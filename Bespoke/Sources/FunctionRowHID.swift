import Foundation

/// Resolves the Spotlight / Dictation HID usages for this keyboard, then remaps them.
@MainActor
enum FunctionRowHID {
    private static var cachedMap: String?

    /// Off-main `ioreg`. Never call `waitUntilExit` on the main thread — that nested run
    /// loop freezes launch and Spotlight reopen.
    static func preload(then onMain: @escaping @MainActor () -> Void) {
        Task.detached(priority: .utility) {
            let map = loadMap()
            await MainActor.run {
                cachedMap = map
                onMain()
            }
        }
    }

    static func usage(for key: FunctionRowKey) -> UInt64 {
        if let map = cachedMap,
            let usage = FnFunctionUsageMap.hidutilUsage(
                forKeyboardUsage: key.keyboardUsage, map: map)
        {
            return usage
        }
        return key.fallbackHidutilUsage
    }

    /// Live `ioreg` drain. Tests call this so a wait-first deadlock cannot land.
    nonisolated static func loadMap() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        process.arguments = ["-r", "-c", "AppleHIDKeyboardEventDriverV2"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            NSLog("Bespoke: ioreg function-row map failed: %@", error.localizedDescription)
            return nil
        }
        // Drain before waitUntilExit. This dump is ~90KB and the pipe is ~64KB,
        // so waiting first deadlocks ioreg in write() for the life of the app.
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        killer.cancel()
        if process.isRunning { process.waitUntilExit() }
        guard process.terminationStatus == 0,
            let text = String(data: data, encoding: .utf8)
        else { return nil }
        return extractMap(from: text)
    }

    nonisolated static func extractMap(from ioreg: String) -> String? {
        guard let range = ioreg.range(of: "FnFunctionUsageMap") else { return nil }
        let tail = ioreg[range.upperBound...]
        guard let eq = tail.range(of: "=") else { return nil }
        let afterEq = tail[eq.upperBound...].trimmingCharacters(in: .whitespaces)
        guard afterEq.hasPrefix("\"") else { return nil }
        let inner = afterEq.dropFirst()
        guard let end = inner.firstIndex(of: "\"") else { return nil }
        let value = String(inner[..<end])
        return value.isEmpty ? nil : value
    }
}
