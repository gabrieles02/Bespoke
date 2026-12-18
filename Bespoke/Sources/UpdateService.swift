import AppKit
import Foundation

/// A single GitHub release entry displayed in the in-app Changelog and used by update checks.
struct ReleaseNote: Codable, Equatable, Sendable {
    var tagName: String
    var version: String
    var title: String
    var publishedDate: Date?
    var body: String
    var htmlURL: String
    var downloadURL: String?
}

/// Pure semver comparison seam (testable headless without network).
enum VersionComparator {
    static func normalized(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        return s
    }

    static func components(_ raw: String) -> [Int] {
        normalized(raw)
            .split(separator: ".")
            .map { Int($0) ?? 0 }
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let a = components(candidate)
        let b = components(current)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }
}

enum UpdateCheckState: Equatable {
    case idle
    case checking
    case upToDate(String)
    case updateAvailable(ReleaseNote)
    case installing(String)
    case failed(String)
}

/// Checks GitHub Releases for newer versions and caches release notes for the in-app Changelog.
@MainActor
final class UpdateService {
    static let shared = UpdateService()

    static let repoOwner = "gabrieles02"
    static let repoName = "Bespoke"
    static let releasesAPIURL = URL(
        string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases?per_page=20")!
    static let releasesPageURL = URL(
        string: "https://github.com/\(repoOwner)/\(repoName)/releases")!

    private static let cachedReleasesKey = "cachedGitHubReleasesV1"
    private static let lastAutoCheckKey = "lastAutoUpdateCheckTime"
    private static let autoCheckInterval: TimeInterval = 12 * 3600

    private(set) var state: UpdateCheckState = .idle {
        didSet {
            if state != oldValue { notifyObservers() }
        }
    }
    private(set) var lastResultWasUserInitiated = false
    private(set) var releases: [ReleaseNote]
    private var observers: [UUID: () -> Void] = [:]

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3"
    }

