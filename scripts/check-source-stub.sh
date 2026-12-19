#!/usr/bin/env bash
# Drift check: verify the AdventureWorksSource stub matches the restored AdventureWorks2022.
# Builds the stub dacpac and runs a read-only SqlPackage DeployReport against the dev instance.
# Objects that exist only in AdventureWorks are ignored (Drop*NotInSource=False); any
# remaining operation, or a failed plan verification (exit code from sqlpackage), means a
# stub definition differs from the real database.
source "$(dirname "$0")/lib.sh"

PROJ="$REPO_ROOT/src/sql/AdventureWorksSource/AdventureWorksSource.sqlproj"
DACPAC="$REPO_ROOT/src/sql/AdventureWorksSource/bin/Release/AdventureWorksSource.dacpac"
REPORT_DIR="$REPO_ROOT/artifacts/reports"
REPORT="$REPORT_DIR/source-stub-drift.xml"
mkdir -p "$REPORT_DIR"

log "building stub project"
dotnet build "$PROJ" -c Release -nologo -v quiet

port="$(grep '^MSSQL_DEV_PORT=' "$ENV_FILE" | cut -d= -f2-)"
pw="$(grep '^MSSQL_DEV_SA_PASSWORD=' "$ENV_FILE" | cut -d= -f2-)"

log "comparing stub with AdventureWorks2022 on dev (read-only)"
dotnet sqlpackage /a:DeployReport /q:True /sf:"$DACPAC" \
    /tsn:"127.0.0.1,${port:-14330}" /tdn:AdventureWorks2022 /tu:sa /tp:"$pw" /ttsc:True /op:"$REPORT" \
    /p:DropObjectsNotInSource=False /p:DropIndexesNotInSource=False \
    /p:DropConstraintsNotInSource=False /p:DropDmlTriggersNotInSource=False \
    /p:DropExtendedPropertiesNotInSource=False /p:DropPermissionsNotInSource=False \
    /p:DropRoleMembersNotInSource=False /p:DropStatisticsNotInSource=False \
    /p:ScriptDatabaseOptions=False >/dev/null

if grep -q '<Operation ' "$REPORT"; then
    printf 'ERROR: stub drift detected; operations in %s:\n' "${REPORT#"$REPO_ROOT"/}" >&2
    grep -o '<Operation Name="[^"]*">\(<Item Value="[^"]*"[^>]*>\)*' "$REPORT" \
        | sed -E 's/<Operation Name="([^"]*)">/  \1: /; s/<Item Value="([^"]*)"[^>]*>/\1 /g' >&2
    exit 1
fi
log "OK: stub matches AdventureWorks2022 (report: ${REPORT#"$REPO_ROOT"/})"
