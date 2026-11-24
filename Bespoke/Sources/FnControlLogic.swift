import CoreGraphics
import Foundation

/// An app where Fn is posted as Left Control instead of acting as a modifier.
struct FnControlApp: Equatable, Codable, Sendable {
    var bundleIdentifier: String
    var displayName: String
    var bundlePath: String
    var pathToken: String

    var id: String { bundleIdentifier.isEmpty ? bundlePath : bundleIdentifier }

    static func pathToken(bundlePath: String, displayName: String) -> String {
        let file = URL(fileURLWithPath: bundlePath).lastPathComponent
        var base = file.lowercased()
        if base.hasSuffix(".app") { base.removeLast(4) }
        let collapsed = base.replacingOccurrences(of: " ", with: "")
        if !collapsed.isEmpty { return collapsed }
        return displayName.lowercased().replacingOccurrences(of: " ", with: "")
    }

    static func make(fromAppPath path: String) -> FnControlApp? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        else { return nil }
        let url = URL(fileURLWithPath: path)
        let bundle = Bundle(url: url)
        let name =
            (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return FnControlApp(
            bundleIdentifier: bundle?.bundleIdentifier ?? "",
            displayName: name,
            bundlePath: path,
            pathToken: pathToken(bundlePath: path, displayName: name)
        )
    }
}

enum FnControlTarget {
    struct AppIdentity: Equatable {
        var bundleIdentifier = ""
        var bundlePath = ""
        var executablePath = ""
        var ancestorBundleIdentifiers: [String] = []
        var ancestorBundlePaths: [String] = []
    }

    /// Frontmost matches a selected app by id, path, a parent process, or an
    /// Application Support folder named after that app (Java games launched
    /// from a selected launcher).
    static func matches(_ app: AppIdentity, selected: [FnControlApp]) -> Bool {
        guard !selected.isEmpty else { return false }
        for target in selected {
            if !target.bundleIdentifier.isEmpty {
                if app.bundleIdentifier == target.bundleIdentifier { return true }
                if app.ancestorBundleIdentifiers.contains(target.bundleIdentifier) {
                    return true
                }
            }
            if !target.bundlePath.isEmpty {
                if app.bundlePath == target.bundlePath { return true }
                if app.ancestorBundlePaths.contains(target.bundlePath) { return true }
            }
            if !target.pathToken.isEmpty {
                let hay = "\(app.bundlePath) \(app.executablePath)".lowercased()
                if hay.contains("/application support/\(target.pathToken)/") {
                    return true
                }
            }
        }
        return false
    }
}

enum FnControlAction: Equatable {
    case passthrough
    case controlDown
    case controlUp
}

enum FnAsControl {
    /// `kVK_Function`. Kept numeric so the harness does not import Carbon.
    static let fnKeyCode = 0x3F
    /// NX_DEVICE left/right Command bits.
    private static let commandDeviceBits: UInt64 = 0x18
    /// F1–F20 (`kVK_F1`…`kVK_F20`).
    private static let functionKeyCodes: Set<Int> = [
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
        0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A,
    ]

    static func isCommand(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskCommand)
    }

    static func mappingWanted(matchesFrontmost: Bool, commandDown: Bool) -> Bool {
        matchesFrontmost && !commandDown
    }

    static func isArmed(enabled: Bool, hasApps: Bool) -> Bool {
        enabled && hasApps
    }

    static func action(
        matchesFrontmost: Bool,
        keyCode: Int,
        isFlagsChanged: Bool,
        flags: CGEventFlags
    ) -> FnControlAction {
        guard matchesFrontmost, isFlagsChanged, keyCode == fnKeyCode else {
            return .passthrough
        }
        if isCommand(flags) { return .passthrough }
        return flags.contains(.maskSecondaryFn) ? .controlDown : .controlUp
    }

    /// Command+Fn+F3 should arrive as F3. Drop Command (and left/right device
    /// bits) while Fn is down or the key is an F-key.
    static func keyFlags(
        _ flags: CGEventFlags, matchesFrontmost: Bool, keyCode: Int
    ) -> CGEventFlags {
        guard matchesFrontmost, isCommand(flags) else { return flags }
        guard flags.contains(.maskSecondaryFn) || functionKeyCodes.contains(keyCode)
        else { return flags }
        var raw = flags.rawValue
        raw &= ~CGEventFlags.maskCommand.rawValue
        raw &= ~commandDeviceBits
        return CGEventFlags(rawValue: raw)
    }
}