    var feedbackURL: URL {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let body = """
        **Bespoke version:** \(currentVersion)
        **macOS:** \(os)

        **What happened or what would you like to see?**

        """
        var comps = URLComponents(
            string: "https://github.com/\(Self.repoOwner)/\(Self.repoName)/issues/new")!
        comps.queryItems = [URLQueryItem(name: "body", value: body)]
        return comps.url ?? Self.releasesPageURL
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.cachedReleasesKey),
            let decoded = try? JSONDecoder().decode([ReleaseNote].self, from: data),
            !decoded.isEmpty
        {
            self.releases = Self.mergeWithBundled(decoded)
        } else {
            self.releases = Self.bundledFallbackReleases
        }
    }

    /// Merges live/cached GitHub releases with `bundledFallbackReleases` (preferring GitHub entries
    /// when versions match) and sorts newest-first so an upgraded build always shows its own notes
    /// immediately even offline or before GitHub responds.
    private static func mergeWithBundled(_ remote: [ReleaseNote]) -> [ReleaseNote] {
        var byVersion: [String: ReleaseNote] = [:]
        for item in bundledFallbackReleases {
            byVersion[item.version] = item
        }
        for item in remote {
            byVersion[item.version] = item
        }
        return byVersion.values.sorted { a, b in
            if VersionComparator.isVersion(a.version, newerThan: b.version) { return true }
            if VersionComparator.isVersion(b.version, newerThan: a.version) { return false }
            return a.tagName > b.tagName
        }
    }

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func notifyObservers() {
        for cb in observers.values { cb() }
    }

    /// Quietly checks once every 12 hours when automatic checks are enabled.
    func checkOnLaunchIfNeeded(store: SettingsStore) {
        guard store.autoCheckUpdates else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastAutoCheckKey)
        let now = Date().timeIntervalSince1970
        guard now - last >= Self.autoCheckInterval else { return }
        UserDefaults.standard.set(now, forKey: Self.lastAutoCheckKey)
        Task { [weak self] in
            await self?.checkForUpdates(userInitiated: false)
        }
    }

    private var isFetching = false

    func checkForUpdates(userInitiated: Bool) async {
        if isFetching || state == .checking { return }
        if case .installing = state { return }
        isFetching = true
        defer { isFetching = false }
        lastResultWasUserInitiated = userInitiated
        if userInitiated { state = .checking }
        do {
            let fetched = try await fetchReleasesFromGitHub()
            if !fetched.isEmpty {
                let merged = Self.mergeWithBundled(fetched)
                releases = merged
                persistCache(merged)
                if let latest = fetched.first,
                    VersionComparator.isVersion(latest.version, newerThan: currentVersion)
                {
                    state = .updateAvailable(latest)
                } else {
                    state = .upToDate(currentVersion)
                }
            } else {
                state = .upToDate(currentVersion)
            }
        } catch {
            if userInitiated {
                state = .failed("Could not check for updates")
            }
        }
    }

    /// Refreshes release notes for the in-app Changelog; returns whether fresh data came from GitHub.
    func refreshChangelog() async -> Bool {
        do {
            let fetched = try await fetchReleasesFromGitHub()
            if !fetched.isEmpty {
                let merged = Self.mergeWithBundled(fetched)
                releases = merged
                persistCache(merged)
                if let latest = fetched.first,
                    VersionComparator.isVersion(latest.version, newerThan: currentVersion)
                {
                    state = .updateAvailable(latest)
                }
                return true
            }
            return false
        } catch {
            return false
        }
    }

    /// Downloads the release zip, replaces the installed app bundle, and relaunches Bespoke.
    /// Falls back to opening the release download URL in the browser if direct install isn't possible.
    func installUpdate(_ release: ReleaseNote) async {
        guard let urlString = release.downloadURL,
            urlString.hasSuffix(".zip"),
            let zipURL = URL(string: urlString)
        else {
            openDownload(for: release)
            return
        }

        state = .installing("Downloading \(release.tagName)…")
        let fm = FileManager.default
        var workDir: URL?
        var helperLaunched = false
        do {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            let session = URLSession(configuration: cfg)
            defer { session.finishTasksAndInvalidate() }
            let (tempFile, response) = try await session.download(from: zipURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }

            state = .installing("Installing \(release.tagName)…")
            let dir = fm.temporaryDirectory.appendingPathComponent("bespoke-update-\(UUID().uuidString)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            workDir = dir
            let localZip = dir.appendingPathComponent("update.zip")
            try fm.moveItem(at: tempFile, to: localZip)

            let extractDir = dir.appendingPathComponent("extracted")
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

            let unzipOk = await Task.detached(priority: .userInitiated) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = ["-x", "-k", localZip.path, extractDir.path]
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    return proc.terminationStatus == 0
                } catch {
                    return false
                }
            }.value

            let extractedApp = extractDir.appendingPathComponent("Bespoke.app")
            guard unzipOk, fm.fileExists(atPath: extractedApp.path) else {
                try? fm.removeItem(at: dir)
                openDownload(for: release)
                state = .updateAvailable(release)
                return
            }

            let targetPath = Bundle.main.bundlePath.hasSuffix(".app")
                ? Bundle.main.bundlePath
                : "/Applications/Bespoke.app"
            let pid = ProcessInfo.processInfo.processIdentifier

            let script = """
            #!/bin/sh
            i=0
            while kill -0 \(pid) 2>/dev/null && [ $i -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
            /usr/bin/xattr -cr "\(extractedApp.path)" 2>/dev/null || true
            rm -rf "\(targetPath)"
            cp -R "\(extractedApp.path)" "\(targetPath)"
            rm -rf "\(dir.path)"
            open "\(targetPath)"
            """
            let scriptURL = dir.appendingPathComponent("apply.sh")
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)

            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = [scriptURL.path]
            try helper.run()
            helperLaunched = true
            NSApp.terminate(nil)
        } catch {
            if !helperLaunched, let dir = workDir {
                try? fm.removeItem(at: dir)
            }
            openDownload(for: release)
            state = .updateAvailable(release)
        }
    }

    func openDownload(for release: ReleaseNote) {
        let target = release.downloadURL ?? release.htmlURL
        if let url = URL(string: target) {
            NSWorkspace.shared.open(url)
        }
    }

    private func persistCache(_ items: [ReleaseNote]) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.cachedReleasesKey)
        }
    }

    private func fetchReleasesFromGitHub() async throws -> [ReleaseNote] {
        var req = URLRequest(url: Self.releasesAPIURL, timeoutInterval: 10)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Bespoke/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let decoder = JSONDecoder()
        let raw = try decoder.decode([GitHubReleaseDTO].self, from: data)
        let iso = ISO8601DateFormatter()
        return raw
            .filter { !$0.draft && !$0.prerelease }
            .map { dto in
                // Prefer `.zip` for seamless in-app self-update, falling back to `.dmg` if needed.
                let assetURL =
                    dto.assets.first(where: { $0.name.hasSuffix(".zip") })?.browserDownloadURL
                    ?? dto.assets.first(where: { $0.name.hasSuffix(".dmg") })?.browserDownloadURL
                return ReleaseNote(
                    tagName: dto.tagName,
                    version: VersionComparator.normalized(dto.tagName),
                    title: dto.name.isEmpty ? dto.tagName : dto.name,
                    publishedDate: dto.publishedAt.flatMap { iso.date(from: $0) },
                    body: dto.body ?? "",
                    htmlURL: dto.htmlURL,
                    downloadURL: assetURL
                )
            }
    }

    private struct GitHubReleaseDTO: Decodable {
        struct Asset: Decodable {
            var name: String
            var browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        var tagName: String
        var name: String
        var body: String?
        var draft: Bool
        var prerelease: Bool
        var publishedAt: String?
        var htmlURL: String
        var assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case draft
            case prerelease
            case publishedAt = "published_at"
            case htmlURL = "html_url"
            case assets
        }
    }

    /// Bundled release notes shown immediately offline or before the first GitHub fetch completes.
    static let bundledFallbackReleases: [ReleaseNote] = [
        ReleaseNote(
            tagName: "v1.3",
            version: "1.3",
            title: "Bespoke 1.3",
            publishedDate: nil,
            body: """
            ## New
            - Hide and Restore / Hide actions available in all Windows titlebar gesture pickers (so hidden apps can be brought right back with Cmd+Tab)
            - One-click Restart Wi-Fi button directly inside the Wi-Fi header of the Stats Network flyout (works even when Wi-Fi is disconnected and refreshes live once reconnected)
            - DMG installer alongside the ZIP download on GitHub Releases

            ## Improvements
            - Distinct crossed-eye glyph for Hide actions in Settings and the floating gesture tooltip
            - Replaced post-update Changelog popups and the opt-out checkbox with quiet What's New blue dots beside Changelog and updated settings
            """,
            htmlURL: "https://github.com/\(repoOwner)/\(repoName)/releases/tag/v1.3",
            downloadURL: nil
        ),
        ReleaseNote(
            tagName: "v1.2",
            version: "1.2",
            title: "Bespoke 1.2",
            publishedDate: nil,
            body: """
            ## New
            - Offline-first Stats toggle under Network & Ping for live ping, public IP lookup, and on-demand speed tests (with hover info details)
            - Per-row "What's New" accent dots in the left margin after updates

            ## Improvements
            - Component-specific thermal color scales (CPU die, SSD NAND, battery), 0-10 Wi-Fi signal scale, Bluetooth accessory battery scale, SSD storage usage scale, and progressive Memory Pressure ring gradient
            - Wi-Fi status dot in the main Stats popover now reflects overall 0-10 signal quality
            - Semi-opaque nested Stats cards for crisp readability over light wallpapers while keeping the outer Liquid Glass shell translucent
            - Vibrant General footer version badge (`Bespoke v1.2`) over light and dark backgrounds
            - Deep battery, CPU, and memory optimizations across telemetry, event taps, multitouch, hover focus, display brightness, and feature guides (0.0% idle CPU, 0 memory leaks)
            """,
            htmlURL: "https://github.com/\(repoOwner)/\(repoName)/releases/tag/v1.2",
            downloadURL: nil
        ),
        ReleaseNote(
            tagName: "v1.1",
            version: "1.1",
            title: "Bespoke 1.1",
            publishedDate: nil,
            body: """
            ## New
            - In-app update checker with optional automatic checks on launch
            - Built-in Changelog powered by GitHub Releases
            - Send Feedback shortcut to open a prefilled GitHub issue
            - Interactive feature guides with animated wireframe previews on every page

            ## Improvements
            - Pill-shaped buttons, dropdowns, modifier chips, and editable time inputs
            - Static 640x640 settings window layout with larger section labels and confirmation sheet before resetting Windows gestures
            - Cleaned up open-source build config with ad-hoc signing by default
            """,
            htmlURL: "https://github.com/\(repoOwner)/\(repoName)/releases/tag/v1.1",
            downloadURL: nil
        ),
        ReleaseNote(
            tagName: "v1.0",
            version: "1.0",
            title: "Bespoke 1.0",
            publishedDate: nil,
            body: """
            ## Initial release
            - Function-row remapping for F4, F5, and F6 to keyboard shortcuts or Apple Shortcuts
            - Configurable Space switching speed from Native to Instant
            - Trackpad edge sliders for brightness and volume with palm and typing rejection
            - Two-finger titlebar window snapping, grids, pinch actions, and hover focus
            - Cursor-aware DDC/CI brightness control for external monitors
            - Menu bar status modes and live System Stats popover
            """,
            htmlURL: "https://github.com/\(repoOwner)/\(repoName)/releases/tag/v1.0",
            downloadURL: nil
        ),
    ]
}
