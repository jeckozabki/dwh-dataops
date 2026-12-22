#!/usr/bin/env bash
# Controlled deployment of DwhDemo.dacpac with a generated rollback script (brief §10).
#
#   scripts/deploy.sh <uat1|uat2|rc|test> [--dacpac FILE] [--composition FILE]
#                     [--allow-irreversible] [--adopt [--pending-composition FILE]]
#                     [--expect-report FILE]
#   (uat is an alias of uat1; environments are defined in scripts/lib.sh)
#   --composition: the dacpac is a shared-UAT composition (scripts/compose-uat.sh); the JSON is
#   archived and recorded in deploy.DeploymentHistory.Composition.
#   --expect-report: a release package's offline deploy report (previous release -> this one).
#   Before publishing, the target's own report must list the same operations, so RC runs the
#   change production will run (brief §9.6 step 4); otherwise nothing is published (exit 1).
#
# Steps: verify target -> find the current version (archived dacpac of the last applied
# deployment) and check for drift -> deploy report + forward script -> classify reversible /
# irreversible (irreversible is blocked, exit 4, unless --allow-irreversible) -> generate the
# rollback script (previous version <- new version) -> publish -> verify target == dacpac ->
# smoke tests -> record deploy.DeploymentHistory + archive.
#
# Never rolls back automatically: on failure it prints the rollback command for a human.
# First deployment into a missing database is a baseline (its rollback drops the database).
# --adopt registers an existing, history-less database that already equals the dacpac.
# --pending-composition (scripts/uat-restored.sh): the composition a restore from production took
# out of the database. It is archived, not recorded as deployed: compose-uat.sh starts from it.
# Archive: ${DEPLOY_ARCHIVE_DIR:-.data/deployments}/<history name>/<ref>/ (uat1 -> uat)
source "$(dirname "$0")/lib.sh"

env="${1:-}"; shift || true
dacpac="$REPO_ROOT/artifacts/dacpac/DwhDemo.dacpac"; allow_irreversible=0; adopt=0; composition=""
expect_report=""; pending=""
while (( $# )); do
    case "$1" in
        --dacpac) dacpac="$(realpath "$2")"; shift 2 ;;
        --composition) composition="$(realpath "$2")"; shift 2 ;;
        --allow-irreversible) allow_irreversible=1; shift ;;
        --adopt) adopt=1; shift ;;
        --pending-composition) pending="$(realpath "$2")"; shift 2 ;;
        --expect-report) expect_report="$(realpath "$2")"; shift 2 ;;
        *) die "unknown option: $1" ;;
    esac
done
profile="$(deploy_profile "$env")"
[[ -f "$dacpac" ]] || die "dacpac not found: $dacpac (run 'make build')"
[[ -f "$(dirname "$dacpac")/AdventureWorksSource.dacpac" ]] || die "AdventureWorksSource.dacpac must sit next to $dacpac"
ensure_dwh_env "$env"
database="$DWH_DATABASE"
henv="$(env_history_name "$env")"   # deploy.DeploymentHistory.Environment and archive directory
started="$(date -u +%Y-%m-%dT%H:%M:%S.000)"
commit="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"
dirty=""; git -C "$REPO_ROOT" diff --quiet HEAD 2>/dev/null || dirty="-dirty"
ref="$(date -u +%Y%m%dT%H%M%SZ)-${commit:0:8}${dirty}"
root="${DEPLOY_ARCHIVE_DIR:-$REPO_ROOT/.data/deployments}/$henv"
dir="$root/$ref"
mkdir -p "$dir/previous"
if [[ -n "$composition" ]]; then
    [[ -f "$composition" ]] || die "composition not found: $composition"
    cp "$composition" "$dir/composition.json"
fi

# 1. Target verification -------------------------------------------------------------------
verify_target "$env"

# 2. Current version and drift -------------------------------------------------------------
dtool state "$henv" > "$dir/state-before.json"
new_info="$(dtool dacinfo "$dacpac")"; echo "$new_info" > "$dir/dacinfo.json"
new_version="$(jget "$dir/dacinfo.json" version)"; new_sha="$(jget "$dir/dacinfo.json" sha256)"
cp "$dacpac" "$(dirname "$dacpac")/AdventureWorksSource.dacpac" "$dir/"
db_exists="$(jget "$dir/state-before.json" database_exists)"
has_history="$(jget "$dir/state-before.json" history)"

