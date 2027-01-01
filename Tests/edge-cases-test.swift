import AppKit
import Carbon.HIToolbox
import Foundation

// Edge-case harness for Bespoke's pure-logic seams. Runs headless under a fake
// HOME (see Scripts/run-tests.sh) so it never touches real preferences.
//
// Part D: own assignments persist across SettingsStore reloads; a cleared
// binding stays cleared.

@main
@MainActor
struct EdgeCases {
    static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            print("PASS: \(message)")
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func decodeAssignment(_ json: String) -> FunctionRowAssignment? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(FunctionRowAssignment.self, from: data)
    }

    static func main() {
        MainActor.assumeIsolated { run() }
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
        exit(failures == 0 ? 0 : 1)
    }

    static func run() {
        partA_decoderEdges()
        partB_hidMapEdges()
        partC_captureRules()
        partD_persist()
        partE_payloadShapes()
        partF_hidutilMerge()
        partG_hoverDelay()
        partH_brightness()
        partJ_windowGestures()
        partK_edgeSliders()
        partL_statsAndBattery()
        partM_updates()
        partN_protectionIndicator()
        partO_toolsAndTweaks()
    }

    // MARK: - A: decoder edges — everything unknown becomes Don't Remap.

    static func partA_decoderEdges() {
        let chord = KeyShortcut(carbonKeyCode: 6, carbonModifiers: 768)
        expect(
            decodeAssignment(#"{"shortcut":{"carbonKeyCode":6,"carbonModifiers":768}}"#)
                == .some(.shortcut(chord)),
            "A1 modern shortcut payload decodes")
        expect(
            decodeAssignment(#"{"shortcut":null}"#) == .some(.none),
            "A2 explicit null shortcut degrades to none")
        expect(
            decodeAssignment(#"{}"#) == .some(.none),
            "A3 empty object degrades to none")
        expect(
            decodeAssignment(#"{"snippets":{}}"#) == .some(.none),
            "A4 legacy snippets payload degrades to none")
        expect(
            decodeAssignment(#"{"shortcut":{"carbonKeyCode":"x"}}"#) == nil,
            "A5 mistyped fields fail decode (store falls back to none)")
        expect(
            decodeAssignment(#""snippets""#) == nil,
            "A6 bare legacy string fails decode (store falls back to none)")
        expect(
            decodeAssignment("") == nil,
            "A7 empty string fails decode (store falls back to none)")
        expect(
            decodeAssignment("not json{{") == nil,
            "A8 garbage fails decode (store falls back to none)")
        if let data = try? JSONEncoder().encode(FunctionRowAssignment.shortcut(chord)),
            let json = String(data: data, encoding: .utf8)
        {
            expect(
                decodeAssignment(json) == .some(.shortcut(chord)),
                "A9 own encoding round-trips")
        } else {
            expect(false, "A9 own encoding round-trips")
        }
        expect(
            decodeAssignment(#"{"appShortcut":"Toggle Coding Focus"}"#)
                == .some(.appShortcut("Toggle Coding Focus")),
            "A10 Shortcuts.app payload decodes")
        expect(
            decodeAssignment(#"{"appShortcut":""}"#) == .some(.none),
            "A11 empty Shortcuts.app name degrades to none")
        if let data = try? JSONEncoder().encode(
            FunctionRowAssignment.appShortcut("Toggle Coding Focus")),
            let json = String(data: data, encoding: .utf8)
        {
            expect(
                decodeAssignment(json) == .some(.appShortcut("Toggle Coding Focus")),
                "A12 Shortcuts.app encoding round-trips")
        } else {
            expect(false, "A12 Shortcuts.app encoding round-trips")
        }
    }

    // MARK: - B: HID map parser edges — unknown input means nil, caller falls back.

    static func partB_hidMapEdges() {
        let map = "0x0007003d,0x000c0221,0x0007003e,0x000c00cf"
        expect(
            FnFunctionUsageMap.hidutilUsage(forKeyboardUsage: 0x3D, map: map) == 0xC0000_0221,
            "B1 F4 resolves to Consumer AC Search")
        expect(
            FnFunctionUsageMap.hidutilUsage(forKeyboardUsage: 0x3E, map: map) == 0xC0000_00CF,
            "B2 F5 resolves to Voice Command")
        expect(
            FnFunctionUsageMap.hidutilUsage(forKeyboardUsage: 0x3F, map: map) == nil,
            "B3 unknown usage returns nil")
        expect(
            FnFunctionUsageMap.hidutilUsage(
                forKeyboardUsage: 0x3C, map: "0x0007003c,0xff010010") == 0xFF01_0000_0010,
            "B14 F3 resolves to Apple Vendor Mission Control")
        expect(
            FunctionRowKey.missionControl.fallbackHidutilUsage == 0xFF01_0000_0010
                && FunctionRowKey.missionControl.aliasHidutilUsage == 0x7000_0006_B,
            "B15 Mission Control fallback and F16 alias usages are valid")
        expect(
            FnFunctionUsageMap.hidutilUsage(
                forKeyboardUsage: 0x3F, map: "0x0007003f,0x0001009b") == 0x1_0000_009B,
            "B12 F6 resolves to Generic Desktop Do Not Disturb")
        expect(
            FunctionRowKey.doNotDisturb.fallbackHidutilUsage == 0x1_0000_009B,
            "B13 DND fallback matches the Focus usage")
        expect(
            FnFunctionUsageMap.hidutilUsage(forKeyboardUsage: 0x3D, map: "") == nil,
            "B4 empty map returns nil")
        expect(
            FnFunctionUsageMap.hidutilUsage(forKeyboardUsage: 0x3D, map: "garbage") == nil,
            "B5 unparseable map returns nil")
        expect(
            FnFunctionUsageMap.hidutilUsage(forKeyboardUsage: 0x3D, map: "0x0007003d") == nil,
            "B6 odd token count returns nil")
        expect(
            FnFunctionUsageMap.hidutilUsage(
                forKeyboardUsage: 0x3D, map: "  0X0007003D ,\n 0x000C0221  ") == 0xC0000_0221,
            "B7 uppercase prefix and whitespace tolerated")
        expect(
            FnFunctionUsageMap.hidutilUsage(
                forKeyboardUsage: 0x3D,
                map: "0x0007003d,0x000c0001,0x0007003d,0x000c0221") == 0xC0000_0001,
            "B8 first matching pair wins")
        expect(
            FunctionRowHID.extractMap(from: "no map here") == nil,
            "B9 ioreg without the key returns nil")
        expect(
            FunctionRowHID.extractMap(from: #"... "FnFunctionUsageMap" = "0x1,0x2" ..."#)
                == "0x1,0x2",
            "B10 ioreg value extracted")
        let ioregStarted = Date()
        let liveMap = FunctionRowHID.loadMap()
        let ioregElapsed = Date().timeIntervalSince(ioregStarted)
        expect(ioregElapsed < 2, "B14 ioreg drain finishes in under 2s")
        expect(
            liveMap != nil && !(liveMap?.isEmpty ?? true),
            "B14b live ioreg yields FnFunctionUsageMap")
        print("ARTIFACT ioreg-drain \(String(format: "%.3f", ioregElapsed))s map=\(liveMap?.count ?? 0) chars")
        expect(
            FunctionRowHID.extractMap(from: #"... "FnFunctionUsageMap" = "" ..."#) == nil,
            "B11 empty ioreg value returns nil")
    }

    // MARK: - C: capture rules — what becomes a shortcut, and what stays stable.

    static func partC_captureRules() {
        expect(
            KeyShortcut(keyCode: 0, modifierFlags: [.command]) != nil,
            "C1 Cmd+A captures")
        expect(
            KeyShortcut(keyCode: 0, modifierFlags: []) == nil,
            "C2 bare letter does not capture")
        expect(
            KeyShortcut(keyCode: Int(kVK_F4), modifierFlags: []) != nil,
            "C3 bare function key captures")
        expect(
            KeyShortcut(keyCode: Int(kVK_Escape), modifierFlags: []) == nil,
            "C4 bare Escape does not capture (it cancels instead)")
        expect(
            KeyShortcut(keyCode: 0, modifierFlags: [.function]) == nil,
            "C5 Fn alone does not capture")
        expect(
            KeyShortcut(carbonKeyCode: 8, carbonModifiers: 768)
                == KeyShortcut(carbonKeyCode: 8, carbonModifiers: 768 | 0xFF00_0000),
            "C6 device bits do not affect equality")
        let flags: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        expect(
            KeyShortcut.modifierFlags(from: KeyShortcut.carbonModifiers(from: flags)) == flags,
            "C7 modifier round-trip is lossless")
    }

    // MARK: - D: own assignments persist; cleared bindings stay cleared.

    // Key names mirror SettingsStore's private keys; update together.
    static func resetDefaults() {
        let own = UserDefaults.standard
        for key in [
            "spotlightKeyAction", "dictationKeyAction", "doNotDisturbKeyAction",
            "hoverActivationEnabled", "hoverActivationDelayMs",
            "externalBrightnessEnabled",
            "glideSpeed", "windowGestureConfig", "edgeSliderConfig", "statsConfig",
            "statsCPUChartRange", "statsBatteryChartRange", "statsNetworkChartRange",
            "protectionIndicatorConfig", "toolsConfig",
            "autoCheckUpdates", "showChangelogAfterUpdate",
            "lastSeenAppVersion", "unseenFeatureSections", "unseenFeatureRows",
            "previewWindowsHapticDotShownV1",
        ] {
            own.removeObject(forKey: key)
        }
    }

    static func partD_persist() {
        resetDefaults()
        let first = SettingsStore()
        expect(
            first.assignment(for: .spotlight) == .none
                && first.assignment(for: .dictation) == .none,
            "D1 fresh store has no assignments")

        let ownChord = KeyShortcut(carbonKeyCode: 8, carbonModifiers: 2560)
        first.setAssignment(.shortcut(ownChord), for: .spotlight)
        let second = SettingsStore()
        expect(
            second.assignment(for: .spotlight) == .shortcut(ownChord),
            "D2 own assignments survive a relaunch")

        second.setAssignment(.none, for: .spotlight)
        second.setAssignment(.none, for: .dictation)
        let third = SettingsStore()
        expect(
            third.assignment(for: .spotlight) == .none
                && third.assignment(for: .dictation) == .none,
            "D3 cleared bindings stay cleared after relaunch")
    }

    // MARK: - E: hidutil payload shapes.

    static func partE_payloadShapes() {
        expect(
            HidutilKeyMapping.payload([]) == #"{"UserKeyMapping":[]}"#,
            "E1 empty payload clears the mapping")
        let payload = HidutilKeyMapping.payload([
            HidutilKeyMapping.Pair(src: 0xC0000_0221, dst: 0x7000_0006_E),
            HidutilKeyMapping.Pair(src: UInt64.max, dst: 0),
        ])
        expect(
            payload.contains("HIDKeyboardModifierMappingSrc")
                && payload.contains("HIDKeyboardModifierMappingDst")
                && payload.contains("0x"),
            "E2 non-empty payload carries hex src/dst entries")
    }

    // MARK: - F: hidutil dump parse + merge — foreign mappings (Caps Lock hyperkey) survive.

    static func partF_hidutilMerge() {
        let caps = HidutilKeyMapping.Pair(src: 0x7000_0003_9, dst: 0x7000_0006_D)
        let spotlight = HidutilKeyMapping.Pair(src: 0xC0000_0221, dst: 0x7000_0006_E)
        let dictation = HidutilKeyMapping.Pair(src: 0xC0000_00CF, dst: 0x7000_0006_F)
        let dump = """
            RegistryID  Key                   Value
            100000aab   UserKeyMapping   (
                    {
                    HIDKeyboardModifierMappingDst = 30064771181;
                    HIDKeyboardModifierMappingSrc = 30064771129;
                }
            )
            """
        expect(
            HidutilKeyMapping.parseDump(dump) == [caps],
            "F1 keyboard dump parses Caps Lock → F18")
        expect(
            HidutilKeyMapping.parseDump("UserKeyMapping   (null)") == [],
            "F2 null dump is empty")
        expect(
            HidutilKeyMapping.parseDump("") == [],
            "F3 empty dump is empty")

        let merged = HidutilKeyMapping.merge(
            ours: [spotlight, dictation],
            existing: [caps],
            previouslyWrittenSrcs: []
        )
        expect(
            merged.contains(caps) && merged.contains(spotlight) && merged.contains(dictation),
            "F4 first apply keeps Caps Lock and adds both function-row pairs")

        let afterDropDictation = HidutilKeyMapping.merge(
            ours: [spotlight],
            existing: [caps, spotlight, dictation],
            previouslyWrittenSrcs: [spotlight.src, dictation.src]
        )
        expect(
            afterDropDictation.contains(caps) && afterDropDictation.contains(spotlight)
                && !afterDropDictation.contains(dictation),
            "F5 clearing Dictation removes only that src")

        let afterQuit = HidutilKeyMapping.merge(
            ours: [],
            existing: [caps, spotlight, dictation],
            previouslyWrittenSrcs: [spotlight.src, dictation.src]
        )
        expect(
            afterQuit == [caps],
            "F6 quit restores Caps Lock only")

        let hexDump = "{ HIDKeyboardModifierMappingSrc = 0xC00000221; HIDKeyboardModifierMappingDst = 0x70000006E; }"
        expect(
            HidutilKeyMapping.parseDump(hexDump) == [spotlight],
            "F7 hex dump values parse")
    }

    // MARK: - G: hover delay ticks and store defaults.

    static func partG_hoverDelay() {
        expect(HoverDelay.nearest(0) == .ms0, "G1 0 stays instant")
        expect(HoverDelay.nearest(24) == .ms0, "G2 24 rounds down to 0")
        expect(HoverDelay.nearest(25) == .ms50, "G3 25 rounds half-up to 50")
        expect(HoverDelay.nearest(100) == .ms100, "G4 100 is a tick")
        expect(HoverDelay.nearest(249) == .ms250, "G5 249 snaps to 250")
        expect(HoverDelay.nearest(500) == .ms500, "G6 500 is a tick")
        expect(HoverDelay.nearest(975) == .ms1000, "G6b 975 snaps to 1000")
        expect(HoverDelay.nearest(1000) == .ms1000, "G6c 1000 is the top tick")
        expect(HoverDelay.nearest(1500) == .ms1000, "G6d over-range clamps to 1000")
        expect(HoverDelay.nearest(-40) == .ms0, "G7 negative clamps to 0")

        resetDefaults()
        let store = SettingsStore()
        expect(!store.hoverActivationEnabled, "G8 hover is off on a fresh store")
        expect(
            store.hoverActivationDelay == .ms100,
            "G9 missing delay key defaults to 100 ms, not 0")
        store.setHoverActivationDelay(HoverDelay.nearest(37))
        expect(store.hoverActivationDelay == .ms50, "G10 37 snaps to 50 through the store")
        store.setHoverActivationDelay(.ms0)
        expect(store.hoverActivationDelay == .ms0, "G11 0 ms is persistable")
        store.setHoverActivationEnabled(true)
        expect(store.hoverActivationEnabled, "G12 enable persists in-memory")

        let reloaded = SettingsStore()
        expect(reloaded.hoverActivationEnabled, "G13 enable survives a new store")
        expect(reloaded.hoverActivationDelay == .ms0, "G14 0 ms survives a new store")

        expect(GlideSpeed.from(rawValue: 0) == .native, "G15 native is stop 0")
        expect(GlideSpeed.from(rawValue: 6) == .instant, "G16 instant is stop 6")
        expect(GlideSpeed.from(rawValue: 99) == .instant, "G17 unknown stop falls back to instant")
        expect(GlideSpeed.instant.sliderPosition == 0, "G20 Instant is the leftmost slider stop")
        expect(GlideSpeed.native.sliderPosition == 6, "G21 Native is the rightmost slider stop")
        expect(
            GlideSpeed.from(sliderPosition: 0) == .instant
                && GlideSpeed.from(sliderPosition: 6) == .native,
            "G22 slider position inverts to stored speed")
        store.setGlideSpeed(.gentle)
        expect(store.glideSpeed == .gentle, "G18 gentle is persistable")
        let reloadedGlide = SettingsStore()
        expect(reloadedGlide.glideSpeed == .gentle, "G19 glide speed survives a new store")
    }

    // MARK: - H: cursor-display brightness — keys, steps, DDC packets, intercept.

    static func partH_brightness() {
        expect(BrightnessStep.next(current: 50, maximum: 100, isUp: true, fine: false) == 56, "H1 coarse up is max/16")
        expect(BrightnessStep.next(current: 50, maximum: 100, isUp: false, fine: false) == 44, "H2 coarse down")
        expect(BrightnessStep.next(current: 97, maximum: 100, isUp: true, fine: false) == 100, "H3 clamp to max")
        expect(BrightnessStep.next(current: 3, maximum: 100, isUp: false, fine: false) == 0, "H4 clamp to 0")
        expect(BrightnessStep.next(current: 50, maximum: 100, isUp: true, fine: true) == 51, "H5 fine up is 1")
        expect(BrightnessStep.next(current: 50, maximum: 80, isUp: true, fine: false) == 55, "H6 step follows the display max")
        expect(BrightnessStep.next(current: 10, maximum: 0, isUp: true, fine: false) == 16, "H7 missing max falls back to 100")

        let upDown = BrightnessKey.parseAuxControl(
            subtype: 8, data1: (2 << 16) | (0x0A << 8))
        expect(upDown?.key == .up && upDown?.isDown == true, "H8 brightness-up key-down")
        let downUp = BrightnessKey.parseAuxControl(
            subtype: 8, data1: (3 << 16) | (0x0B << 8))
        expect(downUp?.key == .down && downUp?.isDown == false, "H9 brightness-down key-up")
        expect(
            BrightnessKey.parseAuxControl(subtype: 8, data1: (7 << 16) | (0x0A << 8)) == nil,
            "H10 mute is ignored")
        expect(
            BrightnessKey.parseAuxControl(subtype: 0, data1: (2 << 16) | (0x0A << 8)) == nil,
            "H11 non-aux subtype is ignored")
        expect(
            BrightnessKey.parseKeyCode(BrightnessKey.f14KeyCode) == .down,
            "H11b F14 (107) parses as brightness down (external keyboard / remapped HID)")
        expect(
            BrightnessKey.parseKeyCode(BrightnessKey.f15KeyCode) == .up,
            "H11c F15 (113) parses as brightness up (external keyboard / remapped HID)")
        expect(
            BrightnessKey.parseKeyCode(145) == .down && BrightnessKey.parseKeyCode(144) == .up
                && BrightnessKey.parseKeyCode(0) == nil,
            "H11d legacy 145/144 parse and normal keys return nil")

        expect(
            BrightnessKey.action(key: .up, keyIsDown: true, modifiers: []) == .step(.up, fine: false),
            "H12 unmodified press is a coarse step")
        expect(
            BrightnessKey.action(key: .down, keyIsDown: true, modifiers: [.option, .shift])
                == .step(.down, fine: true),
            "H13 option-shift is a fine step")
        expect(
            BrightnessKey.action(key: .up, keyIsDown: true, modifiers: [.option]) == .passthrough,
            "H14 option alone passes through to Displays settings")
        expect(
            BrightnessKey.action(key: .up, keyIsDown: false, modifiers: []) == .passthrough,
            "H15 key-up passes through")
        expect(
            BrightnessKey.action(key: nil, keyIsDown: true, modifiers: []) == .passthrough,
            "H16 unknown key passes through")

        expect(
            ExternalBrightnessTarget.intercepts(isBuiltin: true, hasDDC: true, enabled: true)
                == false,
            "H17 built-in stays with macOS")
        expect(
            ExternalBrightnessTarget.intercepts(isBuiltin: false, hasDDC: true, enabled: true)
                == true,
            "H18 external with DDC is ours")
        expect(
            ExternalBrightnessTarget.intercepts(isBuiltin: false, hasDDC: false, enabled: true)
                == false,
            "H19 external without DDC is left alone")
        expect(
            ExternalBrightnessTarget.intercepts(isBuiltin: false, hasDDC: true, enabled: false)
                == false,
            "H28 toggle off never intercepts")

        resetDefaults()
        let brightnessStore = SettingsStore()
        expect(
            brightnessStore.externalBrightnessEnabled,
            "H29 missing brightness key defaults on")
        brightnessStore.setExternalBrightnessEnabled(false)
        expect(
            !brightnessStore.externalBrightnessEnabled,
            "H30 disable is visible in-memory")
        let reloadedBrightness = SettingsStore()
        expect(
            !reloadedBrightness.externalBrightnessEnabled,
            "H31 disable survives a new store")
        reloadedBrightness.setExternalBrightnessEnabled(true)
        expect(
            SettingsStore().externalBrightnessEnabled,
            "H32 enable survives a new store")

        let write = DDCPackets.write(command: DDCPackets.luminance, value: 50)
        expect(write.count == 6, "H20 write packet is 6 bytes")
        expect(
            Array(write.prefix(5)) == [0x84, 0x03, 0x10, 0x00, 0x32],
            "H21 write header is luminance 50")
        expect(
            write[5]
                == DDCPackets.checksum(initial: 0x6E ^ 0x51, bytes: write.dropLast()),
            "H22 write checksum covers the payload")

        let read = DDCPackets.readRequest(command: DDCPackets.luminance)
        expect(Array(read.prefix(3)) == [0x82, 0x01, 0x10], "H23 read header is luminance")
        expect(
            read[3] == DDCPackets.checksum(initial: 0x6E ^ 0x51, bytes: read.dropLast()),
            "H24 read checksum covers host + dataAddress + payload (VESA DDC/CI)")
        let legacyRead = DDCPackets.legacyReadRequest(command: DDCPackets.luminance)
        expect(
            legacyRead[3] == DDCPackets.checksum(initial: 0x6E, bytes: legacyRead.dropLast()),
            "H24b legacy read fallback checksum omits dataAddress")

        var reply = [UInt8](repeating: 0, count: 11)
        reply[6] = 0
        reply[7] = 100
        reply[8] = 0
        reply[9] = 42
        reply[10] = DDCPackets.checksum(initial: 0x50, bytes: reply.dropLast())
        expect(
            DDCPackets.parseReadReply(reply).map { $0.current == 42 && $0.max == 100 } == true,
            "H25 valid reply parses current/max")
        var errReply: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0]
        errReply[10] = DDCPackets.checksum(initial: 0x50, bytes: errReply.dropLast())
        expect(
            DDCPackets.parseReadReply(errReply) == nil,
            "H25b unsupported VCP error reply is rejected")
        reply[10] ^= 0xFF
        expect(DDCPackets.parseReadReply(reply) == nil, "H26 bad checksum is rejected")
        expect(DDCPackets.parseReadReply([0, 1, 2]) == nil, "H27 short reply is rejected")
    }

    // MARK: - J: Window titlebar & Dock gestures, role modifiers, live geometry, and double-tap.

    static func partJ_windowGestures() {
        expect(
            WindowGestureClassifier.classify(dx: 0.02, dy: 0.01, pinchRatio: 1.0) == nil,
            "J1 sub-threshold movement returns nil")
        expect(
            WindowGestureClassifier.classify(dx: -0.10, dy: 0.01, pinchRatio: 1.0) == .left,
            "J2 swipe left classifies")
        expect(
            WindowGestureClassifier.classify(dx: 0.10, dy: 0.0, pinchRatio: 1.0) == .right,
            "J3 swipe right classifies")
        expect(
            WindowGestureClassifier.classify(dx: 0.0, dy: 0.10, pinchRatio: 1.0) == .up,
            "J4 swipe up classifies")
        expect(
            WindowGestureClassifier.classify(dx: 0.0, dy: -0.10, pinchRatio: 1.0) == .down,
            "J5 swipe down classifies")
        expect(
            WindowGestureClassifier.classify(dx: -0.09, dy: 0.09, pinchRatio: 1.0) == .topLeft,
            "J6 diagonal top-left classifies")
        expect(
            WindowGestureClassifier.classify(dx: 0.09, dy: -0.09, pinchRatio: 1.0) == .bottomRight,
            "J7 diagonal bottom-right classifies")
        expect(
            WindowGestureClassifier.classify(dx: 0.0, dy: 0.0, pinchRatio: 0.72) == .pinchIn,
            "J8 pinch-in classifies")
        expect(
            WindowGestureClassifier.classify(dx: 0.0, dy: 0.0, pinchRatio: 1.32) == .pinchOut,
            "J9 pinch-out classifies")

        let cfg = WindowGestureConfig()
        expect(
            cfg.resolveAction(for: .up, heldModifiers: []) == .maximize,
            "J10 plain Up swipe maximizes 100%")
        expect(
            cfg.resolveAction(for: .up, heldModifiers: [.shift]) == .almostMaximize,
            "J11 Secondary (Shift)+Up swipe does 90% max")
        expect(
            cfg.resolveAction(for: .right, heldModifiers: [.command]) == .moveScreenRight,
            "J12 Screen (Cmd)+Right moves to right display")
        expect(
            cfg.resolveAction(for: .down, heldModifiers: [.control]) == .closeWindow,
            "J12b General (Ctrl)+Down closes window")
        expect(
            cfg.resolveAction(for: .pinchInTwice, heldModifiers: []) == .quitApp,
            "J12c Double pinch in quits app without extra modifiers")
        expect(
            cfg.resolveAction(for: .topLeft, heldModifiers: [.shift]) == .topLeftSixth,
            "J12d Secondary (Shift)+TopLeft snaps to top-left sixth")

        let screen = CGRect(x: 0, y: 25, width: 1600, height: 1000)
        let almost = WindowSnapGeometry.targetFrame(
            for: .almostMaximize, currentFrame: .zero, visibleFrame: screen)
        expect(
            almost == CGRect(x: 80, y: 75, width: 1440, height: 900),
            "J13 almostMaximize produces exact centered 90% rect")
        let almost80 = WindowSnapGeometry.targetFrame(
            for: .almostMaximize, currentFrame: .zero, visibleFrame: screen, almostMaxPercent: 80)
        expect(
            almost80 == CGRect(x: 160, y: 125, width: 1280, height: 800),
            "J13b custom almostMaxPercent produces exact centered 80% rect")

        let half = WindowSnapGeometry.targetFrame(
            for: .leftHalf, currentFrame: CGRect(x: 200, y: 200, width: 600, height: 500),
            visibleFrame: screen)!
        expect(half == CGRect(x: 0, y: 25, width: 800, height: 1000), "J14 Left half is exact 50%")
        let third = WindowSnapGeometry.targetFrame(
            for: .leftThird, currentFrame: half, visibleFrame: screen)!
        expect(abs(third.width - 533) <= 1, "J15 Left third starts at 1/3")
        let rightThird = WindowSnapGeometry.targetFrame(
            for: .rightThird, currentFrame: third, visibleFrame: screen)!
        expect(abs(rightThird.width - 533) <= 1 && rightThird.maxX == screen.maxX, "J16 Right third snaps cleanly to rightmost 1/3")

        let dest = CGRect(x: 1600, y: 0, width: 2560, height: 1440)
        let adj = WindowSnapGeometry.adjacentDisplay(
            from: screen, in: [screen, dest], direction: .moveScreenRight)
        expect(adj == dest, "J17a directional adjacentDisplay finds right display")
        let moved = WindowSnapGeometry.frameOnOtherDisplay(
            currentFrame: CGRect(x: 0, y: 25, width: 800, height: 1000),
            sourceVisible: screen, destVisible: dest)
        expect(
            moved.minX == 1600 && moved.width == 1280 && moved.height == 1440,
            "J17b cross-display move scales proportionally onto destination")

        resetDefaults()
        let store = SettingsStore()
        var custom = store.windowGestureConfig
        custom.swipeUpAlt.modifier = .option
        custom.swipeUpAlt.almostMaxPercent = 80
        custom.cancelTimeoutSeconds = 1.2
        custom.swipeDown.action = .restoreOrMinimize
        custom.thirds.modifier = .function
        store.setWindowGestureConfig(custom)
        let reloadedWindowGestures = SettingsStore().windowGestureConfig
        let resolvedAlt = reloadedWindowGestures.resolveBinding(for: .up, heldModifiers: [.option])
        expect(
            resolvedAlt.action == .almostMaximize
                && resolvedAlt.almostMaxPercent == 80
                && abs(reloadedWindowGestures.cancelTimeoutSeconds - 1.2) < 0.001
                && reloadedWindowGestures.swipeDown.action == .restoreOrMinimize
                && reloadedWindowGestures.resolveAction(for: .left, heldModifiers: [.function]) == .leftThird,
            "J18 per-action single modifiers, Almost Max %, and cancel timeout survive relaunch")

        // Double-tap Restore → Center workflow (Finder bottom-left → left half → double-tap → double-tap)
        let finderOrig = CGRect(x: 20, y: 580, width: 520, height: 420)
        let finderHalf = CGRect(x: 0, y: 25, width: 800, height: 1000)
        let step1 = WindowRestoreTarget.resolve(
            savedFrame: finderOrig, currentFrame: finderHalf, visibleFrame: screen)
        expect(
            step1.target == finderOrig && step1.consumedSaved,
            "J19 1st double-tap restores exact pre-snap frame")
        let step2 = WindowRestoreTarget.resolve(
            savedFrame: nil, currentFrame: finderOrig, visibleFrame: screen)
        expect(
            step2.target == CGRect(x: 540, y: 315, width: 520, height: 420) && !step2.consumedSaved,
            "J20 2nd double-tap (or no prior snap state) centers window immediately")

        let dt = GestureDoubleTapDetector()
        expect(
            !dt.noteTapCompleted(windowID: 42, duration: 0.09, maxMove: 0.01, minPinch: 0.98, maxPinch: 1.02, liftTimestamp: 10.0),
            "J21 first 2-finger tap arms double-tap detector")
        expect(
            dt.noteTapCompleted(windowID: 42, duration: 0.09, maxMove: 0.01, minPinch: 0.99, maxPinch: 1.01, liftTimestamp: 10.22),
            "J22 second 2-finger tap within gap fires double-tap")
        expect(
            !dt.noteTapCompleted(windowID: 42, duration: 0.09, maxMove: 0.01, minPinch: 0.99, maxPinch: 1.01, liftTimestamp: 10.40),
            "J23 third tap resets cleanly instead of triple-firing")
        expect(
            !dt.noteTapCompleted(windowID: 42, duration: 0.09, maxMove: 0.08, minPinch: 0.99, maxPinch: 1.01, liftTimestamp: 10.55),
            "J24 moving swipe does not count as tap")

        // Grid drag-chaining: Thirds & Sixths only (never Quarters)
        expect(
            WindowGridStepper(initialAction: .topLeft, cx: 0.5, cy: 0.5) == nil,
            "J25 Quarters do not enter grid drag-chaining")
        var thirdStep = WindowGridStepper(initialAction: .leftThird, cx: 0.30, cy: 0.50)!
        // Follow-through further left clamps cleanly at Left 1/3
        expect(
            !thirdStep.update(cx: 0.20, cy: 0.50, sensitivity: .normal)
                && thirdStep.currentSpan.minCol == 0 && thirdStep.currentSpan.maxCol == 0,
            "J26a follow-through past left edge clamps at Left 1/3 with zero deadzone")
        // Nudge right -> Left 2/3
        expect(
            thirdStep.update(cx: 0.26, cy: 0.50, sensitivity: .normal)
                && thirdStep.currentSpan.minCol == 0 && thirdStep.currentSpan.maxCol == 1
                && abs(thirdStep.currentSpan.frame(in: screen).width - 1067) <= 1,
            "J26b dragging right from Left 1/3 expands immediately to Left 2/3")
        // Continue right -> Center 1/3 -> Right 2/3 -> Right 1/3
        _ = thirdStep.update(cx: 0.32, cy: 0.50, sensitivity: .normal)
        expect(
            thirdStep.currentSpan.minCol == 1 && thirdStep.currentSpan.maxCol == 1,
            "J27a continuing right resets cleanly through Center 1/3")
        _ = thirdStep.update(cx: 0.44, cy: 0.50, sensitivity: .normal)
        expect(
            thirdStep.currentSpan.minCol == 2 && thirdStep.currentSpan.maxCol == 2,
            "J27b continuing right reaches Right 1/3")
        // From Right 1/3, drag left -> Right 2/3
        _ = thirdStep.update(cx: 0.52, cy: 0.50, sensitivity: .normal) // clamp right follow-through
        expect(
            thirdStep.update(cx: 0.46, cy: 0.50, sensitivity: .normal)
                && thirdStep.currentSpan.minCol == 1 && thirdStep.currentSpan.maxCol == 2,
            "J27c dragging left from Right 1/3 immediately creates Right 2/3")
        // Drag back all the way left -> cleanly returns to Left 1/3 (never stuck at 2/3)
        _ = thirdStep.update(cx: 0.28, cy: 0.50, sensitivity: .normal)
        expect(
            thirdStep.currentSpan.minCol == 0 && thirdStep.currentSpan.maxCol == 0,
            "J27d dragging back left cleanly resets to Left 1/3 without getting stuck")

        var sixthStep = WindowGridStepper(initialAction: .topLeftSixth, cx: 0.30, cy: 0.70)!
        expect(
            sixthStep.update(cx: 0.36, cy: 0.70, sensitivity: .normal)
                && sixthStep.currentSpan.minCol == 0 && sixthStep.currentSpan.maxCol == 1
                && sixthStep.currentSpan.minRow == 0 && sixthStep.currentSpan.maxRow == 0,
            "J28 dragging horizontally from Top-Left Sixth connects 2/6")
        expect(
            sixthStep.update(cx: 0.36, cy: 0.61, sensitivity: .normal)
                && sixthStep.currentSpan.minCol == 0 && sixthStep.currentSpan.maxCol == 1
                && sixthStep.currentSpan.minRow == 0 && sixthStep.currentSpan.maxRow == 1
                && sixthStep.currentSpan.frame(in: screen).height == 1000,
            "J29 dragging down from Top-Left 2/6 connects 4/6 (2×2 block)")

        // Two-stage Double Pinch In (Close -> pause/rebound -> Quit)
        var pinch = GesturePinchTracker()
        expect(
            pinch.process(dist: 0.25, startDist: 0.35, timestamp: 1.0, sensitivity: .normal) == .firstPinch,
            "J30a first inward pinch enters firstPinch")
        expect(
            pinch.process(dist: 0.25, startDist: 0.35, timestamp: 1.09, sensitivity: .normal) == .armedForSecond,
            "J30b short pause (>= 75 ms) arms second pinch stage")
        expect(
            pinch.process(dist: 0.19, startDist: 0.35, timestamp: 1.15, sensitivity: .normal) == .secondPinch,
            "J30c second inward pinch promotes to secondPinch (Quit)")

        // Clickable icon toggle disables binding without erasing action/modifier
        var toggleCfg = WindowGestureConfig()
        toggleCfg.pinchIn.enabled = false
        expect(
            toggleCfg.resolveAction(for: .pinchIn, heldModifiers: []) == .none
                && toggleCfg.pinchIn.action == .closeWindow,
            "J31 disabled binding resolves to .none while preserving configured action")

        // Move between spaces (Ctrl + Left / Right by default, customizable & toggleable)
        expect(
            cfg.resolveAction(for: .left, heldModifiers: [.control]) == .moveSpaceLeft
                && cfg.resolveAction(for: .right, heldModifiers: [.control]) == .moveSpaceRight,
            "J32a Ctrl+Left/Right resolves to Move between spaces")
        var noSpaceCfg = WindowGestureConfig()
        noSpaceCfg.spaceMove.enabled = false
        expect(
            noSpaceCfg.resolveAction(for: .left, heldModifiers: [.control]) == .leftHalf,
            "J32b disabling Move between spaces falls back cleanly without erasing modifier")
        let parsedHotKey = WindowSpaceHelper.parseSymbolicHotKey(entry: [
            "enabled": 1,
            "value": ["parameters": [65535, 124, 8_650_752]],
        ])
        expect(
            parsedHotKey?.keyCode == 124
                && parsedHotKey?.flags.contains(.maskControl) == true,
            "J32c parses macOS AppleSymbolicHotKeys 79/81 entry")
        let sampleSpaces: [WindowSpaceHelper.ManagedSpaceEntry] = [
            .init(id: 1, type: 0),
            .init(id: 2, type: 4), // fullscreen space
            .init(id: 3, type: 0),
        ]
        expect(
            WindowSpaceHelper.hasAdjacentDesktopSpace(spaces: sampleSpaces, currentID: 1, movingRight: true)
                && !WindowSpaceHelper.hasAdjacentDesktopSpace(spaces: sampleSpaces, currentID: 1, movingRight: false)
                && !WindowSpaceHelper.hasAdjacentDesktopSpace(spaces: sampleSpaces, currentID: 3, movingRight: true),
            "J32d detects adjacent desktop spaces across fullscreen spaces")

        // Bumped sensitivity scale + anti-false-trigger gates + strict 2×2 Quarter corner hopping
        expect(
            abs(GestureSensitivity.normal.swipeThreshold - 0.044) < 0.001
                && GestureSensitivity.verySnappy.swipeThreshold < GestureSensitivity.snappy.swipeThreshold
                && GestureSensitivity.snappy.swipeThreshold < GestureSensitivity.normal.swipeThreshold,
            "J33a sensitivity bumped across the board (old Very Snappy == new Normal)")
        expect(
            WindowGestureClassifier.isCoherentTwoFingerSwipe(
                dx: 0.026, dy: 0, f0dx: 0.026, f0dy: 0, f1dx: 0.026, f1dy: 0,
                sensitivity: .verySnappy)
                && !WindowGestureClassifier.isCoherentTwoFingerSwipe(
                    dx: 0.026, dy: 0, f0dx: 0.052, f0dy: 0, f1dx: 0.0, f1dy: 0,
                    sensitivity: .verySnappy),
            "J33b coherent 2-finger gate accepts tiny flicks while rejecting 1-finger rolls")
        expect(
            WindowGestureClassifier.classify(
                dx: 0, dy: 0, pinchRatio: 0.88, pinchDelta: -0.008, sensitivity: .verySnappy) == nil
                && WindowGestureClassifier.classify(
                    dx: 0, dy: 0, pinchRatio: 0.88, pinchDelta: -0.025, sensitivity: .verySnappy) == .pinchIn,
            "J33c pinch delta floor blocks close-finger wobble while passing deliberate pinches")

        var qStep = WindowQuarterStepper(initialAction: .topLeft, cx: 0.30, cy: 0.70)!
        _ = qStep.update(cx: 0.22, cy: 0.78, sensitivity: .verySnappy) // clamp top-left coast
        expect(
            qStep.currentAction == .topLeft
                && qStep.update(cx: 0.25, cy: 0.78, sensitivity: .verySnappy)
                && qStep.currentAction == .topRight
                && qStep.update(cx: 0.25, cy: 0.74, sensitivity: .verySnappy)
                && qStep.currentAction == .bottomRight
                && qStep.update(cx: 0.22, cy: 0.74, sensitivity: .verySnappy)
                && qStep.currentAction == .bottomLeft,
            "J33d Quarter stepper hops effortlessly corner-to-corner and never produces Halves")

        // Smart Restore invalidation (manual 3-finger drag & cross-display safety) + Shift+Double-tap Center
        let snappedRec = SavedWindowFrameRecord(preSnapFrame: finderOrig, snappedFrame: finderHalf)
        let manualDragged = CGRect(x: 340, y: 210, width: 800, height: 1000)
        let afterManualDrag = WindowRestoreTarget.resolve(
            savedRecord: snappedRec, currentFrame: manualDragged, visibleFrame: screen)
        expect(
            !afterManualDrag.didRestore && afterManualDrag.consumedSaved
                && afterManualDrag.target == CGRect(x: 400, y: 25, width: 800, height: 1000),
            "J34a manual drag invalidates stale Restore and Centers cleanly")

        let otherDisplayOrig = CGRect(x: 1900, y: 200, width: 600, height: 500)
        let crossDispRec = SavedWindowFrameRecord(preSnapFrame: otherDisplayOrig, snappedFrame: finderHalf)
        let crossDispResolve = WindowRestoreTarget.resolve(
            savedRecord: crossDispRec, currentFrame: finderHalf, visibleFrame: screen)
        expect(
            !crossDispResolve.didRestore && crossDispResolve.target.minX < screen.maxX,
            "J34b Restore never teleports window back to a different display")

        expect(
            cfg.resolveAction(for: .doubleTap, heldModifiers: []) == .restoreOrCenter,
            "J34c Double-tap resolves cleanly to Restore / Center")

        expect(
            WindowGestureClassifier.classify(dx: -0.05, dy: -0.10, pinchRatio: 1.0, sensitivity: .normal) == .bottomLeft
                && WindowGestureClassifier.classify(dx: 0.05, dy: -0.10, pinchRatio: 1.0, sensitivity: .normal) == .bottomRight
                && WindowGestureClassifier.classify(dx: 0.0, dy: -0.10, pinchRatio: 1.0, sensitivity: .normal) == .down,
            "J34d isotropic trackpad aspect ratio gives bottom Quarters room without Minimize stealing them")

        // Dedicated Sixths modifier (e.g. Ctrl) covers all 8 directions without falling back to Halves/Quarters/Minimize
        var sixthsCtrl = WindowGestureConfig()
        sixthsCtrl.sixths.modifier = .control
        sixthsCtrl.thirds.modifier = .shift
        sixthsCtrl.spaceMove.modifier = .option
        sixthsCtrl.screenMove.modifier = .command
        expect(
            sixthsCtrl.resolveAction(for: .topLeft, heldModifiers: [.control]) == .topLeftSixth
                && sixthsCtrl.resolveAction(for: .up, heldModifiers: [.control]) == .topCenterSixth
                && sixthsCtrl.resolveAction(for: .topRight, heldModifiers: [.control]) == .topRightSixth
                && sixthsCtrl.resolveAction(for: .bottomLeft, heldModifiers: [.control]) == .bottomLeftSixth
                && sixthsCtrl.resolveAction(for: .down, heldModifiers: [.control]) == .bottomCenterSixth
                && sixthsCtrl.resolveAction(for: .bottomRight, heldModifiers: [.control]) == .bottomRightSixth
                && sixthsCtrl.resolveAction(for: .left, heldModifiers: [.control]) == .leftTwoSixths
                && sixthsCtrl.resolveAction(for: .right, heldModifiers: [.control]) == .rightTwoSixths,
            "J35a dedicated Sixths modifier resolves to Sixths in all 8 directions (never Halves/Quarters/Minimize)")
        var colSixth = WindowGridStepper(initialAction: .leftTwoSixths, cx: 0.5, cy: 0.5)!
        expect(
            colSixth.currentSpan.cols == 3 && colSixth.currentSpan.rows == 2
                && colSixth.currentSpan.minCol == 0 && colSixth.currentSpan.maxCol == 0
                && colSixth.currentSpan.minRow == 0 && colSixth.currentSpan.maxRow == 1
                && colSixth.update(cx: 0.5, cy: 0.56, sensitivity: .normal)
                && colSixth.currentSpan.minRow == 0 && colSixth.currentSpan.maxRow == 0,
            "J35b leftTwoSixths enters 3×2 Sixths stepper and nudging up narrows cleanly to Top-Left 1/6")
        expect(
            WindowGestureAction.snapPickerOptions.contains(.hideApp)
                && WindowGestureAction.snapPickerOptions.contains(.restoreOrHide)
                && WindowGestureAction.windowActionPickerOptions.contains(.hideApp)
                && WindowGestureAction.windowActionPickerOptions.contains(.restoreOrHide)
                && WindowGestureAction.hideApp.title == "Hide"
                && WindowGestureAction.restoreOrHide.title == "Restore / Hide",
            "J36 Hide and Restore / Hide are available in all Windows gesture pickers")

        var hideCfg = WindowGestureConfig()
        hideCfg.swipeDown = WindowGestureBinding(action: .restoreOrHide)
        hideCfg.pinchIn = WindowGestureBinding(action: .hideApp)
        expect(
            hideCfg.resolveAction(for: .down, heldModifiers: []) == .restoreOrHide
                && hideCfg.resolveAction(for: .pinchIn, heldModifiers: []) == .hideApp,
            "J36b Hide and Restore / Hide resolve cleanly for swipe-down and pinch-in")

        // Dock icon gestures: lifecycle + fullscreen mapping, modifiers, custom bindings, persistence, and app matching
        expect(
            WindowGestureAction.quitApp.dockAction == .quitApp
                && WindowGestureAction.hideApp.dockAction == .hideApp
                && WindowGestureAction.restoreOrHide.dockAction == .hideApp
                && WindowGestureAction.minimize.dockAction == .minimize
                && WindowGestureAction.restoreOrMinimize.dockAction == .minimize
                && WindowGestureAction.closeWindow.dockAction == .closeWindow
                && WindowGestureAction.toggleFullscreen.dockAction == .toggleFullscreen
                && WindowGestureAction.maximize.dockAction == nil
                && WindowGestureAction.leftHalf.dockAction == nil
                && WindowGestureAction.moveScreenRight.dockAction == nil
                && WindowGestureAction.moveSpaceRight.dockAction == nil,
            "J37a WindowGestureAction.dockAction maps Quit/Hide/Minimize/Close/Full Screen (including Restore variants)")

        let defaultDock = WindowGestureConfig()
        expect(
            defaultDock.dockGesturesEnabled == true
                && defaultDock.resolveDockAction(for: .pinchIn, heldModifiers: []) == .closeWindow
                && defaultDock.resolveDockAction(for: .pinchInTwice, heldModifiers: []) == .quitApp
                && defaultDock.resolveDockAction(for: .pinchOut, heldModifiers: []) == .toggleFullscreen
                && defaultDock.resolveDockAction(for: .down, heldModifiers: []) == .minimize
                && defaultDock.resolveDockAction(for: .down, heldModifiers: [.control]) == .closeWindow
                && defaultDock.resolveDockAction(for: .left, heldModifiers: []) == .none
                && defaultDock.resolveDockAction(for: .up, heldModifiers: []) == .none
                && defaultDock.resolveDockAction(for: .doubleTap, heldModifiers: []) == .none,
            "J37b default Dock icon bindings resolve lifecycle & Full Screen actions and ignore geometric gestures")

        var customDock = WindowGestureConfig()
        customDock.swipeDown = WindowGestureBinding(action: .restoreOrHide)
        customDock.doubleTap = WindowGestureBinding(action: .hideApp)
        customDock.sixths.modifier = .control
        customDock.swipeDownAlt = WindowGestureBinding(modifier: .control, action: .quitApp)
        customDock.pinchIn.enabled = false
        expect(
            customDock.resolveDockAction(for: .down, heldModifiers: []) == .hideApp
                && customDock.resolveDockAction(for: .doubleTap, heldModifiers: []) == .hideApp
                && customDock.resolveDockAction(for: .down, heldModifiers: [.control]) == .quitApp
                && customDock.resolveDockAction(for: .pinchIn, heldModifiers: []) == .none
                && customDock.resolveDockAction(for: .pinchInTwice, heldModifiers: []) == .quitApp,
            "J37c custom Dock bindings honor Restore/Hide, double-tap, modifiers without geometric shadowing, and disabled rows")

        let legacyWindowGestureJSON = #"{"enabled":true}"#.data(using: .utf8)!
        let decodedLegacyWindowGesture = try? JSONDecoder().decode(WindowGestureConfig.self, from: legacyWindowGestureJSON)
        expect(
            decodedLegacyWindowGesture?.dockGesturesEnabled == true,
            "J37d legacy WindowGestureConfig JSON defaults dockGesturesEnabled to true")

        resetDefaults()
        let dockStore = SettingsStore()
        var dockOff = dockStore.windowGestureConfig
        dockOff.dockGesturesEnabled = false
        dockStore.setWindowGestureConfig(dockOff)
        expect(
            SettingsStore().windowGestureConfig.dockGesturesEnabled == false,
            "J37e dockGesturesEnabled persists across relaunch")

        // Lossless migration from any prior *Config key containing window gesture JSON
        resetDefaults()
        UserDefaults.standard.removeObject(forKey: "legacyPriorGestureConfig")
        var prior = WindowGestureConfig()
        prior.swipeDown.action = .hideApp
        prior.cancelTimeoutSeconds = 1.5
        if let data = try? JSONEncoder().encode(prior), let json = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(json, forKey: "legacyPriorGestureConfig")
            let migrated = SettingsStore().windowGestureConfig
            expect(
                migrated.swipeDown.action == .hideApp
                    && abs(migrated.cancelTimeoutSeconds - 1.5) < 0.001
                    && UserDefaults.standard.string(forKey: "windowGestureConfig") != nil
                    && UserDefaults.standard.object(forKey: "legacyPriorGestureConfig") == nil,
                "J37g prior window gesture config migrates losslessly to windowGestureConfig")
        } else {
            expect(false, "J37g prior window gesture config migrates losslessly to windowGestureConfig")
        }

        let dockCandidates: [DockAppCandidate] = [
            .init(
                pid: 100,
                bundleURLPath: "/Applications/WhatsApp.app",
                resolvedBundleURLPath: "/Applications/WhatsApp.app",
                bundleIdentifier: "net.whatsapp.WhatsApp",
                localizedName: "\u{200E}WhatsApp",
                isRegularApp: true
            ),
            .init(
                pid: 200,
                bundleURLPath: "/Applications/Safari.app",
                resolvedBundleURLPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                bundleIdentifier: "com.apple.Safari",
                localizedName: "Safari",
                isRegularApp: true
            ),
            .init(
                pid: 300,
                bundleURLPath: "/Applications/HelperHost.app/Contents/Helper.app",
                resolvedBundleURLPath: "/Applications/HelperHost.app/Contents/Helper.app",
                bundleIdentifier: "com.example.app",
                localizedName: "Example",
                isRegularApp: false
            ),
            .init(
                pid: 301,
                bundleURLPath: "/Applications/Example.app",
                resolvedBundleURLPath: "/Applications/Example.app",
                bundleIdentifier: "com.example.app",
                localizedName: "Example",
                isRegularApp: true
            ),
        ]
        expect(
            DockAppMatcher.matchPID(
                itemURLPath: "/Applications/WhatsApp.app/",
                resolvedItemURLPath: "/Applications/WhatsApp.app",
                itemBundleIdentifier: "net.whatsapp.WhatsApp",
                itemTitle: "WhatsApp",
                candidates: dockCandidates) == 100
                && DockAppMatcher.matchPID(
                    itemURLPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                    resolvedItemURLPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                    itemBundleIdentifier: "com.apple.Safari",
                    itemTitle: "Safari",
                    candidates: dockCandidates) == 200
                && DockAppMatcher.matchPID(
                    itemURLPath: nil,
                    resolvedItemURLPath: nil,
                    itemBundleIdentifier: "com.example.app",
                    itemTitle: "Example",
                    candidates: dockCandidates) == 301
                && DockAppMatcher.matchPID(
                    itemURLPath: "/Applications/NotRunning.app",
                    resolvedItemURLPath: "/Applications/NotRunning.app",
                    itemBundleIdentifier: "com.none.app",
                    itemTitle: "NotRunning",
                    candidates: dockCandidates) == nil,
            "J37f DockAppMatcher matches by URL, Cryptex/symlink/bundleID, prefers regular apps over helpers, and returns nil if not running")
    }

    // MARK: - K: Trackpad Edge Sliders accidental-touch & palm rejection model.

    static func partK_edgeSliders() {
        func contact(
            id: Int32 = 1, x: Float, y: Float, size: Float = 1.0, major: Float = 8.0
        ) -> TouchContact {
            TouchContact(
                id: id, state: .touching, x: x, y: y, vx: 0, vy: 0,
                size: size, majorAxis: major, minorAxis: 6.0, density: 1.0)
        }

        let cfg = EdgeSliderConfig()
        let sm = EdgeSliderStateMachine()

        _ = sm.process(frame: TouchFrame(timestamp: 1.0, contacts: [contact(x: 0.5, y: 0.3)]), secondsSinceKeystroke: 5.0, config: cfg)
        let centerOut = sm.process(frame: TouchFrame(timestamp: 1.1, contacts: [contact(x: 0.5, y: 0.5)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(!centerOut.isEngaged && centerOut.steps.isEmpty, "K1 center trackpad touch is rejected")

        sm.reset()
        _ = sm.process(frame: TouchFrame(timestamp: 2.0, contacts: [contact(x: 0.03, y: 0.4, size: 3.1, major: 19.0)]), secondsSinceKeystroke: 5.0, config: cfg)
        let palmOut = sm.process(frame: TouchFrame(timestamp: 2.1, contacts: [contact(x: 0.03, y: 0.6, size: 3.1, major: 19.0)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(!palmOut.isEngaged, "K2 palm / large contact ellipse on edge is rejected")

        sm.reset()
        _ = sm.process(frame: TouchFrame(timestamp: 3.0, contacts: [contact(x: 0.03, y: 0.4)]), secondsSinceKeystroke: 0.12, config: cfg)
        let typeOut = sm.process(frame: TouchFrame(timestamp: 3.1, contacts: [contact(x: 0.03, y: 0.55)]), secondsSinceKeystroke: 0.22, config: cfg)
        expect(!typeOut.isEngaged, "K3 edge touch during typing cooldown is rejected")

        sm.reset()
        _ = sm.process(frame: TouchFrame(timestamp: 4.0, contacts: [contact(x: 0.03, y: 0.04)]), secondsSinceKeystroke: 5.0, config: cfg)
        let cornerOut = sm.process(frame: TouchFrame(timestamp: 4.1, contacts: [contact(x: 0.03, y: 0.20)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(!cornerOut.isEngaged, "K4 bottom-corner touch is rejected")

        sm.reset()
        let candStart = sm.process(frame: TouchFrame(timestamp: 5.0, contacts: [contact(x: 0.03, y: 0.4)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(candStart.isCandidate && !candStart.isEngaged, "K5a edge touch enters candidate state for cursor anchor snapshot")
        let driftOut = sm.process(frame: TouchFrame(timestamp: 5.08, contacts: [contact(x: 0.12, y: 0.48)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(!driftOut.isEngaged && !driftOut.isCandidate, "K5 inward horizontal drift yields immediately to pointer")

        sm.reset()
        let candLeft = sm.process(frame: TouchFrame(timestamp: 6.0, contacts: [contact(x: 0.03, y: 0.30)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(candLeft.isCandidate && !candLeft.isEngaged, "K6a left-edge touch enters candidate before locking")
        let engage = sm.process(frame: TouchFrame(timestamp: 6.08, contacts: [contact(x: 0.035, y: 0.36)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(
            engage.isEngaged && !engage.isCandidate && engage.steps == [EdgeSliderStep(function: .brightness, isUp: true)],
            "K6 deliberate left-edge slide up engages brightness up")
        let cont = sm.process(frame: TouchFrame(timestamp: 6.14, contacts: [contact(x: 0.035, y: 0.42)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(
            cont.isEngaged && cont.steps == [EdgeSliderStep(function: .brightness, isUp: true)],
            "K7 continued slide emits additional brightness step")

        let multi = sm.process(
            frame: TouchFrame(timestamp: 6.18, contacts: [contact(id: 1, x: 0.035, y: 0.44), contact(id: 2, x: 0.4, y: 0.5)]),
            secondsSinceKeystroke: 5.0, config: cfg)
        expect(!multi.isEngaged && multi.steps.isEmpty, "K8 second finger immediately disengages edge slider")

        // Trailing single finger on the edge after 2-finger contact must NOT re-engage until all lifted.
        let trailing1 = sm.process(
            frame: TouchFrame(timestamp: 6.22, contacts: [contact(id: 1, x: 0.035, y: 0.50)]),
            secondsSinceKeystroke: 5.0, config: cfg)
        let trailing2 = sm.process(
            frame: TouchFrame(timestamp: 6.28, contacts: [contact(id: 1, x: 0.035, y: 0.58)]),
            secondsSinceKeystroke: 5.0, config: cfg)
        expect(!trailing1.isEngaged && !trailing2.isEngaged && trailing2.steps.isEmpty, "K10 trailing finger after 2-finger gesture stays rejected until all lifted")

        sm.reset()
        _ = sm.process(frame: TouchFrame(timestamp: 7.0, contacts: [contact(x: 0.97, y: 0.60)]), secondsSinceKeystroke: 5.0, config: cfg)
        let volDown = sm.process(frame: TouchFrame(timestamp: 7.08, contacts: [contact(x: 0.965, y: 0.53)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(
            volDown.isEngaged && volDown.steps == [EdgeSliderStep(function: .volume, isUp: false)],
            "K9 deliberate right-edge slide down emits volume down")
    }

    // MARK: - L: Battery paused state, fixed-size RingBuffer, and StatsConfig persistence.

    static func partL_statsAndBattery() {
        var paused = BatterySnapshot()
        paused.isPresent = true
        paused.externalConnected = true
        paused.isCharging = false
        paused.fullyCharged = false
        paused.percent = 80
        expect(paused.isChargingPaused, "L1 plugged in at 80% not charging is detected as paused")

        var charging = paused
        charging.isCharging = true
        charging.minutesToFull = 72
        expect(!charging.isChargingPaused && charging.shortTimeToFull == "1:12", "L2 actively charging formats time-to-full")

        var onBat = paused
        onBat.externalConnected = false
        expect(!onBat.isChargingPaused, "L3 unplugged battery is not paused")

        var ring = RingBuffer(capacity: 3)
        ring.append(1); ring.append(2); ring.append(3); ring.append(4)
        expect(ring.orderedValues() == [2, 3, 4], "L4 fixed-capacity ring buffer wraps in order with O(1) memory")

        resetDefaults()
        let store = SettingsStore()
        var sc = store.statsConfig
        sc.menuBarMode = .appIcon
        sc.showDisk = false
        sc.showGPU = false
        sc.showSensors = false
        sc.enableOnlineNetworkTools = true
        store.setStatsConfig(sc)
        let reloaded = SettingsStore().statsConfig
        expect(
            reloaded.menuBarMode == .appIcon && !reloaded.showDisk && !reloaded.showGPU
                && !reloaded.showSensors && reloaded.enableOnlineNetworkTools,
            "L5 StatsConfig persists all modules across relaunch")

        let gb: UInt64 = 1_073_741_824
        let nominalPressure = TelemetryMath.memoryPressurePercent(
            totalBytes: 24 * gb, wiredBytes: 3 * gb, compressedBytes: 3 * gb,
            appBytes: 8 * gb, swapUsedBytes: 0, kernelPressureLevel: 1)
        let critPressure = TelemetryMath.memoryPressurePercent(
            totalBytes: 24 * gb, wiredBytes: 8 * gb, compressedBytes: 6 * gb,
            appBytes: 8 * gb, swapUsedBytes: 2 * gb, kernelPressureLevel: 4)
        expect(
            nominalPressure > 20 && nominalPressure < 50 && critPressure >= 82,
            "L6 memoryPressurePercent aligns with nominal vs critical kernel pressure")

        expect(
            TelemetryMath.formatUptime(9 * 3600 + 19 * 60) == "9 hours, 19 minutes"
                && TelemetryMath.formatUptime(2 * 86400 + 3 * 3600) == "2 days, 3 hours"
                && TelemetryMath.formatUptime(60) == "1 minute",
            "L7 uptime formats cleanly")

        let legacyJSON = #"{"menuBarMode":"battery","showCPU":true,"showDisk":false}"#.data(using: .utf8)!
        let decoded = try? JSONDecoder().decode(StatsConfig.self, from: legacyJSON)
        expect(
            decoded?.showSensors == true && decoded?.showGPU == true && decoded?.showDisk == false
                && decoded?.enableOnlineNetworkTools == false && StatsConfig().enableOnlineNetworkTools == false,
            "L8 legacy StatsConfig decodes cleanly with Sensors/GPU enabled and online network tools off by default")

        let qExc = TelemetryMath.wifiQuality(rssi: -48, noise: -92)
        let qGood = TelemetryMath.wifiQuality(rssi: -65, noise: -90)
        let qFair = TelemetryMath.wifiQuality(rssi: -74, noise: -90)
        let qWeak = TelemetryMath.wifiQuality(rssi: -84, noise: -92)
        expect(
            qExc.grade == .excellent && qExc.bars == 4 && qExc.snrDb == 44
                && qGood.grade == .good && qGood.bars == 3
                && qFair.grade == .fair && qFair.bars == 2
                && qWeak.grade == .weak && qWeak.bars == 1,
            "L9 Wi-Fi signal/noise grades accurately into Excellent/Good/Fair/Weak")
        let qDrop = TelemetryMath.wifiQuality(rssi: -90, noise: -92)
        expect(
            qExc.scoreOutOf10 >= 9 && qGood.scoreOutOf10 >= 5 && qGood.scoreOutOf10 <= 7
                && qFair.scoreOutOf10 >= 3 && qFair.scoreOutOf10 <= 5
                && qWeak.scoreOutOf10 <= 2 && qDrop.scoreOutOf10 == 0,
            "L9b Wi-Fi 0-10 signal strength score scales monotonically from strong to near-drop")

        let nowTs: TimeInterval = 1_000_000
        let pts: [BatteryHistoryPoint] = [
            .init(timestamp: nowTs - 100_000, percent: 95, isCharging: false),
            .init(timestamp: nowTs - 5_000, percent: 85, isCharging: false),
            .init(timestamp: nowTs - 600, percent: 80, isCharging: false),
        ]
        let oneHr = TelemetryMath.filterBatteryHistory(pts, range: .oneHour, now: nowTs)
        let sevenDay = TelemetryMath.filterBatteryHistory(pts, range: .sevenDays, now: nowTs)
        expect(
            oneHr.count == 2 && oneHr.first?.percent == 85 && sevenDay.count == 3,
            "L10 battery charge history filters cleanly by timeframe with anchor interpolation")

        expect(
            TelemetryMath.autoPercentCeiling(for: [8, 14, 16]) == 25
                && TelemetryMath.autoPercentCeiling(for: [12, 28, 30]) == 40
                && TelemetryMath.autoPercentCeiling(for: [10, 75, 80]) == 100,
            "L11 CPU chart auto-scaling prevents flat low-load sparklines")

        resetDefaults()
        expect(
            StatsChartPreferences.cpuRange() == .fiveMin
                && StatsChartPreferences.batteryRange() == .twentyFourHours
                && StatsChartPreferences.networkRange() == .oneMin,
            "L12a chart timeframes fall back to defaults when unset")
        StatsChartPreferences.setCPURange(.fifteenMin)
        StatsChartPreferences.setBatteryRange(.sixHours)
        StatsChartPreferences.setNetworkRange(.fiveMin)
        expect(
            StatsChartPreferences.cpuRange() == .fifteenMin
                && StatsChartPreferences.batteryRange() == .sixHours
                && StatsChartPreferences.networkRange() == .fiveMin,
            "L12b chart timeframes persist across popover closes and app relaunches")
        UserDefaults.standard.set("15m", forKey: StatsChartPreferences.networkRangeKey)
        expect(
            StatsChartPreferences.networkRange() == .oneMin,
            "L12c unsupported network timeframe falls back cleanly to 1m")
        resetDefaults()

        expect(
            TelemetryMath.resolveEnergyMode(isLowPowerModeEnabled: true, activePowerPrefs: nil) == .lowPower
                && TelemetryMath.resolveEnergyMode(isLowPowerModeEnabled: false, activePowerPrefs: ["LowPowerMode": 1]) == .lowPower
                && TelemetryMath.resolveEnergyMode(isLowPowerModeEnabled: false, activePowerPrefs: ["HighPowerMode": 1]) == .highPower
                && TelemetryMath.resolveEnergyMode(isLowPowerModeEnabled: false, activePowerPrefs: ["PowerMode": 2]) == .highPower
                && TelemetryMath.resolveEnergyMode(isLowPowerModeEnabled: false, activePowerPrefs: ["LowPowerMode": 0]) == .automatic
                && TelemetryMath.resolveEnergyMode(isLowPowerModeEnabled: false, activePowerPrefs: nil) == .automatic,
            "L13 EnergyMode resolves Low Power, High Power, and Automatic accurately")
    }

    // MARK: - M: Version comparison & auto-update preference persistence.

    static func partM_updates() {
        expect(VersionComparator.isVersion("v1.2", newerThan: "1.1"), "M1 v1.2 > 1.1")
        expect(VersionComparator.isVersion("1.10", newerThan: "1.2"), "M2 1.10 > 1.2 (numeric semver)")
        expect(VersionComparator.isVersion("1.1.1", newerThan: "1.1"), "M3 1.1.1 > 1.1")
        expect(!VersionComparator.isVersion("v1.1", newerThan: "1.1"), "M4 equal version is not newer")
        expect(!VersionComparator.isVersion("1.0.9", newerThan: "1.1"), "M5 1.0.9 is not newer than 1.1")

        resetDefaults()
        let fresh = SettingsStore()
        expect(fresh.autoCheckUpdates == true, "M6 auto-check updates defaults to on")
        fresh.setAutoCheckUpdates(false)
        let reloaded = SettingsStore()
        expect(reloaded.autoCheckUpdates == false, "M7 auto-check updates off survives reload")

        _ = reloaded.handleAppVersionTransition(currentVersion: "1.2")
        let upgraded = reloaded.handleAppVersionTransition(currentVersion: "1.3")
        expect(upgraded == true, "M8 upgrading from 1.2 to 1.3 records an app version transition")
        expect(
            !reloaded.unseenFeatureSectionRawValues.contains(0)
                && !reloaded.isFeatureRowNew("general.changelog", inSectionRawValue: 0),
            "M9 upgrade does not place a What's New dot on General -> Changelog")
        expect(
            reloaded.unseenFeatureSectionRawValues.contains(3)
                && reloaded.isFeatureRowNew("windows.swipeDown", inSectionRawValue: 3)
                && reloaded.unseenFeatureSectionRawValues.contains(4)
                && reloaded.isFeatureRowNew("stats.network", inSectionRawValue: 4),
            "M10 v1.3 upgrade marks Windows -> Swipe down and Menu Bar -> Network & Ping dots")
        reloaded.markFeatureSectionSeen(rawValue: 4)
        expect(!reloaded.unseenFeatureSectionRawValues.contains(4), "M11 visiting section clears sidebar dot")
        expect(
            reloaded.isFeatureRowNew("stats.network", inSectionRawValue: 4),
            "M11b in-page row dot stays visible while still on the page")
        reloaded.markFeatureRowsSeen(inSectionRawValue: 4)
        expect(
            !reloaded.isFeatureRowNew("stats.network", inSectionRawValue: 4),
            "M11c leaving the page clears in-page row dot")
        expect(
            !reloaded.handleAppVersionTransition(currentVersion: "1.3"),
            "M12 launching same version again does not re-trigger upgrade dots")
        let upgradedMinor = reloaded.handleAppVersionTransition(currentVersion: "1.4")
        expect(
            upgradedMinor == true
                && reloaded.unseenFeatureSectionRawValues.contains(1)
                && reloaded.isFeatureRowNew("keyboard.capsLockDelay", inSectionRawValue: 1)
                && reloaded.isFeatureRowNew("keyboard.preventAccidentalQuit", inSectionRawValue: 1)
                && reloaded.unseenFeatureSectionRawValues.contains(3)
                && reloaded.isFeatureRowNew("windows.dockGestures", inSectionRawValue: 3)
                && reloaded.isFeatureRowNew("windows.unminimizeOnSwitch", inSectionRawValue: 3)
                && reloaded.unseenFeatureSectionRawValues.contains(4)
                && reloaded.isFeatureRowNew("menuBar.protectionOverride", inSectionRawValue: 4)
                && reloaded.isFeatureRowNew("menuBar.soundInputDevices", inSectionRawValue: 4)
                && reloaded.unseenFeatureSectionRawValues.contains(5)
                && reloaded.isFeatureRowNew("tools.keepAwake", inSectionRawValue: 5)
                && reloaded.unseenFeatureSectionRawValues.contains(6)
                && reloaded.isFeatureRowNew("tools.cleaningMode", inSectionRawValue: 6)
                && reloaded.isFeatureRowNew("tools.muteMic", inSectionRawValue: 6)
                && reloaded.isFeatureRowNew("tools.finderCutPaste", inSectionRawValue: 6)
                && reloaded.isFeatureRowNew("tools.dmgInstaller", inSectionRawValue: 6)
                && reloaded.isFeatureRowNew("tools.dockSpacers", inSectionRawValue: 6),
            "M13 v1.4 upgrade marks Keyboard, Windows, Menu Bar, Power, and Utilities What's New dots")
    }

    // MARK: - N: Protection Override Live Activity & menu bar icon hiding pure-logic seams.

    static func partN_protectionIndicator() {
        expect(
            ProtectionIndicatorLogic.normalizeIdentityKey("bundle:com.bespoke.app") == "com.bespoke.app"
                && ProtectionIndicatorLogic.normalizeIdentityKey("path:/usr/local/bin/tool") == "/usr/local/bin/tool"
                && ProtectionIndicatorLogic.normalizeIdentityKey("com.plain.id") == "com.plain.id",
            "N1 identityKey normalization strips bundle:/path: prefixes cleanly")

        expect(
            ProtectionIndicatorLogic.hiddenClients(in: nil) == nil
                && ProtectionIndicatorLogic.hiddenClients(in: [:]) == []
                && ProtectionIndicatorLogic.hiddenClients(in: [
                    ProtectionIndicatorLogic.hiddenClientsKey: "not-an-array"
                ]) == nil
                && ProtectionIndicatorLogic.hiddenClients(in: [
                    ProtectionIndicatorLogic.hiddenClientsKey: ["a", "b"]
                ]) == ["a", "b"],
            "N2 hiddenClients distinguishes unreadable/malformed domains (nil) from empty ([])")

        let added = ProtectionIndicatorLogic.updatedHiddenClients(["a", "b", "a"], ids: ["b", "c"], hidden: true)
        let removed = ProtectionIndicatorLogic.updatedHiddenClients(added, ids: ["b"], hidden: false)
        expect(
            added == ["a", "b", "c"] && removed == ["a", "c"],
            "N3 updatedHiddenClients deduplicates, preserves order, and removes cleanly")

        let target = ProtectionIndicatorLogic.targetBundleID
        let otherKey: [String: Any] = ["bundle": ["_0": "com.example.other"]]
        let otherVal: [String: Any] = ["isAllowed": true, "extraField": 42]
        let initialTracked: [Any] = [otherKey, otherVal]

        let inserted = ProtectionIndicatorLogic.updatingTrackedEntries(
            initialTracked, targetBundleID: target, allowed: false)!
        expect(
            inserted.count == 4
                && ProtectionIndicatorLogic.trackedEntryIndex(in: inserted, targetBundleID: target) == 0
                && ProtectionIndicatorLogic.isTrackedEntryDisallowed(in: inserted, targetBundleID: target),
            "N4 updatingTrackedEntries inserts disallowed entry when missing")

        let flippedOn = ProtectionIndicatorLogic.updatingTrackedEntries(
            inserted, targetBundleID: target, allowed: true)!
        expect(
            flippedOn.count == 4
                && !ProtectionIndicatorLogic.isTrackedEntryDisallowed(in: flippedOn, targetBundleID: target),
            "N5 updatingTrackedEntries flips isAllowed in-place without duplicating")

        let restoredRemoved = ProtectionIndicatorLogic.restoringTrackedEntries(
            inserted, targetBundleID: target, savedPair: [])!
        expect(
            restoredRemoved.count == 2
                && ProtectionIndicatorLogic.trackedEntryIndex(in: restoredRemoved, targetBundleID: target) == nil
                && ProtectionIndicatorLogic.trackedEntryIndex(in: restoredRemoved, targetBundleID: "com.example.other") == 0,
            "N6 restoringTrackedEntries removes inserted entry while preserving other apps")

        var pacing = MenuBarHidingPacing()
        expect(
            pacing.canFlip(at: 100, pending: false, remaining: 3, failures: 0, limit: 1),
            "N7a fresh pacing allows initial flip")
        pacing.restarted(at: 100)
        expect(
            !pacing.canFlip(at: 105, pending: false, remaining: 2, failures: 0, limit: 1)
                && pacing.replacementReady(at: 105)
                && pacing.canFlip(at: 105, pending: false, remaining: 2, failures: 0, limit: 1),
            "N7b replacementReady advances post-restart flip without moving restart deadline")
        pacing.flipped(at: 105)
        expect(
            !pacing.canFlip(at: 110, pending: false, remaining: 2, failures: 1, limit: 1)
                && pacing.canFlip(at: 116, pending: false, remaining: 2, failures: 1, limit: 1),
            "N7c flip backoff gates retries during restart cooldown")

        let sampleDisplayState: [String: Any] = [
            "clients": [
                [
                    "client": [
                        "identityKey": "bundle:com.bespoke.app",
                        "displayName": "Bespoke",
                        "bundlePath": "/Applications/Bespoke.app",
                    ],
                    "addedTime": 900.0,
                ]
            ]
        ]
        let sampleData = try? PropertyListSerialization.data(
            fromPropertyList: sampleDisplayState, format: .binary, options: 0)
        let parsedClients = ProtectionIndicatorLogic.parseDisplayInUseState(
            sampleData, systemUptime: 1000.0, now: Date(timeIntervalSince1970: 2000.0))
        expect(
            parsedClients.count == 1
                && parsedClients[0].id == "com.bespoke.app"
                && parsedClients[0].displayName == "Bespoke"
                && parsedClients[0].bundlePath == "/Applications/Bespoke.app"
                && parsedClients[0].lastUsed == Date(timeIntervalSince1970: 1900.0),
            "N8 parseDisplayInUseState extracts client identity, path, and uptime-relative lastUsed")

        resetDefaults()
        let store = SettingsStore()
        expect(
            !store.protectionIndicatorConfig.isActive
                && store.protectionIndicatorConfig.liveActivityMode == .shown
                && !store.protectionIndicatorConfig.hideMenuBarIcon
                && !store.protectionIndicatorConfig.hideNewApps,
            "N9 ProtectionIndicatorConfig defaults to completely off and hideNewApps off (0 idle work, opt-in trust)")
        var cfg = store.protectionIndicatorConfig
        cfg.liveActivityMode = .allApps
        cfg.hideMenuBarIcon = true
        store.setProtectionIndicatorConfig(cfg)
        let reloadedCfg = SettingsStore().protectionIndicatorConfig
        expect(
            reloadedCfg.isActive
                && reloadedCfg.liveActivityMode == .allApps
                && reloadedCfg.hideMenuBarIcon,
            "N10 ProtectionIndicatorConfig persists across relaunch")

        let mergedClients = ProtectionIndicatorLogic.mergeTrackedClientIDs(
            activeIDs: ["com.bespoke.app"],
            hiddenIDs: ["com.bespoke.app"],
            knownIDs: ["com.bespoke.app", "com.example.agent", "com.example.removed"],
            removedIDs: ["com.example.removed"]
        )
        expect(
            mergedClients == ["com.bespoke.app", "com.example.agent"],
            "N11 mergeTrackedClientIDs keeps disabled known apps in list and excludes explicitly removed apps")
    }

    // MARK: - O: Tools & System Tweaks pure logic

    static func partO_toolsAndTweaks() {
        // O1-O4: Cleaning Mode consecutive-tap unlock state machine (5 taps default)
        var cleaner = CleaningUnlockStateMachine(
            unlockKeyCode: kVK_Escape,
            requiredTaps: CleaningUnlockStateMachine.defaultRequiredTaps,
            maxGapSeconds: 2.5)
        expect(
            cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: false, timestamp: 1.0)
                == .progress(count: 1, required: 5),
            "O1a first Esc tap advances progress to 1/5")
        expect(
            cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: true, timestamp: 1.1)
                == .ignored && cleaner.tapCount == 1,
            "O1b held Esc autorepeat does not advance unlock count (cloth-proof)")
        expect(
            cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: false, timestamp: 1.4)
                == .progress(count: 2, required: 5),
            "O1c second Esc tap advances progress to 2/5")
        expect(
            cleaner.handleKeyDown(keyCode: kVK_ANSI_A, isAutorepeat: false, timestamp: 1.5)
                == .reset && cleaner.tapCount == 0,
            "O2 pressing any other key resets Cleaning Mode tap count immediately")
        _ = cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: false, timestamp: 2.0)
        expect(
            cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: false, timestamp: 5.0)
                == .progress(count: 1, required: 5),
            "O3 gap exceeding maxGapSeconds starts a fresh tap sequence")
        expect(
            cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: false, timestamp: 5.3)
                == .progress(count: 2, required: 5)
                && cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: false, timestamp: 5.6)
                    == .progress(count: 3, required: 5)
                && cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: false, timestamp: 5.9)
                    == .progress(count: 4, required: 5)
                && cleaner.handleKeyDown(keyCode: kVK_Escape, isAutorepeat: false, timestamp: 6.2)
                    == .unlocked
                && cleaner.tapCount == 0,
            "O4 five consecutive Esc taps unlock Cleaning Mode and reset state")

        // O5-O6: Prevent Accidental Quits key matcher
        let defaultQuit = ToolsConfig.defaultQuitShortcut  // ⌘⇧Q
        expect(
            ToolsKeyMatcher.evaluateQuitKey(
                enabled: true, quitShortcut: defaultQuit, keyCode: kVK_ANSI_Q,
                flags: [.maskCommand, .maskAlphaShift], isAutorepeat: false)
                == .blockPlainCmdQ,
            "O5a plain ⌘Q (even with Caps Lock on) is blocked")
        expect(
            ToolsKeyMatcher.evaluateQuitKey(
                enabled: true, quitShortcut: defaultQuit, keyCode: kVK_ANSI_Q,
                flags: [.maskCommand, .maskShift], isAutorepeat: false)
                == .triggerQuit,
            "O5b ⌘⇧Q triggers clean app quit")
        expect(
            ToolsKeyMatcher.evaluateQuitKey(
                enabled: true, quitShortcut: defaultQuit, keyCode: kVK_ANSI_Q,
                flags: [.maskCommand, .maskShift], isAutorepeat: true)
                == .blockPlainCmdQ,
            "O5c autorepeat on quit shortcut does not double-quit background apps")
        expect(
            ToolsKeyMatcher.evaluateQuitKey(
                enabled: false, quitShortcut: defaultQuit, keyCode: kVK_ANSI_Q,
                flags: [.maskCommand], isAutorepeat: false)
                == .pass,
            "O6 disabled accidental-quit guard passes ⌘Q untouched")

        // O7-O8: Finder Cut & Paste state machine
        var cut = FinderCutState()
        cut.arm(changeCount: 42, itemCount: 3)
        expect(
            cut.isPending && FinderCutState.toastText(forCount: 1) == "Cut 1 item"
                && FinderCutState.toastText(forCount: 3) == "Cut 3 items",
            "O7 FinderCutState arms with changeCount and formats singular/plural toast")
        expect(
            cut.consumeForPaste(currentChangeCount: 42) && !cut.isPending,
            "O8a matching pasteboard changeCount transforms ⌘V into Move and clears state")
        cut.arm(changeCount: 50, itemCount: 2)
        expect(
            !cut.consumeForPaste(currentChangeCount: 51) && !cut.isPending,
            "O8b copying anything else invalidates pending cut so ⌘V stays normal paste")

        // O9: Sound menu bar item classifier
        expect(
            SoundMenuItemMatcher.isSoundMenuBarItem(
                ownerBundleID: "com.apple.controlcenter",
                role: "AXMenuBarItem",
                identifier: "com.apple.menuextra.sound",
                description: "Sound",
                title: nil)
                && !SoundMenuItemMatcher.isSoundMenuBarItem(
                    ownerBundleID: "com.apple.controlcenter",
                    role: "AXMenuBarItem",
                    identifier: "com.apple.menuextra.wifi",
                    description: "Wi-Fi",
                    title: nil)
                && !SoundMenuItemMatcher.isSoundMenuBarItem(
                    ownerBundleID: "com.example.thirdparty",
                    role: "AXMenuBarItem",
                    identifier: "sound",
                    description: "Sound",
                    title: nil),
            "O9 SoundMenuItemMatcher matches Control Center Sound item and rejects Wi-Fi/third-party")

        // O10: hdiutil info -plist DMG parser
        let sampleHdiutil: [String: Any] = [
            "images": [
                [
                    "image-path": "/Users/example/Downloads/SampleApp-1.2.dmg",
                    "system-entities": [
                        ["mount-point": "/Volumes/SampleApp"]
                    ],
                ],
                [
                    "image-path": "/Users/example/Documents/Archive.iso",
                    "system-entities": [
                        ["mount-point": "/Volumes/ArchiveISO"]
                    ],
                ],
            ]
        ]
        let hdiData = try! PropertyListSerialization.data(
            fromPropertyList: sampleHdiutil, format: .xml, options: 0)
        let matchedDMG = DMGInspectionLogic.findBackingDMG(
            forMountPoint: "/Volumes/SampleApp", hdiutilPlistData: hdiData)
        expect(
            matchedDMG?.imagePath == "/Users/example/Downloads/SampleApp-1.2.dmg"
                && DMGInspectionLogic.findBackingDMG(
                    forMountPoint: "/Volumes/ArchiveISO", hdiutilPlistData: hdiData) == nil
                && DMGInspectionLogic.findBackingDMG(
                    forMountPoint: "/Volumes/USBStick", hdiutilPlistData: hdiData) == nil,
            "O10 DMGInspectionLogic matches mounted .dmg volumes and rejects non-DMG mounts")

        let rawIOKitData = "/Users/example/Downloads/FastApp.dmg\0".data(using: .utf8)!
        let rawISOData = "/Users/example/Downloads/Archive.iso".data(using: .utf8)!
        expect(
            DMGInspectionLogic.decodeIOKitImagePath(rawIOKitData) == "/Users/example/Downloads/FastApp.dmg"
                && DMGInspectionLogic.decodeIOKitImagePath("/Users/example/Downloads/FastApp.dmg") == "/Users/example/Downloads/FastApp.dmg"
                && DMGInspectionLogic.decodeIOKitImagePath(rawISOData) == nil
                && DMGInspectionLogic.decodeIOKitImagePath(nil) == nil,
            "O10b DMGInspectionLogic decodes in-process IOKit image-path Data/String and filters extensions")

        // O11: Dock spacer dictionary builder
        let regSpacer = DockSpacerLogic.tileDictionary(small: false)
        let smallSpacer = DockSpacerLogic.tileDictionary(small: true)
        expect(
            (regSpacer["tile-type"] as? String) == "spacer-tile"
                && (smallSpacer["tile-type"] as? String) == "small-spacer-tile",
            "O11 DockSpacerLogic builds standard and small spacer tile dictionaries")

        // O12: ToolsConfig defaults (0 idle work) and persistence round-trip
        resetDefaults()
        let freshStore = SettingsStore()
        expect(
            !freshStore.toolsConfig.needsKeyEventTap
                && !freshStore.toolsConfig.needsMouseEventTap
                && !freshStore.toolsConfig.removeCapsLockDelay
                && !freshStore.toolsConfig.dmgInstallerEnabled
                && !freshStore.toolsConfig.unminimizeOnAppSwitch,
            "O12a ToolsConfig defaults to completely off (0 idle event tap / observer cost)")
        var nextTools = freshStore.toolsConfig
        nextTools.removeCapsLockDelay = true
        nextTools.preventAccidentalQuit = true
        nextTools.soundMenuShowsInputDevices = true
        nextTools.finderCutPasteEnabled = true
        nextTools.dmgInstallerEnabled = true
        nextTools.keepAwakeMode = .systemOnly
        nextTools.muteMicShortcut = KeyShortcut(carbonKeyCode: kVK_ANSI_M, carbonModifiers: cmdKey | shiftKey)
        freshStore.setToolsConfig(nextTools)
        let reloadedTools = SettingsStore().toolsConfig
        expect(
            reloadedTools == nextTools
                && reloadedTools.needsKeyEventTap
                && reloadedTools.needsMouseEventTap,
            "O12b ToolsConfig persists all settings and shortcuts across relaunch")

        // O13: Unified WindowGestureSteering — smooth cardinal→corner upgrade & unrestricted quarter escape
        // Scenario 1: Initial slightly-steep down-right swipe triggers `.down`, then user nudges right -> `.bottomRight`
        let upgradedToCorner = WindowGestureSteering.steer(
            activeGesture: .down,
            rawDX: 0.040,
            rawDY: -0.075,
            pivotDX: 0.040,
            pivotDY: -0.005,
            pinchRatio: 1.0,
            pinchDelta: 0.0,
            sensitivity: .verySnappy,
            canResolve: { _ in true }
        )
        expect(
            upgradedToCorner == .bottomRight,
            "O13a nudging right after an accidental Down swipe glides smoothly into Bottom-Right corner (not Right Half)")

        // Scenario 2: Once in `.bottomRight`, user coasts further down-right -> pivot follows with zero misfire
        var coastPX: Float = 0.50
        var coastPY: Float = 0.50
        WindowGestureSteering.advancePivotForCoasting(
            activeGesture: .bottomRight, cx: 0.58, cy: 0.42, pivotCX: &coastPX, pivotCY: &coastPY)
        expect(
            coastPX == 0.58 && coastPY == 0.42,
            "O13b coasting further into Bottom-Right advances pivot cleanly with zero deadzone")

        // Scenario 3: From `.bottomRight`, flicking straight right escapes to `.right` (Right Half),
        // straight up escapes to `.up` (Maximize), and straight down escapes to `.down` (Hide/Minimize).
        let toRightHalf = WindowGestureSteering.steer(
            activeGesture: .bottomRight,
            rawDX: 0.14, rawDY: -0.07,
            pivotDX: 0.05, pivotDY: 0.0,
            pinchRatio: 1.0, pinchDelta: 0.0,
            sensitivity: .verySnappy,
            canResolve: { _ in true }
        )
        let toMaximize = WindowGestureSteering.steer(
            activeGesture: .bottomRight,
            rawDX: 0.06, rawDY: 0.01,
            pivotDX: 0.0, pivotDY: 0.08,
            pinchRatio: 1.0, pinchDelta: 0.0,
            sensitivity: .verySnappy,
            canResolve: { _ in true }
        )
        let toHide = WindowGestureSteering.steer(
            activeGesture: .bottomRight,
            rawDX: 0.06, rawDY: -0.15,
            pivotDX: 0.0, pivotDY: -0.08,
            pinchRatio: 1.0, pinchDelta: 0.0,
            sensitivity: .verySnappy,
            canResolve: { _ in true }
        )
        expect(
            toRightHalf == .right && toMaximize == .up && toHide == .down,
            "O13c from Bottom-Right corner, steering straight right/up/down escapes cleanly to Right Half / Maximize / Hide")

        // O14: Non-resizable window protection
        expect(
            WindowGestureAction.leftHalf.changesWindowSize
                && WindowGestureAction.bottomRight.changesWindowSize
                && WindowGestureAction.maximize.changesWindowSize
                && WindowGestureAction.toggleFullscreen.changesWindowSize
                && !WindowGestureAction.center.changesWindowSize
                && !WindowGestureAction.closeWindow.changesWindowSize
                && !WindowGestureAction.minimize.changesWindowSize
                && !WindowGestureAction.hideApp.changesWindowSize
                && !WindowGestureAction.moveScreenRight.changesWindowSize,
            "O14a changesWindowSize blocks snaps/fullscreen on non-resizable windows while keeping center/move/lifecycle")

        let fixedWin = CGRect(x: 100, y: 100, width: 640, height: 640)
        let movedFixed = WindowSnapGeometry.frameOnOtherDisplay(
            currentFrame: fixedWin,
            sourceVisible: CGRect(x: 0, y: 25, width: 1440, height: 875),
            destVisible: CGRect(x: 1440, y: 25, width: 2560, height: 1415),
            preserveSize: true
        )
        expect(
            movedFixed.size == fixedWin.size,
            "O14b moving a non-resizable window to another display preserves its exact fixed size")

        // O15: Modifier+F5 passthrough for RemapEngine
        expect(
            ToolsKeyMatcher.shouldTriggerPlainFunctionRowRemap(flags: [])
                && ToolsKeyMatcher.shouldTriggerPlainFunctionRowRemap(flags: [.maskAlphaShift])
                && !ToolsKeyMatcher.shouldTriggerPlainFunctionRowRemap(flags: [.maskAlternate])
                && !ToolsKeyMatcher.shouldTriggerPlainFunctionRowRemap(flags: [.maskCommand]),
            "O15 plain F5 triggers Function Row remap while ⌥F5 / ⌘F5 pass through to Tools shortcuts")

        // O16: Closed-Lid Keep Awake safety cutoffs & lid-open auto-disable
        var eval = ClosedLidSafetyEvaluator()
        expect(
            eval.evaluate(
                lidClosed: false, batteryPresent: true, batteryPercent: 60,
                externalConnected: false, cpuTempC: 55, batteryTempC: 32,
                disableOnLidOpen: true, minBatteryPercent: 20, maxCPUTempC: 85
            ) == nil && !eval.sawLidClosed,
            "O16a stays active before lid has been closed")
        expect(
            eval.evaluate(
                lidClosed: true, batteryPresent: true, batteryPercent: 58,
                externalConnected: false, cpuTempC: 62, batteryTempC: 34,
                disableOnLidOpen: true, minBatteryPercent: 20, maxCPUTempC: 85
            ) == nil && eval.sawLidClosed,
            "O16b records lid closed and stays active within safe limits")
        expect(
            eval.evaluate(
                lidClosed: false, batteryPresent: true, batteryPercent: 58,
                externalConnected: false, cpuTempC: 62, batteryTempC: 34,
                disableOnLidOpen: true, minBatteryPercent: 20, maxCPUTempC: 85
            ) == .lidOpened,
            "O16c reopening lid after it was closed triggers lidOpened stop")
        expect(
            eval.evaluate(
                lidClosed: true, batteryPresent: true, batteryPercent: 20,
                externalConnected: false, cpuTempC: 60, batteryTempC: 34,
                disableOnLidOpen: true, minBatteryPercent: 20, maxCPUTempC: 85
            ) == .lowBattery(20),
            "O16d unplugged battery at cutoff triggers lowBattery stop")
        expect(
            eval.evaluate(
                lidClosed: true, batteryPresent: true, batteryPercent: 18,
                externalConnected: true, cpuTempC: 60, batteryTempC: 34,
                disableOnLidOpen: true, minBatteryPercent: 20, maxCPUTempC: 85
            ) == nil,
            "O16e battery cutoff does not trigger while plugged into AC power")
        expect(
            eval.evaluate(
                lidClosed: true, batteryPresent: true, batteryPercent: 80,
                externalConnected: true, cpuTempC: 86.2, batteryTempC: 35,
                disableOnLidOpen: true, minBatteryPercent: 20, maxCPUTempC: 85
            ) == .highCPUTemperature(86),
            "O16f high CPU temperature triggers cutoff even on AC power")
        expect(
            eval.evaluate(
                lidClosed: true, batteryPresent: true, batteryPercent: 80,
                externalConnected: false, cpuTempC: 65, batteryTempC: 43.5,
                disableOnLidOpen: true, minBatteryPercent: 20, maxCPUTempC: 85
            ) == .highBatteryTemperature(44),
            "O16g high battery temperature triggers thermal cutoff")

        // O17: Notification Center & interactive overlay rejection on titlebar gestures
        let notifBanner = CGRect(x: 1340, y: 44, width: 350, height: 84)
        expect(
            WindowTitlebarHitPolicy.isBlockingNotificationOverlay(
                layer: 25, alpha: 1.0, owner: "Notification Center",
                bounds: notifBanner, cursor: CGPoint(x: 1500, y: 76)),
            "O17a compact floating Notification Center banner blocks titlebar hit-testing")
        expect(
            !WindowTitlebarHitPolicy.isBlockingNotificationOverlay(
                layer: 25, alpha: 1.0, owner: "Notification Center",
                bounds: CGRect(x: 0, y: 0, width: 1710, height: 1107),
                cursor: CGPoint(x: 1500, y: 76)),
            "O17b full-screen Notification Center container defers to pixel-accurate AX hit-test")
        expect(
            !WindowTitlebarHitPolicy.isBlockingNotificationOverlay(
                layer: 2147483628, alpha: 1.0, owner: "Alcove",
                bounds: CGRect(x: 543, y: 0, width: 624, height: 320),
                cursor: CGPoint(x: 700, y: 60)),
            "O17c click-through notch overlays like Alcove are not treated as notification banners")
        expect(
            WindowTitlebarHitPolicy.isObscuredByInteractiveHit(
                candidatePID: 500, candidateWindowID: 1001,
                hitPID: 793, hitWindowID: 2002, hitIsMenuOrPopover: false)
                && WindowTitlebarHitPolicy.isObscuredByInteractiveHit(
                    candidatePID: 500, candidateWindowID: 1001,
                    hitPID: 500, hitWindowID: 1001, hitIsMenuOrPopover: true)
                && WindowTitlebarHitPolicy.isObscuredByInteractiveHit(
                    candidatePID: 500, candidateWindowID: 1001,
                    hitPID: 500, hitWindowID: 9999, hitIsMenuOrPopover: false),
            "O17d AX hit belonging to NotificationCenter/other app, menu/popover, or different window obscures titlebar")
        expect(
            !WindowTitlebarHitPolicy.isObscuredByInteractiveHit(
                candidatePID: 500, candidateWindowID: 1001,
                hitPID: 500, hitWindowID: 1001, hitIsMenuOrPopover: false)
                && WindowTitlebarHitPolicy.isSystemChromeOwner("Notification Center")
                && !WindowTitlebarHitPolicy.isSystemChromeOwner("Safari"),
            "O17e matching app window titlebar passes cleanly while system chrome owners are excluded")

        // O18: Mission Control gesture detection & window thumbnail resolution helpers
        expect(
            MissionControlHitPolicy.isMissionControlOverlayWindow(
                owner: "WindowManager", name: "MissionControlShield-1", layer: 20, alpha: 1.0,
                bounds: CGRect(x: 0, y: 0, width: 1710, height: 1112))
                && !MissionControlHitPolicy.isMissionControlOverlayWindow(
                    owner: "WindowManager", name: "Wallpaper", layer: -2147483624, alpha: 1.0,
                    bounds: CGRect(x: 0, y: 0, width: 1710, height: 1112))
                && !MissionControlHitPolicy.isMissionControlOverlayWindow(
                    owner: "Dock", name: "", layer: 20, alpha: 1.0,
                    bounds: CGRect(x: 0, y: 1040, width: 1710, height: 72)),
            "O18a detects WindowManager Mission Control shield while ignoring desktop wallpaper and normal Dock bar")
        expect(
            MissionControlHitPolicy.isSpacesBarElement(identifier: "mc.spaces.list", roleDescription: nil)
                && MissionControlHitPolicy.isSpacesBarElement(
                    identifier: "ExportedMissionControlAddSpaceButton", roleDescription: nil)
                && !MissionControlHitPolicy.isSpacesBarElement(
                    identifier: "com.apple.Safari.space.2", roleDescription: "window"),
            "O18b excludes Spaces bar controls while keeping Mission Control window thumbnails")
        expect(
            MissionControlHitPolicy.parseBundleID(fromIdentifier: "com.apple.Safari.space.3")
                == "com.apple.Safari"
                && MissionControlHitPolicy.parseBundleID(fromIdentifier: "com.t3tools.t3code.space.12")
                    == "com.t3tools.t3code"
                && MissionControlHitPolicy.parseBundleID(fromIdentifier: "mc.display") == nil
                && MissionControlHitPolicy.parseBundleID(fromIdentifier: "com.apple.WindowManager.space.1")
                    == nil,
            "O18c parses macOS 27 Mission Control <bundleID>.space.<id> thumbnail identifiers cleanly")
        let mcApps = [
            DockAppCandidate(
                pid: 642, bundleURLPath: nil, resolvedBundleURLPath: nil,
                bundleIdentifier: "com.apple.WindowManager", localizedName: "WindowManager",
                isRegularApp: false),
            DockAppCandidate(
                pid: 1200, bundleURLPath: nil, resolvedBundleURLPath: nil,
                bundleIdentifier: "com.apple.Safari", localizedName: "Safari",
                isRegularApp: true),
            DockAppCandidate(
                pid: 1300, bundleURLPath: nil, resolvedBundleURLPath: nil,
                bundleIdentifier: "com.t3tools.t3code", localizedName: "T3 Code",
                isRegularApp: true),
        ]
        expect(
            MissionControlHitPolicy.matchRunningAppPID(
                bundleID: "com.t3tools.t3code", title: "Bespoke", description: "T3 Code",
                candidates: mcApps) == 1300
                && MissionControlHitPolicy.matchRunningAppPID(
                    bundleID: nil, title: "Safari", description: nil, candidates: mcApps) == 1200
                && MissionControlHitPolicy.matchRunningAppPID(
                    bundleID: "com.apple.WindowManager", title: nil, description: nil,
                    candidates: mcApps) == nil,
            "O18d matches running apps by bundleID/name while rejecting WindowManager")
        resetDefaults()
        var mcCfg = SettingsStore().windowGestureConfig
        expect(mcCfg.missionControlGesturesEnabled, "O18e missionControlGesturesEnabled defaults to true")
        mcCfg.missionControlGesturesEnabled = false
        let mcStore = SettingsStore()
        mcStore.setWindowGestureConfig(mcCfg)
        expect(
            !SettingsStore().windowGestureConfig.missionControlGesturesEnabled,
            "O18f missionControlGesturesEnabled persists cleanly across relaunch")

        // O19: Persistent Low Battery Reminder evaluator & config persistence
        expect(
            LowBatteryReminderEvaluator.normalizedThresholds([10, 30, 20, 20, 99, 1]) == [50, 30, 20, 10, 5]
                && LowBatteryReminderEvaluator.normalizedThresholds([]) == [20, 10],
            "O19a normalizedThresholds clamps 5...50%, deduplicates, sorts descending, and caps at 5")

        var batEval = LowBatteryReminderEvaluator()
        let thresholds = [30, 20, 10]
        expect(
            batEval.evaluate(
                batteryPresent: true, batteryPercent: 35,
                externalConnected: false, isCharging: false, thresholds: thresholds) == .none,
            "O19b stays silent while battery is above all thresholds")
        expect(
            batEval.evaluate(
                batteryPresent: true, batteryPercent: 30,
                externalConnected: false, isCharging: false, thresholds: thresholds)
                == .show(threshold: 30, batteryPercent: 30)
                && batEval.evaluate(
                    batteryPresent: true, batteryPercent: 28,
                    externalConnected: false, isCharging: false, thresholds: thresholds)
                    == .updateIfVisible(batteryPercent: 28)
                && batEval.evaluate(
                    batteryPresent: true, batteryPercent: 20,
                    externalConnected: false, isCharging: false, thresholds: thresholds)
                    == .show(threshold: 20, batteryPercent: 20)
                && batEval.evaluate(
                    batteryPresent: true, batteryPercent: 10,
                    externalConnected: false, isCharging: false, thresholds: thresholds)
                    == .show(threshold: 10, batteryPercent: 10),
            "O19c fires each user threshold once on crossing and updates live % in between")

        // Plugging in auto-dismisses; brief cable bump at 9% does not re-pop 10%, charging past 22% re-arms 20% and 10%
        expect(
            batEval.evaluate(
                batteryPresent: true, batteryPercent: 9,
                externalConnected: true, isCharging: true, thresholds: thresholds)
                == .dismissForPowerConnected
                && batEval.evaluate(
                    batteryPresent: true, batteryPercent: 9,
                    externalConnected: false, isCharging: false, thresholds: thresholds)
                    == .updateIfVisible(batteryPercent: 9)
                && batEval.evaluate(
                    batteryPresent: true, batteryPercent: 22,
                    externalConnected: true, isCharging: true, thresholds: thresholds)
                    == .dismissForPowerConnected
                && batEval.evaluate(
                    batteryPresent: true, batteryPercent: 20,
                    externalConnected: false, isCharging: false, thresholds: thresholds)
                    == .show(threshold: 20, batteryPercent: 20),
            "O19d auto-dismisses on power, avoids cable-bump re-pop, and re-arms after charging past threshold")

        // Launching/enabling already below multiple thresholds triggers only the most urgent one once
        var lateEval = LowBatteryReminderEvaluator()
        expect(
            lateEval.evaluate(
                batteryPresent: true, batteryPercent: 18,
                externalConnected: false, isCharging: false, thresholds: thresholds)
                == .show(threshold: 20, batteryPercent: 18)
                && lateEval.evaluate(
                    batteryPresent: true, batteryPercent: 17,
                    externalConnected: false, isCharging: false, thresholds: thresholds)
                    == .updateIfVisible(batteryPercent: 17)
                && lateEval.evaluate(
                    batteryPresent: false, batteryPercent: 100,
                    externalConnected: true, isCharging: false, thresholds: thresholds)
                    == .dismissForPowerConnected,
            "O19e launching below multiple thresholds fires only the nearest threshold and ignores desktops")

        resetDefaults()
        let batStore = SettingsStore()
        expect(!batStore.toolsConfig.lowBatteryReminderEnabled && batStore.toolsConfig.lowBatteryThresholds == [20, 10],
            "O19f lowBatteryReminder defaults off (zero idle work) with [20, 10] thresholds")
        var nextBatTools = batStore.toolsConfig
        nextBatTools.lowBatteryReminderEnabled = true
        nextBatTools.lowBatteryThresholds = [15, 30]
        batStore.setToolsConfig(nextBatTools)
        let reloadedBatTools = SettingsStore().toolsConfig
        expect(
            reloadedBatTools.lowBatteryReminderEnabled
                && reloadedBatTools.lowBatteryThresholds == [30, 15],
            "O19g lowBatteryReminderEnabled and normalized thresholds persist across relaunch")

        expect(
            batStore.toolsConfig.showMuteMicOverlay == true,
            "O20a showMuteMicOverlay defaults to true")
        var nextMicTools = batStore.toolsConfig
        nextMicTools.showMuteMicOverlay = false
        batStore.setToolsConfig(nextMicTools)
        expect(
            SettingsStore().toolsConfig.showMuteMicOverlay == false,
            "O20b showMuteMicOverlay persists cleanly across relaunch")

        // O21: F3-F6 special keycap recognition & cross-alias matching
        let cmdMissionRaw = KeyShortcut(
            carbonKeyCode: KeyShortcut.missionControlRawKeyCode, carbonModifiers: cmdKey)
        let cmdSpotlightAlias = KeyShortcut(
            carbonKeyCode: Int(kVK_F19), carbonModifiers: cmdKey)
        let optDictationAlias = KeyShortcut(
            carbonKeyCode: Int(kVK_F20), carbonModifiers: optionKey)
        let cmdDndAlias = KeyShortcut(
            carbonKeyCode: Int(kVK_F17), carbonModifiers: cmdKey)
        expect(
            KeyShortcut.functionRowKeycap(for: Int(kVK_F3)) == .missionControl
                && KeyShortcut.functionRowKeycap(for: KeyShortcut.missionControlRawKeyCode) == .missionControl
                && KeyShortcut.functionRowKeycap(for: Int(kVK_F16)) == .missionControl
                && KeyShortcut.functionRowKeycap(for: Int(kVK_F4)) == .spotlight
                && KeyShortcut.functionRowKeycap(for: Int(kVK_F19)) == .spotlight
                && KeyShortcut.functionRowKeycap(for: Int(kVK_F5)) == .dictation
                && KeyShortcut.functionRowKeycap(for: Int(kVK_F20)) == .dictation
                && KeyShortcut.functionRowKeycap(for: Int(kVK_F6)) == .doNotDisturb
                && KeyShortcut.functionRowKeycap(for: Int(kVK_F17)) == .doNotDisturb,
            "O21a standard, raw, and alias F3-F6 keycodes resolve to their MacBook function-row keycaps")
        expect(
            ToolsKeyMatcher.matches(cmdMissionRaw, keyCode: Int(kVK_F16), flags: .maskCommand)
                && ToolsKeyMatcher.matches(
                    cmdSpotlightAlias, keyCode: KeyShortcut.spotlightRawKeyCode, flags: .maskCommand)
                && ToolsKeyMatcher.matches(
                    optDictationAlias, keyCode: KeyShortcut.dictationRawKeyCode, flags: .maskAlternate)
                && ToolsKeyMatcher.matches(
                    cmdDndAlias, keyCode: KeyShortcut.doNotDisturbRawKeyCode, flags: .maskCommand),
            "O21b ToolsKeyMatcher matches shortcuts across raw F3-F6 keycodes and HID aliases")
        expect(
            cmdMissionRaw.displayString == "⌘Mission Control"
                && !cmdMissionRaw.displayString.contains("?"),
            "O21c F3 Mission Control display string is readable and never falls back to ?")
    }
}
