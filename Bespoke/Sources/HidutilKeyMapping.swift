import Foundation

/// One `hidutil` UserKeyMapping per remapped function-row key, plus an optional
/// Fn→Control pair while a selected app is frontmost.
/// Writes target the keyboard driver only (`--matching keyboard`) and merge with
/// whatever else is already mapped, so a Caps Lock hyperkey (or similar) survives.
enum HidutilKeyMapping {
    struct Pair: Equatable, Sendable {
        var src: UInt64
        var dst: UInt64
    }

    private final class Table: @unchecked Sendable {
        // userInitiated: a windowless accessory is App-Napped, and `.utility`
        // work is the first thing the system sheds — mappings would never land.
        let queue = DispatchQueue(label: "com.bespoke.app.hidutil-mapping", qos: .userInitiated)
        var pairs: [String: Pair] = [:]
        var previouslyWrittenSrcs: Set<UInt64> = []
        /// `hidutil` deadlocks if it runs while a session tap is inside a callback.
        var suspended = false
    }

    private static let table = Table()

    static func set(_ id: String, src: UInt64, dst: UInt64) {
        table.queue.async {
            table.pairs[id] = Pair(src: src, dst: dst)
            applyIfNeeded()
        }
    }

    static func remove(_ id: String) {
        table.queue.async {
            table.pairs[id] = nil
            applyIfNeeded()
        }
    }

    static func suspend() {
        table.queue.async { table.suspended = true }
    }

    static func resume() {
        table.queue.async {
            table.suspended = false
            applyIfNeeded()
        }
    }

    /// Synchronous for `applicationWillTerminate`, where detached work would not run.
    static func clearAllBlocking() {
        table.queue.sync {
            table.pairs.removeAll()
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

    /// `hidutil --get` dumps decimal src/dst inside `{ ... }` blocks, one service.
    static func parseDump(_ dump: String) -> [Pair] {
        var pairs: [Pair] = []
        let blocks = dump.split(separator: "{", omittingEmptySubsequences: true)
        for block in blocks {
            let src = firstNumber(in: block, label: "HIDKeyboardModifierMappingSrc")
            let dst = firstNumber(in: block, label: "HIDKeyboardModifierMappingDst")
            if let src, let dst { pairs.append(Pair(src: src, dst: dst)) }
        }
        return uniquedBySrc(pairs)
    }

    private static func applyIfNeeded() {
        guard !table.suspended else { return }
        applyLocked()
    }

    private static func applyLocked() {
        let ours = Array(table.pairs.values)
        let merged = merge(
            ours: ours,
            existing: currentPairs(),
            previouslyWrittenSrcs: table.previouslyWrittenSrcs
        )
        apply(payload(merged))
        table.previouslyWrittenSrcs = Set(ours.map(\.src))
    }

    private static func currentPairs() -> [Pair] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property", "--matching", "keyboard", "--get", "UserKeyMapping"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            NSLog("Bespoke: hidutil get failed: %@", error.localizedDescription)
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return parseDump(text)
    }

    private static func uniquedBySrc(_ pairs: [Pair]) -> [Pair] {
        var seen = Set<UInt64>()
        var result: [Pair] = []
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

    private static func apply(_ mapping: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property", "--matching", "keyboard", "--set", mapping]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                NSLog("Bespoke: hidutil remap exited %d", process.terminationStatus)
            }
        } catch {
            NSLog("Bespoke: hidutil remap failed: %@", error.localizedDescription)
        }
    }
}
