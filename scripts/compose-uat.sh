#!/usr/bin/env bash
# Build (and optionally deploy) the composition of a shared UAT database (brief §9.3, ADR 0007).
#
#   scripts/compose-uat.sh <uat1|uat2> (--feature BRANCH[@SHA] | --remove BRANCH | --refresh)
#                          [--base REF] [--deploy [deploy.sh options...]]
#
#   --feature  add a feature to the composition, or move it to a new commit (default: the tip of
#              origin/BRANCH). The other features stay at the commits already deployed.
#   --remove   take a feature out (its objects are dropped; data loss is blocked by deploy.sh).
#   --refresh  bring in the current develop; nothing else changes.
#   --base     the develop revision to compose on (default origin/develop, else develop).
#   --deploy   then run scripts/deploy.sh with the composed dacpac and composition; remaining
#              options go to deploy.sh (e.g. --allow-irreversible, after approval).
#
# Steps: verify the target -> read the deployed composition (deploy.DeploymentHistory) -> plan the
# next one (scripts/compose.py: features already merged into develop drop out) -> merge it in a
# scratch worktree -> build the dacpac. Output: artifacts/composition/<env>/ (or $COMPOSE_OUT):
# DwhDemo.dacpac, AdventureWorksSource.dacpac, composition.json, build.log.
# Exit codes: 0 composed (and deployed), 2 invalid request, 5 the features conflict or do not
# build together; with --deploy, deploy.sh's codes (1 failed, 4 blocked as irreversible).
# COMPOSE_REPO: the Git repository holding the features (default: this repository).
source "$(dirname "$0")/lib.sh"

env="${1:-}"; shift || true
case "$env" in
    uat|uat1|uat2|test) ;;
    *) die "compositions are deployed to the shared UAT databases only (uat1|uat2)" ;;
esac
repo="${COMPOSE_REPO:-$REPO_ROOT}"
action=(); base=""; deploy=0
while (( $# )); do
    case "$1" in
        --feature|--remove) action=("$1" "$2"); shift 2 ;;
        --refresh) action=(); shift ;;
        --base) base="$2"; shift 2 ;;
        --deploy) deploy=1; shift; break ;;
        *) die "unknown option: $1" ;;
    esac
done

has_origin=0; git -C "$repo" remote get-url origin >/dev/null 2>&1 && has_origin=1
if (( has_origin )) && [[ "${COMPOSE_NO_FETCH:-0}" != "1" ]]; then
    log "[$env] fetching develop and feature branches"
    git -C "$repo" fetch --quiet origin \
        '+refs/heads/develop:refs/remotes/origin/develop' \
        '+refs/heads/feature/*:refs/remotes/origin/feature/*'
fi
[[ -n "$base" ]] || { if (( has_origin )); then base=origin/develop; else base=develop; fi; }

ensure_dwh_env "$env"
verify_target "$env"
out="${COMPOSE_OUT:-$REPO_ROOT/artifacts/composition/$(env_history_name "$env")}"
rm -rf -- "$out"; mkdir -p "$out"; out="$(realpath "$out")"
ctool() { uv run --project "$REPO_ROOT" python "$REPO_ROOT/scripts/compose.py" "$@"; }

# 1. The composition deployed now (none before the first composition deployment).
dtool state "$(env_history_name "$env")" > "$out/state.json"
# After a restore from production the history is production's. The composition to start from is
# then the pending one in the archive (scripts/uat-restored.sh); starting from none would silently
# take every other feature out of the database.
dtool current-composition "$out/state.json" "${DEPLOY_ARCHIVE_DIR:-$REPO_ROOT/.data/deployments}/$(env_history_name "$env")" \
    > "$out/current.json" || die "[$env] cannot tell what this database holds; nothing was changed"

# 2. The next composition.
ctool plan --repo "$repo" --env "$env" --base "$base" --current "$out/current.json" "${action[@]}" \
    > "$out/plan.json"
python3 - "$out/plan.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
print(f"==> {c['environment']}: {c['action']}; develop {c['base']['ref']} @ {c['base']['sha'][:8]}")
for f in c["features"]:
    print(f"      + {f['branch']} @ {f['sha'][:8]} (since {f['since']})")
for f in c["dropped"]:
    print(f"      - {f['branch']} @ {f['sha'][:8]} ({f['reason']})")
if not c["features"]:
    print("      (no features under test: develop only)")
PY

# 2b. Overlaps of the deploying feature with the other features in this database (brief §9.4):
# a shared object means acceptance may have to be repeated. Informational only.
if [[ "${action[0]:-}" == "--feature" ]]; then
    feature_sha="$(python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); b=sys.argv[2].split("@")[0]; print(next(f["sha"] for f in c["features"] if f["branch"] == b))' "$out/plan.json" "${action[1]}")"
    if uv run --project "$REPO_ROOT" python "$REPO_ROOT/scripts/features.py" --repo "$repo" overlap "$feature_sha" --base "$base" > "$out/overlap.json" 2>/dev/null; then
        python3 - "$out/plan.json" "$out/overlap.json" "${action[1]%%@*}" <<'PY'
import json, sys
comp, report, me = json.load(open(sys.argv[1])), json.load(open(sys.argv[2])), sys.argv[3]
here = {f["branch"] for f in comp["features"]} - {me}
hits = [o for o in report["overlaps"] if o["branch"] in here]
for o in hits:
    shared = ", ".join(o["direct"] + o["indirect"])
    print(f"==> overlap: {me} shares objects with {o['branch']} in this database: {shared}")
if here and not hits:
    print(f"==> overlap: none with the other features in this database")
PY
    else
        log "[$env] overlap report unavailable (continuing)"
    fi
fi

# 3. Merge it in a scratch worktree and build it.
work="$(mktemp -d)"
cleanup() { git -C "$repo" worktree remove --force "$work/src" >/dev/null 2>&1 || true; rm -rf -- "$work"; }
trap cleanup EXIT
base_sha="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["base"]["sha"])' "$out/plan.json")"
git -C "$repo" worktree add --quiet --detach "$work/src" "$base_sha"
composed="$(ctool merge --composition "$out/plan.json" --worktree "$work/src")" || exit $?
python3 - "$out/plan.json" "$out/composition.json" "$composed" <<'PY'
import json, sys
c = json.load(open(sys.argv[1])); c["composed_commit"] = sys.argv[3]
json.dump(c, open(sys.argv[2], "w"), indent=2)
PY
log "[$env] composed commit ${composed:0:8} (scratch only, never pushed); building"
if ! dotnet build "$work/src/src/sql/DwhDemo/DwhDemo.sqlproj" -c Release -nologo -v quiet > "$out/build.log" 2>&1; then
    tail -20 "$out/build.log" >&2
    printf 'ERROR: [%s] the composition does not build: the features do not work together (see %s)\n' \
        "$env" "${out#"$REPO_ROOT"/}/build.log" >&2
    exit 5
fi
cp "$work/src/src/sql/DwhDemo/bin/Release/DwhDemo.dacpac" \
   "$work/src/src/sql/AdventureWorksSource/bin/Release/AdventureWorksSource.dacpac" "$out/"
log "[$env] composition built: ${out#"$REPO_ROOT"/}/DwhDemo.dacpac"

# 4. Deploy (manual pipeline job, or break-glass from the host).
if (( deploy )); then
    "$REPO_ROOT/scripts/deploy.sh" "$env" --dacpac "$out/DwhDemo.dacpac" --composition "$out/composition.json" "$@"
fi
