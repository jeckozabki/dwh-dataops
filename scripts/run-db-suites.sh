#!/usr/bin/env bash
# Core of the database tests, shared by local runs (scripts/test.sh) and the CI integration job.
# Expects: DWH_SQL_* pointing at a disposable SQL Server, built dacpacs (scripts/build.sh).
#   1. wait until SQL Server accepts connections
#   2. deploy fresh test databases (AwFixture + DwhDemo)
#   3. pytest: integration, dq, (ETL load) smoke, deploy -> JUnit reports in reports/
# Usage: scripts/run-db-suites.sh [extra pytest args]
source "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"

for v in DWH_SQL_HOST DWH_SQL_PORT DWH_SQL_USER DWH_SQL_PASSWORD; do
    [[ -n "${!v:-}" ]] || die "$v is not set"
done
export DWH_REQUIRE_DB=1 DWH_DATABASE="${DWH_DATABASE:-DwhDemo}"
mkdir -p reports artifacts/test

log "waiting for SQL Server at $DWH_SQL_HOST,$DWH_SQL_PORT"
for i in $(seq 1 60); do
    if server="$(dtool server-name 2>/dev/null)"; then break; fi
    (( i == 60 )) && die "SQL Server did not accept connections within 120 s"
    sleep 2
done
log "connected to server '$server'"

log "deploying test databases (log: artifacts/test/deploy.log)"
"$REPO_ROOT/scripts/deploy-test-dbs.sh" > artifacts/test/deploy.log 2>&1 \
    || { tail -30 artifacts/test/deploy.log; die "test database deployment failed"; }

# The deployment scripts check the server's machine name. Locally the test container is named
# sqlserver-test; a CI service container gets a generated name. deploy-test-dbs.sh has just
# proven (tests/support/fixture_db.py guard) that this is a disposable instance, so accept it.
if [[ "$server" != "sqlserver-test" ]]; then
    export DEPLOY_EXPECTED_SERVER="$server"
fi
export DEPLOY_ARCHIVE_DIR="${DEPLOY_ARCHIVE_DIR:-$REPO_ROOT/artifacts/test/deployments}"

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
uv run pytest tests/deploy --junitxml="reports/junit-deploy.xml" "$@" || failed=1

(( failed == 0 )) || die "database tests failed"
log "all database test suites passed"
