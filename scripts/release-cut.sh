#!/usr/bin/env bash
# Cut release X.Y from develop (brief §9.6 steps 1-2). Local only: nothing is pushed.
#
#   scripts/release-cut.sh X.Y [--base REV]        (default base: origin/develop, else develop)
#
# 1. The release cut check must pass (scripts/features.py cut-check X.Y): no feature merged into
#    develop may target another release.
# 2. Branch release/X.Y from the base: DacVersion X.Y.0, release notes docs/releases/vX.Y.0.md
#    from the feature records, the records removed. One commit with the trailer
#    "Release-Cut: X.Y" (release-only, see scripts/release.py merge-back).
# 3. Branch chore/start-X.(Y+1) from the same base, for a merge request into develop: the same
#    notes, the same records removed, DacVersion X.(Y+1).0. Develop moves on to the next version.
# Scratch worktrees are used, so the current checkout is never switched.
# Next steps (each needs approval): push release/X.Y, tag vX.Y.0-rc.1 on it, push the chore branch
# and open its merge request.
# Exit codes: 0 cut, 1 the cut check failed or the branches exist, 2 usage.
source "$(dirname "$0")/lib.sh"

release="${1:-}"; shift || true
[[ "$release" =~ ^([0-9]+)\.([0-9]+)$ ]] || { echo "usage: scripts/release-cut.sh X.Y [--base REV]" >&2; exit 2; }
next="${BASH_REMATCH[1]}.$((BASH_REMATCH[2] + 1))"
repo="${RELEASE_REPO:-$REPO_ROOT}"
base=""
while (( $# )); do
    case "$1" in
        --base) base="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
if [[ -z "$base" ]]; then
    if git -C "$repo" rev-parse --verify -q origin/develop >/dev/null; then base=origin/develop; else base=develop; fi
fi
ftool() { uv run --project "$REPO_ROOT" python "$REPO_ROOT/scripts/features.py" --repo "$repo" "$@"; }

for b in "release/$release" "chore/start-$next"; do
    if git -C "$repo" rev-parse --verify -q "refs/heads/$b" >/dev/null \
        || git -C "$repo" rev-parse --verify -q "refs/remotes/origin/$b" >/dev/null; then
        die "$b already exists"
    fi
done

log "release cut check $release on $base"
ftool cut-check "$release" --base "$base" || die "the release cut check failed: fix the records or the merges first"

work="$(mktemp -d)"
cleanup() {
    for wt in "$work"/*/; do git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1 || true; done
    rm -rf -- "$work"
}
trap cleanup EXIT
ftool notes "$release" --base "$base" --out "$work/notes.md" >/dev/null

# One branch: $1 name, $2 DacVersion, $3 commit message.
cut_branch() {
    local name="$1" version="$2" message="$3" wt="$work/${1//\//-}"
    git -C "$repo" worktree add -q -b "$name" "$wt" "$base"
    local proj="$wt/src/sql/DwhDemo/DwhDemo.sqlproj"
    grep -q '<DacVersion>' "$proj" || die "no DacVersion in $proj"
    sed -i -E "s|<DacVersion>[^<]*</DacVersion>|<DacVersion>$version</DacVersion>|" "$proj"
    mkdir -p "$wt/docs/releases"
    cp "$work/notes.md" "$wt/docs/releases/v$release.0.md"
    find "$wt/changes" -maxdepth 1 -name '*.toml' -print0 2>/dev/null | xargs -0 -r git -C "$wt" rm -q --
    git -C "$wt" add -A
    git -C "$wt" commit -q -m "$message" -m "Release-Cut: $release"
    log "  $name @ $(git -C "$wt" rev-parse --short HEAD): DacVersion $version"
}

log "cutting release/$release from $base @ $(git -C "$repo" rev-parse --short "$base")"
cut_branch "release/$release" "$release.0" "Release cut $release: DacVersion $release.0, release notes"
cut_branch "chore/start-$next" "$next.0" "Start $next: DacVersion $next.0; release notes of $release.0, records collected"

cat <<EOF
==> release $release cut (local branches only; nothing pushed)
    release/$release        the release branch: fixes go here by merge request
    chore/start-$next  for a merge request into develop (develop moves on to $next.0)
    notes: docs/releases/v$release.0.md
Next (each needs approval): git push origin release/$release; git tag v$release.0-rc.1 release/$release
and push the tag (the RC pipeline); push chore/start-$next and open its merge request.
EOF
