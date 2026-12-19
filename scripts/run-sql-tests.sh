#!/usr/bin/env bash
# Run the T-SQL test scripts in tests/sql against DwhDemo on an environment.
# Setup: loads the June-2014 window (the tests' fixed window) with a normal batch first.
# Each script prints PASS/FAIL rows and raises an error on any failure.
# Usage: scripts/run-sql-tests.sh <dev>
source "$(dirname "$0")/lib.sh"

env="${1:-dev}"
[[ "$env" == "dev" ]] || die "SQL tests only run against dev (they create test batches)"

log "[$env] setup: loading test window 2014-06-01..2014-06-30"
"$REPO_ROOT/scripts/run-etl-sql.sh" "$env" 2014-06-01 2014-06-30 >/dev/null

failed=0
for t in scd2_simulation dq_negative failure_recovery; do
    log "[$env] running tests/sql/$t.sql"
    if out="$(sql_exec "$env" -W < "$REPO_ROOT/tests/sql/$t.sql" 2>&1)"; then
        grep -E ' (PASS|FAIL)$' <<<"$out" | sed 's/^/    /'
    else
        grep -E ' (PASS|FAIL)$|^Msg ' <<<"$out" | sed 's/^/    /'
        failed=$((failed + 1))
    fi
done

(( failed == 0 )) || die "$failed SQL test script(s) failed"
log "[$env] all SQL test scripts passed"
