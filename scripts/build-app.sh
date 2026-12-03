#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${1:-release}"
case "$CONFIGURATION" in debug|release) ;; *) printf 'Use debug or release configuration\n' >&2; exit 2 ;; esac
if [[ -n "${SHELF_APP_OUTPUT:-}" ]]; then
  APP_DIR="$SHELF_APP_OUTPUT"
  if [[ -e "$APP_DIR" || -L "$APP_DIR" ]]; then
    printf 'Refusing to replace existing app bundle: %s\n' "$APP_DIR" >&2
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
    REQUIRED_ARCHES=("$(uname -m)")
    ;;
  universal)
    SDK="$(xcrun --sdk macosx --show-sdk-path)"
    INTEL_BIN="$(build_shelf --triple x86_64-apple-macosx14.0 --sdk "$SDK")"
    ARM_BIN="$(build_shelf --triple arm64-apple-macosx14.0 --sdk "$SDK")"
    REQUIRED_ARCHES=(x86_64 arm64)
    ;;
  *)
    printf 'Unsupported SHELF_APP_ARCH: %s\n' "$APP_ARCH" >&2
    exit 2
    ;;
esac

# Read resolved SwiftPM metadata and validate its pinned official source/checksum.
# Never guess a cache path or execute scripts/binaries shipped in the dependency.
SPARKLE_SOURCE="$(python3 -I "$ROOT/scripts/sparkle-tooling.py" framework "$ROOT" "${REQUIRED_ARCHES[@]}")"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$CONTENTS/Frameworks"
if [[ "$APP_ARCH" == universal ]]; then
  xcrun lipo -create "$INTEL_BIN/Shelf" "$ARM_BIN/Shelf" -output "$CONTENTS/MacOS/Shelf"
else
  cp "$BIN_DIR/Shelf" "$CONTENTS/MacOS/Shelf"
fi
chmod 755 "$CONTENTS/MacOS/Shelf"
cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
python3 -I "$ROOT/scripts/sparkle-tooling.py" configure "$ROOT" "$APP_DIR"
# ditto preserves Versions/Current and the framework's other symbolic links.
SPARKLE="$CONTENTS/Frameworks/Sparkle.framework"
ditto --noextattr "$SPARKLE_SOURCE" "$SPARKLE"
SPARKLE_LICENSE="$(dirname "$(dirname "$(dirname "$SPARKLE_SOURCE")")")/LICENSE"
cp "$SPARKLE_LICENSE" "$CONTENTS/Resources/Sparkle-LICENSE"

cp "$ROOT/assets/shelf-offset-provisional.svg" "$CONTENTS/Resources/ShelfOffset.svg"
cp "$ROOT/assets/shelf-app-icon.svg" "$CONTENTS/Resources/ShelfAppIcon.svg"
ICON_WORK="$(mktemp -d "${TMPDIR:-/tmp}/shelf-icon.XXXXXX")"
trap 'rm -rf "$ICON_WORK"' EXIT
mkdir "$ICON_WORK/ShelfIcon.iconset"
swift "$ROOT/scripts/make-icon.swift" "$CONTENTS/Resources/ShelfAppIcon.svg" "$ICON_WORK/ShelfIcon.iconset"
iconutil --convert icns --output "$CONTENTS/Resources/ShelfIcon.icns" "$ICON_WORK/ShelfIcon.iconset"

# Verify every actual Mach-O file, including all Sparkle helpers, before signing.
python3 -I - "$APP_DIR" "${REQUIRED_ARCHES[@]}" <<'PY'
from pathlib import Path
import subprocess
import sys
root = Path(sys.argv[1])
host = root / 'Contents/MacOS/Shelf'
loads = subprocess.check_output(['otool', '-L', str(host)], text=True)
commands = subprocess.check_output(['otool', '-l', str(host)], text=True)
if '@rpath/Sparkle.framework/' not in loads or 'path @executable_path/../Frameworks ' not in commands:
    raise SystemExit('Shelf must link Sparkle with an app-relative Frameworks runpath')
magics = {b'\xfe\xed\xfa\xce', b'\xce\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xcf\xfa\xed\xfe',
          b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca'}
for path in root.rglob('*'):
    if path.is_file() and not path.is_symlink():
        with path.open('rb') as stream:
            is_macho = stream.read(4) in magics
        if is_macho:
            subprocess.run(['xcrun', 'lipo', str(path), '-verify_arch', *sys.argv[2:]], check=True)
            print('Verified architecture:', path.relative_to(root))
PY
xattr -cr "$APP_DIR"
SIGN_IDENTITY="${SHELF_SIGN_IDENTITY:--}"
HELPER_SIGN_ARGS=(--force --sign "$SIGN_IDENTITY" --options runtime)
HOST_SIGN_ARGS=(--force --sign "$SIGN_IDENTITY" --entitlements "$CONTENTS/Resources/Shelf.entitlements")
if [[ "$SIGN_IDENTITY" != - ]]; then
  HELPER_SIGN_ARGS+=(--timestamp)
  HOST_SIGN_ARGS+=(--options runtime --timestamp)
fi
# Inside-out, per upstream's sandbox signing guide. Installer/Autoupdate/Updater
# are intentionally outside the host sandbox; Downloader preserves only its own
# upstream entitlement (empty on the pinned 2.10.1 distribution). No --deep signing.
SPARKLE_VERSION="$SPARKLE/Versions/B"
codesign "${HELPER_SIGN_ARGS[@]}" "$SPARKLE_VERSION/XPCServices/Installer.xpc"
codesign "${HELPER_SIGN_ARGS[@]}" --preserve-metadata=entitlements "$SPARKLE_VERSION/XPCServices/Downloader.xpc"
codesign "${HELPER_SIGN_ARGS[@]}" "$SPARKLE_VERSION/Autoupdate"
codesign "${HELPER_SIGN_ARGS[@]}" "$SPARKLE_VERSION/Updater.app"
codesign "${HELPER_SIGN_ARGS[@]}" "$SPARKLE"
# Local ad hoc host omits Hardened Runtime to avoid enabling Library Validation
# without a team identity. Developer ID path keeps runtime and uses one identity.
codesign "${HOST_SIGN_ARGS[@]}" "$APP_DIR"
codesign --verify --deep --strict --all-architectures --verbose=2 "$APP_DIR"

printf 'Built %s\n' "$APP_DIR"
