import AppKit

@main
struct BespokeMain {
    static func main() {
        // `NSApplication.delegate` does not retain; `NSApplicationMain` never returns,
        // so the stack-local delegate lives for the whole process via `withExtendedLifetime`.
        let delegate: AppDelegate = MainActor.assumeIsolated { AppDelegate() }
        MainActor.assumeIsolated { NSApplication.shared.delegate = delegate }
        withExtendedLifetime(delegate) {
            _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
        }
    }
}
