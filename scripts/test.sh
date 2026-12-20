#!/usr/bin/env bash
# Run the database test suites locally against a fresh, disposable SQL Server (sqlserver-test).
#   1. start the ephemeral container (compose profile "test", no volumes)
#   2. build the dacpacs
#   3. scripts/run-db-suites.sh: deploy fresh test databases, then integration, dq, smoke and
#      deploy suites (the CI integration job runs the same script against a service container)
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

"$REPO_ROOT/scripts/build.sh" >/dev/null
"$REPO_ROOT/scripts/run-db-suites.sh" "$@"
