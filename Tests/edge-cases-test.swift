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
        partJ_swish()
        partK_edgeSliders()
        partL_statsAndBattery()
        partM_updates()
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
            "glideSpeed", "swishConfig", "edgeSliderConfig", "statsConfig",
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
            "H11b F14 (107) parses as brightness down (Alcove / external keyboard)")
        expect(
            BrightnessKey.parseKeyCode(BrightnessKey.f15KeyCode) == .up,
            "H11c F15 (113) parses as brightness up (Alcove / external keyboard)")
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

    // MARK: - J: Swish titlebar gestures, role modifiers, live geometry, and double-tap.

    static func partJ_swish() {
        expect(
            SwishGestureClassifier.classify(dx: 0.02, dy: 0.01, pinchRatio: 1.0) == nil,
            "J1 sub-threshold movement returns nil")
        expect(
            SwishGestureClassifier.classify(dx: -0.10, dy: 0.01, pinchRatio: 1.0) == .left,
            "J2 swipe left classifies")
        expect(
            SwishGestureClassifier.classify(dx: 0.10, dy: 0.0, pinchRatio: 1.0) == .right,
            "J3 swipe right classifies")
        expect(
            SwishGestureClassifier.classify(dx: 0.0, dy: 0.10, pinchRatio: 1.0) == .up,
            "J4 swipe up classifies")
        expect(
            SwishGestureClassifier.classify(dx: 0.0, dy: -0.10, pinchRatio: 1.0) == .down,
            "J5 swipe down classifies")
        expect(
            SwishGestureClassifier.classify(dx: -0.09, dy: 0.09, pinchRatio: 1.0) == .topLeft,
            "J6 diagonal top-left classifies")
        expect(
            SwishGestureClassifier.classify(dx: 0.09, dy: -0.09, pinchRatio: 1.0) == .bottomRight,
            "J7 diagonal bottom-right classifies")
        expect(
            SwishGestureClassifier.classify(dx: 0.0, dy: 0.0, pinchRatio: 0.72) == .pinchIn,
            "J8 pinch-in classifies")
        expect(
            SwishGestureClassifier.classify(dx: 0.0, dy: 0.0, pinchRatio: 1.32) == .pinchOut,
            "J9 pinch-out classifies")

        let cfg = SwishConfig()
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
        let almost = SwishGeometry.targetFrame(
            for: .almostMaximize, currentFrame: .zero, visibleFrame: screen)
        expect(
            almost == CGRect(x: 80, y: 75, width: 1440, height: 900),
            "J13 almostMaximize produces exact centered 90% rect")
        let almost80 = SwishGeometry.targetFrame(
            for: .almostMaximize, currentFrame: .zero, visibleFrame: screen, almostMaxPercent: 80)
        expect(
            almost80 == CGRect(x: 160, y: 125, width: 1280, height: 800),
            "J13b custom almostMaxPercent produces exact centered 80% rect")

        let half = SwishGeometry.targetFrame(
            for: .leftHalf, currentFrame: CGRect(x: 200, y: 200, width: 600, height: 500),
            visibleFrame: screen)!
        expect(half == CGRect(x: 0, y: 25, width: 800, height: 1000), "J14 Left half is exact 50%")
        let third = SwishGeometry.targetFrame(
            for: .leftThird, currentFrame: half, visibleFrame: screen)!
        expect(abs(third.width - 533) <= 1, "J15 Left third starts at 1/3")
        let rightThird = SwishGeometry.targetFrame(
            for: .rightThird, currentFrame: third, visibleFrame: screen)!
        expect(abs(rightThird.width - 533) <= 1 && rightThird.maxX == screen.maxX, "J16 Right third snaps cleanly to rightmost 1/3")

        let dest = CGRect(x: 1600, y: 0, width: 2560, height: 1440)
        let adj = SwishGeometry.adjacentDisplay(
            from: screen, in: [screen, dest], direction: .moveScreenRight)
        expect(adj == dest, "J17a directional adjacentDisplay finds right display")
        let moved = SwishGeometry.frameOnOtherDisplay(
            currentFrame: CGRect(x: 0, y: 25, width: 800, height: 1000),
            sourceVisible: screen, destVisible: dest)
        expect(
            moved.minX == 1600 && moved.width == 1280 && moved.height == 1440,
            "J17b cross-display move scales proportionally onto destination")

        resetDefaults()
        let store = SettingsStore()
        var custom = store.swishConfig
        custom.swipeUpAlt.modifier = .option
        custom.swipeUpAlt.almostMaxPercent = 80
        custom.cancelTimeoutSeconds = 1.2
        custom.swipeDown.action = .restoreOrMinimize
        custom.thirds.modifier = .function
        store.setSwishConfig(custom)
        let reloadedSwish = SettingsStore().swishConfig
        let resolvedAlt = reloadedSwish.resolveBinding(for: .up, heldModifiers: [.option])
        expect(
            resolvedAlt.action == .almostMaximize
                && resolvedAlt.almostMaxPercent == 80
                && abs(reloadedSwish.cancelTimeoutSeconds - 1.2) < 0.001
                && reloadedSwish.swipeDown.action == .restoreOrMinimize
                && reloadedSwish.resolveAction(for: .left, heldModifiers: [.function]) == .leftThird,
            "J18 per-action single modifiers, Almost Max %, and cancel timeout survive relaunch")

        // Double-tap Restore → Center workflow (Finder bottom-left → left half → double-tap → double-tap)
        let finderOrig = CGRect(x: 20, y: 580, width: 520, height: 420)
        let finderHalf = CGRect(x: 0, y: 25, width: 800, height: 1000)
        let step1 = SwishRestoreTarget.resolve(
            savedFrame: finderOrig, currentFrame: finderHalf, visibleFrame: screen)
        expect(
            step1.target == finderOrig && step1.consumedSaved,
            "J19 1st double-tap restores exact pre-Swish frame")
        let step2 = SwishRestoreTarget.resolve(
            savedFrame: nil, currentFrame: finderOrig, visibleFrame: screen)
        expect(
            step2.target == CGRect(x: 540, y: 315, width: 520, height: 420) && !step2.consumedSaved,
            "J20 2nd double-tap (or no prior Swish state) centers window immediately")

        let dt = SwishDoubleTapDetector()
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
            SwishGridStepper(initialAction: .topLeft, cx: 0.5, cy: 0.5) == nil,
            "J25 Quarters do not enter grid drag-chaining")
        var thirdStep = SwishGridStepper(initialAction: .leftThird, cx: 0.30, cy: 0.50)!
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

        var sixthStep = SwishGridStepper(initialAction: .topLeftSixth, cx: 0.30, cy: 0.70)!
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
        var pinch = SwishPinchTracker()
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
        var toggleCfg = SwishConfig()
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
        var noSpaceCfg = SwishConfig()
        noSpaceCfg.spaceMove.enabled = false
        expect(
            noSpaceCfg.resolveAction(for: .left, heldModifiers: [.control]) == .leftHalf,
            "J32b disabling Move between spaces falls back cleanly without erasing modifier")
        let parsedHotKey = SwishSpaceHelper.parseSymbolicHotKey(entry: [
            "enabled": 1,
            "value": ["parameters": [65535, 124, 8_650_752]],
        ])
        expect(
            parsedHotKey?.keyCode == 124
                && parsedHotKey?.flags.contains(.maskControl) == true,
            "J32c parses macOS AppleSymbolicHotKeys 79/81 entry")
        let sampleSpaces: [SwishSpaceHelper.ManagedSpaceEntry] = [
            .init(id: 1, type: 0),
            .init(id: 2, type: 4), // fullscreen space
            .init(id: 3, type: 0),
        ]
        expect(
            SwishSpaceHelper.hasAdjacentDesktopSpace(spaces: sampleSpaces, currentID: 1, movingRight: true)
                && !SwishSpaceHelper.hasAdjacentDesktopSpace(spaces: sampleSpaces, currentID: 1, movingRight: false)
                && !SwishSpaceHelper.hasAdjacentDesktopSpace(spaces: sampleSpaces, currentID: 3, movingRight: true),
            "J32d detects adjacent desktop spaces across fullscreen spaces")

        // Bumped sensitivity scale + anti-false-trigger gates + strict 2×2 Quarter corner hopping
        expect(
            abs(SwishSensitivity.normal.swipeThreshold - 0.044) < 0.001
                && SwishSensitivity.verySnappy.swipeThreshold < SwishSensitivity.snappy.swipeThreshold
                && SwishSensitivity.snappy.swipeThreshold < SwishSensitivity.normal.swipeThreshold,
            "J33a sensitivity bumped across the board (old Very Snappy == new Normal)")
        expect(
            SwishGestureClassifier.isCoherentTwoFingerSwipe(
                dx: 0.026, dy: 0, f0dx: 0.026, f0dy: 0, f1dx: 0.026, f1dy: 0,
                sensitivity: .verySnappy)
                && !SwishGestureClassifier.isCoherentTwoFingerSwipe(
                    dx: 0.026, dy: 0, f0dx: 0.052, f0dy: 0, f1dx: 0.0, f1dy: 0,
                    sensitivity: .verySnappy),
            "J33b coherent 2-finger gate accepts tiny flicks while rejecting 1-finger rolls")
        expect(
            SwishGestureClassifier.classify(
                dx: 0, dy: 0, pinchRatio: 0.88, pinchDelta: -0.008, sensitivity: .verySnappy) == nil
                && SwishGestureClassifier.classify(
                    dx: 0, dy: 0, pinchRatio: 0.88, pinchDelta: -0.025, sensitivity: .verySnappy) == .pinchIn,
            "J33c pinch delta floor blocks close-finger wobble while passing deliberate pinches")

        var qStep = SwishQuarterStepper(initialAction: .topLeft, cx: 0.30, cy: 0.70)!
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
        let snappedRec = SwishSavedFrameRecord(preSnapFrame: finderOrig, snappedFrame: finderHalf)
        let manualDragged = CGRect(x: 340, y: 210, width: 800, height: 1000)
        let afterManualDrag = SwishRestoreTarget.resolve(
            savedRecord: snappedRec, currentFrame: manualDragged, visibleFrame: screen)
        expect(
            !afterManualDrag.didRestore && afterManualDrag.consumedSaved
                && afterManualDrag.target == CGRect(x: 400, y: 25, width: 800, height: 1000),
            "J34a manual drag invalidates stale Restore and Centers cleanly")

        let otherDisplayOrig = CGRect(x: 1900, y: 200, width: 600, height: 500)
        let crossDispRec = SwishSavedFrameRecord(preSnapFrame: otherDisplayOrig, snappedFrame: finderHalf)
        let crossDispResolve = SwishRestoreTarget.resolve(
            savedRecord: crossDispRec, currentFrame: finderHalf, visibleFrame: screen)
        expect(
            !crossDispResolve.didRestore && crossDispResolve.target.minX < screen.maxX,
            "J34b Restore never teleports window back to a different display")

        expect(
            cfg.resolveAction(for: .doubleTap, heldModifiers: []) == .restoreOrCenter,
            "J34c Double-tap resolves cleanly to Restore / Center")

        expect(
            SwishGestureClassifier.classify(dx: -0.05, dy: -0.10, pinchRatio: 1.0, sensitivity: .normal) == .bottomLeft
                && SwishGestureClassifier.classify(dx: 0.05, dy: -0.10, pinchRatio: 1.0, sensitivity: .normal) == .bottomRight
                && SwishGestureClassifier.classify(dx: 0.0, dy: -0.10, pinchRatio: 1.0, sensitivity: .normal) == .down,
            "J34d isotropic trackpad aspect ratio gives bottom Quarters room without Minimize stealing them")

        // Dedicated Sixths modifier (e.g. Ctrl) covers all 8 directions without falling back to Halves/Quarters/Minimize
        var sixthsCtrl = SwishConfig()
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
        var colSixth = SwishGridStepper(initialAction: .leftTwoSixths, cx: 0.5, cy: 0.5)!
        expect(
            colSixth.currentSpan.cols == 3 && colSixth.currentSpan.rows == 2
                && colSixth.currentSpan.minCol == 0 && colSixth.currentSpan.maxCol == 0
                && colSixth.currentSpan.minRow == 0 && colSixth.currentSpan.maxRow == 1
                && colSixth.update(cx: 0.5, cy: 0.56, sensitivity: .normal)
                && colSixth.currentSpan.minRow == 0 && colSixth.currentSpan.maxRow == 0,
            "J35b leftTwoSixths enters 3×2 Sixths stepper and nudging up narrows cleanly to Top-Left 1/6")
        expect(
            SwishAction.snapPickerOptions.contains(.hideApp)
                && SwishAction.snapPickerOptions.contains(.restoreOrHide)
                && SwishAction.windowActionPickerOptions.contains(.hideApp)
                && SwishAction.windowActionPickerOptions.contains(.restoreOrHide)
                && SwishAction.hideApp.title == "Hide"
                && SwishAction.restoreOrHide.title == "Restore / Hide",
            "J36 Hide and Restore / Hide are available in all Windows gesture pickers")

        var hideCfg = SwishConfig()
        hideCfg.swipeDown = SwishActionBinding(action: .restoreOrHide)
        hideCfg.pinchIn = SwishActionBinding(action: .hideApp)
        expect(
            hideCfg.resolveAction(for: .down, heldModifiers: []) == .restoreOrHide
                && hideCfg.resolveAction(for: .pinchIn, heldModifiers: []) == .hideApp,
            "J36b Hide and Restore / Hide resolve cleanly for swipe-down and pinch-in")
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
        _ = sm.process(frame: TouchFrame(timestamp: 5.0, contacts: [contact(x: 0.03, y: 0.4)]), secondsSinceKeystroke: 5.0, config: cfg)
        let driftOut = sm.process(frame: TouchFrame(timestamp: 5.08, contacts: [contact(x: 0.12, y: 0.48)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(!driftOut.isEngaged, "K5 inward horizontal drift yields immediately to pointer")

        sm.reset()
        _ = sm.process(frame: TouchFrame(timestamp: 6.0, contacts: [contact(x: 0.03, y: 0.30)]), secondsSinceKeystroke: 5.0, config: cfg)
        let engage = sm.process(frame: TouchFrame(timestamp: 6.08, contacts: [contact(x: 0.035, y: 0.36)]), secondsSinceKeystroke: 5.0, config: cfg)
        expect(
            engage.isEngaged && engage.steps == [EdgeSliderStep(function: .brightness, isUp: true)],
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
            reloaded.unseenFeatureSectionRawValues.contains(0)
                && reloaded.isFeatureRowNew("general.changelog", inSectionRawValue: 0),
            "M9 every upgrade highlights General -> Changelog with a What's New dot")
        expect(
            reloaded.unseenFeatureSectionRawValues.contains(3)
                && reloaded.isFeatureRowNew("windows.swipeDown", inSectionRawValue: 3)
                && reloaded.unseenFeatureSectionRawValues.contains(6)
                && reloaded.isFeatureRowNew("stats.network", inSectionRawValue: 6),
            "M10 v1.3 upgrade marks Windows -> Swipe down and Stats -> Network & Ping dots")
        reloaded.markFeatureSectionSeen(rawValue: 6)
        expect(!reloaded.unseenFeatureSectionRawValues.contains(6), "M11 visiting section clears sidebar dot")
        expect(
            reloaded.isFeatureRowNew("stats.network", inSectionRawValue: 6),
            "M11b in-page row dot stays visible while still on the page")
        reloaded.markFeatureRowsSeen(inSectionRawValue: 6)
        expect(
            !reloaded.isFeatureRowNew("stats.network", inSectionRawValue: 6),
            "M11c leaving the page clears in-page row dot")
        expect(
            !reloaded.handleAppVersionTransition(currentVersion: "1.3"),
            "M12 launching same version again does not re-trigger upgrade dots")
    }
}
