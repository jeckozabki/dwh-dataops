#!/usr/bin/env bash
# Build a release package for production hand-over (brief §9.6, §10): no deployment happens here.
#   scripts/release-package.sh <out dir> [--previous <git ref>]
#   scripts/release-package.sh <out dir> --promote <rc package dir>
# Built once, on a release candidate tag vX.Y.Z-rc.N (whose version must equal DacVersion). The
# final tag vX.Y.Z promotes the accepted candidate's package instead (--promote): its checksums
# are verified, it must have been built from this commit, and it is copied unchanged, with a
# promotion.json beside it. Nothing is rebuilt.
# The package holds this version's dacpacs plus, generated offline against the previous release
# (default: the highest final tag vA.B.C below this version, by semver, on any branch). The
# previous release's dacpacs come from its promoted package in the registry when there is one:
# they are the files production runs, and RC holds exactly those, so rc.sh can compare checksums.
# A rebuild of the same tag gives the same schema but different bytes. Only a release without a
# package (before M15, or outside CI) is built from its tag.
#   forward.sql / deploy-report.xml   previous release -> this release
#   classification.json               reversible or irreversible (data loss)
#   rollback.sql / rollback-report.xml / rollback-discards.json   this release -> previous release
#   release.json, SHA256SUMS
# Without a previous release the package is a baseline (no forward/rollback scripts).
# A real production deployment still follows docs/deployment-runbook.md (drift check, approval).
source "$(dirname "$0")/lib.sh"

out="${1:?output dir}"; shift || true
previous=""; promote=""
while (( $# )); do
    case "$1" in
        --previous) previous="$2"; shift 2 ;;
        --promote) promote="$(realpath "$2")"; shift 2 ;;
        *) die "unknown option: $1" ;;
    esac
done
mkdir -p "$out"; out="$(realpath "$out")"
rtool() { uv run --project "$REPO_ROOT" python "$REPO_ROOT/scripts/release.py" --repo "$REPO_ROOT" "$@"; }
commit_sha="$(git -C "$REPO_ROOT" rev-parse HEAD)"

if [[ -n "$promote" ]]; then
    tag="${CI_COMMIT_TAG:?--promote runs on a final release tag (CI_COMMIT_TAG)}"
    [[ "$tag" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]] || die "--promote needs a final tag vX.Y.Z, not $tag"
    version="${BASH_REMATCH[1]}"
    rc_tag="$(rtool rc-for-final "$tag")" || die "no accepted candidate to promote"
    rtool verify-package "$promote" --commit "$commit_sha" --version "$version" \
        || die "the candidate package of $rc_tag cannot be promoted"
    rm -rf -- "$out"; cp -a "$promote" "$out"
    python3 - "$out/promotion.json" "$tag" "$rc_tag" "$out/SHA256SUMS" <<'PY'
