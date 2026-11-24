import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: SettingsStore?
    private let engine = RemapEngine()
    private var settingsController: SettingsWindowController?
    private var eventWindow: HiddenEventWindow?
    private var hoverActivation: HoverActivation?
    private var remapActivity: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Ordered in before any other work so Carbon hotkeys have a WindowServer
        // connection from the first moment, including a headless login launch.
        eventWindow = HiddenEventWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        eventWindow?.keepOrderedIn()
        remapActivity = ProcessInfo.processInfo.beginActivity(
            options: [
                .userInitiatedAllowingIdleSystemSleep,
                .suddenTerminationDisabled,
                .automaticTerminationDisabled,
            ],
            reason: "Bespoke remaps must stay live"
        )
        observeWorkspace()
        Task { @MainActor [weak self] in
            // hidutil mappings and Carbon hotkeys are process-global; another live copy
            // would clobber both. Retire any sibling first, then wire this process.
            await SingleInstance.takeOver()
            guard let self else { return }
            let store = SettingsStore()
            let engine = self.engine
            self.store = store
            store.onChange = { [weak store, weak self] key in
                guard let store, let self else { return }
                self.engine.apply(key, assignment: store.assignment(for: key))
            }
            engine.applyAll(store)
            FunctionRowHID.preload { engine.applyAll(store) }
            self.hoverActivation = HoverActivation(store: store)
            SpaceSwitcher.setSpeed(store.glideSpeed)
            store.onGlideChange = { [weak store] in
                guard let store else { return }
                SpaceSwitcher.setSpeed(store.glideSpeed)
            }
            SpaceSwitcher.start()
            BrightnessController.start(store: store)
            FnControlController.start(store: store)
            // A login launch stays headless (no window); a user opening the app
            // from Spotlight or the Applications folder gets the settings window.
            if !Self.isLoginLaunch() {
                self.showSettings()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        HidutilKeyMapping.clearAllBlocking()
    }

    private func showSettings() {
        guard let store else { return }
        if settingsController?.window == nil {
            let controller = SettingsWindowController(store: store)
            controller.onWindowClosed = { [weak self] in self?.reassertRemaps() }
            settingsController = controller
        }
        settingsController?.show()
        reassertRemaps()
    }

    /// Sleep, keyboard republish, and closing settings all drop or stale the
    /// hidutil map / hotkey delivery. Re-write both and keep the hidden panel in.
    private func reassertRemaps() {
        eventWindow?.keepOrderedIn()
        guard let store else { return }
        engine.applyAll(store)
        BrightnessController.refresh()
        FnControlController.refresh()
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor [weak self] in self?.reassertRemaps() }
            }
            workspaceObservers.append(token)
        }
    }

    /// Login launches are headless: launch-at-login is on and the system just booted.
    /// The heuristic can only err toward showing the window, which a reopen also fixes.
    private static func isLoginLaunch() -> Bool {
        LaunchAtLogin.isEnabled && ProcessInfo.processInfo.systemUptime < 180
    }
}
