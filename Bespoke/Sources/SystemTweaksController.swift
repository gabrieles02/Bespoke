import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

private let kToolsKeyDownMask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
private let kToolsMouseMask: CGEventMask =
    (1 << CGEventType.leftMouseDown.rawValue)
    | (1 << CGEventType.leftMouseUp.rawValue)

private let kFinderBundleID = "com.apple.finder"

/// Thread-safe state shared between `SystemTweaksController` (`@MainActor`) and `UnifiedEventTap`.
private final class SystemTweaksTapState: @unchecked Sendable {
    private let lock = UnfairLock()
    private var config = ToolsConfig()
    private var frontmostIsFinder: Bool = false
    private var menuBarRects: [CGRect] = []
    private var cutState = FinderCutState()
    private var injectOptionOnNextMouseUp: Bool = false
    private var optionInjectedTimestamp: CFAbsoluteTime = 0

    func updateConfig(_ next: ToolsConfig) {
        lock.withLock {
            config = next
            if !next.finderCutPasteEnabled {
                cutState.clear()
            }
            if !next.soundMenuShowsInputDevices {
                injectOptionOnNextMouseUp = false
            }
        }
    }

    func setFrontmostIsFinder(_ isFinder: Bool) {
        lock.withLock { frontmostIsFinder = isFinder }
    }

    func setMenuBarRects(_ rects: [CGRect]) {
        lock.withLock { menuBarRects = rects }
    }

    func armFinderCut(changeCount: Int, itemCount: Int) {
        lock.withLock { cutState.arm(changeCount: changeCount, itemCount: itemCount) }
    }

    func clearFinderCut() {
        lock.withLock { cutState.clear() }
    }

    func handle(type: CGEventType, event: CGEvent) -> EventTapAction {
        if type == .leftMouseDown || type == .leftMouseUp {
            return handleMouse(type: type, event: event)
        }
        guard type == .keyDown else { return .pass }
        return handleKeyDown(event: event)
    }

    // MARK: - Keyboard Hot Path (~2 ns when no shortcut matches)

    private func handleKeyDown(event: CGEvent) -> EventTapAction {
        if event.getIntegerValueField(.eventSourceUserData) == RemapEngine.syntheticEventTag {
            return .pass
        }
        if ShortcutCaptureSession.isRecordingAnywhereAtomic {
            return .pass
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        let (cfg, isFinder, hasPendingCut) = lock.withLock {
            (config, frontmostIsFinder, cutState.isPending)
        }

        // 1. Global Tools hotkeys (non-autorepeat)
        if !isAutorepeat {
            if let sc = cfg.keepAwakeShortcut,
                ToolsKeyMatcher.matches(sc, keyCode: keyCode, flags: flags)
            {
                DispatchQueue.main.async {
                    KeepAwakeController.shared.toggle(showToast: true)
                }
                return .swallow
            }
            if let sc = cfg.cleaningModeShortcut,
                ToolsKeyMatcher.matches(sc, keyCode: keyCode, flags: flags)
            {
                DispatchQueue.main.async {
                    CleaningModeController.shared.toggle()
                }
                return .swallow
            }
            if let sc = cfg.muteMicShortcut,
                ToolsKeyMatcher.matches(sc, keyCode: keyCode, flags: flags)
            {
                DispatchQueue.main.async {
                    MicrophoneMuteController.shared.toggle(showToast: true)
                }
                return .swallow
            }
        }

        // 2. Prevent accidental quits (swallow ⌘Q, quit frontmost app on configured shortcut)
        let quitDecision = ToolsKeyMatcher.evaluateQuitKey(
            enabled: cfg.preventAccidentalQuit,
            quitShortcut: cfg.quitShortcut,
            keyCode: keyCode,
            flags: flags,
            isAutorepeat: isAutorepeat
        )
        switch quitDecision {
        case .pass:
            break
        case .blockPlainCmdQ:
            return .swallow
        case .triggerQuit:
            DispatchQueue.main.async {
                SystemTweaksController.shared.quitFrontmostApplication()
            }
            return .swallow
        }

        // 3. Finder Windows-style Cut & Paste (⌘X → ⌘C, then ⌘V → ⌥⌘V)
        if cfg.finderCutPasteEnabled && isFinder {
            let mods = ToolsKeyMatcher.normalizedModifiers(from: flags)
            if mods == .maskCommand && keyCode == kVK_ANSI_X {
                if isAutorepeat { return .swallow }
                if !Self.isFocusedElementTextInput() {
                    DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                        self?.performFinderCut()
                    }
                    return .swallow
                }
            } else if mods == .maskCommand && keyCode == kVK_ANSI_V && hasPendingCut {
                if !isAutorepeat && !Self.isFocusedElementTextInput() {
                    let currentChangeCount = NSPasteboard.general.changeCount
                    let shouldMove = lock.withLock {
                        cutState.consumeForPaste(currentChangeCount: currentChangeCount)
                    }
                    if shouldMove {
                        event.flags.insert(.maskAlternate)
                    }
                }
            }
        }

        return .pass
    }