manifest() {  # write deployment.json from the variables collected so far
    python3 - "$dir/deployment.json" <<PY
import json, os, sys
comp = "$dir/composition.json"
json.dump({k: v for k, v in {
    "environment": "$henv", "action": "$action", "ref": "$ref", "database": "$database",
    "version": "$new_version", "sha256": "$new_sha",
    "previous_version": "${prev_version:-}" or None, "previous_sha256": "${prev_sha:-}" or None,
    "deploy_report_sha256": "${report_sha:-}" or None,
    "rollback_script_sha256": "${rollback_sha:-}" or None,
    "reversible": {"1": True, "0": False}.get("${reversible:-}"),
    "baseline": "${baseline:-0}" == "1",
    "commit_sha": "$commit" or None, "pipeline_id": "${CI_PIPELINE_ID:-}" or None,
    "archive": "$dir", "status": "$status", "schema_applied": "${schema_applied:-0}" == "1",
    "started_at_utc": "$started", "notes": """${notes:-}""" or None,
    "composition": json.load(open(comp)) if os.path.exists(comp) else None,
    # The composition this deployment replaces: a rollback restores it (rollback.sh).
    "previous_composition": json.load(open("$dir/state-before.json")).get("composition"),
    # A composition waiting to be redeployed after a restore from production (uat-restored.sh).
    # The deployment that replaces that state keeps it, so that its rollback can restore it too.
    "pending_composition": json.load(open("$pending")) if "$pending" else None,
    "previous_pending_composition": (json.load(open("${prev_dir:-}/deployment.json")).get("pending_composition")
        if os.path.exists("${prev_dir:-}/deployment.json") else None),
}.items()}, open(sys.argv[1], "w"), indent=2)
PY
}

if (( adopt )); then
    [[ "$db_exists" == "true" && "$has_history" == "false" ]] \
        || die "[$env] --adopt needs an existing database without deployment history"
    action=adopt
    if ! assert_target_matches "$dacpac" "$profile" "$dir/adopt-check.xml"; then
        report_operations "$dir/adopt-check.xml" || true
        die "[$env] database differs from the dacpac (above: what would make it equal); cannot adopt it as version $new_version"
    fi
    status=Succeeded; schema_applied=1; notes="existing database adopted as version $new_version"
    manifest; id="$(dtool record "$dir/deployment.json")"
    log "[$env] adopted $database as version $new_version (history id $id, ref $ref)"
    exit 0
fi

action=deploy
if [[ "$db_exists" != "true" ]]; then
    baseline=1
    log "[$env] $database does not exist: baseline deployment (its rollback drops the database)"
elif [[ "$has_history" != "true" ]]; then
    die "[$env] $database exists without deployment history; verify it, then register it with --adopt (restored from production? scripts/uat-restored.sh)"
else
    # The archive is found by ref under DEPLOY_ARCHIVE_DIR (not by the recorded absolute path),
    # so it can move, e.g. from the working copy to the runner's archive volume.
    prev_dir="$root/$(jget "$dir/state-before.json" ref)"
    prev_version="$(jget "$dir/state-before.json" version)"; prev_sha="$(jget "$dir/state-before.json" sha256)"
    [[ -f "$prev_dir/DwhDemo.dacpac" ]] || die "[$env] archived dacpac of the current version not found in $prev_dir"
    [[ "$(sha256sum "$prev_dir/DwhDemo.dacpac" | cut -d' ' -f1)" == "$prev_sha" ]] \
        || die "[$env] archived dacpac in $prev_dir does not match the recorded SHA-256"
    cp "$prev_dir/DwhDemo.dacpac" "$prev_dir/AdventureWorksSource.dacpac" "$dir/previous/"
    log "[$env] current version $prev_version (ref $(jget "$dir/state-before.json" ref)); checking for drift"
    if ! assert_target_matches "$dir/previous/DwhDemo.dacpac" "$profile" "$dir/drift-check.xml"; then
        report_operations "$dir/drift-check.xml" || true
        die "[$env] drift: the database no longer equals version $prev_version; a rollback script would not be exact. Investigate before deploying."
    fi
    if [[ "$prev_sha" == "$new_sha" ]]; then
        # A composition can change without changing the schema (a feature's non-SQL commit, or
        # a feature that dropped out after its merge). It must still be recorded, because the
        # sign-off checks the composition that is deployed.
        if [[ -z "$composition" ]] || dtool same-composition "$dir/state-before.json" "$dir/composition.json"; then
            log "[$env] version $new_version (same dacpac) is already deployed; nothing to do"
            touch "$dir/NOTHING_TO_DEPLOY"; exit 0
        fi
        log "[$env] same schema, new composition: recording it (the publish changes nothing)"
    fi
