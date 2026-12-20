import Foundation
import IOKit
import IOKit.hid
import IOKit.hidsystem

/// Direct IOKit `UserKeyMapping` management per keyboard service.
///
/// Replaces `/usr/bin/hidutil` subprocesses with in-process `IOHIDEventSystemClient`
/// calls (~1 ms, zero process spawns), merges per keyboard so foreign mappings
/// (e.g. a Caps Lock hyperkey) survive, skips no-op writes, and persists owned
/// source usages across crashes / `SIGKILL`.
enum HidutilKeyMapping {
    struct Pair: Equatable, Hashable, Sendable {
        var src: UInt64
        var dst: UInt64
    }

    private static let ownedSrcsDefaultsKey = "bespokeOwnedHidutilSrcs"
    private static let ownsCapsLockDelayKey = "bespokeOwnsCapsLockDelayOverride"
    private static let userKeyMappingKey = "UserKeyMapping"
    private static let capsLockDelayOverrideKey = "CapsLockDelayOverride"
    private static let srcKey = "HIDKeyboardModifierMappingSrc"
    private static let dstKey = "HIDKeyboardModifierMappingDst"

    private final class Table: @unchecked Sendable {
        let queue = DispatchQueue(label: "com.bespoke.app.hidutil-mapping", qos: .userInitiated)
        let client: IOHIDEventSystemClient = IOHIDEventSystemClientCreateSimpleClient(
            kCFAllocatorDefault)
        var pairs: [String: Pair] = [:]
        var previouslyWrittenSrcs: Set<UInt64>
        var removeCapsLockDelay: Bool = false
        var ownsCapsLockDelay: Bool
        var suspendCount = 0
        var dirtyWhileSuspended = false

        init() {
            let saved = UserDefaults.standard.array(forKey: ownedSrcsDefaultsKey) as? [NSNumber]
            self.previouslyWrittenSrcs = Set(saved?.map(\.uint64Value) ?? [])
            self.ownsCapsLockDelay = UserDefaults.standard.bool(forKey: ownsCapsLockDelayKey)
        }
    }

    private static let table = Table()

    static func set(_ id: String, src: UInt64, dst: UInt64) {
        let pair = Pair(src: src, dst: dst)
        table.queue.async {
            guard table.pairs[id] != pair else { return }
            table.pairs[id] = pair
            applyIfNeeded()
        }
    }

    static func remove(_ id: String) {
        table.queue.async {
            guard table.pairs.removeValue(forKey: id) != nil else { return }
            applyIfNeeded()
        }
    }

    /// Applies multiple id→pair updates in a single IOKit pass (`nil` removes an id).
    static func updateBatch(_ updates: [String: Pair?], forceApply: Bool = false) {
        table.queue.async {
            var changed = forceApply
            for (id, pair) in updates {
                if table.pairs[id] != pair {
                    table.pairs[id] = pair
                    changed = true
                }
            }
            // Also recover stale post-crash mappings if UserDefaults still tracks srcs we no longer own.
            let desiredSrcs = Set(table.pairs.values.map(\.src))
            if !table.previouslyWrittenSrcs.subtracting(desiredSrcs).isEmpty {
                changed = true
            }
            guard changed else { return }
            applyIfNeeded()
        }
    }

    /// Enables or disables instant Caps Lock activation (`CapsLockDelayOverride = 0` vs `-1`).
    /// Only restores `-1` when Bespoke previously wrote `0`, preserving external user configurations.
    static func setCapsLockDelayRemoved(_ removed: Bool, forceApply: Bool = false) {
        table.queue.async {
            let needsRestore = !removed && table.ownsCapsLockDelay
            guard forceApply || table.removeCapsLockDelay != removed || needsRestore else { return }
            table.removeCapsLockDelay = removed
            applyCapsLockDelayLocked(services: keyboardServices())
        }
    }

    /// Re-verifies every keyboard service matches our desired mappings (e.g. after wake or reconnect).
    static func reapply() {
        table.queue.async {
            applyIfNeeded()
        }
    }

    static func suspend() {
        table.queue.async { table.suspendCount += 1 }
    }

    static func resume() {
        table.queue.async {
            if table.suspendCount > 0 { table.suspendCount -= 1 }
            guard table.suspendCount == 0, table.dirtyWhileSuspended else { return }
            table.dirtyWhileSuspended = false
            applyLocked()
        }
    }

    /// Synchronous for `applicationWillTerminate`, where async work would not run.
    static func clearAllBlocking() {
        table.queue.sync {
            table.pairs.removeAll()
            table.removeCapsLockDelay = false
            table.suspendCount = 0
            applyLocked()
        }
    }

