#!/usr/bin/env bash
# Helper for the live demonstration (docs/demo-script.md; phase 1: docs/demo-v0.3.1.md). Read-only: it never pushes, merges,
# deploys, rolls back or tags - those steps stay explicit, approved actions.
#   scripts/demo.sh preflight   check everything the live demo needs (instances, logins, archive,
#                               runner, GitLab settings, CI variables)
#   scripts/demo.sh status      per environment (UAT 1, UAT 2, RC): version, composition, latest
#                               ETL batches; open feature branches; recent pipelines
source "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"

ok=0; bad=0; notes=()
check() {   # check "<description>" <command...>
    local what="$1"; shift
    if "$@" >/dev/null 2>&1; then printf '  ok    %s\n' "$what"; ok=$((ok + 1))
    else printf '  FAIL  %s\n' "$what"; bad=$((bad + 1)); fi
}
info() {    # info "<description>" <command...>: reported, not counted as a failure
    local what="$1"; shift
    if "$@" >/dev/null 2>&1; then printf '  ok    %s\n' "$what"; else printf '  info  not yet: %s\n' "$what"; fi
}
q() { ./scripts/sql.sh "$1" "SET NOCOUNT ON; $2" 2>/dev/null | tail -1 | tr -d '[:space:]'; }
healthy() { [[ "$(docker inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" == healthy ]]; }
runner_online() { ./scripts/runner.sh status 2>/dev/null | grep -q 'status=online'; }
ci_var() { glab variable get "$1" >/dev/null 2>&1 || glab variable list 2>/dev/null | grep -q "^$1[[:space:]]"; }
logins() { [[ "$(q "$1" "SELECT COUNT(*) FROM sys.server_principals WHERE name IN (N'dwh_deployer', N'dwh_etl')")" == 2 ]]; }
deployer_dbcreator() { [[ "$(q "$1" "SELECT IS_SRVROLEMEMBER(N'dbcreator', N'dwh_deployer')")" == 1 ]]; }
db_exists() { [[ "$(q "$1" "SELECT COUNT(*) FROM sys.databases WHERE name = N'$2'")" == 1 ]]; }
has_history() { [[ "$(q "$1" "SELECT COUNT(*) FROM [$2].deploy.DeploymentHistory")" =~ ^[1-9] ]]; }
archive_has_current() {
    local ref
    ref="$(q uat "SELECT TOP (1) DeploymentRef FROM DwhDemo.deploy.DeploymentHistory WHERE SchemaApplied = 1 ORDER BY DeploymentId DESC")"
    [[ -n "$ref" ]] && ./scripts/runner.sh archive uat1 2>/dev/null | grep -qx "  $ref"
}
project() { glab api projects/:id | python3 -c "import json,sys; p=json.load(sys.stdin); sys.exit(0 if str(p.get('$1')) == '$2' else 1)"; }
protected() { glab api "projects/:id/protected_branches/${1//\//%2F}" >/dev/null 2>&1; }
main_frozen() {
    glab api projects/:id/protected_branches/main | python3 -c '
import json, sys
b = json.load(sys.stdin)
sys.exit(0 if all(a["access_level"] == 0 for a in b["push_access_levels"] + b["merge_access_levels"]) else 1)'
}

case "${1:-}" in
preflight)
    log "preflight for the live demo"
    check "git working tree clean"                       git diff --quiet HEAD
    check "glab logged in to gitlab.com"                 glab auth status
    for c in dev uat rc; do check "sqlserver-$c healthy" healthy "dwh-sqlserver-$c"; done
    check "UAT logins dwh_deployer / dwh_etl"            logins uat
    check "RC logins dwh_deployer / dwh_etl"             logins rc
    check "UAT dwh_deployer may create databases"        deployer_dbcreator uat
    check "RC dwh_deployer may create databases"         deployer_dbcreator rc
    check "UAT 1 (DwhDemo) has deployment history"       has_history uat DwhDemo
    check "archive holds the current UAT 1 version"      archive_has_current
    info  "UAT 2 (DwhDemo_UAT2) deployed"                db_exists uat DwhDemo_UAT2
    info  "RC (DwhDemo) deployed (created by 0.4.0-rc.1)" db_exists rc DwhDemo
    check "local runner online (tag uat-local)"          runner_online
    check "default branch is develop"                    project default_branch develop
    check "merge method semi-linear"                     project merge_method rebase_merge
    check "pipelines must succeed"                       project only_allow_merge_if_pipeline_succeeds True
    for b in develop 'feature/*' 'hotfix/*' 'release/*'; do check "$b protected" protected "$b"; done
    check "main frozen"                                  main_frozen
    for v in MSSQL_CI_SA_PASSWORD UAT_DEPLOYER_PASSWORD UAT_ETL_PASSWORD RC_DEPLOYER_PASSWORD RC_ETL_PASSWORD; do
        check "CI variable $v" ci_var "$v"
    done
    log "$ok ok, $bad failed"
    (( bad == 0 ))
    ;;
status)
    for spec in "UAT 1:uat:DwhDemo" "UAT 2:uat:DwhDemo_UAT2" "RC:rc:DwhDemo"; do
        IFS=: read -r name inst db <<<"$spec"
        log "$name ($inst/$db)"
        if ! db_exists "$inst" "$db"; then echo "  not deployed"; continue; fi
        if [[ "$(q "$inst" "SELECT COL_LENGTH(N'[$db].deploy.DeploymentHistory', N'Composition')")" == NULL ]]; then
            # Versions before 0.4.0 have no composition.
            ./scripts/sql.sh "$inst" "SET NOCOUNT ON; SELECT TOP (1) DacVersion, Action, Status, DeploymentRef
                FROM [$db].deploy.DeploymentHistory WHERE SchemaApplied = 1 ORDER BY DeploymentId DESC" 2>/dev/null || true
        else
            ./scripts/sql.sh "$inst" "SET NOCOUNT ON; SELECT TOP (1) DacVersion, Action, Status, DeploymentRef,
                ISNULL(LEFT(JSON_VALUE(Composition, '\$.base.sha'), 8), '-') AS Develop,
                ISNULL((SELECT STRING_AGG(JSON_VALUE(f.value, '\$.branch') + '@' + LEFT(JSON_VALUE(f.value, '\$.sha'), 8), ', ')
                        FROM OPENJSON(Composition, '\$.features') AS f), '-') AS Features
                FROM [$db].deploy.DeploymentHistory WHERE SchemaApplied = 1 ORDER BY DeploymentId DESC" 2>/dev/null || true
        fi
        ./scripts/sql.sh "$inst" "SET NOCOUNT ON; SELECT TOP (3) BatchId, WindowFrom, WindowTo, Status, StartedAtUtc
            FROM [$db].etl.Batch ORDER BY BatchId DESC" 2>/dev/null || true
    done
    log "open feature, release and hotfix branches (origin, not merged into develop)"
    git fetch -q origin 2>/dev/null || true
    git branch -r --no-merged origin/develop --format='  %(refname:short)  %(objectname:short)' \
        | grep -E 'origin/(feature|release|hotfix)/' || echo "  none"
    log "recent pipelines"
    glab api "projects/:id/pipelines?per_page=8" | python3 -c '
import json, sys
for p in json.load(sys.stdin):
    pid, ref, source, status = p["id"], p["ref"], p["source"], p["status"]
    print(f"  {pid}  {ref:<34} {source:<20} {status}")'
    ;;
*)
    sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
