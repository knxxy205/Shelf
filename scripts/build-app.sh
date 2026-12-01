#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${1:-release}"
if [[ -n "${SHELF_APP_OUTPUT:-}" ]]; then
  APP_DIR="$SHELF_APP_OUTPUT"
  if [[ -e "$APP_DIR" ]]; then
    printf 'Refusing to replace existing app bundle: %s\\n' "$APP_DIR" >&2
    exit 2
  fi
  mkdir -p "$(dirname "$APP_DIR")"
else
  APP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/shelf-app.XXXXXX")/Shelf.app"
fi
CONTENTS="$APP_DIR/Contents"
BUILD_ARGS=(--package-path "$ROOT" --configuration "$CONFIGURATION")
APP_ARCH="${SHELF_APP_ARCH:-native}"

build_shelf() {
  swift build "${BUILD_ARGS[@]}" --product Shelf "$@" >&2 || return
  swift build "${BUILD_ARGS[@]}" --show-bin-path "$@"
}

case "$APP_ARCH" in
  native)
    BIN_DIR="$(build_shelf)"
    ;;
  universal)
    SDK="$(xcrun --sdk macosx --show-sdk-path)"
    INTEL_BIN="$(build_shelf --triple x86_64-apple-macosx14.0 --sdk "$SDK")"
    ARM_BIN="$(build_shelf --triple arm64-apple-macosx14.0 --sdk "$SDK")"
    ;;
  *)
    printf 'Unsupported SHELF_APP_ARCH: %s\n' "$APP_ARCH" >&2
    exit 2
    ;;
esac

mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
if [[ "$APP_ARCH" == universal ]]; then
  xcrun lipo -create "$INTEL_BIN/Shelf" "$ARM_BIN/Shelf" -output "$CONTENTS/MacOS/Shelf"
  xcrun lipo "$CONTENTS/MacOS/Shelf" -verify_arch x86_64 arm64
else
  cp "$BIN_DIR/Shelf" "$CONTENTS/MacOS/Shelf"
fi
chmod 755 "$CONTENTS/MacOS/Shelf"
cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/Resources/Shelf.entitlements" "$CONTENTS/Resources/Shelf.entitlements"

cp "$ROOT/assets/shelf-offset-provisional.svg" "$CONTENTS/Resources/ShelfOffset.svg"
cp "$ROOT/assets/shelf-app-icon.svg" "$CONTENTS/Resources/ShelfAppIcon.svg"

ICON_WORK="$(mktemp -d "${TMPDIR:-/tmp}/shelf-icon.XXXXXX")"
trap 'rm -rf "$ICON_WORK"' EXIT
mkdir "$ICON_WORK/ShelfIcon.iconset"
swift "$ROOT/scripts/make-icon.swift" "$CONTENTS/Resources/ShelfAppIcon.svg" "$ICON_WORK/ShelfIcon.iconset"
iconutil --convert icns --output "$CONTENTS/Resources/ShelfIcon.icns" "$ICON_WORK/ShelfIcon.iconset"

xattr -cr "$APP_DIR"
find "$APP_DIR" -exec xattr -d com.apple.FinderInfo {} \; 2>/dev/null || true
find "$APP_DIR" -exec xattr -d 'com.apple.fileprovider.fpfs#P' {} \; 2>/dev/null || true
SIGN_IDENTITY="${SHELF_SIGN_IDENTITY:--}"
SIGN_ARGS=(--force --sign "$SIGN_IDENTITY" --entitlements "$ROOT/Resources/Shelf.entitlements")
if [[ "$SIGN_IDENTITY" != - ]]; then
  SIGN_ARGS+=(--options runtime --timestamp)
fi
codesign "${SIGN_ARGS[@]}" "$APP_DIR"
codesign --verify --strict --verbose=2 "$APP_DIR"

printf 'Built %s\n' "$APP_DIR"
