import Carbon.HIToolbox
import Foundation

/// The MacBook function-row keys that fire Mission Control, Spotlight, Dictation, and Focus instead of F3–F6.
enum FunctionRowKey: String, CaseIterable, Identifiable, Sendable {
    case missionControl
    case spotlight
    case dictation
    case doNotDisturb

    var id: String { rawValue }

    var title: String {
        switch self {
        case .missionControl: "Mission Control (F3)"
        case .spotlight: "Spotlight (F4)"
        case .dictation: "Dictation (F5)"
        case .doNotDisturb: "DND (F6)"
        }
    }

    /// HID keyboard-page usage for the physical F-key (F3 = 0x3C, F4 = 0x3D, F5 = 0x3E, F6 = 0x3F).
    var keyboardUsage: UInt32 {
        switch self {
        case .missionControl: 0x3C
        case .spotlight: 0x3D
        case .dictation: 0x3E
        case .doNotDisturb: 0x3F
        }
    }

    /// Carbon key the special usage is remapped to, so a hotkey can register.
    /// F16, F17, F19, and F20 stay clear of F18 (commonly used as a Caps Lock hyperkey alias).
    var aliasKeyCode: Int {
        switch self {
        case .missionControl: Int(kVK_F16)
        case .spotlight: Int(kVK_F19)
        case .dictation: Int(kVK_F20)
        case .doNotDisturb: Int(kVK_F17)
        }
    }

    /// HID keyboard-page usage for that alias (F16 = 0x6B, F17 = 0x6C, F19 = 0x6E, F20 = 0x6F).
    var aliasHidutilUsage: UInt64 {
        switch self {
        case .missionControl: 0x7000_0006_B
        case .spotlight: 0x7000_0006_E
        case .dictation: 0x7000_0006_F
        case .doNotDisturb: 0x7000_0006_C
        }
    }

    /// When `ioreg` has no map: Mission Control is Apple Vendor 0xFF01/0x0010, Spotlight is
    /// Consumer AC Search, Dictation is Voice Command, Focus is Generic Desktop Do Not Disturb.
    var fallbackHidutilUsage: UInt64 {
        switch self {
        case .missionControl: 0xFF01_0000_0010
        case .spotlight: 0xC0000_0221
        case .dictation: 0xC0000_00CF
        case .doNotDisturb: 0x1_0000_009B
        }
    }

    var mappingID: String { "functionRow.\(rawValue)" }
    var registrationID: String { mappingID }
}

/// What a function-row key does: keep the system function, type a chord, or run a Shortcuts.app shortcut.
enum FunctionRowAssignment: Equatable, Sendable {
    case none
    case shortcut(KeyShortcut)
    case appShortcut(String)
}

// Custom decoding so legacy payloads (e.g. the old `snippets` option, which
// this app does not offer) degrade to "Don't Remap" instead of failing to load.
extension FunctionRowAssignment: Codable {
    private enum CodingKeys: String, CodingKey {
        case shortcut
        case appShortcut
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let name = try container.decodeIfPresent(String.self, forKey: .appShortcut),
            !name.isEmpty
        {
            self = .appShortcut(name)
        } else if let shortcut = try container.decodeIfPresent(KeyShortcut.self, forKey: .shortcut) {
            self = .shortcut(shortcut)
        } else {
            self = .none
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .shortcut(let shortcut):
            try container.encode(shortcut, forKey: .shortcut)
        case .appShortcut(let name):
            try container.encode(name, forKey: .appShortcut)
        case .none:
            break
        }
    }
}

/// Parses Apple's `FnFunctionUsageMap` (keyboard usage, special usage) pairs from `ioreg`.
enum FnFunctionUsageMap {
    static func hidutilUsage(forKeyboardUsage usage: UInt32, map: String) -> UInt64? {
        let tokens = map.split(separator: ",").compactMap { parseHex(String($0)) }
        guard tokens.count >= 2 else { return nil }
        var index = 0
        while index + 1 < tokens.count {
            let keyboard = tokens[index]
            let special = tokens[index + 1]
            index += 2
            let page = keyboard >> 16
            let keyUsage = keyboard & 0xFFFF
            guard page == 0x0007, keyUsage == usage else { continue }
            return packHidutilUsage(fromPacked32: special)
        }
        return nil
    }

    /// `0x000c0221` (page 0x000C, usage 0x0221) → hidutil `0xC00000221`.
    static func packHidutilUsage(fromPacked32 packed: UInt32) -> UInt64 {
        let page = UInt64(packed >> 16)
        let usage = UInt64(packed & 0xFFFF)
        return (page << 32) | usage
    }

    private static func parseHex(_ raw: String) -> UInt32? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex =
            trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X")
            ? String(trimmed.dropFirst(2)) : trimmed
        return UInt32(hex, radix: 16)
    }
}
