import AppKit
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = SettingsStore()
    private let engine = RemapEngine()
    private var settingsController: SettingsWindowController?
    private var lastSettingsSection: SettingsSection = .general
    private var hoverActivation: HoverActivation?
    private var menuBarStats: MenuBarStatsController?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var accessObserverID: UUID?
    private var isWired = false
    private var pendingShowSettings = false
    private var wakeRefreshWorkItem: DispatchWorkItem?
    private var launchedAsLoginItem = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        launchedAsLoginItem = Self.detectLoginLaunch()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Info.plist already sets NSAppSleepDisabled = true and disables sudden/automatic
        // termination; avoid holding a permanent .userInitiated activity assertion so macOS
        // timer coalescing and energy management stay healthy while idle in the background.
        observeWorkspace()
        Task { @MainActor [weak self] in
            await SingleInstance.takeOver()
            guard let self else { return }
            self.wireSubsystems()
            if self.pendingShowSettings || !self.launchedAsLoginItem {
                self.pendingShowSettings = false
                self.showSettings()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isWired {
            showSettings()
        } else {
            pendingShowSettings = true
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        hoverActivation?.stop()
        menuBarStats?.stop()
        EdgeSliderController.resetState()
        SwishTooltip.shared.hide()
        MultitouchStream.shared.unregister(id: "swish")
        MultitouchStream.shared.unregister(id: "edge-slider")
        HidutilKeyMapping.clearAllBlocking()
    }

    private func wireSubsystems() {
        let store = self.store

        store.onChange = { [weak self, weak store] key in
            guard let self, let store else { return }
            self.engine.apply(key, store: store)
        }
        store.onGlideChange = { [weak store] in
            guard let store else { return }
            SpaceSwitcher.setSpeed(store.glideSpeed)
        }

        // Batch initial slot registrations so UnifiedEventTap creates the Mach port ONCE.
        UnifiedEventTap.shared.batch {
            hoverActivation = HoverActivation(store: store)
            SpaceSwitcher.setSpeed(store.glideSpeed)
            SpaceSwitcher.start()
            BrightnessController.start(store: store)
            SwishController.start(store: store)
            EdgeSliderController.start(store: store)
        }

        FunctionRowHID.preload { [weak self, weak store] in
            guard let self, let store else { return }
            self.engine.applyAll(store)
        }

        menuBarStats = MenuBarStatsController(store: store) { [weak self] in
            self?.showSettings()
        }

        accessObserverID = AccessibilityMonitor.shared.addObserver { [weak self] _ in
            self?.applyAllForAccessChange()
        }

        isWired = true
        UpdateService.shared.checkOnLaunchIfNeeded(store: store)
    }

    private func showSettings() {
        if settingsController?.window == nil {
            let controller = SettingsWindowController(
                store: store, initialSection: lastSettingsSection)
            controller.onWindowClosed = { [weak self] section in
                guard let self else { return }
                self.lastSettingsSection = section
                _ = AccessibilityMonitor.shared.checkNow()
                // Release Settings window, dual NSVisualEffectViews, and pane controls once AppKit
                // finishes closing so background RAM stays minimal.
                DispatchQueue.main.async { [weak self] in
                    self?.settingsController = nil
                }
            }
            settingsController = controller
        }
        settingsController?.show()
    }

    private func applyAllForAccessChange() {
        guard isWired else { return }
        UnifiedEventTap.shared.batch {
            hoverActivation?.apply()
            SpaceSwitcher.apply()
            BrightnessController.apply()
            SwishController.apply()
            EdgeSliderController.apply()
        }
        // Run outside `batch` so `UnifiedEventTap.setSlot` reconciles synchronously and
        // reports the real `tapLive` state before writing F4-F6 HID mappings.
        engine.applyAll(store, forceReapplyHID: true)
    }

    private func handleSleepOrLock() {
        guard isWired else { return }
        wakeRefreshWorkItem?.cancel()
        wakeRefreshWorkItem = nil
        SwishController.pauseForSleep()
        BrightnessController.pauseForSleep()
        EdgeSliderController.resetState()
        MultitouchStream.shared.pause()
        UnifiedEventTap.shared.suspend()
        SystemTelemetry.shared.flushBatteryHistory()
    }

    private func scheduleWakeRefresh() {
        wakeRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reassertAll(recreateTaps: true)
        }
        wakeRefreshWorkItem = work
        // 600 ms debounce coalesces didWake + screensDidWake + sessionDidBecomeActive into one pass.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(600), execute: work)
    }

    private func reassertAll(recreateTaps: Bool) {
        guard isWired else { return }
        _ = AccessibilityMonitor.shared.checkNow()
        if recreateTaps {
            FunctionRowHID.preload { [weak self] in
                guard let self else { return }
                self.engine.refresh(self.store)
            }
            MultitouchStream.shared.restartIfActive()
            UnifiedEventTap.shared.batch(forceRecreate: true) {
                SpaceSwitcher.refresh()
                BrightnessController.refresh()
                SwishController.refresh()
                EdgeSliderController.refresh()
                hoverActivation?.apply()
            }
        } else {
            UnifiedEventTap.shared.batch {
                BrightnessController.apply()
                SpaceSwitcher.apply()
                SwishController.apply()
                EdgeSliderController.apply()
            }
            engine.applyAll(store, forceReapplyHID: true)
        }
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ]
        for name in wakeNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor [weak self] in self?.scheduleWakeRefresh() }
            }
            workspaceObservers.append(token)
        }
        let sleepNames: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        for name in sleepNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor [weak self] in self?.handleSleepOrLock() }
            }
            workspaceObservers.append(token)
        }
    }

    private static func detectLoginLaunch() -> Bool {
        if let event = NSAppleEventManager.shared().currentAppleEvent {
            if event.eventID == AEEventID(kAEOpenApplication) {
                if let prop = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData)),
                    prop.enumCodeValue == DescType(keyAELaunchedAsLogInItem)
                {
                    return true
                }
                return false
            }
        }
        return LaunchAtLogin.isEnabled && ProcessInfo.processInfo.systemUptime < 90
    }
}
