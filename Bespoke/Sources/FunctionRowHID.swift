import Foundation
import IOKit

/// Resolves the Spotlight / Dictation / DND HID usages for this keyboard directly from IOKit.
@MainActor
enum FunctionRowHID {
    private static var cachedMap: String?
    private static var hasLoaded = false

    /// Loads `FnFunctionUsageMap` via IOKit off-main (sub-millisecond) and notifies on main.
    static func preload(then onMain: @escaping @MainActor () -> Void) {
        Task.detached(priority: .userInitiated) {
            let map = loadMap()
            await MainActor.run {
                cachedMap = map
                hasLoaded = true
                onMain()
            }
        }
    }

    static func usage(for key: FunctionRowKey) -> UInt64 {
        if !hasLoaded {
            cachedMap = loadMap()
            hasLoaded = true
        }
        if let map = cachedMap,
            let usage = FnFunctionUsageMap.hidutilUsage(
                forKeyboardUsage: key.keyboardUsage, map: map)
        {
            return usage
        }
        return key.fallbackHidutilUsage
    }

    /// Reads `FnFunctionUsageMap` directly from IORegistry (`AppleHIDKeyboardEventDriverV2`),
    /// avoiding any `/usr/sbin/ioreg` subprocess spawn or pipe deadlock.
    nonisolated static func loadMap() -> String? {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(
                kIOMainPortDefault,
                IOServiceMatching("AppleHIDKeyboardEventDriverV2"),
                &iterator
            ) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            if let value = IORegistryEntryCreateCFProperty(
                service, "FnFunctionUsageMap" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Parses `"FnFunctionUsageMap" = "..."` from raw `ioreg` text (retained for test seams).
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
