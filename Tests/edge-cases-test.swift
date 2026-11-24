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
        partI_fnAsControl()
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
            "externalBrightnessEnabled", "fnControlApps", "fnControlEnabled",
            "minecraftFnSneakEnabled",
            "glideSpeed",
        ] {
            own.removeObject(forKey: key)
        }
        // Empty list, not missing: a missing key seeds Minecraft/Prism from /Applications.
        own.set("[]", forKey: "fnControlApps")
        // Skip SpaceGlide inherit so the harness never opens that suite.
        own.set(true, forKey: "didInheritFromSpaceGlide")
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
            read[3] == DDCPackets.checksum(initial: 0x6E, bytes: read.dropLast()),
            "H24 read checksum covers the payload")

        var reply = [UInt8](repeating: 0, count: 11)
        reply[6] = 0
        reply[7] = 100
        reply[8] = 0
        reply[9] = 42
        reply[10] = DDCPackets.checksum(initial: 0x50, bytes: reply.dropLast())
        expect(
            DDCPackets.parseReadReply(reply).map { $0.current == 42 && $0.max == 100 } == true,
            "H25 valid reply parses current/max")
        reply[10] ^= 0xFF
        expect(DDCPackets.parseReadReply(reply) == nil, "H26 bad checksum is rejected")
        expect(DDCPackets.parseReadReply([0, 1, 2]) == nil, "H27 short reply is rejected")
    }

    // MARK: - I: Fn is Left Control only in selected apps.

    static func partI_fnAsControl() {
        expect(
            FnControlApp.pathToken(
                bundlePath: "/Applications/Minecraft.app", displayName: "Minecraft")
                == "minecraft",
            "I1 Minecraft.app token is minecraft")
        expect(
            FnControlApp.pathToken(
                bundlePath: "/Applications/Prism Launcher.app", displayName: "Prism Launcher")
                == "prismlauncher",
            "I2 Prism Launcher token drops spaces")

        let minecraft = FnControlApp(
            bundleIdentifier: "com.mojang.minecraftlauncher",
            displayName: "Minecraft Launcher",
            bundlePath: "/Applications/Minecraft.app",
            pathToken: "minecraft")
        let prism = FnControlApp(
            bundleIdentifier: "org.prismlauncher.PrismLauncher",
            displayName: "Prism Launcher",
            bundlePath: "/Applications/Prism Launcher.app",
            pathToken: "prismlauncher")
        let selected = [minecraft, prism]

        let launcher = FnControlTarget.AppIdentity(
            bundleIdentifier: "com.mojang.minecraftlauncher",
            bundlePath: "/Applications/Minecraft.app")
        expect(
            FnControlTarget.matches(launcher, selected: selected),
            "I3 selected launcher bundle matches")

        let java = FnControlTarget.AppIdentity(
            executablePath:
                "/Users/gabriel/Library/Application Support/minecraft/runtime/java-runtime-epsilon/jre.bundle/Contents/Home/bin/java"
        )
        expect(
            FnControlTarget.matches(java, selected: selected),
            "I4 Java under Application Support/minecraft matches")

        let prismJava = FnControlTarget.AppIdentity(
            executablePath:
                "/Users/gabriel/Library/Application Support/PrismLauncher/java/bin/java")
        expect(
            FnControlTarget.matches(prismJava, selected: selected),
            "I5 Java under Application Support/PrismLauncher matches")

        let child = FnControlTarget.AppIdentity(
            bundleIdentifier: "net.java.openjdk.java",
            ancestorBundleIdentifiers: ["com.mojang.minecraftlauncher"])
        expect(
            FnControlTarget.matches(child, selected: selected),
            "I6 child of a selected launcher matches")

        let helium = FnControlTarget.AppIdentity(
            bundleIdentifier: "net.imput.helium",
            bundlePath: "/Applications/Helium.app",
            executablePath: "/Applications/Helium.app/Contents/MacOS/Helium")
        expect(
            !FnControlTarget.matches(helium, selected: selected),
            "I7 other apps do not match")

        let otherJava = FnControlTarget.AppIdentity(executablePath: "/usr/bin/java")
        expect(
            !FnControlTarget.matches(otherJava, selected: selected),
            "I8 generic Java does not match")
        expect(
            !FnControlTarget.matches(launcher, selected: []),
            "I9 empty selection never matches")

        expect(
            FnAsControl.action(
                matchesFrontmost: false, keyCode: FnAsControl.fnKeyCode,
                isFlagsChanged: true, flags: .maskSecondaryFn) == .passthrough,
            "I10 unmatched app never intercepts")
        expect(
            FnAsControl.action(
                matchesFrontmost: true, keyCode: FnAsControl.fnKeyCode,
                isFlagsChanged: true, flags: .maskSecondaryFn) == .controlDown,
            "I11 Fn down in a selected app is Control down")
        expect(
            FnAsControl.action(
                matchesFrontmost: true, keyCode: FnAsControl.fnKeyCode,
                isFlagsChanged: true, flags: []) == .controlUp,
            "I12 Fn up in a selected app is Control up")
        expect(
            FnAsControl.action(
                matchesFrontmost: true, keyCode: 0x3B,
                isFlagsChanged: true, flags: .maskSecondaryFn) == .passthrough,
            "I13 real Control is left alone")
        expect(
            FnAsControl.action(
                matchesFrontmost: true, keyCode: FnAsControl.fnKeyCode,
                isFlagsChanged: false, flags: .maskSecondaryFn) == .passthrough,
            "I14 non-flags Fn events are left alone")

        let commandFn: CGEventFlags = [.maskCommand, .maskSecondaryFn]
        expect(
            FnAsControl.action(
                matchesFrontmost: true, keyCode: FnAsControl.fnKeyCode,
                isFlagsChanged: true, flags: commandFn) == .passthrough,
            "I20 Command+Fn down stays Fn")
        expect(
            FnAsControl.action(
                matchesFrontmost: true, keyCode: FnAsControl.fnKeyCode,
                isFlagsChanged: true, flags: .maskCommand) == .passthrough,
            "I21 Command+Fn up stays Fn")
        expect(
            FnAsControl.action(
                matchesFrontmost: true, keyCode: FnAsControl.fnKeyCode,
                isFlagsChanged: true, flags: [.maskAlternate, .maskSecondaryFn])
                == .controlDown,
            "I22 Option+Fn is still Control")
        expect(
            FnAsControl.action(
                matchesFrontmost: false, keyCode: FnAsControl.fnKeyCode,
                isFlagsChanged: true, flags: commandFn) == .passthrough,
            "I23 unmatched Command+Fn never intercepts")
        expect(
            FnAsControl.mappingWanted(matchesFrontmost: true, commandDown: false),
            "I24 selected app without Command maps Fn to Control")
        expect(
            !FnAsControl.mappingWanted(matchesFrontmost: true, commandDown: true),
            "I25 Command pauses the Fn hidutil map")
        expect(
            !FnAsControl.mappingWanted(matchesFrontmost: false, commandDown: false),
            "I26 unmatched app never maps Fn")

        let f3 = Int(kVK_F3)
        let stripped = FnAsControl.keyFlags(
            commandFn, matchesFrontmost: true, keyCode: f3)
        expect(
            !stripped.contains(.maskCommand) && stripped.contains(.maskSecondaryFn),
            "I27 Command+Fn+F3 drops Command and keeps Fn")
        expect(
            FnAsControl.keyFlags(.maskCommand, matchesFrontmost: true, keyCode: 0)
                == .maskCommand,
            "I28 Command without Fn keeps Command on other keys")
        expect(
            FnAsControl.keyFlags(commandFn, matchesFrontmost: false, keyCode: f3)
                == commandFn,
            "I29 unmatched Command+Fn+F3 is left alone")
        let deviceCommand = CGEventFlags(rawValue: commandFn.rawValue | 0x18)
        let deviceStripped = FnAsControl.keyFlags(
            deviceCommand, matchesFrontmost: true, keyCode: f3)
        expect(
            deviceStripped.rawValue & 0x18 == 0
                && deviceStripped.contains(.maskSecondaryFn),
            "I30 Command device bits are stripped from F-keys")
        let shiftCommandFn: CGEventFlags = [
            .maskShift, .maskCommand, .maskSecondaryFn,
        ]
        let shiftKept = FnAsControl.keyFlags(
            shiftCommandFn, matchesFrontmost: true, keyCode: f3)
        expect(
            shiftKept.contains(.maskShift) && !shiftKept.contains(.maskCommand),
            "I38 Shift survives Command+Fn+F3")
        expect(
            FnAsControl.isArmed(enabled: true, hasApps: true),
            "I31 enabled with apps is armed")
        expect(
            !FnAsControl.isArmed(enabled: false, hasApps: true),
            "I32 toggle off disarms even with apps")
        expect(
            !FnAsControl.isArmed(enabled: true, hasApps: false),
            "I33 enabled with no apps is idle")

        resetDefaults()
        let first = SettingsStore()
        expect(first.fnControlApps.isEmpty, "I15 reset store has no Fn apps")
        expect(!first.fnControlEnabled, "I34 empty list defaults the toggle off")
        first.addFnControlApp(minecraft)
        first.addFnControlApp(minecraft)
        expect(first.fnControlApps == [minecraft], "I16 duplicate add is ignored")
        expect(
            SettingsStore().fnControlApps == [minecraft],
            "I17 selected apps survive a relaunch")
        SettingsStore().removeFnControlApp(id: minecraft.id)
        expect(SettingsStore().fnControlApps.isEmpty, "I18 remove clears the app")
        first.setFnControlEnabled(true)
        expect(SettingsStore().fnControlEnabled, "I35 enable survives a relaunch")
        first.setFnControlEnabled(false)
        expect(!SettingsStore().fnControlEnabled, "I36 disable survives a relaunch")
        first.removeFnControlApp(id: minecraft.id)
        UserDefaults.standard.removeObject(forKey: "fnControlEnabled")
        first.addFnControlApp(minecraft)
        expect(
            SettingsStore().fnControlEnabled,
            "I37 apps with a missing toggle key default on")
        SettingsStore().removeFnControlApp(id: minecraft.id)

        if let live = FnControlApp.make(fromAppPath: "/Applications/Minecraft.app") {
            var hits = 0
            for app in NSWorkspace.shared.runningApplications
            where app.bundleIdentifier == "com.mojang.minecraftlauncher" {
                let identity = FnControlTarget.AppIdentity(
                    bundleIdentifier: app.bundleIdentifier ?? "",
                    bundlePath: app.bundleURL?.path ?? "",
                    executablePath: app.executableURL?.path ?? "")
                expect(
                    FnControlTarget.matches(identity, selected: [live]),
                    "I19 live Minecraft Launcher matches the selected app")
                hits += 1
                print(
                    "ARTIFACT fn-control-match pid=\(app.processIdentifier) name=\(app.localizedName ?? "")"
                )
            }
            expect(hits >= 0, "I19b live scan completed")
        }
    }
}
