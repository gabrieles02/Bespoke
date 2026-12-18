#!/bin/bash
# Build Bespoke (Release) and package a clean distributable zip in build/release/.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

IDENTITY="${CODE_SIGN_IDENTITY:--}"
DERIVED="build/DerivedData"
APP_NAME="Bespoke.app"
OUT_DIR="build/release"

xcodegen generate >/dev/null

echo "▸ Building ${APP_NAME} (Release)…"
xcodebuild -project Bespoke.xcodeproj -scheme Bespoke -configuration Release \
    -derivedDataPath "$DERIVED" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$IDENTITY" \
    OTHER_CODE_SIGN_FLAGS="--timestamp=none" \
    build >/dev/null

SRC="$DERIVED/Build/Products/Release/${APP_NAME}"
if [ ! -d "$SRC" ]; then
    echo "✗ Build did not produce ${SRC}" >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SRC/Contents/Info.plist")"
ZIP_PATH="${OUT_DIR}/Bespoke-${VERSION}-arm64.zip"
DMG_PATH="${OUT_DIR}/Bespoke-${VERSION}-arm64.dmg"
DMG_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/bespoke-dmg-XXXXXX")"
trap 'rm -rf "$DMG_STAGE"' EXIT

mkdir -p "$OUT_DIR"
rm -f "$ZIP_PATH" "$DMG_PATH"

ditto -c -k --sequesterRsrc --keepParent "$SRC" "$ZIP_PATH"

cp -R "$SRC" "$DMG_STAGE/${APP_NAME}"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create \
    -volname "Bespoke ${VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null

echo "✓ Packaged ${ZIP_PATH}"
echo "✓ Packaged ${DMG_PATH}"
shasum -a 256 "$ZIP_PATH" "$DMG_PATH"
