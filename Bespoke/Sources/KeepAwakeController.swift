import AppKit
import IOKit
import IOKit.pwr_mgt
import LocalAuthentication

/// Native in-process Keep Awake using IOKit `IOPMAssertionCreateWithName` (zero child processes,
/// zero timers, automatic kernel cleanup if the process exits), plus an opt-in Touch-ID-gated
/// Closed-Lid Awake mode (`pmset -a disablesleep 1`) with automatic lid-open, battery, and
/// thermal safety cutoffs.
/// Shows a menu bar status icon *only* while active.
@MainActor
final class KeepAwakeController: NSObject {
    static let shared = KeepAwakeController()

    private weak var store: SettingsStore?
    private var assertionID: IOPMAssertionID = 0
    private var statusItem: NSStatusItem?
    private var observers: [UUID: () -> Void] = [:]

    private var closedLidLockPath: String?
    private var closedLidTimer: Timer?
    private var lastObservedLidClosed = false
    private var safetyEvaluator = ClosedLidSafetyEvaluator()
    private let authQueue = DispatchQueue(
        label: "com.bespoke.app.closed-lid-auth", qos: .userInitiated)

    private(set) var isActive: Bool = false
    private(set) var activeMode: KeepAwakeMode = .displayAndSystem
    private(set) var isClosedLidActive: Bool = false
    private(set) var isAuthenticatingClosedLid: Bool = false

    private override init() {
        super.init()
    }

    func start(store: SettingsStore) {
        self.store = store
        self.activeMode = store.toolsConfig.keepAwakeMode
    }

    func applyConfig(_ config: ToolsConfig) {
        if isClosedLidActive {
            // Keep closed-lid mode running; updated safety thresholds take effect on the next tick.
            updateStatusItemAppearance()
            notifyObservers()
            return
        }
        if isActive && activeMode != config.keepAwakeMode {
            setActive(true, mode: config.keepAwakeMode, showToast: false)
        } else if activeMode != config.keepAwakeMode {
            activeMode = config.keepAwakeMode
            notifyObservers()
        }
    }

    func setAllowDisplaySleep(_ allow: Bool) {
        let mode: KeepAwakeMode = allow ? .systemOnly : .displayAndSystem
        if let store {
            var next = store.toolsConfig
            next.allowDisplaySleep = allow
            store.setToolsConfig(next)
        } else {
            activeMode = mode
            if isActive && !isClosedLidActive {
                setActive(true, mode: mode, showToast: false)
            } else {
                notifyObservers()
            }
        }
    }

    func stop() {
        let wasClosedLid = isClosedLidActive
        releaseClosedLidLock(restoreImmediately: wasClosedLid, synchronous: true)
        stopClosedLidTimer()
        releaseAssertion()
        removeStatusItem()
        let wasAny = isActive || isClosedLidActive
        isActive = false
        isClosedLidActive = false
        isAuthenticatingClosedLid = false
        lastObservedLidClosed = false
        if wasAny {
            notifyObservers()
        }
    }

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    func toggle(showToast: Bool = false) {
        if isClosedLidActive {
            disableClosedLid(reason: nil, showToast: showToast)
            return
        }
        let desiredMode = store?.toolsConfig.keepAwakeMode ?? activeMode
        setActive(!isActive, mode: desiredMode, showToast: showToast)
    }

    func setActive(_ active: Bool, mode: KeepAwakeMode? = nil, showToast: Bool = false) {
        let targetMode = mode ?? store?.toolsConfig.keepAwakeMode ?? activeMode

        if !active {
            if isClosedLidActive {
                disableClosedLid(reason: nil, showToast: showToast)
                return
            }
            releaseAssertion()
            removeStatusItem()
            let changed = isActive
            isActive = false
            activeMode = targetMode
            if changed {
                notifyObservers()
                if showToast {
                    SystemToastHUD.shared.show(
                        text: "Keep Awake Off",
                        symbolName: "cup.and.saucer",
                        tint: .secondaryLabelColor
                    )
                }
            }
            return
        }

        // Switching from Closed-Lid Awake to standard Keep Awake restores normal lid sleep immediately.
        if isClosedLidActive {
            releaseClosedLidLock(restoreImmediately: true, synchronous: false)
            stopClosedLidTimer()
            isClosedLidActive = false
        }

        if isActive && activeMode == targetMode && assertionID != 0 {
            return
        }

        releaseAssertion()
        let assertionType: CFString =
            targetMode == .displayAndSystem
            ? (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString)
            : (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString)

        var newID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Bespoke Keep Awake (\(targetMode.title))" as CFString,
            &newID
        )
        guard result == kIOReturnSuccess else {
            NSLog("Bespoke: IOPMAssertionCreateWithName failed (%d)", result)
            isActive = false
            removeStatusItem()
            notifyObservers()
            return
        }

