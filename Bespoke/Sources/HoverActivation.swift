import AppKit
@preconcurrency import ApplicationServices

private let hoverMouseMask: CGEventMask =
    (1 << CGEventType.mouseMoved.rawValue)
    | (1 << CGEventType.leftMouseDragged.rawValue)
    | (1 << CGEventType.rightMouseDragged.rawValue)
    | (1 << CGEventType.otherMouseDragged.rawValue)

/// Raises and focuses the window under the cursor after the configured delay.
///
/// Receives mouse movement straight from `UnifiedEventTap` off the main thread
/// (zero AppKit `NSEvent` monitors, zero 120 Hz main-thread wakeups) and runs
/// throttled AX hit-testing on a dedicated serial queue with short timeouts.
@MainActor
final class HoverActivation {
    private let store: SettingsStore
    private let worker = HoverWorker()
    private var observers: [NSObjectProtocol] = []

    init(store: SettingsStore) {
        self.store = store
        store.onHoverChange = { [weak self] in self?.apply() }
        apply()
    }

    func stop() {
        removeObservers()
        UnifiedEventTap.shared.removeSlot(.hover)
        worker.configure(enabled: false, delayMs: 100)
    }

    func cancelPending() {
        worker.cancelPending()
    }

    func apply() {
        let enabled = store.hoverActivationEnabled
        let delayMs = store.hoverActivationDelayMs
        let trusted = AccessibilityMonitor.shared.isTrusted
        let want = enabled && trusted
        worker.configure(enabled: want, delayMs: delayMs)

        if want {
            installObservers()
            let worker = self.worker
            UnifiedEventTap.shared.setSlot(
                .hover,
                mask: hoverMouseMask,
                handler: { type, event in
                    if type != .mouseMoved {
                        worker.cancelPending()
                        return .pass
                    }
                    if ShortcutCaptureSession.isRecordingAnywhereAtomic {
                        worker.cancelPending()
                        return .pass
                    }
                    worker.noteCursor(at: event.location)
                    return .pass
                },
                onDisabled: { worker.cancelPending() }
            )
        } else {
            removeObservers()
            UnifiedEventTap.shared.removeSlot(.hover)
        }
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let spaceObs = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.worker.invalidateFocusAndCancel() }
        }
        let appObs = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.worker.invalidateFocusedCache() }
        }
        observers = [spaceObs, appObs]
    }

    private func removeObservers() {
        guard !observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for obs in observers { center.removeObserver(obs) }
        observers.removeAll()
    }
}

// MARK: - Background AX Worker

