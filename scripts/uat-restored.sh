#!/usr/bin/env bash
# Bring a shared UAT database back into the process after the DBA team restored it from a production
# backup (ADR 0008, docs/deployment-runbook.md §10). The restore itself is theirs, on request; it is
# never done from here. Nothing has to be saved before it.
#
#   scripts/uat-restored.sh <uat1|uat2|test> [--release vX.Y.Z] [--base REF] [deploy.sh options...]
#
#   --release  the release production ran when the backup was taken (default: the highest vX.Y.Z)
#   --dacpac   a release dacpac to use instead of --release's (tests)
#   --base     the develop revision to compose on (compose-uat.sh)
#   other options go to deploy.sh (e.g. --allow-irreversible, after approval)
#
# The restore replaced the schema (production's release), the data, the deployment history and the
# users. What UAT held before survives in the deployment archive. Steps:
#   1. check the login is db_owner (else the DBA team still has to run
#      deploy/dba/uat-post-restore.sql); re-map the ETL user;
#   2. adopt the database as the release: it must equal the release's dacpac exactly, otherwise
#      production (or the backup) differs from its release and nothing is registered. The
#      composition UAT held before the restore is recorded as pending. Then close the ETL batches
#      that were running when the backup was taken (they would block every new batch);
#   3. redeploy that composition on the current develop: a normal composition deployment, with its
#      drift check, classification and rollback script (back to the production release).
# If step 3 stops (conflict: exit 5, irreversible: exit 4), the composition stays pending and the
# next deploy-uatN, remove-from-uatN or refresh-uatN starts from it; this script can also be rerun.
source "$(dirname "$0")/lib.sh"

env="${1:-}"; shift || true
case "$env" in
    uat|uat1|uat2|test) ;;
    *) die "only the shared UAT databases are restored from production (uat1|uat2)" ;;
esac
release=""; dacpac=""; compose_args=(--refresh)
while (( $# )); do
    case "$1" in
        --release) release="$2"; shift 2 ;;
        --dacpac) dacpac="$(realpath "$2")"; shift 2 ;;
        --base) compose_args+=(--base "$2"); shift 2 ;;
        *) break ;;
    esac
done
ensure_dwh_env "$env"
verify_target "$env"
root="${DEPLOY_ARCHIVE_DIR:-$REPO_ROOT/.data/deployments}/$(env_history_name "$env")"
work="$(mktemp -d)"; trap 'rm -rf -- "$work"' EXIT

dtool state "$(env_history_name "$env")" > "$work/state.json"
[[ "$(jget "$work/state.json" database_exists)" == "true" ]] || die "[$env] $DWH_DATABASE does not exist (restore not finished?)"
if [[ "$(jget "$work/state.json" history)" == "true" ]]; then
    manifest="$root/$(jget "$work/state.json" ref)/deployment.json"
    [[ -f "$manifest" && -n "$(jget "$manifest" pending_composition)" ]] \
        || die "[$env] $DWH_DATABASE has its deployment history (ref $(jget "$work/state.json" ref)): it was not restored from production; use refresh-uatN"
    log "[$env] already registered at $(jget "$work/state.json" version); its composition is still pending"
else
    # 1. Access.
    dtool is-owner || die "[$env] $DWH_SQL_USER is not db_owner in the restored $DWH_DATABASE: ask the DBA team to run deploy/dba/uat-post-restore.sql on it"
    log "[$env] environment users in the restored database"
    dtool ensure-users | sed 's/^/    /'

    # 2. Adopt it as the production release.
    if [[ -z "$dacpac" ]]; then
        [[ -n "$release" ]] || release="$(uv run --project "$REPO_ROOT" python "$REPO_ROOT/scripts/release.py" --repo "$REPO_ROOT" previous-release 999999.0.0)"
        [[ -n "$release" ]] || die "no release tag found: pass --release vX.Y.Z"
        log "[$env] expecting the schema of release $release"
        "$REPO_ROOT/scripts/release-dacpac.sh" "$release" "$work/release" >/dev/null
        dacpac="$work/release/DwhDemo.dacpac"
    fi
    dtool last-composition "$root" > "$work/last.json"
    if [[ -z "$(jget "$work/last.json" ref)" ]]; then
        log "[$env] WARNING: the archive has no deployment of this database: only develop will be deployed"
    else
        log "[$env] before the restore: deployment $(jget "$work/last.json" ref)"
    fi
    # An empty composition is still pending: develop has to be deployed again.
    python3 - "$work/last.json" "$work/pending.json" <<'PY'
import json, sys
comp = json.load(open(sys.argv[1]))["composition"] or {"features": []}
for f in comp["features"]:
    print(f"      + {f['branch']} @ {f['sha'][:8]} (since {f['since']})")
if not comp["features"]:
    print("      (no features under test)")
json.dump(comp, open(sys.argv[2], "w"), indent=2)
PY
    "$REPO_ROOT/scripts/deploy.sh" "$env" --adopt --dacpac "$dacpac" --pending-composition "$work/pending.json" \
        || die "[$env] $DWH_DATABASE is not at ${release:-the given release}. Ask the DBA team when the backup was taken: production may have been at another release (--release). Otherwise production was changed by hand. Nothing was registered."
fi
dtool close-restored-batches | sed 's/^/    /'

# 3. Redeploy what UAT held before the restore.
status=0
"$REPO_ROOT/scripts/compose-uat.sh" "$env" "${compose_args[@]}" --deploy "$@" || status=$?
if (( status )); then
    log "[$env] $DWH_DATABASE is at the production release; the composition is NOT fully back (exit $status, see above)."
    log "[$env] It stays pending unless the deployment was applied: fix the cause, then rerun this, or use deploy-uatN / remove-from-uatN."
    exit "$status"
fi
log "[$env] back in the process. Next: the ETL batch (etl-uatN); open sign-offs need it"
