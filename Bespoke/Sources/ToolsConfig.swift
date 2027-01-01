import Carbon.HIToolbox
import Foundation

/// Power assertion mode for Keep Awake.
enum KeepAwakeMode: String, Codable, CaseIterable, Sendable {
    case displayAndSystem
    case systemOnly

    var title: String {
        switch self {
        case .displayAndSystem: "Keep Display Awake"
        case .systemOnly: "Allow Display to Sleep"
        }
    }

    var shortTitle: String {
        switch self {
        case .displayAndSystem: "Display On"
        case .systemOnly: "Display Can Sleep"
        }
    }
}

/// Persistent configuration for Bespoke's Tools and lightweight system tweaks.
struct ToolsConfig: Codable, Equatable, Sendable {
    // Keep Awake
    var keepAwakeMode: KeepAwakeMode = .displayAndSystem
    var keepAwakeShortcut: KeyShortcut? = nil
    var closedLidAutoDisableOnOpen: Bool = true
    var closedLidMinBatteryPercent: Int = 20
    var closedLidMaxCPUTempC: Int = 85
    var closedLidSkipWarning: Bool = false

    // Low Battery Reminders
    var lowBatteryReminderEnabled: Bool = false
    var lowBatteryThresholds: [Int] = [20, 10]

    var allowDisplaySleep: Bool {
        get { keepAwakeMode == .systemOnly }
        set { keepAwakeMode = newValue ? .systemOnly : .displayAndSystem }
    }

    // Cleaning Mode
    var cleaningModeShortcut: KeyShortcut? = nil

    // Mute Microphone
    var muteMicShortcut: KeyShortcut? = nil
    var showMuteMicMenuBarIcon: Bool = true
    var showMuteMicOverlay: Bool = true

    // Keyboard tweaks
    var removeCapsLockDelay: Bool = false
    var preventAccidentalQuit: Bool = false
    var quitShortcut: KeyShortcut = ToolsConfig.defaultQuitShortcut

    // Windows tweaks
    var unminimizeOnAppSwitch: Bool = false

    // Menu Bar tweaks
    var soundMenuShowsInputDevices: Bool = false

    // Files & Disk Images
    var finderCutPasteEnabled: Bool = false
    var dmgInstallerEnabled: Bool = false
    var dmgAutoTrashAfterInstall: Bool = true

    static let defaultQuitShortcut = KeyShortcut(
        carbonKeyCode: kVK_ANSI_Q,
        carbonModifiers: cmdKey | shiftKey
    )

    /// Returns true if any feature requiring the `.tools` keyDown event tap is enabled.
    var needsKeyEventTap: Bool {
        preventAccidentalQuit
            || finderCutPasteEnabled
            || keepAwakeShortcut != nil
            || cleaningModeShortcut != nil
            || muteMicShortcut != nil
    }

    /// Returns true if any feature requiring mouse-click interception on `.tools` is enabled.
    var needsMouseEventTap: Bool {
        soundMenuShowsInputDevices
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case keepAwakeMode
        case keepAwakeShortcut
        case closedLidAutoDisableOnOpen
        case closedLidMinBatteryPercent
        case closedLidMaxCPUTempC
        case closedLidSkipWarning
        case lowBatteryReminderEnabled
        case lowBatteryThresholds
        case cleaningModeShortcut
        case muteMicShortcut
        case showMuteMicMenuBarIcon
        case showMuteMicOverlay
        case removeCapsLockDelay
        case preventAccidentalQuit
        case quitShortcut
        case unminimizeOnAppSwitch
        case soundMenuShowsInputDevices
        case finderCutPasteEnabled
        case dmgInstallerEnabled
        case dmgAutoTrashAfterInstall
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keepAwakeMode =
            try c.decodeIfPresent(KeepAwakeMode.self, forKey: .keepAwakeMode) ?? .displayAndSystem
        keepAwakeShortcut = try c.decodeIfPresent(KeyShortcut.self, forKey: .keepAwakeShortcut)
        closedLidAutoDisableOnOpen =
            try c.decodeIfPresent(Bool.self, forKey: .closedLidAutoDisableOnOpen) ?? true
        closedLidMinBatteryPercent =
            try c.decodeIfPresent(Int.self, forKey: .closedLidMinBatteryPercent) ?? 20
        closedLidMaxCPUTempC =
            try c.decodeIfPresent(Int.self, forKey: .closedLidMaxCPUTempC) ?? 85
        closedLidSkipWarning =
            try c.decodeIfPresent(Bool.self, forKey: .closedLidSkipWarning) ?? false
        lowBatteryReminderEnabled =
            try c.decodeIfPresent(Bool.self, forKey: .lowBatteryReminderEnabled) ?? false
        lowBatteryThresholds =
            LowBatteryReminderEvaluator.normalizedThresholds(
                try c.decodeIfPresent([Int].self, forKey: .lowBatteryThresholds) ?? [20, 10]
            )
        cleaningModeShortcut =
            try c.decodeIfPresent(KeyShortcut.self, forKey: .cleaningModeShortcut)
        muteMicShortcut = try c.decodeIfPresent(KeyShortcut.self, forKey: .muteMicShortcut)
        showMuteMicMenuBarIcon =
            try c.decodeIfPresent(Bool.self, forKey: .showMuteMicMenuBarIcon) ?? true
        showMuteMicOverlay =
            try c.decodeIfPresent(Bool.self, forKey: .showMuteMicOverlay) ?? true
        removeCapsLockDelay =
            try c.decodeIfPresent(Bool.self, forKey: .removeCapsLockDelay) ?? false
        preventAccidentalQuit =
            try c.decodeIfPresent(Bool.self, forKey: .preventAccidentalQuit) ?? false
        quitShortcut =
            try c.decodeIfPresent(KeyShortcut.self, forKey: .quitShortcut)
            ?? Self.defaultQuitShortcut
        unminimizeOnAppSwitch =
            try c.decodeIfPresent(Bool.self, forKey: .unminimizeOnAppSwitch) ?? false
        soundMenuShowsInputDevices =
            try c.decodeIfPresent(Bool.self, forKey: .soundMenuShowsInputDevices) ?? false
        finderCutPasteEnabled =
            try c.decodeIfPresent(Bool.self, forKey: .finderCutPasteEnabled) ?? false
        dmgInstallerEnabled =
            try c.decodeIfPresent(Bool.self, forKey: .dmgInstallerEnabled) ?? false
        dmgAutoTrashAfterInstall =
            try c.decodeIfPresent(Bool.self, forKey: .dmgAutoTrashAfterInstall) ?? true
    }
}
