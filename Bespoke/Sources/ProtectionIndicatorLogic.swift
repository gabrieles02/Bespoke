import Foundation

/// How Bespoke handles the macOS 27.3+ System & App Protection Override Live Activity / Dynamic Island pill.
enum ProtectionLiveActivityMode: String, CaseIterable, Codable, Sendable {
    /// Leave macOS Live Activities untouched (restoring any that Bespoke previously hid).
    case shown
    /// Hide the Live Activity for every app using Protection Override (including Bespoke).
    case allApps
    /// Hide the Live Activity only for apps switched on in the Selected Apps list.
    case selectedApps

    var title: String {
        switch self {
        case .shown: "Shown"
        case .allApps: "Hide for All Apps"
        case .selectedApps: "Per App"
        }
    }

    var hides: Bool { self != .shown }
}

/// Persisted configuration for hiding the macOS 27.3+ System & App Protection Override
/// Live Activity / Dynamic Island pill and its `AXVisualSupportAgent` fallback menu bar icon.
struct ProtectionIndicatorConfig: Equatable, Codable, Sendable {
    var liveActivityMode: ProtectionLiveActivityMode = .shown
    var hideMenuBarIcon: Bool = false
    var hideNewApps: Bool = false

    var isActive: Bool {
        hideMenuBarIcon || liveActivityMode.hides
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        liveActivityMode =
            try c.decodeIfPresent(ProtectionLiveActivityMode.self, forKey: .liveActivityMode) ?? .shown
        hideMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .hideMenuBarIcon) ?? false
        hideNewApps = try c.decodeIfPresent(Bool.self, forKey: .hideNewApps) ?? false
    }
}

/// Detected Protection Override client shown in Bespoke's Selected Apps list.
struct ProtectionOverrideClient: Identifiable, Hashable, Sendable {
    /// Client identifier passed to `_AXAPIUsage*` (bundle ID or executable path).
    var id: String
    var displayName: String
    var isLiveActivityHidden: Bool
    var bundlePath: String?
    var lastUsed: Date?
}

/// Pure, headless-testable helpers for macOS 27.3+ Protection Override Live Activity & menu bar icon hiding.
enum ProtectionIndicatorLogic {
    static let targetBundleID = "com.apple.accessibility.AXVisualSupportAgent"
    static let statusItemKey = "NSStatusItem VisibleCC Item-0"
    static let hiddenClientsKey = "APIUsageLiveActivityHiddenClients"
    static let displayInUseStateKey = "DisplayInUseState"
    static let trackedApplicationsKey = "trackedApplications"

    static func normalizeIdentityKey(_ key: String) -> String {
        if key.hasPrefix("bundle:") {
            return String(key.dropFirst("bundle:".count))
        }
        if key.hasPrefix("path:") {
            return String(key.dropFirst("path:".count))
        }
        return key
    }

    /// Reads the saved hidden-clients list from a decoded `com.apple.universalaccess` domain.
    /// Returns `nil` when the domain is unreadable or the key holds a non-string-array value so callers
    /// never overwrite other apps' opt-outs on a failed read. A missing key is an empty list.
    static func hiddenClients(in domain: [String: Any]?) -> [String]? {
        guard let domain else { return nil }
        guard let value = domain[hiddenClientsKey] else { return [] }
        return value as? [String]
    }

    /// Returns `current` with `ids` appended (preserving order, deduplicated) or removed.
    static func updatedHiddenClients(_ current: [String], ids: [String], hidden: Bool) -> [String] {
        var seen = Set<String>()
        let deduped = current.filter { seen.insert($0).inserted }
        if hidden {
            return deduped + ids.filter { seen.insert($0).inserted }
        }
        let removing = Set(ids)
        return deduped.filter { !removing.contains($0) }
    }

    /// Merges active `DisplayInUseState` clients, currently hidden IDs, and persisted known IDs
    /// into a stable client list where toggling an app off never makes it vanish — apps only leave
    /// the list when explicitly placed in `removedIDs`.
    static func mergeTrackedClientIDs(
        activeIDs: [String],
        hiddenIDs: [String],
        knownIDs: [String],
        removedIDs: Set<String>
    ) -> [String] {
        let hiddenSet = Set(hiddenIDs)
        var combined = Set<String>()
        for id in hiddenIDs { combined.insert(id) }
        for id in knownIDs where !removedIDs.contains(id) { combined.insert(id) }
        for id in activeIDs where !removedIDs.contains(id) || hiddenSet.contains(id) {
            combined.insert(id)
        }
        return Array(combined).sorted()
    }

    /// Extracts `(id, displayName, bundlePath, lastUsed)` entries from `DisplayInUseState` binary plist data.
    struct RawClientEntry: Equatable, Sendable {
        var id: String
        var displayName: String
        var bundlePath: String?
        var lastUsed: Date?
    }

    static func parseDisplayInUseState(
        _ data: Data?,
        systemUptime: TimeInterval,
        now: Date = Date()
    ) -> [RawClientEntry] {
        guard let data,
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any],
            let entries = plist["clients"] as? [[String: Any]]
        else { return [] }