private final class HoverWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.bespoke.app.hover", qos: .userInteractive)
    private let systemWide: AXUIElement
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    private var enabled = false
    private var delayMs = 100
    private let stateLock = UnfairLock()
    private var _enabled = false
    private var _latestPoint = CGPoint.zero
    private var _probeScheduled = false
    private var _hasPending = false
    private var _nextAllowedProbeTime: CFAbsoluteTime = 0

    private var lastPoint = CGPoint.zero
    private var pendingRaise: DispatchWorkItem?
    private var pendingTarget: Target?

    /// Cached focused window (invalidated immediately on app-activation & Space-change).
    private var cachedFocused: Target?
    private var cachedFocusedTime: CFAbsoluteTime = 0
    /// Caches the most recent desktop / contained-background window so moving inside it skips 28 Hz AX IPC.
    private var lastSkippedWindowID: CGWindowID = 0
    private var lastSkippedWindowTime: CFAbsoluteTime = 0

    private static let minProbeInterval: CFAbsoluteTime = 0.035  // ~28 Hz max
    private static let focusedCacheTTL: CFAbsoluteTime = 12.0
    private static let skippedWindowTTL: CFAbsoluteTime = 1.5
    private static let popUpMenuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
    private static let chromeOwners: Set<String> = [
        "Dock", "Window Server", "WindowManager", "Control Center", "Control Centre",
        "Notification Center", "Notification Centre", "SystemUIServer",
        "Spotlight", "Text Input Menu", "Control Strip",
    ]

    init() {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.15)
        self.systemWide = sys
    }

    func configure(enabled: Bool, delayMs: Int) {
        stateLock.withLock { _enabled = enabled }
        queue.async { [self] in
            self.enabled = enabled
            self.delayMs = delayMs
            if !enabled { cancelPendingLocked() }
        }
    }

    func cancelPending() {
        let has = stateLock.withLock { _hasPending }
        guard has else { return }
        queue.async { [self] in cancelPendingLocked() }
    }

    func invalidateFocusedCache() {
        queue.async { [self] in
            cachedFocused = nil
            cachedFocusedTime = 0
            lastSkippedWindowID = 0
            lastSkippedWindowTime = 0
        }
    }

    func invalidateFocusAndCancel() {
        queue.async { [self] in
            cachedFocused = nil
            cachedFocusedTime = 0
            lastSkippedWindowID = 0
            lastSkippedWindowTime = 0
            cancelPendingLocked()
        }
    }

    /// Zero-dispatch fast-path on the 120–1000 Hz `UnifiedEventTap` thread:
    /// stores the latest cursor coordinate under `stateLock` and schedules at most one
    /// direct `queue.async` / `queue.asyncAfter` (no double-dispatching) at <= 28 Hz.
    func noteCursor(at point: CGPoint) {
        let now = CFAbsoluteTimeGetCurrent()
        let delay: CFAbsoluteTime? = stateLock.withLock {
            guard _enabled else { return nil }
            _latestPoint = point
            if _probeScheduled { return nil }
            _probeScheduled = true
            return max(0, _nextAllowedProbeTime - now)
        }
        guard let delay else { return }
        if delay <= 0.001 {
            queue.async { [self] in
                self.runScheduledProbe()
            }
        } else {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.runScheduledProbe()
            }
        }
    }

    private func runScheduledProbe() {
        let nextTime = CFAbsoluteTimeGetCurrent() + Self.minProbeInterval
        stateLock.withLock {
            _probeScheduled = false
            _nextAllowedProbeTime = nextTime
        }
        probeLocked()
    }

    private func cancelPendingLocked() {
        pendingRaise?.cancel()
        pendingRaise = nil
        pendingTarget = nil
        stateLock.withLock { _hasPending = false }
    }

    private static func anyMouseButtonPressed() -> Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
            || CGEventSource.buttonState(.combinedSessionState, button: .center)
    }

    private func probeLocked() {
        guard enabled else {
            cancelPendingLocked()
            return
        }
        if ShortcutCaptureSession.isRecordingAnywhereAtomic || Self.anyMouseButtonPressed() {
            cancelPendingLocked()
            return
        }

        let rawPoint = stateLock.withLock { _latestPoint }
        let dx = rawPoint.x - lastPoint.x
        let dy = rawPoint.y - lastPoint.y
        // Ignore sub-2pt micro-jitter so resting hand tremor never hammers WindowServer/AX.
        if (dx * dx + dy * dy) < 4.0 && lastPoint != .zero {
            return
        }
        var point = rawPoint
        if abs(dx) > 0.5 { point.x += dx > 0 ? 3 : -3 }
        if abs(dy) > 0.5 { point.y += dy > 0 ? 3 : -3 }
        lastPoint = rawPoint

        // Single CF-level CGWindowList inspection: checks for open menus, Bespoke's own Settings
        // window, desktop/background skip cache, and fast-path hit on the already-focused window.
        let topWindowID: CGWindowID
        switch inspectWindowStack(at: point, rawPoint: rawPoint) {
        case .blockedByMenu:
            cancelPendingLocked()
            return
        case .ownWindow(let wid, let bounds):
            scheduleOwnWindowLocked(windowID: wid, bounds: bounds)
            return
        case .alreadyFocusedTopmost, .noNormalWindow:
            cancelPendingLocked()
            return
        case .other(let wid):
            if wid != 0 && wid == lastSkippedWindowID
                && (CFAbsoluteTimeGetCurrent() - lastSkippedWindowTime) < Self.skippedWindowTTL
            {
                cancelPendingLocked()
                return
            }
            topWindowID = wid
        }

        guard let resolved = resolveTarget(at: point) else {
            if topWindowID != 0 {
                lastSkippedWindowID = topWindowID
                lastSkippedWindowTime = CFAbsoluteTimeGetCurrent()
            }
            cancelPendingLocked()
            return
        }
        if resolved.target.pid == selfPID {
            cancelPendingLocked()
            return
        }
        if isBarelyOnScreen(resolved.target.bounds, at: point) {
            cancelPendingLocked()
            return
        }

        if let focused = focusedTargetCached() {
            if focused.sameWindow(as: resolved.target) {
                cancelPendingLocked()
                return
            }
            if contained(focused.bounds, in: resolved.target.bounds) {
                lastSkippedWindowID = topWindowID != 0 ? topWindowID : resolved.target.windowID
                lastSkippedWindowTime = CFAbsoluteTimeGetCurrent()
                cancelPendingLocked()
                return
            }
        }

        lastSkippedWindowID = 0
        scheduleLocked(resolved.target, window: resolved.window)
    }

    private enum StackInspection {
        case blockedByMenu
        case ownWindow(CGWindowID, CGRect)
        case alreadyFocusedTopmost
        case noNormalWindow
        case other(CGWindowID)
    }

    private static func cfInt(_ dict: CFDictionary, _ key: CFString) -> Int? {
        guard let raw = CFDictionaryGetValue(dict, Unmanaged.passUnretained(key).toOpaque()) else {
            return nil
        }
        let cfNum = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
        guard CFGetTypeID(cfNum) == CFNumberGetTypeID() else { return nil }
        var val = 0
        return CFNumberGetValue(unsafeBitCast(cfNum, to: CFNumber.self), .intType, &val) ? val : nil
    }

    private static func cfDouble(_ dict: CFDictionary, _ key: CFString) -> Double? {
        guard let raw = CFDictionaryGetValue(dict, Unmanaged.passUnretained(key).toOpaque()) else {
            return nil
        }
        let cfNum = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
        guard CFGetTypeID(cfNum) == CFNumberGetTypeID() else { return nil }
        var val = 0.0
        return CFNumberGetValue(unsafeBitCast(cfNum, to: CFNumber.self), .doubleType, &val) ? val : nil
    }

    private static func cfString(_ dict: CFDictionary, _ key: CFString) -> String? {
        guard let raw = CFDictionaryGetValue(dict, Unmanaged.passUnretained(key).toOpaque()) else {
            return nil
        }
        let cfObj = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
        guard CFGetTypeID(cfObj) == CFStringGetTypeID() else { return nil }
        return unsafeBitCast(cfObj, to: CFString.self) as String
    }

    private static func cfBounds(_ dict: CFDictionary) -> CGRect? {
        guard let raw = CFDictionaryGetValue(dict, Unmanaged.passUnretained(kCGWindowBounds).toOpaque()) else {
            return nil
        }
        let cfObj = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
        guard CFGetTypeID(cfObj) == CFDictionaryGetTypeID() else { return nil }
        return CGRect(dictionaryRepresentation: unsafeBitCast(cfObj, to: CFDictionary.self))
    }

    private func inspectWindowStack(at point: CGPoint, rawPoint: CGPoint) -> StackInspection {
        guard
            let cfList = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        else { return .other(0) }

        let count = CFArrayGetCount(cfList)
        var topmostLayer0: (pid: pid_t, wid: CGWindowID, bounds: CGRect)?

        for i in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(cfList, i) else { continue }
            let info = unsafeBitCast(ptr, to: CFDictionary.self)
            guard let layer = Self.cfInt(info, kCGWindowLayer) else { continue }
            let isMenuLayer = (layer >= Self.popUpMenuLevel && layer <= Self.popUpMenuLevel + 2)
            guard isMenuLayer || layer == 0 else { continue }
            if let alpha = Self.cfDouble(info, kCGWindowAlpha), alpha < 0.05 { continue }
            guard let bounds = Self.cfBounds(info), bounds.width >= 20, bounds.height >= 20 else {
                continue
            }

            if isMenuLayer {
                return .blockedByMenu
            }

            if bounds.contains(point) {
                if let owner = Self.cfString(info, kCGWindowOwnerName),
                    Self.chromeOwners.contains(owner)
                {
                    continue
                }
                if let pidVal = Self.cfInt(info, kCGWindowOwnerPID) {
                    let wid = CGWindowID(Self.cfInt(info, kCGWindowNumber) ?? 0)
                    topmostLayer0 = (pid_t(pidVal), wid, bounds)
                    break  // list is front-to-back; no popup menu can exist behind layer 0
                }
            }
        }

        guard let top = topmostLayer0 else {
            return .noNormalWindow
        }

        if let focused = cachedFocused,
            (CFAbsoluteTimeGetCurrent() - cachedFocusedTime) < Self.focusedCacheTTL,
            focused.pid == top.pid,
            top.wid != 0,
            focused.windowID == top.wid
        {
            return .alreadyFocusedTopmost
        }
        if top.pid == selfPID {
            if top.bounds.contains(rawPoint) {
                return .ownWindow(top.wid, top.bounds)
            }
            return .blockedByMenu  // nudged point clipped our own window edge
        }
        return .other(top.wid)
    }

    private func scheduleOwnWindowLocked(windowID: CGWindowID, bounds: CGRect) {
        let target = Target(pid: selfPID, windowID: windowID, bounds: bounds)
        if let pending = pendingTarget, pending.sameWindow(as: target) { return }
        cancelPendingLocked()
        pendingTarget = target
        stateLock.withLock { _hasPending = true }
        let capturedDelay = delayMs
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRaise = nil
            self.pendingTarget = nil
            self.stateLock.withLock { self._hasPending = false }
            guard self.enabled else { return }
            if ShortcutCaptureSession.isRecordingAnywhereAtomic || Self.anyMouseButtonPressed() {
                return
            }
            // Cache own window as focused so moving inside Bespoke Settings doesn't re-wake main every 35 ms.
            self.cachedFocused = target
            self.cachedFocusedTime = CFAbsoluteTimeGetCurrent()
            DispatchQueue.main.async {
                let targetNum = Int(windowID)
                guard let nsWin = NSApp.windows.first(where: {
                    $0.isVisible && $0.windowNumber > 0 && $0.windowNumber == targetNum
                }) else { return }
                guard !(nsWin.isKeyWindow && NSApp.isActive) else { return }
                nsWin.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        pendingRaise = work
        if capturedDelay <= 0 {
            queue.async(execute: work)
        } else {
            queue.asyncAfter(deadline: .now() + .milliseconds(capturedDelay), execute: work)
        }
    }

    private func scheduleLocked(_ target: Target, window: AXUIElement?) {
        if let pending = pendingTarget, pending.sameWindow(as: target) { return }
        cancelPendingLocked()
        pendingTarget = target
        stateLock.withLock { _hasPending = true }
        let capturedDelay = delayMs
        let work = DispatchWorkItem { [weak self] in
            self?.raiseLocked(window, target: target)
        }
        pendingRaise = work
        if capturedDelay <= 0 {
            queue.async(execute: work)
        } else {
            queue.asyncAfter(deadline: .now() + .milliseconds(capturedDelay), execute: work)
        }
    }

    private func raiseLocked(_ window: AXUIElement?, target: Target) {
        pendingRaise = nil
        pendingTarget = nil
        stateLock.withLock { _hasPending = false }
        guard enabled, target.pid != selfPID else { return }
        if ShortcutCaptureSession.isRecordingAnywhereAtomic || Self.anyMouseButtonPressed() {
            return
        }
        guard let currentLoc = CGEvent(source: nil)?.location,
            target.bounds.insetBy(dx: -4, dy: -4).contains(currentLoc)
        else { return }

        if let window {
            AXUIElementSetMessagingTimeout(window, 0.2)
            if let current = makeTarget(from: window), !current.sameWindow(as: target) { return }
            _ = AXUIElementSetAttributeValue(
                window, kAXMainAttribute as CFString, kCFBooleanTrue)
            let raised = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            guard raised == .success || raised == .actionUnsupported else { return }
        }
        cachedFocused = target
        cachedFocusedTime = CFAbsoluteTimeGetCurrent()
        let pid = target.pid
        DispatchQueue.main.async {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
    }

    // MARK: - Hit testing

    private struct Resolved {
        var target: Target
        var window: AXUIElement?
    }

    private func resolveTarget(at point: CGPoint) -> Resolved? {
        var element: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(
            systemWide, Float(point.x), Float(point.y), &element)
        if let element, let window = walkToWindow(element, depth: 0) {
            guard !isDesktopWindow(window), let target = makeTarget(from: window) else {
                return nil
            }
            return Resolved(target: target, window: window)
        }
        switch error {
        case .success, .attributeUnsupported, .failure, .apiDisabled:
            return nil
        default:
            return fallbackTarget(at: point)
        }
    }

    private func walkToWindow(_ element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 20 else { return nil }
        let role = AXHelpers.string(element, kAXRoleAttribute as CFString)
        if role == (kAXDockItemRole as String)
            || role == (kAXMenuRole as String)
            || role == (kAXMenuItemRole as String)
            || role == (kAXMenuBarRole as String)
            || role == (kAXMenuBarItemRole as String)
        {
            return nil
        }
        if role == (kAXScrollAreaRole as String),
            AXHelpers.string(element, kAXSubroleAttribute as CFString) == "AXDesktop"
        {
            return nil
        }
        if role == (kAXWindowRole as String)
            || role == (kAXSheetRole as String)
            || role == (kAXDrawerRole as String)
        {
            return element
        }
        if let parent = AXHelpers.element(element, kAXParentAttribute as CFString),
            let window = walkToWindow(parent, depth: depth + 1)
        {
            return window
        }
        return AXHelpers.element(element, kAXWindowAttribute as CFString)
    }

    private func fallbackTarget(at point: CGPoint) -> Resolved? {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0 else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            if let owner = info[kCGWindowOwnerName as String] as? String,
                Self.chromeOwners.contains(owner)
            {
                continue
            }
            guard
                let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                bounds.width >= 20, bounds.height >= 20,
                bounds.contains(point),
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                pid != selfPID
            else { continue }

            let cgWindowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            var windowsObj: AnyObject?
            if AXUIElementCopyAttributeValue(
                app, kAXWindowsAttribute as CFString, &windowsObj) == .success,
                let windows = windowsObj as? [AXUIElement]
            {
                if cgWindowID != 0,
                    let matched = windows.first(where: { AXHelpers.windowID(of: $0) == cgWindowID }),
                    let target = makeTarget(from: matched)
                {
                    return Resolved(target: target, window: matched)
                }
                for window in windows {
                    guard let frame = AXHelpers.frame(of: window) else { continue }
                    if abs(frame.origin.x - bounds.origin.x) < 8,
                        abs(frame.origin.y - bounds.origin.y) < 8,
                        abs(frame.width - bounds.width) < 16,
                        abs(frame.height - bounds.height) < 16,
                        let target = makeTarget(from: window)
                    {
                        return Resolved(target: target, window: window)
                    }
                }
            }
            return Resolved(
                target: Target(pid: pid, windowID: cgWindowID, bounds: bounds), window: nil)
        }
        return nil
    }

    private func focusedTargetCached() -> Target? {
        let now = CFAbsoluteTimeGetCurrent()
        if let cached = cachedFocused, (now - cachedFocusedTime) < Self.focusedCacheTTL {
            return cached
        }
        guard let app = AXHelpers.element(systemWide, kAXFocusedApplicationAttribute as CFString)
        else { return nil }
        var focusedPID: pid_t = 0
        if AXUIElementGetPid(app, &focusedPID) == .success, focusedPID == selfPID {
            return nil
        }
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let window = AXHelpers.element(app, kAXFocusedWindowAttribute as CFString),
            let target = makeTarget(from: window)
        else { return nil }
        cachedFocused = target
        cachedFocusedTime = now
        return target
    }

    private func isDesktopWindow(_ window: AXUIElement) -> Bool {
        if AXHelpers.string(window, kAXSubroleAttribute as CFString) == "AXDesktop" { return true }
        let wid = AXHelpers.windowID(of: window)
        if wid != 0,
            let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid)
                as? [[String: Any]],
            let layer = list.first?[kCGWindowLayer as String] as? Int,
            layer < 0
        {
            return true
        }
        return false
    }

    private func contained(_ inner: CGRect, in outer: CGRect) -> Bool {
        inner.minX > outer.minX && inner.minY > outer.minY
            && inner.maxX < outer.maxX && inner.maxY < outer.maxY
    }

    private func isBarelyOnScreen(_ windowRect: CGRect, at point: CGPoint) -> Bool {
        guard let displayID = DisplayHelpers.display(at: point) else { return true }
        let visible = CGDisplayBounds(displayID).intersection(windowRect)
        return visible.isNull || visible.width < 4 || visible.height < 4
    }

    private func makeTarget(from window: AXUIElement) -> Target? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success,
            let frame = AXHelpers.frame(of: window)
        else { return nil }
        return Target(pid: pid, windowID: AXHelpers.windowID(of: window), bounds: frame)
    }

    private struct Target {
        var pid: pid_t
        var windowID: CGWindowID
        var bounds: CGRect

        func sameWindow(as other: Target) -> Bool {
            if pid != other.pid { return false }
            if windowID != 0 && other.windowID != 0 { return windowID == other.windowID }
            return Int(bounds.origin.x.rounded()) == Int(other.bounds.origin.x.rounded())
                && Int(bounds.origin.y.rounded()) == Int(other.bounds.origin.y.rounded())
                && Int(bounds.width.rounded()) == Int(other.bounds.width.rounded())
                && Int(bounds.height.rounded()) == Int(other.bounds.height.rounded())
        }
    }
}