    static func payload(_ pairs: [Pair]) -> String {
        if pairs.isEmpty { return #"{"UserKeyMapping":[]}"# }
        let items = pairs.map { pair in
            #"{"HIDKeyboardModifierMappingSrc":\#(hex(pair.src)),"HIDKeyboardModifierMappingDst":\#(hex(pair.dst))}"#
        }.joined(separator: ",")
        return #"{"UserKeyMapping":[\#(items)]}"#
    }

    /// Foreign pairs stay; srcs we last wrote (or are about to write) are replaced by `ours`.
    static func merge(
        ours: [Pair], existing: [Pair], previouslyWrittenSrcs: Set<UInt64>
    ) -> [Pair] {
        let ourSrcs = Set(ours.map(\.src))
        let foreign = existing.filter { pair in
            !previouslyWrittenSrcs.contains(pair.src) && !ourSrcs.contains(pair.src)
        }
        return uniquedBySrc(foreign + ours)
    }

    /// Parses `hidutil --get` text dumps (retained for test seams).
    static func parseDump(_ dump: String) -> [Pair] {
        var pairs: [Pair] = []
        let blocks = dump.split(separator: "{", omittingEmptySubsequences: true)
        for block in blocks {
            let src = firstNumber(in: block, label: srcKey)
            let dst = firstNumber(in: block, label: dstKey)
            if let src, let dst { pairs.append(Pair(src: src, dst: dst)) }
        }
        return uniquedBySrc(pairs)
    }

    private static func applyIfNeeded() {
        guard table.suspendCount == 0 else {
            table.dirtyWhileSuspended = true
            return
        }
        table.dirtyWhileSuspended = false
        applyLocked()
    }

    private static func applyLocked() {
        let ours = table.pairs.values.sorted { $0.src < $1.src }
        let services = keyboardServices()
        guard !services.isEmpty else { return }

        var allSucceeded = true
        for service in services {
            let existing = readPairs(from: service)
            let merged = merge(
                ours: ours,
                existing: existing,
                previouslyWrittenSrcs: table.previouslyWrittenSrcs
            )
            if Set(merged) != Set(existing) {
                if !writePairs(merged, to: service) {
                    allSucceeded = false
                }
            }
        }
        guard allSucceeded else { return }
        let nextSrcs = Set(ours.map(\.src))
        if nextSrcs != table.previouslyWrittenSrcs {
            table.previouslyWrittenSrcs = nextSrcs
            let encoded = nextSrcs.map { NSNumber(value: $0) }
            UserDefaults.standard.set(encoded, forKey: ownedSrcsDefaultsKey)
        }
        applyCapsLockDelayLocked(services: services)
    }

    private static func applyCapsLockDelayLocked(services: [IOHIDServiceClient]) {
        guard !services.isEmpty else { return }
        if table.removeCapsLockDelay {
            var allOK = true
            for service in services {
                let current =
                    (IOHIDServiceClientCopyProperty(service, capsLockDelayOverrideKey as CFString)
                    as? NSNumber)?.intValue
                if current != 0 {
                    let ok = IOHIDServiceClientSetProperty(
                        service, capsLockDelayOverrideKey as CFString, NSNumber(value: 0))
                    if !ok { allOK = false }
                }
            }
            if allOK && !table.ownsCapsLockDelay {
                table.ownsCapsLockDelay = true
                UserDefaults.standard.set(true, forKey: ownsCapsLockDelayKey)
            }
        } else if table.ownsCapsLockDelay {
            var allOK = true
            for service in services {
                let current =
                    (IOHIDServiceClientCopyProperty(service, capsLockDelayOverrideKey as CFString)
                    as? NSNumber)?.intValue
                if current != -1 {
                    let ok = IOHIDServiceClientSetProperty(
                        service, capsLockDelayOverrideKey as CFString, NSNumber(value: -1))
                    if !ok { allOK = false }
                }
            }
            if allOK {
                table.ownsCapsLockDelay = false
                UserDefaults.standard.removeObject(forKey: ownsCapsLockDelayKey)
            }
        }
    }

    private static func keyboardServices() -> [IOHIDServiceClient] {
        guard let all = IOHIDEventSystemClientCopyServices(table.client) as? [IOHIDServiceClient]
        else { return [] }
        return all.filter {
            IOHIDServiceClientConformsTo(
                $0,
                UInt32(kHIDPage_GenericDesktop),
                UInt32(kHIDUsage_GD_Keyboard)
            ) != 0
        }
    }

    private static func readPairs(from service: IOHIDServiceClient) -> [Pair] {
        guard
            let raw = IOHIDServiceClientCopyProperty(service, userKeyMappingKey as CFString)
                as? [[String: Any]]
        else { return [] }
        var pairs: [Pair] = []
        pairs.reserveCapacity(raw.count)
        for dict in raw {
            guard
                let src = (dict[srcKey] as? NSNumber)?.uint64Value,
                let dst = (dict[dstKey] as? NSNumber)?.uint64Value
            else { continue }
            pairs.append(Pair(src: src, dst: dst))
        }
        return uniquedBySrc(pairs)
    }

    @discardableResult
    private static func writePairs(_ pairs: [Pair], to service: IOHIDServiceClient) -> Bool {
        let dicts: [[String: NSNumber]] = pairs.map { pair in
            [
                srcKey: NSNumber(value: pair.src),
                dstKey: NSNumber(value: pair.dst),
            ]
        }
        let ok = IOHIDServiceClientSetProperty(
            service, userKeyMappingKey as CFString, dicts as CFArray)
        if !ok {
            NSLog("Bespoke: IOHIDServiceClientSetProperty(UserKeyMapping) failed")
        }
        return ok
    }

    private static func uniquedBySrc(_ pairs: [Pair]) -> [Pair] {
        var seen = Set<UInt64>()
        var result: [Pair] = []
        result.reserveCapacity(pairs.count)
        for pair in pairs where seen.insert(pair.src).inserted {
            result.append(pair)
        }
        return result
    }

    private static func firstNumber(in block: Substring, label: String) -> UInt64? {
        guard let range = block.range(of: label) else { return nil }
        let tail = block[range.upperBound...]
        guard let eq = tail.firstIndex(of: "=") else { return nil }
        var raw = tail[tail.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if let end = raw.firstIndex(where: { $0 == ";" || $0 == "\n" || $0 == "\r" }) {
            raw = String(raw[..<end]).trimmingCharacters(in: .whitespaces)
        }
        if raw.hasPrefix("0x") || raw.hasPrefix("0X") {
            return UInt64(raw.dropFirst(2), radix: 16)
        }
        return UInt64(raw)
    }

    private static func hex(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16)
    }
}
