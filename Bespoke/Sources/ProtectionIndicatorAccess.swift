import AppKit
import Foundation
import os

/// Scoped access helper for the two macOS user-preference locations required to hide the
/// macOS 27.3+ System & App Protection Override Live Activity and fallback menu bar icon.
///
/// Full Disk Access is not required: choosing each location in an `NSOpenPanel` grants access
/// solely to that file or folder (and triggers macOS's "data from other apps" prompt for
/// Control Center's group container). Security-scoped bookmarks are stored and reapplied at
/// launch. Full Disk Access also works automatically if already granted.
enum ProtectionIndicatorAccess {
    enum Location: String, CaseIterable, Sendable {
        case universalAccess
        case controlCenter

        var url: URL {
            switch self {
            case .universalAccess: ProtectionIndicatorAccess.universalAccessURL
            case .controlCenter: ProtectionIndicatorAccess.controlCenterURL
            }
        }

        fileprivate var bookmarkKey: String { "protectionIndicatorBookmark.\(rawValue)" }
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// Control Center's preferences folder (`trackedApplications` allowlist).
    static var controlCenterURL: URL {
        home.appendingPathComponent(
            "Library/Group Containers/group.com.apple.controlcenter/Library/Preferences",
            isDirectory: true
        )
    }

    /// `com.apple.universalaccess.plist`, where macOS stores `APIUsageLiveActivityHiddenClients`.
    static var universalAccessURL: URL {
        home.appendingPathComponent(
            "Library/Preferences/com.apple.universalaccess.plist",
            isDirectory: false
        )
    }

    private static let probeKey = "BespokeProtectionAccessCheck"
    /// Session-cached write capability so we NEVER spawn periodic `defaults` write/delete probes
    /// in the background. Invalidated only when the user grants access or a real write fails.
    private static let writeCache = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// Returns whether Bespoke can read (and therefore update) Control Center's preferences.
    /// Pure in-process `FileManager` check (zero subprocesses, zero disk writes).
    nonisolated static func controlCenterReadable() -> Bool {
        let dir = controlCenterURL
        let plist = dir.appendingPathComponent("group.com.apple.controlcenter.plist")
        if FileManager.default.isReadableFile(atPath: plist.path) {
            return true
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) != nil
    }

    /// Returns the cached session answer for `com.apple.universalaccess` write access, or probes
    /// once on demand (e.g. when Settings → Menu Bar opens or after a real write fails).
    nonisolated static func universalAccessWritable(forceProbe: Bool = false) -> Bool {
        if !forceProbe, let cached = writeCache.withLock({ $0 }) {
            return cached
        }
        let writable = runDefaults(["write", "com.apple.universalaccess", probeKey, "-bool", "true"])
        if writable {
            _ = runDefaults(["delete", "com.apple.universalaccess", probeKey])
        }
        writeCache.withLock { $0 = writable }
        return writable
    }

    /// Records a known write capability outcome from a real operation without extra probing.
    nonisolated static func noteUniversalAccessWritable(_ writable: Bool) {
        writeCache.withLock { $0 = writable }
    }

    nonisolated static func invalidateCache() {
        writeCache.withLock { $0 = nil }
    }

    @MainActor
    @discardableResult
    static func request(_ location: Location) -> Bool {
        let target = location.url.standardizedFileURL
        NSApp.activate(ignoringOtherApps: true)
        if location == .controlCenter {
            // Touching the group container first triggers macOS's "data from other apps" prompt.
            let fd = open(target.path, O_RDONLY)
            if fd >= 0 { close(fd) }
        }

        let delegate = SingleTargetOpenPanelDelegate(targetPath: target.path)
        let panel = NSOpenPanel()
        panel.delegate = delegate
        panel.canChooseFiles = (location == .universalAccess)
        panel.canChooseDirectories = (location == .controlCenter)
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.prompt = "Allow"

        switch location {
        case .controlCenter:
            panel.directoryURL = target
            panel.title = "Allow Access to Menu Bar Settings"
            panel.message =
                "Click Allow to grant Bespoke access to this “Preferences” folder so it can hide the Protection Override menu bar icon."
        case .universalAccess:
            panel.directoryURL = target
            panel.title = "Allow Access to Live Activity Settings"
            panel.message =
                "Select “com.apple.universalaccess.plist”, then click Allow so Bespoke can hide Protection Override Live Activities."
        }

        guard panel.runModal() == .OK,
            let picked = panel.url?.standardizedFileURL,
            picked.path == target.path
        else { return false }

        if let bookmark = try? picked.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            UserDefaults.standard.set(bookmark, forKey: location.bookmarkKey)
        }
        _ = picked.startAccessingSecurityScopedResource()
        invalidateCache()
        return true
    }

    /// Reapplies any previously saved security-scoped bookmarks on launch. Zero disk I/O if none exist.
    static func restoreBookmarks() {
        for location in Location.allCases {
            guard let data = UserDefaults.standard.data(forKey: location.bookmarkKey) else {
                continue
            }
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                bookmarkDataIsStale: &stale
            ) else { continue }
            _ = url.startAccessingSecurityScopedResource()
            if stale,
                let fresh = try? url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            {
                UserDefaults.standard.set(fresh, forKey: location.bookmarkKey)
            }
        }
    }

    private nonisolated static func runDefaults(_ arguments: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return false }
        proc.waitUntilExit()
        return proc.terminationStatus == 0
    }
}

@MainActor
private final class SingleTargetOpenPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    let targetPath: String

    init(targetPath: String) {
        self.targetPath = targetPath
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.standardizedFileURL.path == targetPath
    }
}
