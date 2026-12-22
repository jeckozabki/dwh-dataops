#!/usr/bin/env bash
# Get the dacpacs of a final release: the files production runs.
#   scripts/release-dacpac.sh <vX.Y.Z> <out dir>
# From the release's promoted package in the registry when there is one (CI only, checksums and
# commit verified). Otherwise (outside CI, or a release before M15) they are built from the tag:
# the same schema, but different bytes.
# Prints the candidate tag of the package on stdout (nothing if built); messages go to stderr.
source "$(dirname "$0")/lib.sh"

tag="${1:-}"; out="${2:-}"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ && -n "$out" ]] || die "usage: scripts/release-dacpac.sh <vX.Y.Z> <out dir>"
mkdir -p "$out"; out="$(realpath "$out")"
commit="$(git -C "$REPO_ROOT" rev-parse --verify --quiet "$tag^{commit}")" || die "release tag $tag not found (fetch tags?)"
rtool() { uv run --project "$REPO_ROOT" python "$REPO_ROOT/scripts/release.py" --repo "$REPO_ROOT" "$@"; }

work="$(mktemp -d)"
trap 'git -C "$REPO_ROOT" worktree remove --force "$work/src" >/dev/null 2>&1 || true; rm -rf -- "$work"' EXIT
if [[ -n "${CI_JOB_TOKEN:-}" ]] && rc_tag="$(rtool rc-for-final "$tag" 2>/dev/null)" \
    && "$REPO_ROOT/scripts/package-registry.sh" download "$rc_tag" "$work/package" >/dev/null 2>&1; then
    rtool verify-package "$work/package" --commit "$commit" --version "${tag#v}" >&2 \
        || die "the package of $tag ($rc_tag) fails verification"
    cp "$work/package/DwhDemo.dacpac" "$work/package/AdventureWorksSource.dacpac" "$out/"
    log "release $tag: the dacpacs of its package ($rc_tag, from the registry; not rebuilt)" >&2
    echo "$rc_tag"
else
    log "building release $tag (git worktree; no package of it in the registry)" >&2
    git -C "$REPO_ROOT" worktree add --detach "$work/src" "$tag" >/dev/null 2>&1
    [[ -f "$work/src/src/sql/DwhDemo/DwhDemo.sqlproj" ]] || die "$tag has no DwhDemo project"
    dotnet build "$work/src/src/sql/DwhDemo/DwhDemo.sqlproj" -c Release -nologo -v quiet >&2
    cp "$work/src/src/sql/DwhDemo/bin/Release/DwhDemo.dacpac" \
       "$work/src/src/sql/AdventureWorksSource/bin/Release/AdventureWorksSource.dacpac" "$out/"
fi
