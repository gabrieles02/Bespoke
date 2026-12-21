#!/bin/bash
# Build Bespoke (Release) and package a clean distributable ZIP and styled Retina DMG in build/release/.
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
VOL_NAME="Bespoke ${VERSION}"
ZIP_PATH="${OUT_DIR}/Bespoke-${VERSION}-arm64.zip"
DMG_PATH="${OUT_DIR}/Bespoke-${VERSION}-arm64.dmg"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bespoke-dmg-XXXXXX")"
RW_DMG="${WORK_DIR}/rw.dmg"
MOUNT_POINT=""

cleanup() {
    if [ -n "$MOUNT_POINT" ] && [ -d "$MOUNT_POINT" ]; then
        hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || hdiutil detach "$MOUNT_POINT" -force -quiet 2>/dev/null || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$OUT_DIR"
rm -f "$ZIP_PATH" "$DMG_PATH"

echo "▸ Packaging ZIP…"
ditto -c -k --sequesterRsrc --keepParent "$SRC" "$ZIP_PATH"

echo "▸ Rendering Retina DMG artwork…"
BG_1X="${WORK_DIR}/bg-1x.png"
BG_2X="${WORK_DIR}/bg-2x.png"
BG_TIFF="${WORK_DIR}/background.tiff"
swift Scripts/render-dmg-bg.swift "$BG_1X" "$BG_2X"
tiffutil -cathidpicheck "$BG_1X" "$BG_2X" -out "$BG_TIFF" >/dev/null

echo "▸ Building styled DMG (${VOL_NAME})…"
APP_KB="$(du -sk "$SRC" | awk '{print $1}')"
DMG_MB=$(( (APP_KB / 1024) + 32 ))

# Create & attach an empty read-write HFS+ DMG first (no .app at mount time so live DMG installers ignore it).
hdiutil create \
    -size "${DMG_MB}m" \
    -fs HFS+ \
    -volname "$VOL_NAME" \
    -type UDIF \
    -ov \
    "$RW_DMG" >/dev/null

ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
MOUNT_POINT="$(echo "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')"
if [ -z "$MOUNT_POINT" ] || [ ! -d "$MOUNT_POINT" ]; then
    echo "✗ Failed to attach temporary writable DMG" >&2
    exit 1
fi

mkdir -p "$MOUNT_POINT/.background"
cp "$BG_TIFF" "$MOUNT_POINT/.background/background.tiff"
ditto "$SRC" "$MOUNT_POINT/${APP_NAME}"
ln -s /Applications "$MOUNT_POINT/Applications"

if [ -f "$SRC/Contents/Resources/AppIcon.icns" ]; then
    cp "$SRC/Contents/Resources/AppIcon.icns" "$MOUNT_POINT/.VolumeIcon.icns"
    SetFile -a C "$MOUNT_POINT"
    SetFile -a V "$MOUNT_POINT/.VolumeIcon.icns"
fi
SetFile -a V "$MOUNT_POINT/.background"

# Write exact Finder window bounds, hidden chrome, Retina background, and icon coordinates to .DS_Store.
# Note: 660x400 content + 36 pt macOS titlebar = 660x436 outer bounds.
# Also set background color to #E4EBED (16-bit sRGB: 58596, 60395, 60909) so manually resizing the
# window extends seamlessly in the exact base mineral tone instead of showing white.
osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "${VOL_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        try
            set sidebar width of container window to 0
        end try
        delay 0.4
        set the bounds of container window to {220, 140, 880, 576}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 128
        set text size of viewOptions to 12
        set background color of viewOptions to {58596, 60395, 60909}
        set background picture of viewOptions to file ".background:background.tiff"
        set position of item "${APP_NAME}" of container window to {185, 179}
        set position of item "Applications" of container window to {475, 179}
        update without registering applications
        delay 0.5
        close
        open
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {220, 140, 880, 576}
        update without registering applications
        delay 1.0
        close
    end tell
end tell
APPLESCRIPT

sync
for _ in 1 2 3 4 5; do
    [ -f "$MOUNT_POINT/.DS_Store" ] && break
    sleep 0.3
done
if [ ! -f "$MOUNT_POINT/.DS_Store" ]; then
    echo "✗ Finder did not flush .DS_Store into DMG" >&2
    exit 1
fi
chmod -Rf go-w "$MOUNT_POINT" 2>/dev/null || true

hdiutil detach "$MOUNT_POINT" -quiet
MOUNT_POINT=""

hdiutil convert "$RW_DMG" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov \
    -o "$DMG_PATH" >/dev/null

echo "✓ Packaged ${ZIP_PATH}"
echo "✓ Packaged ${DMG_PATH}"
shasum -a 256 "$ZIP_PATH" "$DMG_PATH"
