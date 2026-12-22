#!/usr/bin/env bash
# Apply the rollback script of a deployment (human-approved only; never run automatically).
#
#   scripts/rollback.sh <uat1|uat2|rc|test> <deployment-ref> --confirm   (uat = uat1)
#
# The operator must also type the database name (or set CONFIRM_DATABASE to it, e.g. in a
# manual CI job). Checks before applying:
#   * the deployment is the environment's current version (nothing deployed after it),
#   * the target still equals that deployment's dacpac (otherwise the script is not exact).
# After applying: verifies the target equals the previous version, runs the smoke tests and
# records the rollback in deploy.DeploymentHistory. Data loaded after the deployment stays;
# data held only in objects the deployment added is lost (listed before confirmation).
source "$(dirname "$0")/lib.sh"

env="${1:-}"; ref="${2:-}"; confirm="${3:-}"
profile="$(deploy_profile "$env")"
[[ -n "$ref" ]] || die "usage: scripts/rollback.sh <uat1|uat2|rc|test> <deployment-ref> --confirm"
henv="$(env_history_name "$env")"
root="${DEPLOY_ARCHIVE_DIR:-$REPO_ROOT/.data/deployments}/$henv"
src="$root/$ref"
[[ -f "$src/deployment.json" && -f "$src/rollback.sql" ]] || die "no archived deployment $ref in ${root#"$REPO_ROOT"/}"
[[ "$(jget "$src/deployment.json" action)" == "deploy" ]] || die "$ref is not a deployment"
[[ "$(sha256sum "$src/rollback.sql" | cut -d' ' -f1)" == "$(jget "$src/deployment.json" rollback_script_sha256)" ]] \
    || die "rollback.sql of $ref does not match its recorded SHA-256; refusing"

ensure_dwh_env "$env"
database="$(jget "$src/deployment.json" database)"
[[ "$database" == "$DWH_DATABASE" ]] || die "deployment $ref targeted $database, but DWH_DATABASE is $DWH_DATABASE"
new_version="$(jget "$src/deployment.json" version)"
baseline="$(jget "$src/deployment.json" baseline)"
prev_version="$(jget "$src/deployment.json" previous_version)"

echo "Rollback of deployment $ref on $env"
echo "  database : $database"
if [[ "$baseline" == "true" ]]; then
    echo "  effect   : baseline deployment -> the database is DROPPED"
else
    echo "  effect   : version $new_version -> $prev_version"
fi
echo "  discards : $(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("; ".join(d) if d else "nothing (no data is held only by objects this deployment added)")' "$src/rollback-discards.json")"
echo "  script   : ${src#"$REPO_ROOT"/}/rollback.sql"

[[ "$confirm" == "--confirm" ]] || die "review the above, then re-run with --confirm"
typed="${CONFIRM_DATABASE:-}"
if [[ -z "$typed" ]]; then
    [[ -t 0 ]] || die "type the database name to confirm (interactive), or set CONFIRM_DATABASE"
    read -r -p "Type the database name ($database) to confirm: " typed
fi
[[ "$typed" == "$database" ]] || die "confirmation did not match; nothing was changed"

verify_target "$env"

started="$(date -u +%Y-%m-%dT%H:%M:%S.000)"
dtool state "$henv" > "$src/state-before-rollback.json"
[[ "$(jget "$src/state-before-rollback.json" ref)" == "$ref" ]] \
    || die "[$env] $ref is not the current version (current: $(jget "$src/state-before-rollback.json" ref)); only the latest deployment can be rolled back"
assert_target_matches "$src/DwhDemo.dacpac" "$profile" "$src/rollback-precheck.xml" \
    || die "[$env] the target no longer equals version $new_version (drift); the rollback script is not exact. Investigate first."

log "[$env] applying rollback script"
dtool apply "$src/rollback.sql"

if [[ "$baseline" == "true" ]]; then
    if dtool db-exists; then die "[$env] $database still exists after the baseline rollback"; fi
    log "[$env] baseline rolled back: $database dropped (its deployment history went with it; archive kept in ${src#"$REPO_ROOT"/})"
    exit 0
fi

ref_rb="$(date -u +%Y%m%dT%H%M%SZ)-rollback-of-$ref"
dir="$root/$ref_rb"; mkdir -p "$dir"
cp "$src/previous/DwhDemo.dacpac" "$src/previous/AdventureWorksSource.dacpac" "$dir/"
assert_target_matches "$dir/DwhDemo.dacpac" "$profile" "$dir/verify.xml" \
    || die "[$env] after the rollback the target does not equal version $prev_version (see $dir/verify.xml)"
log "[$env] schema verified: target equals version $prev_version"

log "[$env] smoke tests"
if (cd "$REPO_ROOT" && uv run pytest tests/smoke -q --junitxml="$dir/smoke-junit.xml") > "$dir/smoke.log" 2>&1; then
    status=Succeeded; notes="rollback of $ref; smoke tests passed"
else
    status=Failed; notes="rollback of $ref applied; smoke tests failed (see smoke.log)"
fi
python3 - "$dir/deployment.json" <<PY
import json, sys
src = json.load(open("$src/deployment.json"))
json.dump({
    "environment": "$henv", "action": "rollback", "ref": "$ref_rb", "database": "$database",
    "version": src["previous_version"], "sha256": src["previous_sha256"],
    "previous_version": src["version"], "previous_sha256": src["sha256"],
    "rollback_script_sha256": src["rollback_script_sha256"],
    "commit_sha": src.get("commit_sha"), "pipeline_id": "${CI_PIPELINE_ID:-}" or None,
    "archive": "$dir", "status": "$status", "schema_applied": True,
    "started_at_utc": "$started", "notes": "$notes",
    # A shared UAT database returns to the composition it had before the rolled-back deployment;
    # without it the next compose-uat.sh would start from develop alone.
    "composition": src.get("previous_composition"),
    # Back to a database restored from production: its composition is waiting again.
    "pending_composition": src.get("previous_pending_composition"),
}, open(sys.argv[1], "w"), indent=2)
PY
id="$(dtool record "$dir/deployment.json")"
log "[$env] rollback recorded (history id $id, ref $ref_rb), status $status"
[[ "$status" == "Succeeded" ]] || exit 1