    // MARK: - Mouse Hot Path (Sound Menu Bar Click Shows Input Devices)

    private func handleMouse(type: CGEventType, event: CGEvent) -> EventTapAction {
        if type == .leftMouseUp {
            let shouldInject = lock.withLock { () -> Bool in
                guard injectOptionOnNextMouseUp else { return false }
                injectOptionOnNextMouseUp = false
                return (CFAbsoluteTimeGetCurrent() - optionInjectedTimestamp) < 2.0
            }
            if shouldInject {
                event.flags.insert(.maskAlternate)
            }
            return .pass
        }

        // Fast-path: reject clicks with modifiers already held or outside every menu bar strip (~5 ns).
        let mods = ToolsKeyMatcher.normalizedModifiers(from: event.flags)
        guard mods.isEmpty else { return .pass }

        let pt = event.location
        let (enabled, rects) = lock.withLock { (config.soundMenuShowsInputDevices, menuBarRects) }
        guard enabled else { return .pass }
        guard rects.contains(where: { $0.contains(pt) }) else { return .pass }

        if Self.isSoundMenuBarItem(at: pt) {
            event.flags.insert(.maskAlternate)
            lock.withLock {
                injectOptionOnNextMouseUp = true
                optionInjectedTimestamp = CFAbsoluteTimeGetCurrent()
            }
        }
        return .pass
    }

    // MARK: - Finder Cut Helper

    private func performFinderCut() {
        let preCount = NSPasteboard.general.changeCount
        let copyShortcut = KeyShortcut(carbonKeyCode: kVK_ANSI_C, carbonModifiers: cmdKey)
        copyShortcut.postSynthesized(tag: RemapEngine.syntheticEventTag)

        // Wait briefly for Finder to finish populating NSPasteboard after ⌘C.
        var postCount = preCount
        for _ in 0..<6 {
            usleep(30_000)
            postCount = NSPasteboard.general.changeCount
            if postCount != preCount { break }
        }
        guard postCount != preCount else {
            clearFinderCut()
            return
        }

        let urls =
            (NSPasteboard.general.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL]) ?? []

        guard !urls.isEmpty else {
            clearFinderCut()
            return
        }

        armFinderCut(changeCount: postCount, itemCount: urls.count)
        let text = FinderCutState.toastText(forCount: urls.count)
        DispatchQueue.main.async {
            SystemToastHUD.shared.show(
                text: text,
                symbolName: "scissors",
                tint: .labelColor,
                duration: 1.25
            )
        }
    }

    // MARK: - Fast Timeout-Guarded AX Probes

    private static let textInputRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField",
    ]

    private static func isFocusedElementTextInput() -> Bool {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.04)
        guard let focused = AXHelpers.element(sys, kAXFocusedUIElementAttribute as CFString) else {
            return false
        }
        AXUIElementSetMessagingTimeout(focused, 0.04)
        if let role = AXHelpers.string(focused, kAXRoleAttribute as CFString) {
            if textInputRoles.contains(role) { return true }
            if role == "AXStaticText" {
                var editable: AnyObject?
                if AXUIElementCopyAttributeValue(focused, "AXEditable" as CFString, &editable)
                    == .success,
                    (editable as? Bool) == true
                {
                    return true
                }
            }
        }
        return false
    }

    private static func isSoundMenuBarItem(at cgPoint: CGPoint) -> Bool {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.04)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(cgPoint.x), Float(cgPoint.y), &hit)
            == .success,
            let element = hit
        else { return false }

        var candidates: [AXUIElement] = [element]
        AXUIElementSetMessagingTimeout(element, 0.04)
        if let parent = AXHelpers.element(element, kAXParentAttribute as CFString) {
            candidates.append(parent)
        }

        for candidate in candidates {
            AXUIElementSetMessagingTimeout(candidate, 0.04)
            var pid: pid_t = 0
            AXUIElementGetPid(candidate, &pid)
            let ownerBundle = pid > 0
                ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                : nil
            let role = AXHelpers.string(candidate, kAXRoleAttribute as CFString)
            let identifier = AXHelpers.string(candidate, "AXIdentifier" as CFString)
            let description = AXHelpers.string(candidate, kAXDescriptionAttribute as CFString)
            let title = AXHelpers.string(candidate, kAXTitleAttribute as CFString)

            if SoundMenuItemMatcher.isSoundMenuBarItem(
                ownerBundleID: ownerBundle,
                role: role,
                identifier: identifier,
                description: description,
                title: title
            ) {
                return true
            }
        }
        return false
    }
}

