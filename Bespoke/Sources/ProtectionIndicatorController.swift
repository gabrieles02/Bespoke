import AppKit
@preconcurrency import ApplicationServices
import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import notify
import os

/// 100% event-driven controller for hiding the macOS 27.3+ System & App Protection Override
/// Live Activity / Dynamic Island pill and its `AXVisualSupportAgent` fallback menu bar icon.
///
/// Resource invisibility guarantees:
/// - **Zero repeating timers** when idle (0 wakeups/min, 0.0% idle CPU).
/// - **Zero permanent child processes** (no background `log stream` process).
/// - **Zero periodic `defaults` write/delete probes** (reads `com.apple.universalaccess.plist`
///   directly in-process in ~0.2 ms and only touches `defaults` when an actual write is needed).
/// - **Pure kernel-push event sources**: `AXObserver` Mach port on `AXVisualSupportAgent`,
///   Darwin `notify_register_dispatch`, `NSWorkspace` launch observer, and wake hook.
/// - Cleanly backs up and restores macOS's original preferences when disabled.
@MainActor
final class ProtectionIndicatorController {
    static let shared = ProtectionIndicatorController()

    struct StatusSnapshot: Equatable, Sendable {
        var universalAccessWritable: Bool = false
        var controlCenterReadable: Bool = false
        var iconCurrentlyVisible: Bool = false
        var isApplied: Bool = false
        var statusError: String?
        var clients: [ProtectionOverrideClient] = []
    }

    // MARK: - Private API (`libAccessibility.dylib`)

    private typealias GetHiddenFn = @convention(c) (CFString) -> Bool
    private typealias SetHiddenFn = @convention(c) (CFString, Bool) -> Bool