fi

# 3. Forward report, script and classification -------------------------------------------
log "[$env] deploy report and forward script for version $new_version"
dotnet sqlpackage /a:DeployReport /q:True /sf:"$dacpac" /pr:"$profile" "${DWH_TARGET[@]}" /op:"$dir/deploy-report.xml" >/dev/null
dotnet sqlpackage /a:Script /q:True /sf:"$dacpac" /pr:"$profile" "${DWH_TARGET[@]}" /op:"$dir/deploy.sql" >/dev/null
# Role permissions the new version no longer grants: SqlPackage's publish leaves them (see
# role_permission_revokes in lib.sh), so they are revoked explicitly right after publishing.
: > "$dir/role-revokes.txt"
[[ "${baseline:-0}" == "1" ]] || role_permission_revokes "$dacpac" "$profile" "$dir/role-revokes.txt"
if [[ -s "$dir/role-revokes.txt" ]]; then
    { printf 'USE [%s];\nGO\n' "$database"; sed 's/$/\nGO/' "$dir/role-revokes.txt"; } > "$dir/role-revokes.sql"
    { printf '\nGO\n/* Applied by scripts/deploy.sh after the publish: role permissions not in %s */\n' "$new_version"
      cat "$dir/role-revokes.sql"; } >> "$dir/deploy.sql"
fi
report_sha="$(sha256sum "$dir/deploy-report.xml" | cut -d' ' -f1)"
if [[ -n "$expect_report" ]]; then
    if ! dtool same-operations "$expect_report" "$dir/deploy-report.xml" > "$dir/expected-report-diff.txt"; then
        sed 's/^/    /' "$dir/expected-report-diff.txt"
        touch "$dir/BLOCKED"
        die "[$env] the target would not get the release package's changes (above): is it at the package's previous release, without drift? Nothing was published."
    fi
    sed 's/^/    /' "$dir/expected-report-diff.txt"
    log "[$env] the target's changes equal the release package's forward script"
fi
report_operations "$dir/deploy-report.xml" | sed 's/^/    /' || true
[[ -s "$dir/role-revokes.txt" ]] && sed 's/^/      Revoke (role permission): /' "$dir/role-revokes.txt"
dtool classify "$dir/deploy-report.xml" > "$dir/classification.json"
if [[ "$(jget "$dir/classification.json" irreversible)" == "true" ]]; then
    reversible=0
    log "[$env] IRREVERSIBLE change (data loss the rollback cannot undo):"
    python3 -c 'import json,sys; [print("    -", r) for r in json.load(open(sys.argv[1]))["reasons"]]' "$dir/classification.json"
    if (( ! allow_irreversible )); then
        touch "$dir/BLOCKED"
        log "[$env] blocked. Prefer expand/migrate/contract; or re-run with --allow-irreversible after human approval."
        exit 4
    fi
    log "[$env] --allow-irreversible given: proceeding with explicit approval"
else
    reversible=1
    log "[$env] classification: reversible"
fi

# 4. Rollback script ------------------------------------------------------------------------
if [[ "${baseline:-0}" == "1" ]]; then
    cat > "$dir/rollback.sql" <<SQL
/* Rollback of baseline deployment $ref ($database $new_version on $env).
   The database did not exist before this deployment: rolling back drops it, including all data. */
:on error exit
:setvar DatabaseName "$database"
USE [master];
GO
IF DB_ID(N'\$(DatabaseName)') IS NOT NULL
BEGIN
    ALTER DATABASE [\$(DatabaseName)] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE [\$(DatabaseName)];
END;
GO
SQL
    echo '["the whole database (baseline deployment)"]' > "$dir/rollback-discards.json"
