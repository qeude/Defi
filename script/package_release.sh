#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Defi"
IDENTITY="Defi Release"
INFO_PLIST="$ROOT_DIR/Support/Defi-Info.plist"
VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$INFO_PLIST")"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"
ZIP_NAME="$APP_NAME-v$VERSION.zip"
ZIP_PATH="$ROOT_DIR/dist/$ZIP_NAME"
CHECKSUM_PATH="$ZIP_PATH.sha256"
DMG_NAME="$APP_NAME-v$VERSION.dmg"
DMG_PATH="$ROOT_DIR/dist/$DMG_NAME"
SYMBOLS_PATH="$ROOT_DIR/dist/$APP_NAME-v$VERSION.dSYM.zip"

security find-identity -p codesigning -v \
  | grep -F "\"$IDENTITY\"" >/dev/null \
  || {
    echo "Missing signing identity: $IDENTITY" >&2
    echo "Run ./script/setup_release_certificate.sh first." >&2
    exit 1
  }

DEFI_BUILD_ARCH=arm64 \
DEFI_CODESIGN_IDENTITY="$IDENTITY" \
  "$ROOT_DIR/script/build_and_run.sh" --stage

[[ "$(lipo -archs "$APP_BUNDLE/Contents/MacOS/defi-daemon")" == "arm64" ]] || exit 1
PICTURES_BINARY="$APP_BUNDLE/Contents/XPCServices/com.qeude.defi.pictures.xpc/Contents/MacOS/defi-pictures"
[[ "$(lipo -archs "$APP_BUNDLE/Contents/MacOS/defi")" == "arm64" ]] || exit 1
[[ "$(lipo -archs "$PICTURES_BINARY")" == "arm64" ]] || exit 1
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
codesign -dvv "$APP_BUNDLE" 2>&1 \
  | grep -F "Authority=$IDENTITY" >/dev/null

if find "$APP_BUNDLE" -type f \( \
  -name '*.p12' -o -name '*.pem' -o -name '*.key' \
  -o -name '*.mobileprovision' -o -name '.env*' \
\) -print -quit | grep -q .; then
  echo "Release bundle contains a private or provisioning file" >&2
  exit 1
fi

if strings "$APP_BUNDLE/Contents/MacOS/defi-daemon" \
    "$APP_BUNDLE/Contents/MacOS/defi" "$PICTURES_BINARY" \
  | grep -Ei '/Users/|[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,}' \
    >/dev/null; then
  echo "Release binaries contain a personal path or email address" >&2
  exit 1
fi

unlink "$ZIP_PATH" >/dev/null 2>&1 || true
unlink "$CHECKSUM_PATH" >/dev/null 2>&1 || true
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
(
  cd "$ROOT_DIR/dist"
  /usr/bin/shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256"
)
/usr/bin/unzip -tq "$ZIP_PATH"

# What ships has no local symbols: this names the functions of a crash report.
uuids() { /usr/bin/xcrun dwarfdump --uuid "$@" | cut -d ' ' -f 2 | sort; }
[[ "$(uuids "$APP_BUNDLE/Contents/MacOS/defi-daemon" "$APP_BUNDLE/Contents/MacOS/defi" "$PICTURES_BINARY")" == "$(uuids "$APP_BUNDLE.dSYM")" ]] || {
  echo "$APP_BUNDLE.dSYM does not hold the symbols of every binary" >&2
  exit 1
}
unlink "$SYMBOLS_PATH" >/dev/null 2>&1 || true
/usr/bin/ditto -c -k --keepParent "$APP_BUNDLE.dSYM" "$SYMBOLS_PATH"

# Drag-and-drop installation. Browser downloads stay quarantined: see README.
DMG_ROOT="$(mktemp -d)"
trap 'rm -rf "$DMG_ROOT"' EXIT
/usr/bin/ditto "$APP_BUNDLE" "$DMG_ROOT/$APP_NAME.app"
ln -s /Applications "$DMG_ROOT/Applications"
# DS_Store holds the window size, the icon positions, and an alias to /Volumes/Defi/.background/background.png:
# renaming the volume or the picture needs a new one. background.png is background.svg at 2x and 144 dpi.
mkdir "$DMG_ROOT/.background"
cp "$ROOT_DIR/Support/DMG/background.png" "$DMG_ROOT/.background/background.png"
cp "$ROOT_DIR/Support/DMG/DS_Store" "$DMG_ROOT/.DS_Store"
unlink "$DMG_PATH" >/dev/null 2>&1 || true
/usr/bin/hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$DMG_ROOT" -format UDZO "$DMG_PATH"
/usr/bin/hdiutil verify -quiet "$DMG_PATH"
(
  cd "$ROOT_DIR/dist"
  /usr/bin/shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256"
)

echo "Created $ZIP_PATH"
echo "Created $CHECKSUM_PATH"
echo "Created $DMG_PATH"
echo "Created $SYMBOLS_PATH"
