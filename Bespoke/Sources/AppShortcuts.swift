import AppKit
import Foundation

/// Thin wrapper around `/usr/bin/shortcuts` so a function-row key can run a
/// Shortcuts.app shortcut by name. Listing is sync and cheap; running hops off
/// the main thread because `waitUntilExit` would freeze the hotkey callback.
enum AppShortcuts {
    static func listNames() -> [String] {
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
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    static func run(_ name: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus != 0 {
                    NSLog(
                        "Bespoke: shortcuts run \"%@\" exited %d", name, process.terminationStatus)
                }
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

    static func appIcon(size: CGFloat = 16) -> NSImage {
        let fallback = NSImage(
            systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Shortcuts")
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts")
        let image = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? fallback
            ?? NSImage(size: NSSize(width: size, height: size))
        let copy = image.copy() as? NSImage ?? image
        copy.size = NSSize(width: size, height: size)
        return copy
    }
}
