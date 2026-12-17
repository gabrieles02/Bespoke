#!/bin/bash
# Build Bespoke (Release) and install it to /Applications so Spotlight and Finder can open it.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [ -n "${CODE_SIGN_IDENTITY:-}" ]; then
    IDENTITY="$CODE_SIGN_IDENTITY"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"Bespoke Self-Signed"'; then
    IDENTITY="Bespoke Self-Signed"
else
    DEV_CERT="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/{print $2; exit}')"
    IDENTITY="${DEV_CERT:--}"
fi
DERIVED="build/DerivedData"
APP_NAME="Bespoke.app"
DEST="/Applications/${APP_NAME}"

echo "▸ Building ${APP_NAME} (Release, signing: ${IDENTITY})…"
xcodebuild -project Bespoke.xcodeproj -scheme Bespoke -configuration Release \
    -derivedDataPath "$DERIVED" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$IDENTITY" \
    OTHER_CODE_SIGN_FLAGS="--timestamp=none" \
    build

SRC="$DERIVED/Build/Products/Release/${APP_NAME}"
if [ ! -d "$SRC" ]; then
    echo "✗ Build did not produce ${SRC}" >&2
    exit 1
fi

echo "▸ Installing to ${DEST}"
killall Bespoke 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x Bespoke >/dev/null 2>&1 || break
    sleep 0.1
done
killall -9 Bespoke 2>/dev/null || true
rm -rf "$DEST"
cp -R "$SRC" "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f -R -trusted "$DEST"

echo "✓ ${DEST}"
echo "  Open it from Spotlight (⌘Space, type Bespoke) to change its settings."
echo "  At login it starts silently with no window, no Dock icon, and no menu bar icon."
