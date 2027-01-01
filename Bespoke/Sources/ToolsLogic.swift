import Carbon.HIToolbox
import CoreGraphics
import Foundation

// MARK: - Cleaning Mode Unlock Sequence State Machine

/// Pure state machine for Cleaning Mode's consecutive-tap unlock sequence.
///
/// Requires `requiredTaps` consecutive presses of `unlockKeyCode` (default `Esc`) with
/// no other keys pressed in between and no gap exceeding `maxGapSeconds`. Autorepeats
/// (from holding a key down or dragging a cloth across the keyboard) are ignored so
/// accidental sustained pressure never unlocks the screen.
struct CleaningUnlockStateMachine: Sendable {
    enum StepResult: Equatable, Sendable {
        case ignored
        case progress(count: Int, required: Int)
        case reset
        case unlocked
    }

    static let defaultRequiredTaps: Int = 5

    let unlockKeyCode: Int
    let requiredTaps: Int
    let maxGapSeconds: Double

    private(set) var tapCount: Int = 0
    private(set) var lastTapTimestamp: Double?

    init(
        unlockKeyCode: Int = kVK_Escape,
        requiredTaps: Int = CleaningUnlockStateMachine.defaultRequiredTaps,
        maxGapSeconds: Double = 2.5
    ) {
        self.unlockKeyCode = unlockKeyCode
        self.requiredTaps = max(2, requiredTaps)
        self.maxGapSeconds = max(0.5, maxGapSeconds)
    }

    mutating func reset() {
        tapCount = 0
        lastTapTimestamp = nil
    }

    mutating func handleKeyDown(
        keyCode: Int, isAutorepeat: Bool, timestamp: Double
    ) -> StepResult {
        if isAutorepeat {
            return .ignored
        }
        guard keyCode == unlockKeyCode else {
            let hadProgress = tapCount > 0
            reset()
            return hadProgress ? .reset : .ignored
        }

        if let last = lastTapTimestamp, (timestamp - last) > maxGapSeconds {
            tapCount = 0
        }
        tapCount += 1
        lastTapTimestamp = timestamp

        if tapCount >= requiredTaps {
            reset()
            return .unlocked
        }
        return .progress(count: tapCount, required: requiredTaps)
    }

    /// Expires stale partial progress if the user stopped tapping mid-sequence.
    mutating func expireIfNeeded(now: Double) -> Bool {
        guard tapCount > 0, let last = lastTapTimestamp else { return false }
        if (now - last) > maxGapSeconds {
            reset()
            return true
        }
        return false
    }
}

// MARK: - Shortcut & Accidental Quit Matching

enum ToolsKeyMatcher {
    /// Masks raw `CGEventFlags` down to the four real chord modifiers (ignoring Caps Lock,
    /// Fn, Numeric Pad, and device-dependent bits).
    @inline(__always)
    static func normalizedModifiers(from flags: CGEventFlags) -> CGEventFlags {
        flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
    }

    @inline(__always)
    static func matches(_ shortcut: KeyShortcut, keyCode: Int, flags: CGEventFlags) -> Bool {
        KeyShortcut.areEquivalentKeyCodes(keyCode, shortcut.carbonKeyCode)
            && normalizedModifiers(from: flags) == shortcut.cgEventFlags
    }

    /// Returns `true` if a Function Row alias key press (F4/F5/F6) has no chord modifiers held
    /// and should therefore trigger the Function Row remap rather than passing through to
    /// modifier+F-key shortcuts (such as `⌥F5` for Mute Microphone).
    @inline(__always)
    static func shouldTriggerPlainFunctionRowRemap(flags: CGEventFlags) -> Bool {
        normalizedModifiers(from: flags).isEmpty
    }

    enum QuitKeyDecision: Equatable, Sendable {
        case pass
        case blockPlainCmdQ
        case triggerQuit
    }

    static func evaluateQuitKey(
        enabled: Bool,
        quitShortcut: KeyShortcut,
        keyCode: Int,
        flags: CGEventFlags,
        isAutorepeat: Bool
    ) -> QuitKeyDecision {
        guard enabled else { return .pass }
        let mods = normalizedModifiers(from: flags)
        if KeyShortcut.areEquivalentKeyCodes(keyCode, quitShortcut.carbonKeyCode)
            && mods == quitShortcut.cgEventFlags
        {
            return isAutorepeat ? .blockPlainCmdQ : .triggerQuit
        }
        if keyCode == kVK_ANSI_Q && mods == .maskCommand {
            return .blockPlainCmdQ
        }
        return .pass
    }
}

// MARK: - Finder Cut & Paste State Machine

/// Pure state machine coordinating Finder `⌘X` → `⌘V` (Move Items Here) using
/// `NSPasteboard.general.changeCount` so copying anything else automatically cancels the cut.
struct FinderCutState: Equatable, Sendable {
    private(set) var pasteboardChangeCount: Int?
    private(set) var itemCount: Int = 0

