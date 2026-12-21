#!/usr/bin/env bash
# Store and fetch release packages in the project's GitLab generic package registry (brief §9.6).
#
#   scripts/package-registry.sh upload   <package dir> <tag>     (vX.Y.Z-rc.N)
#   scripts/package-registry.sh download <tag> <package dir>
#
# The package is one archive, DwhDemo-<tag>.tar.gz, in the generic package DwhDemo, version
# <tag without v>. Uploaded once, by the pipeline of the release candidate tag; downloaded by the
# final tag's pipeline, which promotes it (scripts/release-package.sh --promote). CI only: uses
# CI_API_V4_URL, CI_PROJECT_ID and CI_JOB_TOKEN (the job token may read and write this project's
# package registry; no personal token is needed).
source "$(dirname "$0")/lib.sh"

cmd="${1:-}"
: "${CI_API_V4_URL:?CI only (CI_API_V4_URL)}" "${CI_PROJECT_ID:?CI only}" "${CI_JOB_TOKEN:?CI only}"
url() { echo "$CI_API_V4_URL/projects/$CI_PROJECT_ID/packages/generic/DwhDemo/${1#v}/DwhDemo-$1.tar.gz"; }

case "$cmd" in
    upload)
        dir="${2:?package dir}"; tag="${3:?tag}"
        [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$ ]] || die "packages are uploaded by release candidate tags, not $tag"
        archive="$(mktemp -d)/DwhDemo-$tag.tar.gz"
        tar -czf "$archive" -C "$dir" .
        log "uploading DwhDemo-$tag.tar.gz ($(du -h "$archive" | cut -f1)) to the package registry"
        curl --fail-with-body -sS --header "JOB-TOKEN: $CI_JOB_TOKEN" --upload-file "$archive" "$(url "$tag")" >/dev/null
        log "uploaded: $(url "$tag")"
        ;;
    download)
        tag="${2:?tag}"; dir="${3:?package dir}"
        mkdir -p "$dir"
        archive="$(mktemp -d)/DwhDemo-$tag.tar.gz"
        curl --fail-with-body -sS --header "JOB-TOKEN: $CI_JOB_TOKEN" -o "$archive" "$(url "$tag")" \
            || die "no package for $tag in the registry (its candidate pipeline must have uploaded it)"
        tar -xzf "$archive" -C "$dir"
        log "downloaded the package of $tag into $dir"
        ;;
    *) echo "usage: scripts/package-registry.sh upload <dir> <rc tag> | download <tag> <dir>" >&2; exit 2 ;;
esac
