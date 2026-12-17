import AppKit
import Foundation

/// Wrapper around `/usr/bin/shortcuts` so a function-row key can run a
/// Shortcuts.app shortcut by name. Listing is cached and refreshed off the main
/// thread with a timeout so opening the menu never stalls the UI or event taps.
enum AppShortcuts {
    private static let cacheLock = UnfairLock()
    private nonisolated(unsafe) static var cachedNames: [String]?
    private nonisolated(unsafe) static var lastFetchTime: CFAbsoluteTime = 0
    private nonisolated(unsafe) static var isFetching = false
    private nonisolated(unsafe) static var pendingCompletions: [@MainActor ([String]) -> Void] = []

    private static let cacheTTL: CFAbsoluteTime = 30.0

    static func preloadNames() {
        let shouldStart: Bool = cacheLock.withLock {
            let now = CFAbsoluteTimeGetCurrent()
            if isFetching { return false }
            if cachedNames != nil && (now - lastFetchTime) < cacheTTL { return false }
            isFetching = true
            return true
        }
        guard shouldStart else { return }
        DispatchQueue.global(qos: .utility).async {
            let fetched = fetchNames()
            let waiters: [@MainActor ([String]) -> Void] = cacheLock.withLock {
                isFetching = false
                if let fetched {
                    cachedNames = fetched
                    lastFetchTime = CFAbsoluteTimeGetCurrent()
                }
                let w = pendingCompletions
                pendingCompletions.removeAll()
                return w
            }
            if !waiters.isEmpty {
                let result = fetched ?? cacheLock.withLock { cachedNames } ?? []
                DispatchQueue.main.async {
                    for cb in waiters { cb(result) }
                }
            }
        }
    }

    /// Returns cached names immediately if available (refreshing in background only if stale);
    /// otherwise deduplicates in-flight fetches and invokes completion on `@MainActor`.
    @MainActor
    static func loadNames(_ completion: @escaping @MainActor ([String]) -> Void) {
        let (cached, isStale): ([String]?, Bool) = cacheLock.withLock {
            let stale = (CFAbsoluteTimeGetCurrent() - lastFetchTime) >= cacheTTL
            return (cachedNames, stale)
        }
        if let cached {
            completion(cached)
            if isStale { preloadNames() }
            return
        }
        let shouldStart: Bool = cacheLock.withLock {
            pendingCompletions.append(completion)
            if isFetching { return false }
            isFetching = true
            return true
        }
        guard shouldStart else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let fetched = fetchNames()
            let waiters: [@MainActor ([String]) -> Void] = cacheLock.withLock {
                isFetching = false
                if let fetched {
                    cachedNames = fetched
                    lastFetchTime = CFAbsoluteTimeGetCurrent()
                }
                let w = pendingCompletions
                pendingCompletions.removeAll()
                return w
            }
            let result = fetched ?? []
            DispatchQueue.main.async {
                for cb in waiters { cb(result) }
            }
        }
    }

    /// Returns `nil` on error/timeout so transient failures never wipe a valid cached list.
    nonisolated static func fetchNames() -> [String]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["list"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            NSLog("Bespoke: shortcuts list failed: %@", error.localizedDescription)
            return nil
        }
        let pid = process.processIdentifier
        let killer = DispatchWorkItem {
            if pid > 0 { _ = kill(pid, SIGTERM) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.5, execute: killer)
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        killer.cancel()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
            let text = String(data: data, encoding: .utf8)
        else { return nil }
        return text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    static func run(_ name: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { proc in
                if proc.terminationStatus != 0 {
                    NSLog("Bespoke: shortcuts run \"%@\" exited %d", name, proc.terminationStatus)
                }
            }
            do {
                try process.run()
            } catch {
                NSLog("Bespoke: shortcuts run failed: %@", error.localizedDescription)
            }
        }
    }

    static func openApp() {
        guard
            let url = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: "com.apple.shortcuts")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