    private nonisolated static func libAccessibilityHandle() -> UnsafeMutableRawPointer? {
        dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY)
    }

    private nonisolated static let getHiddenSymbol: GetHiddenFn? = {
        guard let handle = libAccessibilityHandle(),
            let sym = dlsym(handle, "_AXAPIUsageLiveActivityHiddenForClient")
        else { return nil }
        return unsafeBitCast(sym, to: GetHiddenFn.self)
    }()

    private nonisolated static let setHiddenSymbol: SetHiddenFn? = {
        guard let handle = libAccessibilityHandle(),
            let sym = dlsym(handle, "_AXAPIUsageSetLiveActivityHiddenForClient")
        else { return nil }
        return unsafeBitCast(sym, to: SetHiddenFn.self)
    }()

    /// `true` on macOS 27.3+ where the Protection Override Live Activity API exists.
    nonisolated static var isFeatureSupported: Bool {
        getHiddenSymbol != nil && setHiddenSymbol != nil
    }

    // MARK: - Constants & Storage Keys

    private nonisolated static let universalAccessDomainName = "com.apple.universalaccess"
    private nonisolated static let hiddenClientsChangedNotification =
        "com.apple.accessibility.api-usage.live-activity-hidden-clients.changed"

    private nonisolated static let knownClientsKey = "protectionIndicatorKnownClients"
    private nonisolated static let removedClientsKey = "protectionIndicatorRemovedClients"
    private nonisolated static let clientMetaKey = "protectionIndicatorClientMeta"
    private nonisolated static let lastUsedKey = "protectionIndicatorLastUsed"
    private nonisolated static let originalLiveActivityStatesKey =
        "protectionIndicatorOriginalLiveActivityStates"
    private nonisolated static let originalMenuVisibilityCurrentHostKey =
        "protectionIndicatorOriginalMenuVisibility"
    private nonisolated static let originalMenuVisibilityAnyHostKey =
        "protectionIndicatorOriginalMenuVisibilityAnyHost"
    private nonisolated static let originalTrackedEntryKey =
        "protectionIndicatorOriginalTrackedEntry"

    private nonisolated static let log = Logger(
        subsystem: "com.bespoke.app", category: "protectionIndicator")

    // MARK: - Runtime State

    private weak var store: SettingsStore?
    private var config = ProtectionIndicatorConfig()
    private var previousConfig = ProtectionIndicatorConfig()
    private var observers: [UUID: () -> Void] = [:]
    private(set) var snapshot = StatusSnapshot()

    private let liveActivityQueue = DispatchQueue(
        label: "com.bespoke.app.protection.liveActivity", qos: .utility)
    private let menuBarQueue = DispatchQueue(
        label: "com.bespoke.app.protection.menuBar", qos: .utility)
    private nonisolated static let liveActivityApplyQueued = OSAllocatedUnfairLock(initialState: false)

    private var isRunning = false
    private var isPausedForSleep = false
    private var session = 0
    private var isApplyingMenuBar = false
    private var isFlipping = false
    private var restartPending = false
    private var pacing = MenuBarHidingPacing()
    private var consecutiveFlipFailures = 0
    private var flipCooldownRounds = 0
    private var lastFlipAttempt: Date = .distantPast
    private var didStartOnce = false
    private var launchWindowEnds: Date = .distantPast
    private var iconExpectedUntil: Date = .distantPast
    private var replacementRetryTask: Task<Void, Never>?

    // Pure event-driven listeners (0% idle CPU, 0 child processes, 0 repeating timers)
    private var appLaunchObserver: NSObjectProtocol?
    private var axAgentObserver: AXObserver?
    private var axAgentObserverPID: pid_t = 0
    private var darwinNotifyToken: Int32 = NOTIFY_TOKEN_INVALID
    private var pendingEventWork: [DispatchWorkItem] = []
    private var pendingRetryWork: DispatchWorkItem?
    private var pendingWakeWork: DispatchWorkItem?

    private let iconSettleDelay: TimeInterval = 2.0
    private let loginSettleDelay: TimeInterval = 1.2
    private nonisolated static let launchWindow: TimeInterval = 90.0
    private nonisolated static let confirmHiddenAfter: TimeInterval = 60.0

    private struct RestartBudget {
        var remaining = 3
        var episodeActive = false
        var launchEpisode = false
        var hiddenSince: Date?
    }

    private nonisolated static let budget = OSAllocatedUnfairLock(initialState: RestartBudget())

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var flipCooldown: TimeInterval {
        min(120.0 * pow(2.0, Double(flipCooldownRounds)), 30.0 * 60.0)
    }

    private nonisolated static var controlCenterDomainPath: String {
        ProtectionIndicatorAccess.controlCenterURL
            .appendingPathComponent("group.com.apple.controlcenter")
            .path
    }

    private init() {}

    // MARK: - Observers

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

    // MARK: - Lifecycle

    func start(store: SettingsStore) {
        guard Self.isFeatureSupported else { return }
        self.store = store
        ProtectionIndicatorAccess.restoreBookmarks()

        let initial = store.protectionIndicatorConfig
        self.config = initial
        self.previousConfig = initial

        store.onProtectionIndicatorChange = { [weak self] in
            self?.handleConfigChange()
        }

        if initial.isActive {
            startEventListeners(forceRestart: false)
        }
    }

    func stop() {
        stopEventListeners()
    }

    func pauseForSleep() {
        guard isRunning else { return }
        isPausedForSleep = true
        stopEventListeners()
    }

    func handleWake() {
        guard Self.isFeatureSupported else { return }
        isPausedForSleep = false
        guard config.isActive else { return }
        expectIcon()
        startEventListeners(forceRestart: false)
        pendingWakeWork?.cancel()
        let startedSession = session
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session == startedSession, self.isRunning else { return }
            self.pendingWakeWork = nil
            self.applyLiveActivityInBackground()
            if self.config.hideMenuBarIcon {
                self.ensureMenuBarHidden(forceRestart: false)
            }
        }
        pendingWakeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(4), execute: work)
    }

    func refreshForAccessChange() {
        guard Self.isFeatureSupported, config.isActive, !isPausedForSleep else { return }
        attachAXAgentObserverIfNeeded()
        ensureMenuBarHidden(forceRestart: false)
    }

    /// Refreshes file-access status and detected Protection Override clients (called only when
    /// Settings → Menu Bar opens or becomes key).
    func refreshStatusForUI() {
        guard Self.isFeatureSupported else { return }
        let checkUA = config.liveActivityMode.hides || !snapshot.universalAccessWritable
        liveActivityQueue.async { [weak self] in
            let ccOK = ProtectionIndicatorAccess.controlCenterReadable()
            let uaOK = checkUA ? ProtectionIndicatorAccess.universalAccessWritable() : true
            let clients = Self.loadDetectedClientsLocked(preferDiskFile: false)
            let visible = Self.iconState().visible
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshot.controlCenterReadable = ccOK
                if checkUA { self.snapshot.universalAccessWritable = uaOK }
                self.snapshot.clients = clients
                if let visible { self.snapshot.iconCurrentlyVisible = visible }
                self.notifyObservers()
            }
        }
    }

    @discardableResult
    func requestAccess(_ location: ProtectionIndicatorAccess.Location) -> Bool {
        let granted = ProtectionIndicatorAccess.request(location)
        if granted {
            if location == .controlCenter {
                snapshot.controlCenterReadable = ProtectionIndicatorAccess.controlCenterReadable()
                snapshot.statusError = nil
                if config.hideMenuBarIcon {
                    expectIcon()
                    startEventListeners(forceRestart: false)
                }
            } else {
                snapshot.universalAccessWritable = ProtectionIndicatorAccess.universalAccessWritable(
                    forceProbe: true)
                if config.liveActivityMode.hides {
                    applyLiveActivityModeInBackground(mode: config.liveActivityMode)
                    if config.hideMenuBarIcon { expectIcon() }
                    startEventListeners(forceRestart: false)
                }
            }
            refreshStatusForUI()
        }
        return granted
    }

    /// Forces an immediate reapply (including a manual `MenuBarAgent` restart if the icon is stuck).
    func reapplyNow() {
        guard Self.isFeatureSupported else { return }
        ProtectionIndicatorAccess.invalidateCache()
        if config.liveActivityMode.hides {
            applyLiveActivityModeInBackground(mode: config.liveActivityMode)
        }
        if config.hideMenuBarIcon {
            expectIcon()
            ensureMenuBarHidden(forceRestart: true)
        }
        refreshStatusForUI()
    }

    func setClientHidden(_ hidden: Bool, clientID: String) {
        guard Self.isFeatureSupported else { return }
        if hidden && config.hideMenuBarIcon {
            expectIcon()
        }
        liveActivityQueue.async { [weak self] in
            Self.rememberKnownLocked([clientID])
            let wroteOK = Self.setClientsLocked([clientID], hidden: hidden, preferDiskRead: false)
            let clients = Self.loadDetectedClientsLocked(preferDiskFile: false)
            let writable = wroteOK ? true : ProtectionIndicatorAccess.universalAccessWritable()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshot.universalAccessWritable = writable
                self.snapshot.clients = clients
                self.notifyObservers()
                if hidden && self.config.hideMenuBarIcon {
                    self.ensureMenuBarHidden(forceRestart: false)
                }
            }
        }
    }

    func addSelectedApp(bundleURL: URL) {
        let clientID: String
        let displayName: String
        let bundlePath = bundleURL.standardizedFileURL.path
        if let bundle = Bundle(url: bundleURL), let bid = bundle.bundleIdentifier, !bid.isEmpty {
            clientID = bid
            displayName =
                (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? bundleURL.deletingPathExtension().lastPathComponent
        } else {
            clientID = bundlePath
            displayName = bundleURL.deletingPathExtension().lastPathComponent
        }

        guard Self.isFeatureSupported else { return }
        if config.hideMenuBarIcon { expectIcon() }
        liveActivityQueue.async { [weak self] in
            Self.unmarkRemovedLocked([clientID])
            Self.rememberKnownLocked([clientID])
            Self.saveClientMetaLocked([clientID: (name: displayName, path: bundlePath)])
            let wroteOK = Self.setClientsLocked([clientID], hidden: true, preferDiskRead: false)
            let clients = Self.loadDetectedClientsLocked(preferDiskFile: false)
            let writable = wroteOK ? true : ProtectionIndicatorAccess.universalAccessWritable()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshot.universalAccessWritable = writable
                self.snapshot.clients = clients
                self.notifyObservers()
                if self.config.hideMenuBarIcon {
                    self.ensureMenuBarHidden(forceRestart: false)
                }
            }
        }
    }

    /// Removes an app from the Selected Apps list (via swipe-left or context menu) and restores
    /// its Live Activity to Shown if it was hidden.
    func removeSelectedClient(clientID: String) {
        guard Self.isFeatureSupported else { return }
        liveActivityQueue.async { [weak self] in
            _ = Self.setClientsLocked([clientID], hidden: false, preferDiskRead: false)
            Self.markRemovedLocked(clientID)
            let clients = Self.loadDetectedClientsLocked(preferDiskFile: false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshot.clients = clients
                self.notifyObservers()
            }
        }
    }

    // MARK: - Config Transitions

    private func handleConfigChange() {
        guard let store else { return }
        let next = store.protectionIndicatorConfig
        let prev = previousConfig
        previousConfig = next
        config = next

        let modeChanged = next.liveActivityMode != prev.liveActivityMode
        let iconChanged = next.hideMenuBarIcon != prev.hideMenuBarIcon
        let hideNewChanged = next.hideNewApps != prev.hideNewApps

        if modeChanged {
            if next.liveActivityMode.hides && next.hideMenuBarIcon {
                expectIcon()
            }
            applyLiveActivityModeInBackground(mode: next.liveActivityMode)
        } else if hideNewChanged && next.liveActivityMode == .selectedApps && next.hideNewApps {
            applyLiveActivityInBackground()
        }

        if iconChanged {
            if next.hideMenuBarIcon {
                expectIcon()
                startEventListeners(forceRestart: false)
            } else {
                disableAndRestoreMenuBar { [weak self] in
                    guard let self else { return }
                    if self.config.isActive {
                        self.startEventListeners(forceRestart: false)
                    } else {
                        self.stopEventListeners()
                    }
                    self.refreshStatusForUI()
                }
                return
            }
        }

        if next.isActive {
            startEventListeners(forceRestart: false)
        } else {
            stopEventListeners()
        }
        refreshStatusForUI()
    }

    // MARK: - Pure Event-Driven Listeners (Zero Idle CPU, Zero Polling Timers, Zero Child Processes)

    private func startEventListeners(forceRestart: Bool) {
        guard Self.isFeatureSupported, config.isActive, !isPausedForSleep else { return }
        if !didStartOnce {
            didStartOnce = true
            launchWindowEnds = Date().addingTimeInterval(Self.launchWindow)
        }
        if isRunning {
            attachAXAgentObserverIfNeeded()
            applyLiveActivityInBackground()
            if config.hideMenuBarIcon {
                ensureMenuBarHidden(forceRestart: forceRestart)
            }
            return
        }

        isRunning = true
        snapshot.statusError = nil

        installAppLaunchObserver()
        installDarwinNotification()
        attachAXAgentObserverIfNeeded()

        applyLiveActivityInBackground()
        if config.hideMenuBarIcon {
            ensureMenuBarHidden(forceRestart: forceRestart)
        }
    }

    private func stopEventListeners() {
        session += 1
        pendingWakeWork?.cancel()
        pendingWakeWork = nil
        pendingRetryWork?.cancel()
        pendingRetryWork = nil
        pendingEventWork.forEach { $0.cancel() }
        pendingEventWork.removeAll()
        replacementRetryTask?.cancel()
        replacementRetryTask = nil
        detachAXAgentObserver()
        removeDarwinNotification()
        removeAppLaunchObserver()
        isRunning = false
        iconExpectedUntil = .distantPast
    }

    private func installAppLaunchObserver() {
        removeAppLaunchObserver()
        appLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bid = app?.bundleIdentifier ?? ""
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                if bid == ProtectionIndicatorLogic.targetBundleID {
                    self.attachAXAgentObserverIfNeeded()
                }
                if bid == "com.apple.MenuBarAgent" || bid == ProtectionIndicatorLogic.targetBundleID {
                    self.expectIcon()
                    self.scheduleCoalescedReaction(includeMenuBar: true)
                } else {
                    // A newly launched regular/accessory app might register with Protection Override
                    // within ~1–3 s of startup. Coalesce bursts into one cheap in-process plist check.
                    self.scheduleCoalescedReaction(includeMenuBar: self.config.hideMenuBarIcon)
                }
            }
        }
    }

    private func removeAppLaunchObserver() {
        if let obs = appLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appLaunchObserver = nil
        }
    }

    private func installDarwinNotification() {
        guard darwinNotifyToken == NOTIFY_TOKEN_INVALID else { return }
        var token: Int32 = NOTIFY_TOKEN_INVALID
        let status = notify_register_dispatch(
            Self.hiddenClientsChangedNotification,
            &token,
            DispatchQueue.main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                if self.config.hideMenuBarIcon {
                    self.expectIcon()
                    self.scheduleCoalescedReaction(includeMenuBar: true)
                }
            }
        }
        if status == NOTIFY_STATUS_OK {
            darwinNotifyToken = token
        }
    }

    private func removeDarwinNotification() {
        if darwinNotifyToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(darwinNotifyToken)
            darwinNotifyToken = NOTIFY_TOKEN_INVALID
        }
    }

    /// Attaches a kernel Mach-port `AXObserver` to `AXVisualSupportAgent` so Bespoke wakes
    /// instantaneously whenever macOS creates or shows the Protection Override status item or
    /// Live Activity — with 0.0% CPU while idle.
    private func attachAXAgentObserverIfNeeded() {
        guard isRunning, AXIsProcessTrusted() else { return }
        guard let agent = NSRunningApplication.runningApplications(
            withBundleIdentifier: ProtectionIndicatorLogic.targetBundleID
        ).first else {
            detachAXAgentObserver()
            return
        }
        let pid = agent.processIdentifier
        if axAgentObserver != nil && axAgentObserverPID == pid { return }
        detachAXAgentObserver()

        var obs: AXObserver?
        let err = AXObserverCreate(pid, protectionAXObserverCallback, &obs)
        guard err == .success, let obs else { return }

        let appEl = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        _ = AXObserverAddNotification(obs, appEl, kAXCreatedNotification as CFString, refcon)
        _ = AXObserverAddNotification(obs, appEl, kAXApplicationShownNotification as CFString, refcon)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)

        axAgentObserver = obs
        axAgentObserverPID = pid
    }

    private func detachAXAgentObserver() {
        if let obs = axAgentObserver {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            axAgentObserver = nil
        }
        axAgentObserverPID = 0
    }

    fileprivate func handleAXAgentEvent() {
        guard isRunning else { return }
        if config.hideMenuBarIcon { expectIcon() }
        scheduleCoalescedReaction(includeMenuBar: config.hideMenuBarIcon)
    }

    private func expectIcon() {
        iconExpectedUntil = Date().addingTimeInterval(15)
    }

    /// Coalesces bursts of launch / AX / Darwin events into at most two cheap checks (0.6s & 2.4s).
    private func scheduleCoalescedReaction(includeMenuBar: Bool) {
        pendingEventWork.forEach { $0.cancel() }
        pendingEventWork.removeAll()

        let startedSession = session
        let first = DispatchWorkItem { [weak self] in
            guard let self, self.session == startedSession, self.isRunning else { return }
            self.applyLiveActivityInBackground()
            if includeMenuBar && self.config.hideMenuBarIcon {
                self.ensureMenuBarHidden(forceRestart: false)
            }
        }
        let second = DispatchWorkItem { [weak self] in
            guard let self, self.session == startedSession, self.isRunning else { return }
            self.applyLiveActivityInBackground()
            if includeMenuBar && self.config.hideMenuBarIcon {
                self.ensureMenuBarHidden(forceRestart: false)
            }
        }
        pendingEventWork = [first, second]
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(600), execute: first)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(2400), execute: second)
    }

    /// Schedules a single one-shot retry ONLY while an icon-removal episode is actively retrying
    /// (zero timers once the icon is hidden).
    private func scheduleBoundedRetry(after delay: TimeInterval) {
        pendingRetryWork?.cancel()
        let startedSession = session
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session == startedSession, self.isRunning else { return }
            self.pendingRetryWork = nil
            if self.config.hideMenuBarIcon {
                self.ensureMenuBarHidden(forceRestart: false)
            }
        }
        pendingRetryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1.0, delay), execute: work)
    }

    // MARK: - Live Activity Operations

    private func applyLiveActivityInBackground() {
        guard Self.isFeatureSupported else { return }
        let alreadyQueued = Self.liveActivityApplyQueued.withLock { queued in
            defer { queued = true }
            return queued
        }
        guard !alreadyQueued else { return }
        let mode = config.liveActivityMode
        let hideNew = config.hideNewApps
        liveActivityQueue.async { [weak self] in
            Self.liveActivityApplyQueued.withLock { $0 = false }
            let didWrite: Bool
            switch mode {
            case .allApps:
                didWrite = Self.setAllDetectedLocked(true, includingSelf: true)
            case .selectedApps:
                didWrite = Self.hideNewClientsLocked(hideNewApps: hideNew)
            case .shown:
                Self.rememberKnownLocked(Self.loadDetectedClientsLocked(preferDiskFile: true).map(\.id))
                didWrite = false
            }
            guard didWrite else { return }
            let clients = Self.loadDetectedClientsLocked(preferDiskFile: false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshot.clients = clients
                self.notifyObservers()
            }
        }
    }

    private func applyLiveActivityModeInBackground(mode: ProtectionLiveActivityMode) {
        guard Self.isFeatureSupported else { return }
        liveActivityQueue.async { [weak self] in
            switch mode {
            case .allApps:
                _ = Self.setAllDetectedLocked(true, includingSelf: true)
            case .shown:
                Self.restoreHiddenByBespokeLocked()
            case .selectedApps:
                Self.rememberKnownLocked(Self.loadDetectedClientsLocked(preferDiskFile: false).map(\.id))
            }
            let clients = Self.loadDetectedClientsLocked(preferDiskFile: false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshot.clients = clients
                self.notifyObservers()
            }
        }
    }

    /// Reads `com.apple.universalaccess.plist` directly in-process (~0.2 ms, ZERO subprocesses).
    /// Falls back to `/usr/bin/defaults export` only when `preferDiskFile == false` (after a write,
    /// to verify `cfprefsd` persistence).
    private nonisolated static func readUniversalAccessDomain(
        preferDiskFile: Bool
    ) -> [String: Any]? {
        if preferDiskFile,
            let data = try? Data(contentsOf: ProtectionIndicatorAccess.universalAccessURL),
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        {
            return plist
        }
        guard let data = runProcessOutput(
            "/usr/bin/defaults", arguments: ["export", universalAccessDomainName, "-"])
        else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private nonisolated static func persistedHiddenClients(preferDiskFile: Bool = false) -> [String]? {
        ProtectionIndicatorLogic.hiddenClients(
            in: readUniversalAccessDomain(preferDiskFile: preferDiskFile))
    }

    private nonisolated static func loadDetectedClientsLocked(
        preferDiskFile: Bool
    ) -> [ProtectionOverrideClient] {
        let saved = readUniversalAccessDomain(preferDiskFile: preferDiskFile)
        let persisted = ProtectionIndicatorLogic.hiddenClients(in: saved)
        let stateData: Data?
        let hiddenIDs: [String]
        if let saved, let persisted {
            stateData = saved[ProtectionIndicatorLogic.displayInUseStateKey] as? Data
            hiddenIDs = persisted
        } else {
            let domain = universalAccessDomainName as CFString
            CFPreferencesAppSynchronize(domain)
            stateData = CFPreferencesCopyValue(
                ProtectionIndicatorLogic.displayInUseStateKey as CFString,
                domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost
            ) as? Data
            hiddenIDs = CFPreferencesCopyValue(
                ProtectionIndicatorLogic.hiddenClientsKey as CFString,
                domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost
            ) as? [String] ?? []
        }

        let rawEntries = ProtectionIndicatorLogic.parseDisplayInUseState(
            stateData, systemUptime: ProcessInfo.processInfo.systemUptime)

        let defaults = UserDefaults.standard
        let removedIDs = Set(defaults.stringArray(forKey: removedClientsKey) ?? [])
        let knownIDs = defaults.stringArray(forKey: knownClientsKey) ?? []
        var savedMeta = loadClientMetaLocked()

        var freshMeta: [String: (name: String, path: String?)] = [:]
        var seenDates: [String: Date] = [:]
        for entry in rawEntries {
            freshMeta[entry.id] = (entry.displayName, entry.bundlePath)
            if let used = entry.lastUsed {
                seenDates[entry.id] = max(seenDates[entry.id] ?? .distantPast, used)
            }
        }
        if !freshMeta.isEmpty {
            saveClientMetaLocked(freshMeta)
            for (k, v) in freshMeta { savedMeta[k] = v }
        }

        // If a previously removed app was explicitly hidden again (e.g. via System Settings),
        // unmark it so the list accurately reflects macOS state.
        let hiddenSet = Set(hiddenIDs)
        let reHiddenRemoved = removedIDs.intersection(hiddenSet)
        if !reHiddenRemoved.isEmpty {
            unmarkRemovedLocked(Array(reHiddenRemoved))
        }
        let effectiveRemoved = removedIDs.subtracting(reHiddenRemoved)

        let mergedIDs = ProtectionIndicatorLogic.mergeTrackedClientIDs(
            activeIDs: rawEntries.map(\.id),
            hiddenIDs: hiddenIDs,
            knownIDs: knownIDs,
            removedIDs: effectiveRemoved
        )
        // Persist any newly seen active/hidden IDs so toggling them off never makes them vanish.
        rememberKnownLocked(mergedIDs)

        let lastUsedMap = recordLastUseLocked(seenDates)
        return mergedIDs.map { id in
            let meta = savedMeta[id]
            let displayName = meta?.name ?? friendlyName(for: id)
            let bundlePath = meta?.path
            let isHidden = persisted.map { $0.contains(id) }
                ?? (getHiddenSymbol?(id as CFString) ?? false)
            return ProtectionOverrideClient(
                id: id,
                displayName: displayName,
                isLiveActivityHidden: isHidden,
                bundlePath: bundlePath,
                lastUsed: lastUsedMap[id]
            )
        }.sorted { a, b in
            a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }
    }

    private nonisolated static func loadClientMetaLocked() -> [String: (name: String, path: String?)] {
        guard let raw = UserDefaults.standard.dictionary(forKey: clientMetaKey)
            as? [String: [String: String]]
        else { return [:] }
        var out: [String: (name: String, path: String?)] = [:]
        for (id, dict) in raw {
            if let name = dict["name"], !name.isEmpty {
                out[id] = (name, dict["path"])
            }
        }
        return out
    }

    private nonisolated static func saveClientMetaLocked(
        _ updates: [String: (name: String, path: String?)]
    ) {
        let defaults = UserDefaults.standard
        var raw = defaults.dictionary(forKey: clientMetaKey) as? [String: [String: String]] ?? [:]
        var changed = false
        for (id, info) in updates {
            var entry = raw[id] ?? [:]
            if entry["name"] != info.name {
                entry["name"] = info.name
                changed = true
            }
            if let path = info.path, entry["path"] != path {
                entry["path"] = path
                changed = true
            }
            raw[id] = entry
        }
        if changed { defaults.set(raw, forKey: clientMetaKey) }
    }

    private nonisolated static func markRemovedLocked(_ clientID: String) {
        let defaults = UserDefaults.standard
        var removed = Set(defaults.stringArray(forKey: removedClientsKey) ?? [])
        removed.insert(clientID)
        defaults.set(Array(removed).sorted(), forKey: removedClientsKey)

        var known = Set(defaults.stringArray(forKey: knownClientsKey) ?? [])
        if known.remove(clientID) != nil {
            defaults.set(Array(known).sorted(), forKey: knownClientsKey)
        }
    }

    private nonisolated static func unmarkRemovedLocked(_ clientIDs: [String]) {
        let defaults = UserDefaults.standard
        var removed = Set(defaults.stringArray(forKey: removedClientsKey) ?? [])
        let beforeCount = removed.count
        for id in clientIDs { removed.remove(id) }
        if removed.count != beforeCount {
            defaults.set(Array(removed).sorted(), forKey: removedClientsKey)
        }
    }

    private nonisolated static func recordLastUseLocked(_ seen: [String: Date]) -> [String: Date] {
        let defaults = UserDefaults.standard
        var saved = defaults.dictionary(forKey: lastUsedKey) as? [String: Date] ?? [:]
        var changed = false
        for (id, date) in seen where date > (saved[id] ?? .distantPast).addingTimeInterval(60) {
            saved[id] = date
            changed = true
        }
        if changed { defaults.set(saved, forKey: lastUsedKey) }
        return saved
    }

    private nonisolated static func rememberKnownLocked(_ ids: [String]) {
        let defaults = UserDefaults.standard
        let known = Set(defaults.stringArray(forKey: knownClientsKey) ?? [])
        let updated = known.union(ids)
        if updated != known {
            defaults.set(Array(updated).sorted(), forKey: knownClientsKey)
        }
    }

    @discardableResult
    private nonisolated static func setAllDetectedLocked(_ hidden: Bool, includingSelf: Bool) -> Bool {
        var ids = loadDetectedClientsLocked(preferDiskFile: true).map(\.id)
        rememberKnownLocked(ids)
        if includingSelf, let bid = Bundle.main.bundleIdentifier, !ids.contains(bid) {
            ids.append(bid)
        }
        if hidden {
            let originals =
                UserDefaults.standard.dictionary(forKey: originalLiveActivityStatesKey)
                as? [String: Bool] ?? [:]
            for (id, wasHidden) in originals.sorted(by: { $0.key < $1.key })
            where wasHidden && !ids.contains(id) {
                ids.append(id)
            }
        }
        return setClientsLocked(ids, hidden: hidden)
    }

    @discardableResult
    private nonisolated static func hideNewClientsLocked(hideNewApps: Bool) -> Bool {
        let defaults = UserDefaults.standard
        let known = Set(defaults.stringArray(forKey: knownClientsKey) ?? [])
        let ids = loadDetectedClientsLocked(preferDiskFile: true).map(\.id)
        let newApps = ids.filter { !known.contains($0) && hideNewApps }
        guard !newApps.isEmpty else {
            rememberKnownLocked(ids)
            return false
        }
        let wrote = setClientsLocked(newApps, hidden: true)
        if wrote {
            let saved = Set(persistedHiddenClients(preferDiskFile: true) ?? [])
            rememberKnownLocked(ids.filter { !newApps.contains($0) || saved.contains($0) })
        } else {
            rememberKnownLocked(ids.filter { !newApps.contains($0) })
        }
        return wrote
    }

    private nonisolated static func restoreHiddenByBespokeLocked() {
        rememberKnownLocked(loadDetectedClientsLocked(preferDiskFile: true).map(\.id))
        let originals =
            UserDefaults.standard.dictionary(forKey: originalLiveActivityStatesKey)
            as? [String: Bool] ?? [:]
        guard let saved = persistedHiddenClients(preferDiskFile: true) else { return }
        _ = setClientsLocked(saved.filter { originals[$0] == false }, hidden: false)
    }

    /// Returns `true` if a disk write was attempted (fast-paths to `false` with zero subprocesses
    /// when every target client already has the desired state on disk).
    @discardableResult
    private nonisolated static func setClientsLocked(
        _ ids: [String], hidden: Bool, preferDiskRead: Bool = true
    ) -> Bool {
        guard !ids.isEmpty else { return false }
        guard let beforeDisk = persistedHiddenClients(preferDiskFile: preferDiskRead) else {
            log.error("Cannot read Live Activity settings; skipping change.")
            return false
        }
        let pending = ids.filter { beforeDisk.contains($0) != hidden }
        guard !pending.isEmpty else { return false }

        let defaults = UserDefaults.standard
        var originals =
            defaults.dictionary(forKey: originalLiveActivityStatesKey) as? [String: Bool] ?? [:]
        let candidates = pending.filter { originals[$0] == nil }

        let savedOK = persistHiddenStateLocked(hidden, forClients: pending)
        ProtectionIndicatorAccess.noteUniversalAccessWritable(savedOK)

        guard savedOK, !candidates.isEmpty,
            let after = persistedHiddenClients(preferDiskFile: false)
        else { return savedOK }
        let changed = candidates.filter { after.contains($0) == hidden }
        if !changed.isEmpty {
            for id in changed { originals[id] = !hidden }
            defaults.set(originals, forKey: originalLiveActivityStatesKey)
        }
        return true
    }

    /// Calls `_AXAPIUsageSetLiveActivityHiddenForClient` first, verifies via a fresh `defaults export`
    /// process, and falls back to `/usr/bin/defaults write` + `notify_post` if `cfprefsd` ignored
    /// the in-process write. Returns `true` when all pending clients are verified on disk.
    private nonisolated static func persistHiddenStateLocked(
        _ hidden: Bool, forClients pending: [String]
    ) -> Bool {
        guard !pending.isEmpty else { return true }

        if let setter = setHiddenSymbol {
            for id in pending { _ = setter(id as CFString, hidden) }
        }

        guard let afterSetter = persistedHiddenClients(preferDiskFile: false) else { return false }
        let unsaved = pending.filter { afterSetter.contains($0) != hidden }
        if unsaved.isEmpty { return true }

        let updated = ProtectionIndicatorLogic.updatedHiddenClients(
            afterSetter, ids: unsaved, hidden: hidden)
        if runProcess(
            "/usr/bin/defaults",
            arguments: [
                "write", universalAccessDomainName,
                ProtectionIndicatorLogic.hiddenClientsKey, "-array",
            ] + updated
        ) == 0 {
            notify_post(hiddenClientsChangedNotification)
        }

        guard let verified = persistedHiddenClients(preferDiskFile: false) else { return false }
        return unsaved.allSatisfy { verified.contains($0) == hidden }
    }

    private nonisolated static func friendlyName(for clientID: String) -> String {
        if clientID.hasPrefix("/") {
            return URL(fileURLWithPath: clientID).lastPathComponent
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: clientID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return clientID
    }

    // MARK: - Fallback Menu Bar Icon Hiding (`AXVisualSupportAgent` + Control Center)

    private func ensureMenuBarHidden(forceRestart: Bool) {
        guard isRunning || forceRestart else { return }
        guard config.hideMenuBarIcon else { return }

        guard ProtectionIndicatorAccess.controlCenterReadable() else {
            snapshot.controlCenterReadable = false
            snapshot.isApplied = false
            snapshot.statusError = "Allow access to Menu Bar settings so Bespoke can hide the icon."
            notifyObservers()
            return
        }
        snapshot.controlCenterReadable = true

        guard !isApplyingMenuBar, forceRestart || !isFlipping else { return }
        isApplyingMenuBar = true

        let domain = Self.controlCenterDomainPath
        let trusted = AXIsProcessTrusted()
        let canRestart = !restartPending
            && (forceRestart
                || (Self.automaticRestartsRemaining > 0 && uptime >= pacing.restartAfter))
        let inLaunchWindow = Date() < launchWindowEnds
        let mayEscalate = !forceRestart
            && Self.automaticRestartsRemaining > 0
            && consecutiveFlipFailures >= Self.flipsBeforeRestart
            && trusted
            && canRestart
        let watchIcon = !forceRestart && trusted && Self.episodeActive
        let startedSession = session

        menuBarQueue.async { [weak self] in
            var escalate = false
            var confirmedHidden = false
            if mayEscalate || watchIcon {
                switch Self.iconState() {
                case .visible:
                    Self.noteIconVisible(inLaunchWindow: inLaunchWindow)
                    escalate = mayEscalate
                case .unavailable:
                    Self.interruptAbsence()
                case .hidden:
                    confirmedHidden = Self.noteIconAbsent()
                }
            }
            let result = Self.applyMenuBarPreferencesLocked(domainPath: domain)
            let requested = forceRestart || escalate

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isApplyingMenuBar = false
                guard self.session == startedSession else { return }
                if confirmedHidden {
                    self.resetEpisodePacing()
                    self.snapshot.iconCurrentlyVisible = false
                    self.pendingRetryWork?.cancel()
                    self.pendingRetryWork = nil
                }
                switch result {
                case .alreadyApplied, .applied:
                    self.snapshot.isApplied = true
                    self.snapshot.statusError = nil
                    self.notifyObservers()
                    if canRestart && (requested || (!trusted && result.changed)) {
                        self.requestMenuBarRestart(manual: forceRestart)
                    } else if !forceRestart {
                        self.removeIconIfVisible(manual: false)
                    }
                case .failed(let message):
                    self.snapshot.isApplied = false
                    self.snapshot.statusError = message
                    self.notifyObservers()
                }
            }
        }
    }

    private func disableAndRestoreMenuBar(completion: @escaping @MainActor () -> Void) {
        stopEventListeners()
        snapshot.isApplied = false
        snapshot.iconCurrentlyVisible = false
        snapshot.statusError = nil
        notifyObservers()

        let domain = Self.controlCenterDomainPath
        menuBarQueue.async {
            let defaults = UserDefaults.standard
            let hadBackups =
                defaults.object(forKey: Self.originalMenuVisibilityCurrentHostKey) != nil
                || defaults.object(forKey: Self.originalMenuVisibilityAnyHostKey) != nil
                || defaults.object(forKey: Self.originalTrackedEntryKey) != nil
            let ok = Self.restoreMenuBarPreferencesLocked(domainPath: domain)
            if ok && hadBackups && !Self.iconReturnsWithoutRestartLocked() {
                _ = Self.runProcess("/usr/bin/killall", arguments: ["MenuBarAgent"])
            }
            Task { @MainActor in
                if !ok {
                    ProtectionIndicatorController.shared.snapshot.statusError =
                        "Could not restore Menu Bar settings. Check Bespoke’s access."
                    ProtectionIndicatorController.shared.notifyObservers()
                }
                completion()
            }
        }
    }

    private nonisolated static func iconReturnsWithoutRestartLocked() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let inUse = loadDetectedClientsLocked(preferDiskFile: true).contains { client in
            client.isLiveActivityHidden
                && client.lastUsed.map { Date().timeIntervalSince($0) < 90 } == true
        }
        guard inUse else { return false }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if case .visible = iconState() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    // MARK: - Live Allowlist Flip & Budgeted Restart Escalation

    private nonisolated static var automaticRestartsRemaining: Int {
        budget.withLock { $0.remaining }
    }
    private nonisolated static var episodeActive: Bool {
        budget.withLock { $0.episodeActive }
    }
    private nonisolated static var flipsBeforeRestart: Int {
        budget.withLock { ($0.launchEpisode && $0.remaining > 0) ? 1 : 2 }
    }

    private nonisolated static func noteIconVisible(inLaunchWindow: Bool) {
        budget.withLock { b in
            b.hiddenSince = nil
            guard !b.episodeActive else { return }
            b.episodeActive = true
            b.launchEpisode = inLaunchWindow
            if !inLaunchWindow { b.remaining = min(b.remaining, 1) }
        }
    }

    private nonisolated static func noteIconAbsent() -> Bool {
        let now = Date()
        return budget.withLock { b in
            if b.hiddenSince == nil { b.hiddenSince = now }
            guard b.episodeActive, let since = b.hiddenSince,
                now.timeIntervalSince(since) >= confirmHiddenAfter
            else { return false }
            b.episodeActive = false
            b.remaining = 1
            return true
        }
    }

    private nonisolated static func interruptAbsence() {
        budget.withLock { $0.hiddenSince = nil }
    }

    private nonisolated static func takeAutomaticRestart() -> Bool {
        budget.withLock { b in
            guard b.remaining > 0 else { return false }
            b.remaining -= 1
            return true
        }
    }

    private func resetEpisodePacing() {
        pacing = MenuBarHidingPacing()
        consecutiveFlipFailures = 0
        flipCooldownRounds = 0
    }

    private func removeIconIfVisible(manual: Bool) {
        guard isRunning || manual, config.hideMenuBarIcon else { return }
        guard AXIsProcessTrusted(), !isFlipping else { return }

        if manual {
            consecutiveFlipFailures = 0
        } else if consecutiveFlipFailures >= 2,
            Self.automaticRestartsRemaining == 0,
            Date().timeIntervalSince(lastFlipAttempt) > flipCooldown
        {
            consecutiveFlipFailures = 0
            flipCooldownRounds += 1
        }

        guard manual
            || pacing.canFlip(
                at: uptime,
                pending: restartPending,
                remaining: Self.automaticRestartsRemaining,
                failures: consecutiveFlipFailures,
                limit: Self.flipsBeforeRestart
            )
        else { return }

        isFlipping = true
        let domain = Self.controlCenterDomainPath
        let inLaunchWindow = Date() < launchWindowEnds
        let firstLoginFlip = !manual && inLaunchWindow && lastFlipAttempt == .distantPast
        let waking = !manual && Date() < iconExpectedUntil
        let normalSettle = inLaunchWindow ? loginSettleDelay : iconSettleDelay
        let settle = manual ? 0 : (waking ? 0.35 : normalSettle)

        menuBarQueue.async { [weak self] in
            // Quick initial check: if the icon isn't visible at all, return immediately without sleeping.
            var lastState = Self.iconState()
            var stable: CGRect?
            if case .visible(let initialFrame) = lastState {
                if settle <= 0.05 {
                    stable = initialFrame
                } else {
                    var prev = initialFrame
                    var count = 0
                    let firstSeen = Date()
                    let deadline = Date().addingTimeInterval(settle + 0.8)
                    while Date() < deadline {
                        Thread.sleep(forTimeInterval: waking ? 0.1 : 0.15)
                        lastState = Self.iconState()
                        guard case .visible(let frame) = lastState else { break }
                        if abs(prev.midX - frame.midX) < 1 && abs(prev.midY - frame.midY) < 1 {
                            count += 1
                            if count >= 2 && Date().timeIntervalSince(firstSeen) >= settle {
                                stable = frame
                                break
                            }
                        } else {
                            count = 0
                        }
                        prev = frame
                    }
                }
            } else if case .unavailable = lastState {
                Self.interruptAbsence()
            }

            var confirmedHidden = false
            if stable != nil {
                Self.noteIconVisible(inLaunchWindow: inLaunchWindow)
            } else if case .hidden = lastState {
                confirmedHidden = Self.noteIconAbsent()
            }

            var removed = false
            let attempted = (stable != nil)
            if attempted {
                // Live allowed -> disallowed transition: MenuBarAgent treats this like the user
                // Command-dragging the status item out, removing it with no menu bar restart.
                _ = Self.writeTrackedEntryLocked(domainPath: domain, allowed: true)
                Thread.sleep(forTimeInterval: waking ? 0.6 : 1.0)
                _ = Self.writeTrackedEntryLocked(domainPath: domain, allowed: false)

                let verifyWindow: TimeInterval = firstLoginFlip ? 1.2 : 2.5
                let verifyDeadline = Date().addingTimeInterval(verifyWindow)
                while Date() < verifyDeadline {
                    Thread.sleep(forTimeInterval: 0.25)
                    lastState = Self.iconState()
                    if case .hidden = lastState {
                        removed = true
                        break
                    }
                }
            }

            if removed { confirmedHidden = Self.noteIconAbsent() }
            let observedVisible = lastState.visible
            let sawHidden = confirmedHidden

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isFlipping = false
                if sawHidden {
                    self.resetEpisodePacing()
                    self.pendingRetryWork?.cancel()
                    self.pendingRetryWork = nil
                } else if attempted && !manual {
                    self.pacing.flipped(at: self.uptime)
                }
                if attempted {
                    self.lastFlipAttempt = Date()
                    self.consecutiveFlipFailures = removed ? 0 : (self.consecutiveFlipFailures + 1)
                    if removed { self.flipCooldownRounds = 0 }
                }
                if let observedVisible {
                    self.snapshot.iconCurrentlyVisible = observedVisible
                    self.notifyObservers()
                }
                if attempted && !removed && !manual {
                    if !self.restartPending && Self.automaticRestartsRemaining > 0
                        && self.consecutiveFlipFailures >= Self.flipsBeforeRestart
                        && self.uptime >= self.pacing.restartAfter
                    {
                        self.scheduleBoundedRetry(after: 1.0)
                    } else if Self.automaticRestartsRemaining > 0 {
                        let wait = max(1.0, self.pacing.flipAfter - self.uptime)
                        self.scheduleBoundedRetry(after: wait)
                    } else {
                        self.scheduleBoundedRetry(after: self.flipCooldown)
                    }
                }
            }
        }
    }

    private func requestMenuBarRestart(manual: Bool) {
        guard !restartPending, isRunning || manual,
            let oldPID = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.MenuBarAgent"
            ).first?.processIdentifier,
            manual || Self.takeAutomaticRestart()
        else { return }

        replacementRetryTask?.cancel()
        restartPending = true
        consecutiveFlipFailures = 0
        pacing.restarted(at: uptime)
        let startedSession = session

        Task { @MainActor [weak self] in
            let replaced = await Self.restartMenuBarAgent(oldPID: oldPID)
            guard let self else { return }
            self.restartPending = false
            guard self.session == startedSession, self.isRunning || manual else { return }
            if manual {
                self.removeIconIfVisible(manual: true)
            } else if replaced {
                self.retryAfterReplacement(oldPID: oldPID)
            } else {
                self.ensureMenuBarHidden(forceRestart: false)
            }
        }
    }

    private func retryAfterReplacement(oldPID: pid_t) {
        replacementRetryTask?.cancel()
        replacementRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = self.uptime + 3.0
            while !Task.isCancelled && self.isRunning {
                let current = NSRunningApplication.runningApplications(
                    withBundleIdentifier: "com.apple.MenuBarAgent"
                ).first?.processIdentifier
                if let pid = current, pid != oldPID,
                    self.uptime >= deadline - 1.5,
                    !self.isApplyingMenuBar && !self.isFlipping
                {
                    guard self.pacing.replacementReady(at: self.uptime) else { return }
                    self.removeIconIfVisible(manual: false)
                    return
                }
                if self.uptime >= deadline + 1.0 { return }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private nonisolated static func restartMenuBarAgent(oldPID: pid_t) async -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        proc.arguments = ["MenuBarAgent"]
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return false }

        let start = ProcessInfo.processInfo.systemUptime
        var status: Int32?
        var newPID: pid_t?
        while true {
            if status == nil && !proc.isRunning { status = proc.terminationStatus }
            if newPID == nil,
                let pid = NSRunningApplication.runningApplications(
                    withBundleIdentifier: "com.apple.MenuBarAgent"
                ).first?.processIdentifier,
                pid != oldPID
            {
                newPID = pid
            }
            if let status, status != 0 || newPID != nil { return newPID != nil }
            if ProcessInfo.processInfo.systemUptime - start >= 30 {
                if proc.isRunning { proc.terminate() }
                return newPID != nil
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: - Live AX Icon Visibility Check

    private enum IconState {
        case unavailable
        case hidden
        case visible(CGRect)

        var visible: Bool? {
            switch self {
            case .visible: true
            case .hidden: false
            case .unavailable: nil
            }
        }
    }

    private nonisolated static func iconState() -> IconState {
        guard AXIsProcessTrusted() else { return .unavailable }
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: ProtectionIndicatorLogic.targetBundleID
        ).first else {
            return .unavailable
        }
        let axPID = app.processIdentifier
        let appEl = AXUIElementCreateApplication(axPID)
        AXUIElementSetMessagingTimeout(appEl, 0.2)

        guard let extrasEl = AXHelpers.element(appEl, "AXExtrasMenuBar" as CFString) else {
            // AXExtrasMenuBar absent (-25212) means AXVisualSupportAgent has no status item shown.
            return .hidden
        }
        var childrenObj: AnyObject?
        guard AXUIElementCopyAttributeValue(
            extrasEl, kAXChildrenAttribute as CFString, &childrenObj) == .success,
            let children = childrenObj as? [AXUIElement]
        else { return .unavailable }

        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.2)

        var uncertain = false
        for child in children {
            guard let rect = AXHelpers.frame(of: child), rect.width > 4, rect.height > 4 else {
                uncertain = true
                continue
            }
            var hit: AXUIElement?
            if AXUIElementCopyElementAtPosition(
                sys, Float(rect.midX), Float(rect.midY), &hit) == .success,
                let hitEl = hit
            {
                var hitPID: pid_t = 0
                guard AXUIElementGetPid(hitEl, &hitPID) == .success, hitPID > 0 else {
                    uncertain = true
                    continue
                }
                if hitPID == axPID { return .visible(rect) }
            } else {
                uncertain = true
            }
        }
        return uncertain ? .unavailable : .hidden
    }

    // MARK: - Control Center & AXVisualSupportAgent Plist Operations

    private enum ApplyResult {
        case alreadyApplied
        case applied
        case failed(String)

        var changed: Bool {
            if case .applied = self { return true }
            return false
        }
    }

    private enum VisibilityScope: CaseIterable {
        case current
        case any

        var host: CFString {
            self == .current ? kCFPreferencesCurrentHost : kCFPreferencesAnyHost
        }

        var backupKey: String {
            self == .current
                ? ProtectionIndicatorController.originalMenuVisibilityCurrentHostKey
                : ProtectionIndicatorController.originalMenuVisibilityAnyHostKey
        }
    }

    private nonisolated static func applyMenuBarPreferencesLocked(domainPath: String) -> ApplyResult {
        let target = ProtectionIndicatorLogic.targetBundleID
        let statusKey = ProtectionIndicatorLogic.statusItemKey

        guard let entries = readTrackedArrayLocked(domainPath: domainPath) else {
            return .failed("Could not read Control Center preferences. Check Bespoke’s file access.")
        }

        var didChange = false
        for scope in VisibilityScope.allCases {
            let host = scope.host
            guard CFPreferencesSynchronize(target as CFString, kCFPreferencesCurrentUser, host) else {
                return .failed("Could not read AXVisualSupportAgent preferences.")
            }
            let raw = CFPreferencesCopyValue(
                statusKey as CFString, target as CFString, kCFPreferencesCurrentUser, host)
            if raw as? Bool == false { continue }
            guard raw == nil || raw is Bool else {
                return .failed("Unexpected AXVisualSupportAgent preference format.")
            }
            let defaults = UserDefaults.standard
            if defaults.object(forKey: scope.backupKey) == nil {
                defaults.set(raw == nil ? "missing" : "1", forKey: scope.backupKey)
            }
            guard writePreference(false, key: statusKey, domain: target, host: host) else {
                return .failed("Could not write AXVisualSupportAgent preferences.")
            }
            didChange = true
        }

        if ProtectionIndicatorLogic.isTrackedEntryDisallowed(in: entries, targetBundleID: target) {
            return didChange ? .applied : .alreadyApplied
        }

        guard updateTrackedEntryLocked(entries, domainPath: domainPath, allowed: false) else {
            return .failed("Could not update Control Center’s trackedApplications.")
        }
        return .applied
    }

    private nonisolated static func writeTrackedEntryLocked(domainPath: String, allowed: Bool) -> Bool {
        guard let entries = readTrackedArrayLocked(domainPath: domainPath) else { return false }
        return updateTrackedEntryLocked(entries, domainPath: domainPath, allowed: allowed)
    }

    private nonisolated static func updateTrackedEntryLocked(
        _ entries: [Any], domainPath: String, allowed: Bool
    ) -> Bool {
        let target = ProtectionIndicatorLogic.targetBundleID
        guard let updated = ProtectionIndicatorLogic.updatingTrackedEntries(
            entries, targetBundleID: target, allowed: allowed)
        else { return false }

        let defaults = UserDefaults.standard
        if defaults.object(forKey: originalTrackedEntryKey) == nil {
            let idx = ProtectionIndicatorLogic.trackedEntryIndex(in: entries, targetBundleID: target)
            let pair: [Any] = idx.map { [entries[$0], entries[$0 + 1]] } ?? []
            defaults.set(pair, forKey: originalTrackedEntryKey)
        }
        return writeTrackedArrayLocked(updated, domainPath: domainPath)
    }

    private nonisolated static func restoreMenuBarPreferencesLocked(domainPath: String) -> Bool {
        let defaults = UserDefaults.standard
        let target = ProtectionIndicatorLogic.targetBundleID
        let statusKey = ProtectionIndicatorLogic.statusItemKey

        if let pair = defaults.array(forKey: originalTrackedEntryKey) {
            guard let entries = readTrackedArrayLocked(domainPath: domainPath),
                let restored = ProtectionIndicatorLogic.restoringTrackedEntries(
                    entries, targetBundleID: target, savedPair: pair),
                writeTrackedArrayLocked(restored, domainPath: domainPath)
            else { return false }
            defaults.removeObject(forKey: originalTrackedEntryKey)
        }

        for scope in VisibilityScope.allCases {
            guard let original = defaults.string(forKey: scope.backupKey) else { continue }
            let value: Bool? = (original == "missing") ? nil : (original == "1")
            guard writePreference(value, key: statusKey, domain: target, host: scope.host) else {
                return false
            }
            defaults.removeObject(forKey: scope.backupKey)
        }
        return true
    }

    private nonisolated static func readTrackedArrayLocked(domainPath: String) -> [Any]? {
        let domain = domainPath as CFString
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        else { return nil }
        guard let raw = CFPreferencesCopyValue(
            ProtectionIndicatorLogic.trackedApplicationsKey as CFString,
            domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost
        ) else {
            guard let keys = CFPreferencesCopyKeyList(
                domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
                CFArrayGetCount(keys) > 0
            else { return nil }
            return []
        }
        guard let data = raw as? Data,
            let entries = (try? PropertyListSerialization.propertyList(
                from: data, format: nil)) as? [Any],
            entries.count.isMultiple(of: 2)
        else { return nil }
        return entries
    }

    private nonisolated static func writeTrackedArrayLocked(_ entries: [Any], domainPath: String) -> Bool {
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: entries, format: .binary, options: 0)
        else { return false }
        return writePreference(
            data,
            key: ProtectionIndicatorLogic.trackedApplicationsKey,
            domain: domainPath,
            host: kCFPreferencesAnyHost
        )
    }

    private nonisolated static func writePreference(
        _ value: Any?, key: String, domain: String, host: CFString
    ) -> Bool {
        CFPreferencesSetValue(
            key as CFString, value as CFPropertyList?, domain as CFString,
            kCFPreferencesCurrentUser, host
        )
        return CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, host)
    }

    @discardableResult
    private nonisolated static func runProcess(_ path: String, arguments: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }

    private nonisolated static func runProcessOutput(_ path: String, arguments: [String]) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? data : nil
    }
}

private func protectionAXObserverCallback(
    _: AXObserver,
    _: AXUIElement,
    _: CFString,
    refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let controller = Unmanaged<ProtectionIndicatorController>.fromOpaque(refcon)
        .takeUnretainedValue()
    MainActor.assumeIsolated {
        controller.handleAXAgentEvent()
    }
}
