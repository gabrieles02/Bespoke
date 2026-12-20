import Foundation

/// One-shot helper for adding standard or small spacers to the macOS Dock.
/// Zero background footprint: runs only when explicitly clicked in Settings.
enum DockSpacerController {
    private static let dockDomain = "com.apple.dock"
    private static let persistentAppsKey = "persistent-apps"

    @discardableResult
    static func addSpacer(small: Bool) -> Bool {
        let domain = dockDomain as CFString
        let key = persistentAppsKey as CFString
        let existing =
            (CFPreferencesCopyAppValue(key, domain) as? [[String: Any]]) ?? []
        var updated = existing
        updated.append(DockSpacerLogic.tileDictionary(small: small))

        CFPreferencesSetAppValue(key, updated as CFArray, domain)
        guard CFPreferencesAppSynchronize(domain) else { return false }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        proc.arguments = ["Dock"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        return true
    }
}
