#!/bin/bash
# Local preparation only; no upload, key generation, or downloaded tool execution.
# 1. scripts/archive-update.sh /path/to/Shelf.app /fresh/path/Shelf-b102.zip
# 2. swift scripts/update-sign.swift sign PRIVATE_KEY ARCHIVE > SIGNATURE_JSON
# 3. python3 -I scripts/sparkle-tooling.py appcast APP ARCHIVE SIGNATURE_JSON DOWNLOAD_URL FEED_OUTPUT
set -euo pipefail
if [[ $# -ne 2 ]]; then
  printf 'Usage: %s APP_BUNDLE NEW_ZIP_PATH\n' "$0" >&2
  exit 2
fi
APP="$1"
OUTPUT="$2"
if [[ ! -d "$APP" || "$APP" != *.app || "$OUTPUT" != *.zip ]]; then
  printf 'Expected an existing .app bundle and a new .zip output path\n' >&2
  exit 2
fi
if [[ -e "$OUTPUT" || -L "$OUTPUT" ]]; then
  printf 'Refusing to replace existing archive: %s\n' "$OUTPUT" >&2
  exit 2
fi
codesign --verify --deep --strict --all-architectures --verbose=2 "$APP"
mkdir -p "$(dirname "$OUTPUT")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/shelf-update-archive.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
# Native ditto preserves framework symlinks. Sign only the final ZIP bytes.
ditto -c -k --keepParent --noextattr --norsrc "$APP" "$WORK/update.zip"
unzip -tq "$WORK/update.zip"
mv -n "$WORK/update.zip" "$OUTPUT"
if [[ -e "$WORK/update.zip" ]]; then
  printf 'Archive output appeared during packaging; it was not replaced\n' >&2
  exit 2
fi
printf 'Archived %s\n' "$OUTPUT"