        var byID: [String: RawClientEntry] = [:]
        for entry in entries {
            guard let clientDict = entry["client"] as? [String: Any],
                let identityKey = clientDict["identityKey"] as? String
            else { continue }
            let id = normalizeIdentityKey(identityKey)
            let displayName = (clientDict["displayName"] as? String) ?? id
            let bundlePath = clientDict["bundlePath"] as? String
            let used = parseLastUse(in: entry, systemUptime: systemUptime, now: now)
            if var existing = byID[id] {
                if let used, used > (existing.lastUsed ?? .distantPast) {
                    existing.lastUsed = used
                }
                if existing.bundlePath == nil { existing.bundlePath = bundlePath }
                byID[id] = existing
            } else {
                byID[id] = RawClientEntry(
                    id: id, displayName: displayName, bundlePath: bundlePath, lastUsed: used)
            }
        }
        return Array(byID.values)
    }

    private static func parseLastUse(
        in entry: [String: Any], systemUptime: TimeInterval, now: Date
    ) -> Date? {
        var times: [Double] = []
        for key in ["addedTime", "lastTimedActivityTime"] {
            if let t = entry[key] as? Double { times.append(t) }
        }
        for tap in entry["taps"] as? [[String: Any]] ?? [] {
            if let t = tap["lastAssertedTime"] as? Double { times.append(t) }
        }
        guard let latest = times.max() else { return nil }
        return now.addingTimeInterval(min(0, latest - systemUptime))
    }

    // MARK: - Control Center `trackedApplications` Flat Alternating Array Helpers

    static func trackedBundleID(fromKey key: Any) -> String? {
        guard let dict = key as? [String: Any],
            let bundle = dict["bundle"] as? [String: Any],
            let id = bundle["_0"] as? String
        else { return nil }
        return id
    }

    static func trackedEntryIndex(in entries: [Any], targetBundleID: String) -> Int? {
        guard entries.count.isMultiple(of: 2) else { return nil }
        return stride(from: 0, to: entries.count, by: 2).first {
            trackedBundleID(fromKey: entries[$0]) == targetBundleID
        }
    }

    static func isTrackedEntryDisallowed(in entries: [Any], targetBundleID: String) -> Bool {
        guard let idx = trackedEntryIndex(in: entries, targetBundleID: targetBundleID),
            let value = entries[idx + 1] as? [String: Any]
        else { return false }
        return (value["isAllowed"] as? Bool) == false
    }

    /// Returns a copy of `entries` with `isAllowed` set for `targetBundleID`, preserving unknown fields
    /// on an existing entry or inserting a new key/value pair at index 0 if missing.
    static func updatingTrackedEntries(
        _ entries: [Any], targetBundleID: String, allowed: Bool
    ) -> [Any]? {
        guard entries.count.isMultiple(of: 2) else { return nil }
        var updated = entries
        if let idx = trackedEntryIndex(in: entries, targetBundleID: targetBundleID) {
            guard var value = entries[idx + 1] as? [String: Any] else { return nil }
            value["isAllowed"] = allowed
            updated[idx + 1] = value
        } else {
            let key: [String: Any] = ["bundle": ["_0": targetBundleID]]
            let value: [String: Any] = [
                "isAllowed": allowed,
                "location": key,
                "menuItemLocations": [key],
            ]
            updated.insert(contentsOf: [key, value], at: 0)
        }
        return updated
    }

    /// Restores a previously saved original `[key, value]` pair (or empty `[]` if Bespoke inserted the entry).
    static func restoringTrackedEntries(
        _ entries: [Any], targetBundleID: String, savedPair: [Any]
    ) -> [Any]? {
        guard entries.count.isMultiple(of: 2), savedPair.isEmpty || savedPair.count == 2 else {
            return nil
        }
        var updated = entries
        if let idx = trackedEntryIndex(in: entries, targetBundleID: targetBundleID) {
            updated.replaceSubrange(idx..<(idx + 2), with: savedPair)
        } else if savedPair.count == 2 {
            updated.insert(contentsOf: savedPair, at: 0)
        }
        return updated
    }
}

/// Pacing & exponential backoff for live Control Center allowlist flips vs budgeted `MenuBarAgent` restarts.
struct MenuBarHidingPacing: Equatable, Sendable {
    private(set) var restartAfter: TimeInterval = 0
    private(set) var flipAfter: TimeInterval = 0
    private var restarts = 0
    private var flips = 0

    func canFlip(
        at now: TimeInterval,
        pending: Bool,
        remaining: Int,
        failures: Int,
        limit: Int
    ) -> Bool {
        let waiting = remaining > 0 && (pending || now < restartAfter)
        return now >= flipAfter && (waiting || failures < limit)
    }

    mutating func restarted(at now: TimeInterval) {
        restarts += 1
        restartAfter = now + (restarts == 1 ? 30 : 90)
        flips = 0
        flipAfter = now + 10
    }

    mutating func replacementReady(at now: TimeInterval) -> Bool {
        guard restarts > 0, flips == 0, now < restartAfter else { return false }
        flipAfter = min(flipAfter, now)
        return true
    }

    mutating func flipped(at now: TimeInterval) {
        flipAfter = now + min(10 * pow(2, Double(flips)), 300)
        flips += 1
    }
}
