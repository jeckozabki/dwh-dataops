#!/usr/bin/env bash
# Helper for the end-to-end demonstration (docs/demo-script.md). Read-only: it never pushes,
# merges, deploys, rolls back or tags - those steps stay explicit, approved actions.
#   scripts/demo.sh preflight   check everything the live demo needs
#   scripts/demo.sh status      UAT version and history, last ETL batches, recent pipelines
source "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"

ok=0; bad=0
check() {   # check "<description>" <command...>
    local what="$1"; shift
    if "$@" >/dev/null 2>&1; then printf '  ok    %s\n' "$what"; ok=$((ok + 1))
    else printf '  FAIL  %s\n' "$what"; bad=$((bad + 1)); fi
}
healthy() { [[ "$(docker inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" == healthy ]]; }
runner_online() { ./scripts/runner.sh status 2>/dev/null | grep -q 'status=online'; }
ci_var() { glab variable get "$1" >/dev/null 2>&1 || glab variable list 2>/dev/null | grep -q "^$1[[:space:]]"; }
develop_protected() { glab api projects/:id/protected_branches/develop >/dev/null 2>&1; }
uat_logins() {
    ./scripts/sql.sh uat "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.server_principals WHERE name IN (N'dwh_deployer', N'dwh_etl')" \
        | tail -1 | grep -q '^2$'
}
uat_has_history() {
    ./scripts/sql.sh uat "SET NOCOUNT ON; SELECT COUNT(*) FROM DwhDemo.deploy.DeploymentHistory" | tail -1 | grep -qv '^0$'
}
archive_has_current() {
    local ref
    ref="$(./scripts/sql.sh uat "SET NOCOUNT ON; SELECT TOP (1) DeploymentRef FROM DwhDemo.deploy.DeploymentHistory WHERE SchemaApplied = 1 ORDER BY DeploymentId DESC" | tail -1 | tr -d '[:space:]')"
    [[ -n "$ref" ]] && ./scripts/runner.sh archive uat1 2>/dev/null | grep -qx "  $ref"
}

case "${1:-}" in
preflight)
    log "preflight for the end-to-end demo"
    check "git working tree clean"                    git diff --quiet HEAD
    check "glab logged in to gitlab.com"              glab auth status
    check "sqlserver-dev healthy"                     healthy dwh-sqlserver-dev
    check "sqlserver-uat healthy"                     healthy dwh-sqlserver-uat
    check "UAT logins dwh_deployer / dwh_etl exist"   uat_logins
    check "UAT DwhDemo has deployment history"        uat_has_history
    check "archive holds the current UAT version"     archive_has_current
    check "local runner online (tag uat-local)"       runner_online
    check "develop is a protected branch"             develop_protected
    check "CI variable MSSQL_CI_SA_PASSWORD"          ci_var MSSQL_CI_SA_PASSWORD
    check "CI variable UAT_DEPLOYER_PASSWORD"         ci_var UAT_DEPLOYER_PASSWORD
    check "CI variable UAT_ETL_PASSWORD"              ci_var UAT_ETL_PASSWORD
    log "$ok ok, $bad failed"
    (( bad == 0 ))
    ;;
status)
    log "UAT deployment history"
    make -s deploy-history
    log "UAT ETL batches (latest 5)"
    ./scripts/sql.sh uat "SET NOCOUNT ON; SELECT TOP (5) BatchId, WindowFrom, WindowTo, Status, StartedAtUtc FROM DwhDemo.etl.Batch ORDER BY BatchId DESC"
    log "recent pipelines"
    glab api "projects/:id/pipelines?per_page=5" | python3 -c '
import json, sys
for p in json.load(sys.stdin):
    pid, ref, source, status = p["id"], p["ref"], p["source"], p["status"]
    print(f"  {pid}  {ref:<34} {source:<20} {status}")'
    ;;
*)
    sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