else
    log "[$env] generating rollback script ($new_version -> $prev_version)"
    # Offline (dacpac vs dacpac): no environment users are involved, so DropPermissionsNotInSource
    # is safe here and makes the rollback revoke permissions the deployment granted.
    rb_args=(/sf:"$dir/previous/DwhDemo.dacpac" /tf:"$dir/DwhDemo.dacpac" /tdn:"$database" /pr:"$profile"
             /p:BlockOnPossibleDataLoss=False /p:DropPermissionsNotInSource=True)
    dotnet sqlpackage /a:Script /q:True "${rb_args[@]}" /op:"$dir/rollback.body.sql" >/dev/null
    dotnet sqlpackage /a:DeployReport /q:True "${rb_args[@]}" /op:"$dir/rollback-report.xml" >/dev/null
    dtool discards "$dir/rollback-report.xml" > "$dir/rollback-discards.json"
    data_undo="$REPO_ROOT/deploy/rollback/$new_version.sql"
    {
        printf '/* Rollback of deployment %s: %s %s -> %s on %s.\n' "$ref" "$database" "$new_version" "$prev_version" "$env"
        printf '   Generated by scripts/deploy.sh (sqlpackage Script, previous dacpac vs deployed dacpac).\n'
        printf '   Apply only with scripts/rollback.sh, which checks the target still equals %s. */\n' "$new_version"
        sed $'1s/^\xEF\xBB\xBF//' "$dir/rollback.body.sql"   # drop the BOM: it is no longer at the file start
        if [[ -f "$data_undo" ]]; then
            printf '\nGO\n/* Data undo for %s (deploy/rollback/%s.sql) */\n' "$new_version" "$new_version"
            cat "$data_undo"
        fi
    } > "$dir/rollback.sql"
    rm -f -- "$dir/rollback.body.sql"
fi
rollback_sha="$(sha256sum "$dir/rollback.sql" | cut -d' ' -f1)"
log "[$env] rollback would discard: $(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("; ".join(d) if d else "nothing")' "$dir/rollback-discards.json")"

# 5. Publish ---------------------------------------------------------------------------------
log "[$env] publishing $new_version"
publish_args=(/a:Publish /q:True /sf:"$dacpac" /pr:"$profile" "${DWH_TARGET[@]}")
(( allow_irreversible )) && publish_args+=(/p:BlockOnPossibleDataLoss=False)
if ! dotnet sqlpackage "${publish_args[@]}" > "$dir/publish.log" 2>&1; then
    tail -15 "$dir/publish.log"
    status=Failed; schema_applied=0; notes="publish failed; see publish.log"
    manifest
    [[ "${baseline:-0}" == "1" ]] || dtool record "$dir/deployment.json" >/dev/null || true
    die "[$env] publish failed. SqlPackage runs the deployment in a transaction where possible; check the target with: scripts/deploy.sh $env (drift check) before retrying."
fi
if [[ -s "$dir/role-revokes.txt" ]]; then
    log "[$env] revoking role permissions not in $new_version"
    dtool apply "$dir/role-revokes.sql" > /dev/null
fi

# 6. Verify the target equals the dacpac (makes the rollback script exact) -------------------
if ! assert_target_matches "$dacpac" "$profile" "$dir/verify.xml"; then
    status=Failed; schema_applied=0; notes="published, but the target differs from the dacpac"
    manifest; dtool record "$dir/deployment.json" >/dev/null || true
    die "[$env] target differs from the dacpac after publishing (see $dir/verify.xml)"
fi
schema_applied=1
if [[ "${baseline:-0}" == "1" ]]; then
    # A new database has no environment users yet (they are not part of the project).
    log "[$env] environment users in the new database"
    dtool ensure-users | sed 's/^/    /'
fi

# 7. Smoke tests -------------------------------------------------------------------------------
log "[$env] smoke tests"
if (cd "$REPO_ROOT" && uv run pytest tests/smoke -q --junitxml="$dir/smoke-junit.xml") > "$dir/smoke.log" 2>&1; then
    status=Succeeded; notes="${baseline:+baseline deployment; }smoke tests passed"
else
    status=Failed; notes="published; smoke tests failed (see smoke.log)"
fi
tail -1 "$dir/smoke.log" | sed 's/^/    /'

# 8. Record -----------------------------------------------------------------------------------
manifest
id="$(dtool record "$dir/deployment.json")"
log "[$env] recorded deployment $id (ref $ref), status $status; archive: ${dir#"$REPO_ROOT"/}"
if [[ "$status" != "Succeeded" ]]; then
    log "[$env] the deployment is live but failed its smoke tests. Decide: fix forward, or roll back with"
    log "      scripts/rollback.sh $env $ref --confirm"
    exit 1
fi
log "[$env] done. Rollback (human-approved only): scripts/rollback.sh $env $ref --confirm"
