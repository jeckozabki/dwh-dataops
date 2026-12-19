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

sqlpackage_target_args dev

log "comparing stub with AdventureWorks2022 on dev (read-only)"
dotnet sqlpackage /a:DeployReport /q:True /sf:"$DACPAC" \
    "${TARGET_ARGS[@]}" /tdn:AdventureWorks2022 /op:"$REPORT" \
    /p:DropObjectsNotInSource=False /p:DropIndexesNotInSource=False \
    /p:DropConstraintsNotInSource=False /p:DropDmlTriggersNotInSource=False \
    /p:DropExtendedPropertiesNotInSource=False /p:DropPermissionsNotInSource=False \
    /p:DropRoleMembersNotInSource=False /p:DropStatisticsNotInSource=False \
    /p:ScriptDatabaseOptions=False >/dev/null

if ! report_operations "$REPORT" >&2; then
    die "stub drift detected; see ${REPORT#"$REPO_ROOT"/}"
fi
log "OK: stub matches AdventureWorks2022 (report: ${REPORT#"$REPO_ROOT"/})"