        assertionID = newID
        isActive = true
        activeMode = targetMode
        ensureStatusItem()
        updateStatusItemAppearance()
        notifyObservers()

        if showToast {
            SystemToastHUD.shared.show(
                text: "Keep Awake · \(targetMode.shortTitle)",
                symbolName: targetMode == .displayAndSystem ? "sun.max.fill" : "moon.zzz.fill",
                tint: .systemOrange
            )
        }
    }

    // MARK: - Closed-Lid Awake (Touch ID + Crash-Safe Watchdog + Thermal/Battery/Lid-Open Cutoffs)

    func requestClosedLidActivation(showToast: Bool = true) {
        guard !isClosedLidActive && !isAuthenticatingClosedLid else { return }

        let cfg = store?.toolsConfig ?? ToolsConfig()
        let needsOneTimeSetup = !Self.hasScopedSudoPermission()
        let shouldShowWarning = needsOneTimeSetup || !cfg.closedLidSkipWarning

        if shouldShowWarning {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Keep Mac awake with lid closed?"
            let lidLine =
                cfg.closedLidAutoDisableOnOpen
                ? "when the lid is reopened, "
                : ""
            let baseWarning =
                "Your Mac will stay awake even when closed on battery. Keeping a running laptop in a closed bag can trap heat and drain the battery.\n\nNormal sleep is restored automatically \(lidLine)if battery drops to \(cfg.closedLidMinBatteryPercent)%, or if CPU temperature reaches \(cfg.closedLidMaxCPUTempC)°C."
            if needsOneTimeSetup {
                alert.informativeText =
                    "\(baseWarning)\n\nTo set this up, macOS will ask for your administrator password once so Bespoke can control system sleep — this feature cannot work without that system permission. After setup, Bespoke will confirm with Touch ID each time."
            } else {
                alert.informativeText = baseWarning
            }
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don't show this warning again"
            alert.addButton(withTitle: needsOneTimeSetup ? "Continue" : "Enable")
            alert.addButton(withTitle: "Cancel")

            NSApp.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            guard response == .alertFirstButtonReturn else {
                notifyObservers()
                return
            }
            if alert.suppressionButton?.state == .on, let store {
                var next = store.toolsConfig
                if !next.closedLidSkipWarning {
                    next.closedLidSkipWarning = true
                    store.setToolsConfig(next)
                }
            }
        }

        guard let lockPath = createClosedLidLockFile() else {
            SystemToastHUD.shared.show(
                text: "Could not start Closed-Lid Awake",
                symbolName: "exclamationmark.triangle.fill",
                tint: .systemOrange
            )
            notifyObservers()
            return
        }

        isAuthenticatingClosedLid = true
        notifyObservers()

        let pid = ProcessInfo.processInfo.processIdentifier
        authQueue.async {
            let outcome: ClosedLidAuthOutcome
            if needsOneTimeSetup {
                outcome = Self.installScopedSudoAndEnableWithWatchdog(
                    lockPath: lockPath, ownerPID: pid)
            } else {
                let touchID = Self.authenticateWithTouchID()
                if touchID == .enabled {
                    outcome = Self.enableWithScopedSudoAndWatchdog(
                        lockPath: lockPath, ownerPID: pid)
                } else {
                    outcome = touchID
                }
            }
            DispatchQueue.main.async {
                self.finishClosedLidAuth(
                    outcome: outcome, lockPath: lockPath, showToast: showToast)
            }
        }
    }

    func disableClosedLid(reason: ClosedLidStopReason? = nil, showToast: Bool = false) {
        let wasActive = isClosedLidActive || isActive
        let wasClosedLid = isClosedLidActive
        releaseClosedLidLock(restoreImmediately: wasClosedLid, synchronous: false)
        stopClosedLidTimer()
        releaseAssertion()
        removeStatusItem()
        isClosedLidActive = false
        isActive = false
        lastObservedLidClosed = false
        safetyEvaluator.reset()
        notifyObservers()

        if let reason {
            SystemToastHUD.shared.show(
                text: reason.toastText,
                symbolName: "laptopcomputer",
                tint: .systemOrange,
                duration: 2.6
            )
        } else if showToast && wasActive {
            SystemToastHUD.shared.show(
                text: "Closed-Lid Awake Off",
                symbolName: "laptopcomputer",
                tint: .secondaryLabelColor
            )
        }
    }

    private enum ClosedLidAuthOutcome: Sendable {
        case enabled
        case cancelled
        case failed
    }

    private func finishClosedLidAuth(
        outcome: ClosedLidAuthOutcome,
        lockPath: String,
        showToast: Bool
    ) {
        isAuthenticatingClosedLid = false

        guard outcome == .enabled else {
            try? FileManager.default.removeItem(atPath: lockPath)
            notifyObservers()
            if outcome == .failed {
                SystemToastHUD.shared.show(
                    text: "Could not enable Closed-Lid Awake",
                    symbolName: "exclamationmark.triangle.fill",
                    tint: .systemOrange
                )
            }
            return
        }

        // Hold a system-only assertion so the internal display turns off cleanly when closed.
        releaseAssertion()
        var newID: IOPMAssertionID = 0
        if IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Bespoke Closed-Lid Keep Awake" as CFString,
            &newID
        ) == kIOReturnSuccess {
            assertionID = newID
        }

        closedLidLockPath = lockPath
        isClosedLidActive = true
        isActive = true
        activeMode = .systemOnly
        safetyEvaluator.reset()
        // Record initial clamshell state immediately in case it's already closed.
        let initiallyClosed = Self.isClamshellClosed()
        lastObservedLidClosed = initiallyClosed
        if initiallyClosed {
            _ = safetyEvaluator.evaluate(
                lidClosed: true,
                batteryPresent: false,
                batteryPercent: 100,
                externalConnected: true,
                cpuTempC: nil,
                batteryTempC: nil,
                disableOnLidOpen: false,
                minBatteryPercent: 0,
                maxCPUTempC: 999
            )
        }

        ensureStatusItem()
        updateStatusItemAppearance()
        startClosedLidTimer()
        notifyObservers()

        if showToast {
            SystemToastHUD.shared.show(
                text: "Closed-Lid Awake On",
                symbolName: "laptopcomputer",
                tint: .systemOrange
            )
        }
    }

    private func startClosedLidTimer() {
        stopClosedLidTimer()
        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkClosedLidSafety()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        closedLidTimer = timer
    }

    private func stopClosedLidTimer() {
        closedLidTimer?.invalidate()
        closedLidTimer = nil
    }

    private func checkClosedLidSafety() {
        guard isClosedLidActive else {
            stopClosedLidTimer()
            return
        }
        let lidClosed = Self.isClamshellClosed()
        let justClosedLid = lidClosed && !lastObservedLidClosed
        lastObservedLidClosed = lidClosed
        if justClosedLid && !Self.hasExternalDisplay() {
            authQueue.async {
                Self.sleepDisplayNow()
            }
        }
        let cfg = store?.toolsConfig ?? ToolsConfig()

        SystemTelemetry.shared.sampleClosedLidSafety { [weak self] sample in
            guard let self, self.isClosedLidActive else { return }
            if let reason = self.safetyEvaluator.evaluate(
                lidClosed: lidClosed,
                batteryPresent: sample.batteryPresent,
                batteryPercent: sample.batteryPercent,
                externalConnected: sample.externalConnected,
                cpuTempC: sample.cpuTempC,
                batteryTempC: sample.batteryTempC,
                disableOnLidOpen: cfg.closedLidAutoDisableOnOpen,
                minBatteryPercent: cfg.closedLidMinBatteryPercent,
                maxCPUTempC: cfg.closedLidMaxCPUTempC
            ) {
                self.disableClosedLid(reason: reason, showToast: true)
            }
        }
    }

    private func createClosedLidLockFile() -> String? {
        let fm = FileManager.default
        guard
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        let dir = caches.appendingPathComponent("com.bespoke.app", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("closed-lid-\(UUID().uuidString).lock")
            let created = fm.createFile(
                atPath: url.path,
                contents: Data("1\n".utf8),
                attributes: [.posixPermissions: 0o600]
            )
            return created ? url.path : nil
        } catch {
            return nil
        }
    }

    private func releaseClosedLidLock(restoreImmediately: Bool = false, synchronous: Bool = false) {
        if let path = closedLidLockPath {
            closedLidLockPath = nil
            try? FileManager.default.removeItem(atPath: path)
        }
        guard restoreImmediately else { return }
        if synchronous {
            if Self.hasScopedSudoPermission() {
                _ = Self.runScopedPMSet(disableSleep: false)
            }
        } else {
            authQueue.async {
                if Self.hasScopedSudoPermission() {
                    _ = Self.runScopedPMSet(disableSleep: false)
                }
            }
        }
    }

    // Filename in /etc/sudoers.d MUST NOT contain dots (sudo ignores files with '.').
    private nonisolated static let sudoersPath = "/private/etc/sudoers.d/bespoke-closed-lid"

    private nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func sudoersPrincipal() -> String {
        let user = NSUserName()
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        if !user.isEmpty, user.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
            return user
        }
        return "%admin"
    }

    private nonisolated static func hasScopedSudoPermission() -> Bool {
        guard FileManager.default.fileExists(atPath: sudoersPath) else { return false }
        return checkSudoAllowed(arguments: ["-a", "disablesleep", "1"])
            && checkSudoAllowed(arguments: ["-a", "disablesleep", "0"])
    }

    private nonisolated static func checkSudoAllowed(arguments: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", "-l", "--", "/usr/bin/pmset"] + arguments
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private nonisolated static func runScopedPMSet(disableSleep: Bool) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = [
            "-n", "--", "/usr/bin/pmset", "-a", "disablesleep", disableSleep ? "1" : "0",
        ]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Prompts with native macOS Touch ID (falling back to device password when unavailable)
    /// using a fresh `LAContext` with zero reuse window so every activation requires confirmation.
    private nonisolated static func authenticateWithTouchID() -> ClosedLidAuthOutcome {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        var canEvalError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &canEvalError) else {
            return .failed
        }
        final class OutcomeBox: @unchecked Sendable {
            var outcome: ClosedLidAuthOutcome = .failed
        }
        let box = OutcomeBox()
        let semaphore = DispatchSemaphore(value: 0)
        context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: "keep your Mac awake while the lid is closed"
        ) { success, error in
            if success {
                box.outcome = .enabled
            } else if let laError = error as? LAError,
                laError.code == .userCancel
                    || laError.code == .appCancel
                    || laError.code == .systemCancel
            {
                box.outcome = .cancelled
            } else {
                box.outcome = .failed
            }
            semaphore.signal()
        }
        semaphore.wait()
        return box.outcome
    }

    /// Fast Touch-ID-backed path once the scoped `/etc/sudoers.d/bespoke-closed-lid` rule is installed.
    private nonisolated static func enableWithScopedSudoAndWatchdog(
        lockPath: String,
        ownerPID: Int32
    ) -> ClosedLidAuthOutcome {
        guard runScopedPMSet(disableSleep: true) else {
            return .failed
        }

        let quotedLock = shellQuote(lockPath)
        let watchdog =
            "trap '/usr/bin/sudo -n -- /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1' EXIT INT TERM; "
            + "while [ -f \(quotedLock) ] && /bin/kill -0 \(ownerPID) 2>/dev/null; do /bin/sleep 1; done; "
            + "/usr/bin/sudo -n -- /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        proc.arguments = ["/bin/sh", "-c", watchdog]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()

        Thread.sleep(forTimeInterval: 0.08)
        return isSleepDisabledInPMSet() ? .enabled : .failed
    }

    /// One-time admin setup: installs a tightly scoped `/private/etc/sudoers.d/bespoke-closed-lid`
    /// rule (allowing ONLY `pmset -a disablesleep 1` and `pmset -a disablesleep 0`, validated via
    /// `visudo -cf`), enables `disablesleep 1` immediately, and detaches a crash-safe watchdog.
    private nonisolated static func installScopedSudoAndEnableWithWatchdog(
        lockPath: String,
        ownerPID: Int32
    ) -> ClosedLidAuthOutcome {
        let principal = sudoersPrincipal()
        let ruleLine =
            "\(principal) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
        let quotedRule = shellQuote(ruleLine)
        let quotedSudoers = shellQuote(sudoersPath)
        let quotedLock = shellQuote(lockPath)
        let watchdog =
            "trap '/usr/bin/pmset -a disablesleep 0' EXIT INT TERM; "
            + "while [ -f \(quotedLock) ] && /bin/kill -0 \(ownerPID) 2>/dev/null; do /bin/sleep 1; done; "
            + "/usr/bin/pmset -a disablesleep 0"
        let quotedWatchdog = shellQuote(watchdog)

        let installSudoers =
            "/bin/mkdir -p /private/etc/sudoers.d && "
            + "TMP=$(/usr/bin/mktemp /private/etc/sudoers.d/.bespoke-closed-lid.XXXXXX) && "
            + "printf '%s\\n' \(quotedRule) > \"$TMP\" && "
            + "/bin/chmod 0440 \"$TMP\" && "
            + "/usr/sbin/chown root:wheel \"$TMP\" && "
            + "if /usr/sbin/visudo -cf \"$TMP\" >/dev/null 2>&1; then "
            + "/bin/mv -f \"$TMP\" \(quotedSudoers); "
            + "else /bin/rm -f \"$TMP\"; fi"

        let shellCmd =
            "\(installSudoers); "
            + "/usr/bin/pmset -a disablesleep 1 && "
            + "/usr/bin/nohup /bin/sh -c \(quotedWatchdog) >/dev/null 2>&1 </dev/null &"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = [
            "-e", "on run argv",
            "-e",
            "do shell script (item 1 of argv) with administrator privileges with prompt \"Bespoke needs one-time administrator permission to control system sleep while the lid is closed.\"",
            "-e", "end run",
            "--", shellCmd,
        ]
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return .failed
        }

        if proc.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errStr = String(data: errData, encoding: .utf8) ?? ""
            if errStr.contains("-128") || errStr.localizedCaseInsensitiveContains("User canceled") {
                return .cancelled
            }
            NSLog("Bespoke: closed-lid auth failed (%d): %@", proc.terminationStatus, errStr)
            return .failed
        }

        // Confirm powerd reflects SleepDisabled = 1 after watchdog detaches.
        Thread.sleep(forTimeInterval: 0.15)
        return isSleepDisabledInPMSet() ? .enabled : .failed
    }

    private nonisolated static func isSleepDisabledInPMSet() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return true
        }
        let text = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("SleepDisabled") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, parts[1] == "1" {
                    return true
                }
            }
        }
        return false
    }

    /// Reads the live lid clamshell state directly from IOKit (`IOPMrootDomain`).
    nonisolated static func isClamshellClosed() -> Bool {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard
            let prop = IORegistryEntryCreateCFProperty(
                service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue()
        else { return false }
        return (prop as? Bool) ?? false
    }

    private nonisolated static func hasExternalDisplay() -> Bool {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return false }
        for id in ids.prefix(Int(count)) {
            if CGDisplayIsBuiltin(id) == 0 {
                return true
            }
        }
        return false
    }

    private nonisolated static func sleepDisplayNow() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["displaysleepnow"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    // MARK: - Lazy Menu Bar Icon (Only Present While Active)

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let allowSleep = (activeMode == .systemOnly)
        button.image = KeepAwakeGlyph.menuBarIcon(
            allowDisplaySleep: allowSleep, closedLid: isClosedLidActive)
        if isClosedLidActive {
            button.toolTip = "Keep Awake: Lid Closed (auto-off enabled)"
        } else {
            button.toolTip = "Keep Awake: \(activeMode.title)"
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let menu = NSMenu()

        let header = NSMenuItem(
            title: isClosedLidActive ? "Closed-Lid Awake Active" : "Keep Awake",
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)

        if isClosedLidActive {
            let cfg = store?.toolsConfig ?? ToolsConfig()
            var parts: [String] = []
            if cfg.closedLidAutoDisableOnOpen { parts.append("Lid open") }
            parts.append("\(cfg.closedLidMinBatteryPercent)%")
            parts.append("\(cfg.closedLidMaxCPUTempC)°C")
            let info = NSMenuItem(
                title: "Auto-off: " + parts.joined(separator: " · "),
                action: nil,
                keyEquivalent: ""
            )
            info.isEnabled = false
            menu.addItem(info)
            menu.addItem(.separator())
        }

        for mode in KeepAwakeMode.allCases {
            let item = NSMenuItem(
                title: mode.title,
                action: #selector(selectModeFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (!isClosedLidActive && activeMode == mode) ? .on : .off
            menu.addItem(item)
        }

        let closedLidItem = NSMenuItem(
            title: isClosedLidActive ? "Keep Awake with Lid Closed" : "Keep Awake with Lid Closed…",
            action: #selector(selectClosedLidFromMenu),
            keyEquivalent: ""
        )
        closedLidItem.target = self
        closedLidItem.state = isClosedLidActive ? .on : .off
        menu.addItem(closedLidItem)

        menu.addItem(.separator())

        let turnOff = NSMenuItem(
            title: "Turn Off",
            action: #selector(turnOffFromMenu),
            keyEquivalent: ""
        )
        turnOff.target = self
        menu.addItem(turnOff)

        statusItem?.menu = menu
        sender.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func selectModeFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let mode = KeepAwakeMode(rawValue: raw)
        else { return }
        if let store {
            var next = store.toolsConfig
            next.keepAwakeMode = mode
            store.setToolsConfig(next)
        }
        setActive(true, mode: mode, showToast: false)
    }

    @objc private func selectClosedLidFromMenu() {
        if isClosedLidActive {
            disableClosedLid(reason: nil, showToast: true)
        } else {
            requestClosedLidActivation(showToast: true)
        }
    }

    @objc private func turnOffFromMenu() {
        setActive(false, showToast: false)
    }

    private func notifyObservers() {
        for cb in observers.values { cb() }
    }
}

/// Pure CoreGraphics template icon combining a Mac display (or closed laptop) and a coffee mug:
/// - **Keep Display Awake**: solid lit display + coffee mug.
/// - **Allow Display to Sleep**: hollow dark display with crescent moon + coffee mug.
/// - **Closed-Lid Awake**: sleek closed laptop silhouette + coffee mug.
enum KeepAwakeGlyph {
    static func menuBarIcon(
        allowDisplaySleep: Bool,
        closedLid: Bool = false,
        size: NSSize = NSSize(width: 25, height: 16)
    ) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let sx = rect.width / 25.0
            let sy = rect.height / 16.0
            ctx.saveGState()
            ctx.scaleBy(x: sx, y: sy)

            let ink = NSColor.black.cgColor
            ctx.setFillColor(ink)
            ctx.setStrokeColor(ink)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            if closedLid {
                // Sleek closed MacBook clamshell (top lid + thin seam + base + tiny thumb notch)
                let lidRect = CGRect(x: 1.2, y: 6.4, width: 12.8, height: 2.3)
                ctx.addPath(
                    CGPath(roundedRect: lidRect, cornerWidth: 1.0, cornerHeight: 1.0, transform: nil))
                ctx.fillPath()

                let baseRect = CGRect(x: 0.8, y: 3.1, width: 13.6, height: 2.5)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.setFillColor(ink)
                ctx.addPath(
                    CGPath(roundedRect: baseRect, cornerWidth: 1.0, cornerHeight: 1.0, transform: nil))
                ctx.fillPath()
                // Tiny front thumb notch cutout on the top edge of the base
                ctx.setBlendMode(.destinationOut)
                let notch = CGRect(x: 6.1, y: 4.9, width: 3.0, height: 0.9)
                ctx.addPath(
                    CGPath(roundedRect: notch, cornerWidth: 0.45, cornerHeight: 0.45, transform: nil))
                ctx.fillPath()
                ctx.endTransparencyLayer()

                // Subtle closed-shield indicator arc above the lid
                ctx.setLineWidth(1.1)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: 4.6, y: 11.1))
                ctx.addQuadCurve(to: CGPoint(x: 10.6, y: 11.1), control: CGPoint(x: 7.6, y: 13.4))
                ctx.strokePath()
            } else {
                // 1. Display bezel + stand (left side)
                let screenRect = CGRect(x: 1.0, y: 4.8, width: 13.2, height: 9.4)
                let screenPath = CGPath(
                    roundedRect: screenRect, cornerWidth: 1.9, cornerHeight: 1.9, transform: nil)

                if allowDisplaySleep {
                    // Hollow screen outline (display allowed to sleep)
                    ctx.setLineWidth(1.35)
                    ctx.addPath(screenPath)
                    ctx.strokePath()

                    // Tiny crescent moon centered inside the dark display
                    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                    ctx.setFillColor(ink)
                    let moonCenter = CGPoint(x: screenRect.midX - 0.3, y: screenRect.midY)
                    ctx.addArc(
                        center: moonCenter, radius: 2.35, startAngle: 0, endAngle: .pi * 2,
                        clockwise: false)
                    ctx.fillPath()
                    ctx.setBlendMode(.destinationOut)
                    ctx.addArc(
                        center: CGPoint(x: moonCenter.x + 1.15, y: moonCenter.y + 0.65),
                        radius: 2.0, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                    ctx.fillPath()
                    ctx.endTransparencyLayer()
                } else {
                    // Solid lit screen (display kept awake)
                    ctx.addPath(screenPath)
                    ctx.fillPath()
                }

                // Stand neck & base
                let neck = CGRect(x: 6.65, y: 2.5, width: 1.9, height: 2.35)
                ctx.fill(neck)
                let base = CGRect(x: 4.1, y: 1.45, width: 7.0, height: 1.25)
                ctx.addPath(
                    CGPath(roundedRect: base, cornerWidth: 0.62, cornerHeight: 0.62, transform: nil))
                ctx.fillPath()
            }

            // 2. Coffee mug + handle + steam (right side)
            let mugRect = CGRect(x: 16.0, y: 1.7, width: 5.5, height: 6.5)
            let mugPath = CGMutablePath()
            let br: CGFloat = 1.6
            let tr: CGFloat = 0.6
            mugPath.move(to: CGPoint(x: mugRect.minX + tr, y: mugRect.maxY))
            mugPath.addLine(to: CGPoint(x: mugRect.maxX - tr, y: mugRect.maxY))
            mugPath.addArc(
                tangent1End: CGPoint(x: mugRect.maxX, y: mugRect.maxY),
                tangent2End: CGPoint(x: mugRect.maxX, y: mugRect.maxY - tr),
                radius: tr
            )
            mugPath.addLine(to: CGPoint(x: mugRect.maxX, y: mugRect.minY + br))
            mugPath.addArc(
                tangent1End: CGPoint(x: mugRect.maxX, y: mugRect.minY),
                tangent2End: CGPoint(x: mugRect.maxX - br, y: mugRect.minY),
                radius: br
            )
            mugPath.addLine(to: CGPoint(x: mugRect.minX + br, y: mugRect.minY))
            mugPath.addArc(
                tangent1End: CGPoint(x: mugRect.minX, y: mugRect.minY),
                tangent2End: CGPoint(x: mugRect.minX, y: mugRect.minY + br),
                radius: br
            )
            mugPath.addLine(to: CGPoint(x: mugRect.minX, y: mugRect.maxY - tr))
            mugPath.addArc(
                tangent1End: CGPoint(x: mugRect.minX, y: mugRect.maxY),
                tangent2End: CGPoint(x: mugRect.minX + tr, y: mugRect.maxY),
                radius: tr
            )
            mugPath.closeSubpath()
            ctx.addPath(mugPath)
            ctx.fillPath()

            // Mug handle
            ctx.setLineWidth(1.15)
            ctx.addArc(
                center: CGPoint(x: mugRect.maxX - 0.1, y: mugRect.midY + 0.3),
                radius: 1.65,
                startAngle: -.pi * 0.45,
                endAngle: .pi * 0.45,
                clockwise: false
            )
            ctx.strokePath()

            // Two subtle steam wisps above the mug
            ctx.setLineWidth(0.95)
            for xOff in [17.7, 19.8] as [CGFloat] {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: xOff, y: 9.7))
                ctx.addCurve(
                    to: CGPoint(x: xOff + 0.15, y: 13.4),
                    control1: CGPoint(x: xOff - 0.85, y: 10.9),
                    control2: CGPoint(x: xOff + 0.95, y: 12.1)
                )
                ctx.strokePath()
            }

            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }
}
