import AppKit

/// HID mappings and event taps are process-global: two live copies would
/// clobber each other's remaps and double-fire every shortcut.
enum SingleInstance {
    private static let ownBundleID = "com.bespoke.app"

    /// The newest launch wins: ask any existing Bespoke process to quit first.
    @MainActor
    static func takeOver() async {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: ownBundleID)
            .filter { $0.processIdentifier != selfPID }
        guard !others.isEmpty else { return }

        NSLog("Bespoke: taking over from %d other instance(s)", others.count)
        for other in others { other.terminate() }
        await settle(others, polls: 60)
        for other in others where !other.isTerminated { other.forceTerminate() }
        await settle(others, polls: 20)
    }

    @MainActor
    private static func settle(_ apps: [NSRunningApplication], polls: Int) async {
        for _ in 0..<polls where apps.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