/// Manages Bespoke's lightweight event-driven system tweaks on the shared `UnifiedEventTap`:
/// - Global hotkeys for Keep Awake, Cleaning Mode, and Mute Microphone
/// - Prevent accidental quits (`⌘Q` → configurable shortcut, default `⌘⇧Q`)
/// - Remove Caps Lock activation delay (via IOKit HID)
/// - Finder Windows-style Cut & Paste (`⌘X` / `⌘V` + subtle toast, no sound)
/// - Sound menu bar click shows input devices
/// - Unminimize window on app switch
@MainActor
final class SystemTweaksController {
    static let shared = SystemTweaksController()

    private weak var store: SettingsStore?
    private let tapState = SystemTweaksTapState()
    private let unminimizeQueue = DispatchQueue(
        label: "com.bespoke.app.unminimize", qos: .utility)
    private var activateObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var isStarted = false

    private init() {}

    func start(store: SettingsStore) {
        self.store = store
        guard !isStarted else {
            apply()
            return
        }
        isStarted = true

        refreshMenuBarRects()
        tapState.setFrontmostIsFinder(
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == kFinderBundleID)

        activateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication
            else { return }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier ?? ""
            MainActor.assumeIsolated {
                self?.handleAppActivated(pid: pid, bundleID: bundleID)
            }
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshMenuBarRects()
            }
        }

        apply()
    }

    func apply(forceReapplyHID: Bool = false) {
        guard let store else { return }
        let cfg = store.toolsConfig
        tapState.updateConfig(cfg)
        HidutilKeyMapping.setCapsLockDelayRemoved(
            cfg.removeCapsLockDelay, forceApply: forceReapplyHID)

        var mask: CGEventMask = 0
        if cfg.needsKeyEventTap { mask |= kToolsKeyDownMask }
        if cfg.needsMouseEventTap { mask |= kToolsMouseMask }

        if mask != 0 && AccessibilityMonitor.shared.isTrusted {
            let state = self.tapState
            UnifiedEventTap.shared.setSlot(
                .tools,
                mask: mask,
                handler: { type, event in state.handle(type: type, event: event) }
            )
        } else {
            UnifiedEventTap.shared.removeSlot(.tools)
        }
    }

    func refresh() {
        refreshMenuBarRects()
        apply(forceReapplyHID: true)
    }

    func stop() {
        if let obs = activateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            activateObserver = nil
        }
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        UnifiedEventTap.shared.removeSlot(.tools)
        isStarted = false
    }

    fileprivate func quitFrontmostApplication() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let bid = app.bundleIdentifier ?? ""
        // Never attempt to terminate Finder, Dock, or system login processes.
        if bid == kFinderBundleID || bid == "com.apple.dock" || bid == "com.apple.loginwindow" {
            return
        }
        app.terminate()
    }

    // MARK: - App Activation (Finder State + Unminimize on App Switch)

    private func handleAppActivated(pid: pid_t, bundleID: String) {
        let isFinder = bundleID == kFinderBundleID
        tapState.setFrontmostIsFinder(isFinder)

        guard store?.toolsConfig.unminimizeOnAppSwitch == true,
            AccessibilityMonitor.shared.isTrusted
        else { return }

        if bundleID == "com.apple.dock" || bundleID == "com.apple.controlcenter" { return }

        unminimizeQueue.async {
            Self.unminimizeIfNoVisibleWindows(pid: pid)
        }
    }

    private nonisolated static func unminimizeIfNoVisibleWindows(pid: pid_t) {
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElem, 0.15)
        var rawWindows: AnyObject?
        guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &rawWindows)
            == .success,
            let windows = rawWindows as? [AXUIElement],
            !windows.isEmpty
        else { return }

        var firstMinimized: AXUIElement?
        var hasVisibleWindow = false

        for win in windows {
            AXUIElementSetMessagingTimeout(win, 0.10)
            let subrole = AXHelpers.string(win, kAXSubroleAttribute as CFString)
            if let subrole, subrole != "AXStandardWindow" && subrole != "AXDialog" {
                continue
            }
            var minObj: AnyObject?
            let isMinimized =
                (AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minObj)
                == .success) && ((minObj as? Bool) == true)
            if isMinimized {
                if firstMinimized == nil { firstMinimized = win }
            } else {
                hasVisibleWindow = true
                break
            }
        }

        if !hasVisibleWindow, let target = firstMinimized {
            _ = AXUIElementSetAttributeValue(
                target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        }
    }

    private func refreshMenuBarRects() {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let rects: [CGRect] = NSScreen.screens.map { screen in
            let cgTop = primaryMaxY - screen.frame.maxY
            let measuredBar = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
            // 44pt safely covers notched MacBooks (37-38pt), standard displays (24-25pt),
            // and auto-hiding menu bars while rejecting >95% of clicks outside the top bar.
            let barHeight = max(44, measuredBar)
            return CGRect(
                x: screen.frame.minX,
                y: cgTop,
                width: screen.frame.width,
                height: barHeight
            )
        }
        tapState.setMenuBarRects(rects)
    }
}
