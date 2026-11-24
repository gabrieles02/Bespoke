import AppKit
@preconcurrency import ApplicationServices

/// Raises and focuses the window under the cursor after the configured delay.
///
/// Uses Accessibility hit-testing and `NSEvent` monitors — never a CGEvent tap —
/// so hidutil writes from remaps cannot deadlock inside a tap callback.
@MainActor
final class HoverActivation {
    private let store: SettingsStore
    private let systemWide = AXUIElementCreateSystemWide()
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var grantTimer: Timer?
    private var pending: DispatchWorkItem?
    private var pendingTarget: Target?
    private var lastPoint = CGPoint.zero
    private var spaceObserver: NSObjectProtocol?

    private static let mouseMask: NSEvent.EventTypeMask = [
        .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
    ]
    private static let chromeOwners: Set<String> = [
        "Dock", "Window Server", "Control Center", "Control Centre",
        "Notification Center", "Notification Centre", "SystemUIServer",
        "Spotlight", "Text Input Menu", "Control Strip",
    ]

    init(store: SettingsStore) {
        self.store = store
        store.onHoverChange = { [weak self] in self?.apply() }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.cancelPending() }
        }
        apply()
    }

    func apply() {
        let want = store.hoverActivationEnabled && Permissions.isAccessibilityTrusted()
        if want {
            startMonitors()
            stopGrantTimer()
        } else {
            stopMonitors()
            if store.hoverActivationEnabled {
                startGrantTimer()
            } else {
                stopGrantTimer()
            }
        }
    }

    // MARK: - Monitors

    private func startMonitors() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.mouseMask) {
            [weak self] _ in
            Task { @MainActor [weak self] in self?.consider() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.mouseMask) {
            [weak self] event in
            Task { @MainActor [weak self] in self?.consider() }
            return event
        }
    }

    private func stopMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        cancelPending()
    }

    private func startGrantTimer() {
        guard grantTimer == nil else { return }
        grantTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) {
            [weak self] _ in
            Task { @MainActor [weak self] in self?.apply() }
        }
    }

    private func stopGrantTimer() {
        grantTimer?.invalidate()
        grantTimer = nil
    }

    // MARK: - Tick

    private func consider() {
        guard store.hoverActivationEnabled, Permissions.isAccessibilityTrusted() else {
            apply()
            return
        }
        if ShortcutCaptureSession.isRecordingAnywhere {
            cancelPending()
            return
        }
        if NSEvent.pressedMouseButtons != 0 {
            cancelPending()
            return
        }

        guard let event = CGEvent(source: nil) else { return }
        var point = event.location
        let moved = hypot(point.x - lastPoint.x, point.y - lastPoint.y)
        // macOS 12+ puts a 3px transparent frame around windows; a visual edge
        // is still inside the neighbour. Nudge further along the movement.
        if moved > 0.5 {
            let dx = point.x - lastPoint.x
            let dy = point.y - lastPoint.y
            point.x += dx > 0 ? 3 : -3
            point.y += dy > 0 ? 3 : -3
        }
        lastPoint = event.location

        guard let window = raisableWindow(at: point), let target = Target(window) else {
            cancelPending()
            return
        }
        if target.isDesktopOrigin || target.isBarelyOnScreen(at: point) {
            cancelPending()
            return
        }
        if let focused = focusedWindow(), Target(focused) == target {
            cancelPending()
            return
        }
        if let focused = focusedWindow(), contained(focused, in: window) {
            cancelPending()
            return
        }
        schedule(target, window: window)
    }

    private func schedule(_ target: Target, window: AXUIElement) {
        if pendingTarget == target { return }
        cancelPending()
        pendingTarget = target
        let delayMs = store.hoverActivationDelay.milliseconds
        let work = DispatchWorkItem { [weak self] in
            self?.raise(window, target: target)
        }
        pending = work
        let delay = DispatchTimeInterval.milliseconds(delayMs)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func raise(_ window: AXUIElement, target: Target) {
        pending = nil
        pendingTarget = nil
        guard store.hoverActivationEnabled else { return }
        guard Target(window) == target else { return }
        guard AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success else { return }
        activate(pid: target.pid)
    }

    private func activate(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        _ = app.activate()
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
        pendingTarget = nil
    }

    // MARK: - Hit testing

    private func raisableWindow(at point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(
            systemWide, Float(point.x), Float(point.y), &element)
        if let element, let window = walkToWindow(element, depth: 0) {
            return window
        }
        switch error {
        case .success, .attributeUnsupported, .failure, .apiDisabled:
            return nil
        default:
            return fallbackWindow(at: point)
        }
    }

    private func walkToWindow(_ element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 20 else { return nil }
        let role = axString(element, kAXRoleAttribute as CFString)
        if role == (kAXDockItemRole as String)
            || role == (kAXMenuRole as String)
            || role == (kAXMenuItemRole as String)
            || role == (kAXMenuBarRole as String)
            || role == (kAXMenuBarItemRole as String)
        {
            return nil
        }
        if role == (kAXWindowRole as String)
            || role == (kAXSheetRole as String)
            || role == (kAXDrawerRole as String)
        {
            return element
        }
        var parent: AnyObject?
        if AXUIElementCopyAttributeValue(
            element, kAXParentAttribute as CFString, &parent) == .success,
            let parent = parent
        {
            let parentEl = parent as! AXUIElement
            if let window = walkToWindow(parentEl, depth: depth + 1) {
                return window
            }
        }
        var windowAttr: AnyObject?
        if AXUIElementCopyAttributeValue(
            element, kAXWindowAttribute as CFString, &windowAttr) == .success,
            let windowAttr
        {
            let window: AXUIElement = windowAttr as! AXUIElement
            return window
        }
        if role == (kAXApplicationRole as String) {
            return fallbackWindow(at: lastPoint)
        }
        return nil
    }

    private func fallbackWindow(at point: CGPoint) -> AXUIElement? {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0 else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 {
                continue
            }
            if let owner = info[kCGWindowOwnerName as String] as? String,
                Self.chromeOwners.contains(owner)
            {
                continue
            }
            guard
                let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                bounds.contains(point)
            else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let app = AXUIElementCreateApplication(pid)
            var windowsObj: AnyObject?
            guard
                AXUIElementCopyAttributeValue(
                    app, kAXWindowsAttribute as CFString, &windowsObj) == .success,
                let windows = windowsObj as? [AXUIElement]
            else {
                activate(pid: pid)
                return nil
            }
            for window in windows {
                guard let frame = axFrame(window) else { continue }
                if abs(frame.origin.x - bounds.origin.x) < 8,
                    abs(frame.origin.y - bounds.origin.y) < 8,
                    abs(frame.width - bounds.width) < 16,
                    abs(frame.height - bounds.height) < 16
                {
                    return window
                }
            }
            activate(pid: pid)
            return nil
        }
        return nil
    }

    private func focusedWindow() -> AXUIElement? {
        var appObj: AnyObject?
        guard
            AXUIElementCopyAttributeValue(
                systemWide, kAXFocusedApplicationAttribute as CFString, &appObj) == .success,
            let appObj
        else { return nil }
        let app: AXUIElement = appObj as! AXUIElement
        var windowObj: AnyObject?
        guard
            AXUIElementCopyAttributeValue(
                app, kAXFocusedWindowAttribute as CFString, &windowObj) == .success,
            let windowObj
        else { return nil }
        let window: AXUIElement = windowObj as! AXUIElement
        return window
    }

    private func contained(_ inner: AXUIElement, in outer: AXUIElement) -> Bool {
        guard let a = axFrame(inner), let b = axFrame(outer) else { return false }
        return a.minX > b.minX && a.minY > b.minY && a.maxX < b.maxX && a.maxY < b.maxY
    }

    private func axString(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func axFrame(_ element: AXUIElement) -> CGRect? {
        var posObj: AnyObject?
        var sizeObj: AnyObject?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXPositionAttribute as CFString, &posObj) == .success,
            AXUIElementCopyAttributeValue(
                element, kAXSizeAttribute as CFString, &sizeObj) == .success,
            let posVal = posObj, let sizeVal = sizeObj
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
            AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private struct Target: Equatable {
        var pid: pid_t
        var x: Int
        var y: Int
        var w: Int
        var h: Int

        init?(_ window: AXUIElement) {
            var pid: pid_t = 0
            guard AXUIElementGetPid(window, &pid) == .success else { return nil }
            var posObj: AnyObject?
            var sizeObj: AnyObject?
            guard
                AXUIElementCopyAttributeValue(
                    window, kAXPositionAttribute as CFString, &posObj) == .success,
                AXUIElementCopyAttributeValue(
                    window, kAXSizeAttribute as CFString, &sizeObj) == .success,
                let posVal = posObj, let sizeVal = sizeObj
            else { return nil }
            var origin = CGPoint.zero
            var size = CGSize.zero
            guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
                AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
            else { return nil }
            self.pid = pid
            self.x = Int(origin.x.rounded())
            self.y = Int(origin.y.rounded())
            self.w = Int(size.width.rounded())
            self.h = Int(size.height.rounded())
        }

        var isDesktopOrigin: Bool {
            guard let primary = NSScreen.screens.first else { return false }
            var origin = CGPoint(x: primary.frame.minX, y: 0)
            for screen in NSScreen.screens {
                let axY = primary.frame.maxY - screen.frame.maxY
                origin.x = min(origin.x, screen.frame.minX)
                origin.y = min(origin.y, axY)
            }
            return abs(Double(x) - origin.x) < 1.5 && abs(Double(y) - origin.y) < 1.5
        }

        func isBarelyOnScreen(at point: CGPoint) -> Bool {
            guard let screen = NSScreen.screens.first(where: { screen in
                let origin = CGPoint(
                    x: screen.frame.minX,
                    y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.frame.maxY)
                let rect = CGRect(origin: origin, size: screen.frame.size)
                return rect.contains(point)
            }) else { return true }
            let origin = CGPoint(
                x: screen.frame.minX,
                y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.frame.maxY)
            let screenRect = CGRect(origin: origin, size: screen.frame.size)
            let windowRect = CGRect(x: x, y: y, width: w, height: h)
            let visible = screenRect.intersection(windowRect)
            return visible.width < 4 || visible.height < 4
        }
    }
}
