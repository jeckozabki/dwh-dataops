#!/usr/bin/env bash
# Build the SQL Database Projects. Produces artifacts/dacpac/DwhDemo.dacpac.
source "$(dirname "$0")/lib.sh"

OUT="$REPO_ROOT/artifacts/dacpac"
mkdir -p "$OUT"
log "building DwhDemo (warnings are errors)"
dotnet build "$REPO_ROOT/src/sql/DwhDemo/DwhDemo.sqlproj" -c Release -nologo -v quiet
cp "$REPO_ROOT/src/sql/DwhDemo/bin/Release/DwhDemo.dacpac" "$OUT/"
cp "$REPO_ROOT/src/sql/AdventureWorksSource/bin/Release/AdventureWorksSource.dacpac" "$OUT/"
( cd "$OUT" && sha256sum ./*.dacpac > SHA256SUMS )
log "dacpacs in ${OUT#"$REPO_ROOT"/}:"
cat "$OUT/SHA256SUMS"
