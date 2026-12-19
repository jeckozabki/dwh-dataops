#!/usr/bin/env bash
# Deploy fresh *test* databases: the AwFixture source (AdventureWorksSource.dacpac + seed data)
# and the DwhDemo warehouse (profile ci.publish.xml, SourceDatabase=AwFixture).
# Connection: DWH_SQL_HOST / DWH_SQL_PORT / DWH_SQL_USER / DWH_SQL_PASSWORD only, so the same
# script runs against the local sqlserver-test container and the CI service container.
# Existing test databases are dropped first; tests/support/fixture_db.py refuses to do that on
# any server hosting AdventureWorks or UAT deployment history.
# Usage: scripts/deploy-test-dbs.sh        (needs `make build` artifacts)
source "$(dirname "$0")/lib.sh"

for v in DWH_SQL_HOST DWH_SQL_PORT DWH_SQL_USER DWH_SQL_PASSWORD; do
    [[ -n "${!v:-}" ]] || die "$v is not set (locally use scripts/test.sh, which sets it)"
done
DACPACS="$REPO_ROOT/artifacts/dacpac"
[[ -f "$DACPACS/DwhDemo.dacpac" && -f "$DACPACS/AdventureWorksSource.dacpac" ]] \
    || die "dacpacs not found; run 'make build' first"

admin() { (cd "$REPO_ROOT" && uv run --project "$REPO_ROOT" python -m support.fixture_db "$@"); }
export PYTHONPATH="$REPO_ROOT/tests:$REPO_ROOT/src/python${PYTHONPATH:+:$PYTHONPATH}"

TARGET=(/tsn:"$DWH_SQL_HOST,$DWH_SQL_PORT" /tu:"$DWH_SQL_USER" /tp:"$DWH_SQL_PASSWORD" /ttsc:True)

log "checking the target is a disposable test instance"
admin guard
log "dropping previous test databases (if any)"
admin drop

log "publishing fixture source AwFixture"
dotnet sqlpackage /a:Publish /q:True /sf:"$DACPACS/AdventureWorksSource.dacpac" "${TARGET[@]}" \
    /tdn:AwFixture /p:BlockOnPossibleDataLoss=True /p:ScriptDatabaseOptions=False
log "seeding AwFixture (tests/fixtures/source_seed.sql)"
admin seed

log "publishing DwhDemo (profile ci.publish.xml)"
dotnet sqlpackage /a:Publish /q:True /sf:"$DACPACS/DwhDemo.dacpac" \
    /pr:"$REPO_ROOT/deploy/profiles/ci.publish.xml" "${TARGET[@]}"
log "test databases ready"