import datetime as dt, hashlib, json, os, sys
target, tag, rc, sums = sys.argv[1:]
json.dump({
    "release_tag": tag, "promoted_from": rc, "rebuilt": False,
    "sha256sums_sha256": hashlib.sha256(open(sums, "rb").read()).hexdigest(),
    "promoted_at_utc": dt.datetime.now(dt.UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "pipeline_id": os.environ.get("CI_PIPELINE_ID") or None,
}, open(target, "w"), indent=2)
PY
    log "release $tag: promoted the package of $rc_tag unchanged (checksums verified) in ${out#"$REPO_ROOT"/}"
    exit 0
fi
profile="$REPO_ROOT/deploy/profiles/uat.publish.xml"   # SQLCMD values of a real environment
log "building this release"
"$REPO_ROOT/scripts/build.sh" >/dev/null
cp "$REPO_ROOT/artifacts/dacpac/DwhDemo.dacpac" "$REPO_ROOT/artifacts/dacpac/AdventureWorksSource.dacpac" "$out/"
new_version="$(dtool dacinfo "$out/DwhDemo.dacpac" | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')"
if [[ -n "${CI_COMMIT_TAG:-}" ]]; then
    rtool check-tag "$CI_COMMIT_TAG" "$new_version" || die "tag and DacVersion disagree"
fi
if [[ -z "$previous" ]]; then
    previous="$(rtool previous-release "$new_version")"
fi

prev_version=""; classification="baseline"; prev_package=""
if [[ -n "$previous" ]]; then
    work="$(mktemp -d)"
    trap 'git -C "$REPO_ROOT" worktree remove --force "$work/src" >/dev/null 2>&1 || true; rm -rf -- "$work"' EXIT
    mkdir -p "$out/previous"
    prev_package=""
    if [[ -n "${CI_JOB_TOKEN:-}" ]] && rc_prev="$(rtool rc-for-final "$previous" 2>/dev/null)" \
        && "$REPO_ROOT/scripts/package-registry.sh" download "$rc_prev" "$work/prevpkg" >/dev/null 2>&1; then
        rtool verify-package "$work/prevpkg" --commit "$(git -C "$REPO_ROOT" rev-parse "$previous^{commit}")" \
            --version "${previous#v}" || die "the package of $previous ($rc_prev) fails verification"
        cp "$work/prevpkg/DwhDemo.dacpac" "$work/prevpkg/AdventureWorksSource.dacpac" "$out/previous/"
        prev_package="$rc_prev"
        log "previous release $previous: the dacpacs of its package ($rc_prev, from the registry; not rebuilt)"
    else
        log "building previous release $previous (git worktree; no package of it in the registry)"
        git -C "$REPO_ROOT" worktree add --detach "$work/src" "$previous" >/dev/null 2>&1
        [[ -f "$work/src/src/sql/DwhDemo/DwhDemo.sqlproj" ]] || die "$previous has no DwhDemo project"
        dotnet build "$work/src/src/sql/DwhDemo/DwhDemo.sqlproj" -c Release -nologo -v quiet >/dev/null
        cp "$work/src/src/sql/DwhDemo/bin/Release/DwhDemo.dacpac" \
           "$work/src/src/sql/AdventureWorksSource/bin/Release/AdventureWorksSource.dacpac" "$out/previous/"
    fi
    prev_version="$(dtool dacinfo "$out/previous/DwhDemo.dacpac" | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')"

    log "forward: $prev_version -> $new_version"
    # Offline dacpac comparisons: DropPermissionsNotInSource is safe (no environment users) and
    # makes both scripts revoke permissions the other version does not grant.
    fwd=(/sf:"$out/DwhDemo.dacpac" /tf:"$out/previous/DwhDemo.dacpac" /tdn:DwhDemo /pr:"$profile"
         /p:DropPermissionsNotInSource=True)
    dotnet sqlpackage /a:Script /q:True "${fwd[@]}" /op:"$out/forward.sql" >/dev/null
    dotnet sqlpackage /a:DeployReport /q:True "${fwd[@]}" /op:"$out/deploy-report.xml" >/dev/null
    dtool classify "$out/deploy-report.xml" > "$out/classification.json"
    classification="$(python3 -c 'import json,sys; print("irreversible" if json.load(open(sys.argv[1]))["irreversible"] else "reversible")' "$out/classification.json")"

    log "rollback: $new_version -> $prev_version"
    rb=(/sf:"$out/previous/DwhDemo.dacpac" /tf:"$out/DwhDemo.dacpac" /tdn:DwhDemo /pr:"$profile" /p:BlockOnPossibleDataLoss=False /p:DropPermissionsNotInSource=True)
    dotnet sqlpackage /a:Script /q:True "${rb[@]}" /op:"$out/rollback.sql" >/dev/null
    dotnet sqlpackage /a:DeployReport /q:True "${rb[@]}" /op:"$out/rollback-report.xml" >/dev/null
    dtool discards "$out/rollback-report.xml" > "$out/rollback-discards.json"
fi

python3 - "$out/release.json" <<PY
import json, sys
json.dump({
    "version": "$new_version", "tag": "${CI_COMMIT_TAG:-}" or None,
    "commit_sha": "$commit_sha",
    "previous_release": "$previous" or None, "previous_version": "$prev_version" or None,
    "previous_package": "$prev_package" or None,
    "classification": "$classification", "pipeline_id": "${CI_PIPELINE_ID:-}" or None,
}, open(sys.argv[1], "w"), indent=2)
PY
(cd "$out" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
log "release package ${new_version} (${classification}${prev_version:+ vs $prev_version}) in ${out#"$REPO_ROOT"/}"
