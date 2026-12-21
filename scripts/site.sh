#!/usr/bin/env bash
# Build the overview site and deck (site/) into public/ for GitLab Pages, and check it.
#   scripts/site.sh [OUT]   default OUT: public/
# Links to the repository use @REPO_URL@ (CI_PROJECT_URL in CI, else derived from the origin
# remote) and @COMMIT@ (the short commit). The check refuses external resources: the site must
# work as it is, without CDNs, fonts or trackers, and contain no unreplaced placeholders.
source "$(dirname "$0")/lib.sh"

out="${1:-$REPO_ROOT/public}"
repo_url="${CI_PROJECT_URL:-}"
if [[ -z "$repo_url" ]]; then
    remote="$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null || true)"
    case "$remote" in
        git@*:*) host="${remote#git@}"; repo_url="https://${host%%:*}/${host#*:}" ;;
        https://*) repo_url="$remote" ;;
    esac
    repo_url="${repo_url%.git}"
fi
[[ -n "$repo_url" ]] || die "no repository URL: set CI_PROJECT_URL"
commit="${CI_COMMIT_SHORT_SHA:-$(git -C "$REPO_ROOT" rev-parse --short HEAD)}"

rm -rf "$out"; mkdir -p "$out"
for f in "$REPO_ROOT"/site/*; do
    name="$(basename "$f")"
    case "$name" in
        *.html) sed -e "s|@REPO_URL@|$repo_url|g" -e "s|@COMMIT@|$commit|g" "$f" > "$out/$name" ;;
        *) cp "$f" "$out/$name" ;;
    esac
done

# Checks: nothing loaded from elsewhere (links to the repository are fine), no placeholders left,
# every local href/src exists.
if grep -nE '<(script|link|img|iframe)[^>]+(src|href)="(https?:)?//' "$out"/*.html; then
    die "the site loads an external resource (above)"
fi
if grep -nE '@[A-Z_]+@' "$out"/*.html; then die "unreplaced placeholder (above)"; fi
for ref in $(grep -ohE '(href|src)="[^"#:]+"' "$out"/*.html | sed -E 's/^(href|src)="//; s/"$//' | sort -u); do
    [[ -e "$out/$ref" ]] || die "broken local link: $ref"
done
log "site built in ${out#"$REPO_ROOT"/}: $(ls "$out" | tr '\n' ' ')(repository links: $repo_url)"