    var isPending: Bool { pasteboardChangeCount != nil }

    mutating func arm(changeCount: Int, itemCount: Int) {
        guard itemCount > 0 else {
            clear()
            return
        }
        self.pasteboardChangeCount = changeCount
        self.itemCount = itemCount
    }

    mutating func clear() {
        pasteboardChangeCount = nil
        itemCount = 0
    }

    /// Returns `true` if `⌘V` should be transformed into `⌥⌘V` (Move Items Here),
    /// consuming the pending cut state either way.
    mutating func consumeForPaste(currentChangeCount: Int) -> Bool {
        guard let expected = pasteboardChangeCount else { return false }
        clear()
        return expected == currentChangeCount
    }

    /// Formats the subtle toast shown after cutting items in Finder.
    static func toastText(forCount count: Int) -> String {
        count == 1 ? "Cut 1 item" : "Cut \(count) items"
    }
}

// MARK: - Sound Menu Bar Item Classifier

enum SoundMenuItemMatcher {
    private static let allowedOwnerBundleIDs: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.menubaragent",
    ]

    /// Classifies whether an Accessibility element hit inside the menu bar strip
    /// is macOS's built-in Sound status item.
    static func isSoundMenuBarItem(
        ownerBundleID: String?,
        role: String?,
        identifier: String?,
        description: String?,
        title: String?
    ) -> Bool {
        guard let owner = ownerBundleID?.lowercased(),
            allowedOwnerBundleIDs.contains(owner)
        else { return false }

        if let role, role != "AXMenuBarItem" && role != "AXButton" {
            return false
        }

        if let id = identifier?.lowercased() {
            if id == "com.apple.menuextra.sound" || id == "sound"
                || id.hasSuffix(".sound") || id.contains("menuextra.sound")
            {
                return true
            }
        }

        let candidates = [description, title].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        for text in candidates {
            if text == "sound" || text == "volume" || text.hasPrefix("sound,")
                || text.hasPrefix("sound ") || text.hasPrefix("volume,")
            {
                return true
            }
        }
        return false
    }
}

// MARK: - Disk Image (`hdiutil info -plist`) Parser

enum DMGInspectionLogic {
    struct MountedDMG: Equatable, Sendable {
        var imagePath: String
        var mountPoint: String
    }

    private static let supportedImageExtensions: Set<String> = ["dmg", "img", "sparseimage", "sparsebundle"]

    /// Decodes the raw `image-path` IOKit property (`Data` UTF-8 bytes or `String`) and validates
    /// that it points to a supported disk image file.
    static func decodeIOKitImagePath(_ rawProperty: Any?) -> String? {
        let rawPath: String?
        if let str = rawProperty as? String {
            rawPath = str
        } else if let data = rawProperty as? Data {
            rawPath = String(data: data, encoding: .utf8)
        } else {
            rawPath = nil
        }
        guard let trimmed = rawPath?.trimmingCharacters(in: CharacterSet(charactersIn: "\0\r\n ")),
            !trimmed.isEmpty,
            isSupportedDiskImagePath(trimmed)
        else { return nil }
        return trimmed
    }

    static func isSupportedDiskImagePath(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return supportedImageExtensions.contains(ext)
    }

    /// Parses `hdiutil info -plist` XML/binary plist data and returns the backing `.dmg`
    /// image path for a specific mounted volume path, or `nil` if the volume is not a disk image.
    static func findBackingDMG(forMountPoint mountPoint: String, hdiutilPlistData data: Data) -> MountedDMG? {
        guard
            let root = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any],
            let images = root["images"] as? [[String: Any]]
        else { return nil }

        let targetMount = standardizePath(mountPoint)
        for image in images {
            guard let imagePath = image["image-path"] as? String, !imagePath.isEmpty else {
                continue
            }
            guard isSupportedDiskImagePath(imagePath) else { continue }

            guard let entities = image["system-entities"] as? [[String: Any]] else { continue }
            for entity in entities {
                guard let mp = entity["mount-point"] as? String, !mp.isEmpty else { continue }
                if standardizePath(mp) == targetMount {
                    return MountedDMG(imagePath: imagePath, mountPoint: mp)
                }
            }
        }
        return nil
    }

    private static func standardizePath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

// MARK: - Dock Spacer Tile Builder

enum DockSpacerLogic {
    static func tileDictionary(small: Bool) -> [String: Any] {
        [
            "tile-data": [String: Any](),
            "tile-type": small ? "small-spacer-tile" : "spacer-tile",
        ]
    }
}

// MARK: - Closed-Lid Keep Awake Safety Evaluator

