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
    Bespoke/Sources/SystemPrimitives.swift \
    Bespoke/Sources/MultitouchStream.swift \
    Bespoke/Sources/WindowGestureLogic.swift \
    Bespoke/Sources/EdgeSliderLogic.swift \
    Bespoke/Sources/StatsConfig.swift \
    Bespoke/Sources/ProtectionIndicatorLogic.swift \
    Bespoke/Sources/ToolsConfig.swift \
    Bespoke/Sources/ToolsLogic.swift \
    Bespoke/Sources/SystemTelemetry.swift \
    Bespoke/Sources/UpdateService.swift \
    Tests/edge-cases-test.swift \
    -F /System/Library/PrivateFrameworks \
    -framework AppKit -framework Carbon -framework CoreWLAN -framework IOKit -framework MultitouchSupport \
    -o "$BIN"

HOME="$FAKE_HOME" "$BIN"
