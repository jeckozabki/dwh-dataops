#!/usr/bin/env bash
# Run the database test suites against a fresh, disposable SQL Server (sqlserver-test).
#   1. start the ephemeral container (compose profile "test", no volumes)
#   2. build the dacpacs and deploy fresh test databases (AwFixture + DwhDemo)
#   3. pytest: integration, then dq, then smoke (after one normal ETL load, as after a deploy),
#      then deploy (deploy.sh / rollback.sh round trips on scratch databases)
#   4. remove the container again (KEEP=1 keeps it running for iterating)
# Dev and UAT are never touched. JUnit reports go to reports/.
# Usage: scripts/test.sh [extra pytest args]
source "$(dirname "$0")/lib.sh"

"$REPO_ROOT/scripts/init-env.sh" >/dev/null
teardown() {
    if [[ "${KEEP:-0}" == "1" ]]; then
        log "KEEP=1: leaving dwh-sqlserver-test running (remove with: make test-env-down)"
    else
        log "removing the test container"
        compose --profile test rm -sfv sqlserver-test >/dev/null 2>&1 || true
    fi
}
trap teardown EXIT

log "starting sqlserver-test"
compose --profile test up -d --wait sqlserver-test >/dev/null
export_dwh_env test
export DWH_REQUIRE_DB=1

mkdir -p "$REPO_ROOT/reports" "$REPO_ROOT/artifacts/test"
"$REPO_ROOT/scripts/build.sh" >/dev/null
log "deploying test databases (log: artifacts/test/deploy.log)"
"$REPO_ROOT/scripts/deploy-test-dbs.sh" > "$REPO_ROOT/artifacts/test/deploy.log" 2>&1 \
    || { tail -20 "$REPO_ROOT/artifacts/test/deploy.log"; die "test database deployment failed"; }

cd "$REPO_ROOT"
failed=0
for suite in integration dq; do
    log "pytest tests/$suite"
    uv run pytest "tests/$suite" --junitxml="reports/junit-$suite.xml" "$@" || failed=1
done

log "loading windows A+B with the runner, then pytest tests/smoke"
uv run dwh-etl run --from 2024-01-01 --to 2024-02-29 > artifacts/test/etl-before-smoke.log 2>&1 \
    || { cat artifacts/test/etl-before-smoke.log; failed=1; }
uv run pytest tests/smoke --junitxml="reports/junit-smoke.xml" "$@" || failed=1

log "pytest tests/deploy (deploy + rollback scripts on scratch databases)"
DEPLOY_ARCHIVE_DIR="$REPO_ROOT/artifacts/test/deployments" \
    uv run pytest tests/deploy --junitxml="reports/junit-deploy.xml" "$@" || failed=1

(( failed == 0 )) || die "database tests failed"
log "all database test suites passed"
