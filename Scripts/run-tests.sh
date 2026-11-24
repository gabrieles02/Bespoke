#!/bin/bash
# Edge-case harness for Bespoke's pure-logic seams. Headless, isolated HOME so it
# never touches real preferences. Exits non-zero on any failure.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

FAKE_HOME="$(mktemp -d /tmp/bespoke-test-home.XXXXXX)"
trap 'rm -rf "$FAKE_HOME"' EXIT

BIN="$FAKE_HOME/edge-cases-test"
swiftc -swift-version 6 \
    Bespoke/Sources/FunctionRowKey.swift \
    Bespoke/Sources/KeyShortcut.swift \
    Bespoke/Sources/HidutilKeyMapping.swift \
    Bespoke/Sources/FunctionRowHID.swift \
    Bespoke/Sources/SettingsStore.swift \
    Bespoke/Sources/HoverDelay.swift \
    Bespoke/Sources/GlideSpeed.swift \
    Bespoke/Sources/BrightnessLogic.swift \
    Bespoke/Sources/FnControlLogic.swift \
    Tests/edge-cases-test.swift \
    -framework AppKit -framework Carbon \
    -o "$BIN"

HOME="$FAKE_HOME" "$BIN"
