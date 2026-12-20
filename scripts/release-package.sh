#!/usr/bin/env bash
# Build a release package for production hand-over (brief §9/§10): no deployment happens here.
#   scripts/release-package.sh <out dir> [--previous <git ref>]
# The package holds this version's dacpacs plus, generated offline against the previous release
# (default: the latest v* tag before HEAD):
#   forward.sql / deploy-report.xml   previous release -> this release
#   classification.json               reversible or irreversible (data loss)
#   rollback.sql / rollback-report.xml / rollback-discards.json   this release -> previous release
#   release.json, SHA256SUMS
# Without a previous release the package is a baseline (no forward/rollback scripts).
# A real production deployment still follows docs/deployment-runbook.md (drift check, approval).
source "$(dirname "$0")/lib.sh"

out="${1:?output dir}"; shift || true
previous=""
while (( $# )); do
    case "$1" in
        --previous) previous="$2"; shift 2 ;;
        *) die "unknown option: $1" ;;
    esac
done
mkdir -p "$out"; out="$(realpath "$out")"
profile="$REPO_ROOT/deploy/profiles/uat.publish.xml"   # SQLCMD values of a real environment
if [[ -z "$previous" ]]; then
    previous="$(git -C "$REPO_ROOT" describe --tags --abbrev=0 --match 'v[0-9]*' HEAD^ 2>/dev/null || true)"
fi

log "building this release"
"$REPO_ROOT/scripts/build.sh" >/dev/null
cp "$REPO_ROOT/artifacts/dacpac/DwhDemo.dacpac" "$REPO_ROOT/artifacts/dacpac/AdventureWorksSource.dacpac" "$out/"
new_version="$(dtool dacinfo "$out/DwhDemo.dacpac" | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')"

prev_version=""; classification="baseline"
if [[ -n "$previous" ]]; then
    work="$(mktemp -d)"
    trap 'git -C "$REPO_ROOT" worktree remove --force "$work/src" >/dev/null 2>&1 || true; rm -rf -- "$work"' EXIT
    log "building previous release $previous (git worktree)"
    git -C "$REPO_ROOT" worktree add --detach "$work/src" "$previous" >/dev/null 2>&1
    [[ -f "$work/src/src/sql/DwhDemo/DwhDemo.sqlproj" ]] || die "$previous has no DwhDemo project"
    dotnet build "$work/src/src/sql/DwhDemo/DwhDemo.sqlproj" -c Release -nologo -v quiet >/dev/null
    mkdir -p "$out/previous"
    cp "$work/src/src/sql/DwhDemo/bin/Release/DwhDemo.dacpac" \
       "$work/src/src/sql/AdventureWorksSource/bin/Release/AdventureWorksSource.dacpac" "$out/previous/"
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
    "commit_sha": "$(git -C "$REPO_ROOT" rev-parse HEAD)",
    "previous_release": "$previous" or None, "previous_version": "$prev_version" or None,
    "classification": "$classification", "pipeline_id": "${CI_PIPELINE_ID:-}" or None,
}, open(sys.argv[1], "w"), indent=2)
PY
(cd "$out" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
log "release package ${new_version} (${classification}${prev_version:+ vs $prev_version}) in ${out#"$REPO_ROOT"/}"
