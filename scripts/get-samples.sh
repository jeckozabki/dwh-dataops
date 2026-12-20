#!/usr/bin/env bash
# Download the Microsoft AdventureWorks sample backups into .data/samples (gitignored)
# and verify them against the committed SHA-256 checksums in scripts/samples.sha256.
#   --record   write checksums for files that have none yet (first-time setup only)
source "$(dirname "$0")/lib.sh"

BASE_URL="https://github.com/Microsoft/sql-server-samples/releases/download/adventureworks"
FILES=(AdventureWorks2022.bak AdventureWorksDW2022.bak)
SUMS="$REPO_ROOT/scripts/samples.sha256"
RECORD=0
[[ "${1:-}" == "--record" ]] && RECORD=1

mkdir -p "$SAMPLES_DIR"
touch "$SUMS"

for f in "${FILES[@]}"; do
    dest="$SAMPLES_DIR/$f"
    expected="$(awk -v f="$f" '$2==f {print $1}' "$SUMS")"

    if [[ -f "$dest" && -n "$expected" ]] && echo "$expected  $dest" | sha256sum -c --status; then
        log "$f present and verified"
        continue
    fi

    log "downloading $f"
    curl --fail --location --silent --show-error -o "$dest.part" "$BASE_URL/$f"
    mv "$dest.part" "$dest"
    chmod 644 "$dest"
    actual="$(sha256sum "$dest" | awk '{print $1}')"

    if [[ -z "$expected" ]]; then
        [[ $RECORD -eq 1 ]] || die "no checksum recorded for $f; rerun with --record after reviewing the source"
        echo "$actual  $f" >> "$SUMS"
        log "recorded checksum for $f: $actual"
    elif [[ "$actual" != "$expected" ]]; then
        rm -f "$dest"
        die "checksum mismatch for $f (expected $expected, got $actual)"
    else
        log "$f verified"
    fi
done
