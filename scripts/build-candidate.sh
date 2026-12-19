#!/usr/bin/env bash
# Build a "candidate" DwhDemo.dacpac: the current SQL project with a patch applied, in a scratch
# copy (the working tree is never modified). Used by the rollback tests (tests/deploy) to have a
# second, known version to deploy and roll back.
# Usage: scripts/build-candidate.sh <patch file> <output dir> [dac version]
#   -> <output dir>/DwhDemo.dacpac and AdventureWorksSource.dacpac
# The candidate's DacVersion is set here (default 99.0.0), so the patches never touch the
# project's real version and keep applying after version bumps.
source "$(dirname "$0")/lib.sh"

patch_file="$(realpath "${1:?patch file}")"; out="${2:?output dir}"; version="${3:-99.0.0}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "dac version must look like 1.2.3"
mkdir -p "$out"; out="$(realpath "$out")"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/src/sql"
for p in DwhDemo AdventureWorksSource; do
    (cd "$REPO_ROOT/src/sql" && tar --exclude=bin --exclude=obj -cf - "$p") | tar -xf - -C "$work/src/sql"
done
cp "$REPO_ROOT/global.json" "$work/"
git -C "$work/src/sql" apply -p1 "$patch_file"   # git apply: no extra tool needed in CI
sed -i -E "s|<DacVersion>[^<]*</DacVersion>|<DacVersion>$version</DacVersion>|" "$work/src/sql/DwhDemo/DwhDemo.sqlproj"
grep -q "<DacVersion>$version</DacVersion>" "$work/src/sql/DwhDemo/DwhDemo.sqlproj" || die "could not set DacVersion"
dotnet build "$work/src/sql/DwhDemo/DwhDemo.sqlproj" -c Release -nologo -v quiet >/dev/null
cp "$work/src/sql/DwhDemo/bin/Release/DwhDemo.dacpac" \
   "$work/src/sql/AdventureWorksSource/bin/Release/AdventureWorksSource.dacpac" "$out/"
log "candidate built from ${patch_file#"$REPO_ROOT"/}: ${out#"$REPO_ROOT"/}/DwhDemo.dacpac"
