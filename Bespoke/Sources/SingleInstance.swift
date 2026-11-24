import AppKit
import Darwin

/// Hidutil mappings and Carbon hotkeys are process-global: two live copies
/// would clobber each other's remaps and double-fire every shortcut.
enum SingleInstance {
    private static let ownBundleID = "com.bespoke.app"
    /// Older Bespoke processes still running under a previous bundle id.
    private static let previousBundleIDs = [
        "com.sezam.bespoke",
        "com.sezam.funckeys",
    ]

    /// The newest launch wins: ask every other Bespoke copy (and older bundle
    /// ids, and SpaceGlide) to quit first.
    @MainActor
    static func takeOver() async {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var others = NSRunningApplication.runningApplications(withBundleIdentifier: ownBundleID)
            .filter { $0.processIdentifier != selfPID }
        for bundleID in previousBundleIDs {
            others += NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        }
        others += NSRunningApplication.runningApplications(withBundleIdentifier: "com.spaceglide.app")
        if !others.isEmpty {
            NSLog("Bespoke: taking over from %d other instance(s)", others.count)
            for other in others { other.terminate() }
            await settle(others, polls: 60)
            for other in others where !other.isTerminated { other.forceTerminate() }
            await settle(others, polls: 20)
        }
        retireSpaceGlideLogin()
    }

    /// SpaceGlide used a LaunchAgent; leaving it would relaunch the old app at login.
    private static func retireSpaceGlideLogin() {
        let uid = getuid()
        let label = "com.spaceglide.app"
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(uid)/\(label)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: url)
        if !LaunchAtLogin.isEnabled { LaunchAtLogin.set(true) }
        NSLog("Bespoke: retired SpaceGlide login item")
    }

    @MainActor
    private static func settle(_ apps: [NSRunningApplication], polls: Int) async {
        for _ in 0..<polls where apps.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
