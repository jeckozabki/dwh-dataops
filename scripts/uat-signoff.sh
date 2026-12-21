#!/usr/bin/env bash
# Record the UAT sign-off of a feature commit (brief §9.2 step 5, ADR 0007).
#
#   scripts/uat-signoff.sh <feature/BRANCH> <SHA> <uat1|uat2|test> [<env>...]
#
# A sign-off is bound to one commit. It is recorded only if, in one of the given environments:
#   - the latest applied deployment succeeded and its composition holds BRANCH at SHA, and
#   - the latest ETL batch started after that deployment succeeded.
# The first environment that satisfies both is recorded in its deployment archive,
# <archive>/<uat|uat2>/signoffs/<branch>/<sha>.json, and copied to artifacts/signoff/
# (or $SIGNOFF_OUT). The pipeline job (uat-signoff) is run by the tester, so the person who ran it
# (GITLAB_USER_LOGIN, else $USER) is who signed off; SIGNOFF_NOTE is recorded with it.
# Exit codes: 0 signed off, 1 not signed off (the reasons are printed), 2 usage.
source "$(dirname "$0")/lib.sh"

branch="${1:-}"; sha="${2:-}"; shift 2 || true
usage() { echo "usage: scripts/uat-signoff.sh <feature/BRANCH> <SHA> <uat1|uat2|test>..." >&2; exit 2; }
[[ "$branch" =~ ^feature/[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || usage
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || usage
(( $# )) || usage
for env in "$@"; do
    case "$env" in uat1|uat2|test) ;; *) usage ;; esac
done

out="${SIGNOFF_OUT:-$REPO_ROOT/artifacts/signoff}"
mkdir -p "$out"; out="$(realpath "$out")"
log "sign-off of $branch @ ${sha:0:8}"
for env in "$@"; do
    henv="$(env_history_name "$env")"
    evidence="$out/evidence-$env.json"; rm -f -- "$evidence"
    # One subshell per environment: each has its own database (UAT 1 and 2 share an instance).
    if ! (
        export DWH_DATABASE; DWH_DATABASE="$(env_database "$env")" || exit 1
        ensure_dwh_env "$env"
        verify_target "$env" >/dev/null
        dtool signoff-evidence "$henv" "$branch" "$sha" > "$evidence"
    ); then
        python3 -c 'import json,sys; [print(f"    {sys.argv[2]}: {r}") for r in json.load(open(sys.argv[1]))["reasons"]]' \
            "$evidence" "$env" 2>/dev/null || echo "    $env: could not be checked"
        continue
    fi
    slug="${branch#feature/}"; slug="${slug//\//-}"
    root="${DEPLOY_ARCHIVE_DIR:-$REPO_ROOT/.data/deployments}/$henv/signoffs/$slug"
    mkdir -p "$root"
    COMMIT_AUTHOR_EMAIL="$(git -C "$REPO_ROOT" log -1 --format=%ae "$sha" 2>/dev/null || true)" \
    python3 - "$evidence" "$root/$sha.json" "$env" <<'PY'
import datetime as dt, json, os, sys
evidence, target, env = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3]
record = {
    "branch": evidence["branch"], "sha": evidence["sha"], "environment": env,
    "database": evidence["database"],
    "signed_off_by": os.environ.get("GITLAB_USER_LOGIN") or os.environ.get("USER") or "unknown",
    "signed_off_at_utc": dt.datetime.now(dt.UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "note": os.environ.get("SIGNOFF_NOTE") or None,
    "pipeline_id": os.environ.get("CI_PIPELINE_ID") or None,
    "job_url": os.environ.get("CI_JOB_URL") or None,
    "deployment": evidence["deployment"], "batch": evidence["batch"],
    # Acceptance is the business tester's, not the developer's (brief §14): recorded, and warned.
    "signed_off_by_author": bool(os.environ.get("GITLAB_USER_EMAIL"))
        and os.environ.get("GITLAB_USER_EMAIL") == os.environ.get("COMMIT_AUTHOR_EMAIL"),
}
if record["signed_off_by_author"]:
    print("WARNING: the commit's author signed off their own feature; acceptance should be the tester's")
json.dump(record, open(target, "w"), indent=2)
PY
    cp "$root/$sha.json" "$out/signoff.json"
    dep_ref="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["deployment"]["ref"])' "$out/signoff.json")"
    batch_id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["batch"]["id"])' "$out/signoff.json")"
    log "[$env] signed off: $branch @ ${sha:0:8} (deployment $dep_ref, ETL batch $batch_id)"
    log "recorded: ${root#"$REPO_ROOT"/}/$sha.json"
    exit 0
done
die "not signed off: deploy this commit to UAT (deploy-uat1 or deploy-uat2), run the ETL batch, test it, then sign off"
