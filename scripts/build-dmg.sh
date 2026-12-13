#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${SHELF_APP_VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")}"
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  printf 'Invalid SHELF_APP_VERSION\n' >&2
  exit 2
fi
SIGN_IDENTITY="${SHELF_SIGN_IDENTITY:--}"
SUFFIX=""
if [[ "$SIGN_IDENTITY" == - ]]; then
  SUFFIX="-local"
fi
OUTPUT="${1:-$ROOT/dist/Shelf-$VERSION-universal$SUFFIX.dmg}"
if [[ "$OUTPUT" != *.dmg ]]; then
  printf 'The output path must end in .dmg\n' >&2
  exit 2
fi
if [[ -e "$OUTPUT" || -L "$OUTPUT" ]]; then
  printf 'Refusing to replace existing disk image: %s\n' "$OUTPUT" >&2
  exit 2
fi
mkdir -p "$(dirname "$OUTPUT")"
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/shelf-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT

DMGBUILD="${SHELF_DMGBUILD:-$ROOT/.build/dmg-tools/bin/dmgbuild}"
if [[ ! -x "$DMGBUILD" ]]; then
  printf 'Install dmgbuild 1.6.7 following README.md (Build DMG), or set SHELF_DMGBUILD.\n' >&2
  exit 2
fi
NAME="${SHELF_DMG_NAME:-Shelf}"
if [[ ! "$NAME" =~ ^Shelf([[:space:]][A-Za-z0-9]+)*$ ]]; then
  printf 'Use Shelf with optional space-separated QA labels for SHELF_DMG_NAME.\n' >&2
  exit 2
fi
APP="$STAGING/$NAME.app"
SHELF_APP_ARCH=universal SHELF_APP_OUTPUT="$APP" "$ROOT/scripts/build-app.sh" release
swift "$ROOT/scripts/make-dmg-background.swift" "$ROOT/assets/shelf-installer.svg" \
  "$ROOT/assets/shelf-offset-provisional.svg" "$STAGING"
"$DMGBUILD" -s "$ROOT/scripts/dmg-settings.py" -D "app=$APP" \
  -D "background=$STAGING/install.png" "$NAME" "$STAGING/Shelf.dmg"
if [[ "$SIGN_IDENTITY" != - ]]; then
  codesign --sign "$SIGN_IDENTITY" --timestamp "$STAGING/Shelf.dmg"
  codesign --verify --verbose=2 "$STAGING/Shelf.dmg"
fi
hdiutil verify "$STAGING/Shelf.dmg"
mv -n "$STAGING/Shelf.dmg" "$OUTPUT"
if [[ -e "$STAGING/Shelf.dmg" ]]; then
  printf 'Disk image was not moved because the output path already exists: %s\n' "$OUTPUT" >&2
  exit 2
fi
printf 'Built %s\n' "$OUTPUT"