enum ClosedLidStopReason: Equatable, Sendable {
    case lidOpened
    case lowBattery(Int)
    case highCPUTemperature(Int)
    case highBatteryTemperature(Int)

    var toastText: String {
        switch self {
        case .lidOpened: "Closed-Lid Awake Off · Lid Opened"
        case .lowBattery(let pct): "Closed-Lid Awake Off · Battery \(pct)%"
        case .highCPUTemperature(let c): "Closed-Lid Awake Off · CPU \(c)°C"
        case .highBatteryTemperature(let c): "Closed-Lid Awake Off · Battery \(c)°C"
        }
    }
}

/// Pure-logic safety guard for Closed-Lid Keep Awake:
/// - Tracks whether the lid has been closed at least once, and triggers `.lidOpened`
///   when reopened (if enabled).
/// - Triggers `.lowBattery` when unplugged at or below the configured battery threshold.
/// - Triggers `.highCPUTemperature` or `.highBatteryTemperature` regardless of AC power
///   to prevent heat buildup inside a closed bag.
struct ClosedLidSafetyEvaluator: Sendable {
    static let maxBatteryTempC: Double = 43.0
    private(set) var sawLidClosed: Bool = false

    mutating func reset() {
        sawLidClosed = false
    }

    mutating func evaluate(
        lidClosed: Bool,
        batteryPresent: Bool,
        batteryPercent: Int,
        externalConnected: Bool,
        cpuTempC: Double?,
        batteryTempC: Double?,
        disableOnLidOpen: Bool,
        minBatteryPercent: Int,
        maxCPUTempC: Int
    ) -> ClosedLidStopReason? {
        if lidClosed {
            sawLidClosed = true
        } else if sawLidClosed && disableOnLidOpen {
            return .lidOpened
        }

        if batteryPresent && !externalConnected && batteryPercent <= minBatteryPercent {
            return .lowBattery(batteryPercent)
        }

        if let cpu = cpuTempC, cpu >= Double(maxCPUTempC) {
            return .highCPUTemperature(Int(cpu.rounded()))
        }

        if let batT = batteryTempC, batT >= Self.maxBatteryTempC {
            return .highBatteryTemperature(Int(batT.rounded()))
        }

        return nil
    }
}

// MARK: - Low Battery Reminder Evaluator

/// Pure, timer-free state machine for persistent low-battery reminders.
/// Driven strictly by kernel `IOPSNotificationCreateRunLoopSource` callbacks.
struct LowBatteryReminderEvaluator: Sendable {
    static let presetThresholds: [Int] = [50, 40, 35, 30, 25, 20, 15, 10, 5]
    static let maxThresholds: Int = 5

    enum Action: Equatable, Sendable {
        case none
        case show(threshold: Int, batteryPercent: Int)
        case updateIfVisible(batteryPercent: Int)
        case dismissForPowerConnected
    }

    private(set) var triggeredThresholds: Set<Int> = []

    /// Clamps to 5...50%, deduplicates, sorts high-to-low, and caps to `maxThresholds`.
    static func normalizedThresholds(_ raw: [Int]) -> [Int] {
        var unique = Set<Int>()
        for value in raw {
            let clamped = max(5, min(50, value))
            unique.insert(clamped)
        }
        let sorted = unique.sorted(by: >)
        if sorted.isEmpty { return [20, 10] }
        return Array(sorted.prefix(maxThresholds))
    }

    mutating func reset() {
        triggeredThresholds.removeAll()
    }

    mutating func evaluate(
        batteryPresent: Bool,
        batteryPercent: Int,
        externalConnected: Bool,
        isCharging: Bool,
        thresholds: [Int]
    ) -> Action {
        guard batteryPresent else {
            triggeredThresholds.removeAll()
            return .dismissForPowerConnected
        }

        let sorted = Self.normalizedThresholds(thresholds)

        // Re-arm thresholds once charge climbs safely past them (prevents re-popping on brief cable bumps).
        let rearmMargin = (externalConnected || isCharging) ? 1 : 3
        triggeredThresholds = triggeredThresholds.filter { threshold in
            batteryPercent < threshold + rearmMargin
        }

        if externalConnected || isCharging {
            return .dismissForPowerConnected
        }

        // Find the lowest (most urgent) threshold currently reached or crossed.
        guard let mostUrgent = sorted.filter({ batteryPercent <= $0 }).min() else {
            return .none
        }

        if !triggeredThresholds.contains(mostUrgent) {
            // Mark this and any higher thresholds as already satisfied in this discharge cycle
            // so launching/enabling below multiple thresholds only triggers the most relevant one.
            for t in sorted where t >= mostUrgent {
                triggeredThresholds.insert(t)
            }
            return .show(threshold: mostUrgent, batteryPercent: batteryPercent)
        }

        return .updateIfVisible(batteryPercent: batteryPercent)
    }
}
