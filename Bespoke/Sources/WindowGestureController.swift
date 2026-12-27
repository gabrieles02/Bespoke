import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

@_silgen_name("CGSMainConnectionID")
private func windowSpaceMainConnectionID() -> UInt32

@_silgen_name("CGSCopyManagedDisplaySpaces")
private func windowCopyManagedDisplaySpaces(_ cid: UInt32) -> Unmanaged<CFArray>?

private let windowGestureEventMask: CGEventMask =
    (1 << CGEventType.scrollWheel.rawValue)
    | (1 << UInt64(29))  // kCGSEventGesture
    | (1 << CGEventType.keyDown.rawValue)

/// Titlebar and Dock two-finger window gesture manager:
/// - Coalesced, time-bounded (~60ms) live active window movement with zero backlog
/// - Latched active gesture tracking (never cancels mid-swipe across center; only cancels
///   when fingers rest still for `cancelTimeoutSeconds` or on `Esc`)
/// - Connected grid drag-chaining for Thirds (1/3 ↔ 2/3) and Sixths (1/6 ↔ 2/6 ↔ 4/6)
/// - Two-stage Double Pinch In (Pinch in → stop/rebound → pinch in more → Quit)
/// - Hairline Glass cursor-replacing tooltip + 2-finger double-tap Restore / Center
enum WindowGestureController {
    @MainActor private static var store: SettingsStore?
    @MainActor private static var screenObserver: NSObjectProtocol?
    private static let worker = WindowGestureWorker()

    @MainActor
    static func start(store: SettingsStore) {
        self.store = store
        store.onWindowGestureChange = { apply() }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in updateCachedScreens() }
            }
        }
        updateCachedScreens()
        apply()
    }

    @MainActor
    static func refresh() {
        updateCachedScreens()
        worker.reset()
        apply()
    }

    @MainActor
    static func pauseForSleep() {
        worker.reset()
        WindowGestureTooltip.shared.hide(preserveFlash: false)
    }

    @MainActor
    static func apply() {
        let config = store?.windowGestureConfig ?? WindowGestureConfig()
        let active = config.enabled && AccessibilityMonitor.shared.isTrusted
        worker.configure(config: config, active: active)
        if active {
            UnifiedEventTap.shared.setSlot(
                .windowGestures,
                mask: windowGestureEventMask,
                handler: { type, event in worker.handleTapEvent(type: type, event: event) },
                onDisabled: { worker.reset() }
            )
            MultitouchStream.shared.register(id: "window-gestures") { frame in
                worker.handleFrame(frame)
            }
        } else {
            MultitouchStream.shared.unregister(id: "window-gestures")
            UnifiedEventTap.shared.removeSlot(.windowGestures)
            WindowGestureTooltip.shared.hide(preserveFlash: false)
        }
    }

    @MainActor
    private static func updateCachedScreens() {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let frames = NSScreen.screens.map { screen in
            let vf = screen.visibleFrame
            return CGRect(
                x: vf.origin.x,
                y: primaryMaxY - vf.maxY,
                width: vf.width,
                height: vf.height
            )
        }.sorted { $0.minX < $1.minX }
        worker.updateVisibleScreens(frames)
    }
}

// MARK: - Background Gesture & Coalesced Window Mover

private final class WindowGestureWorker: @unchecked Sendable {
    private enum FastPhase: UInt8 {
        case idle
        case resolving
        case ignored
        case tracking
    }

    private let queue = DispatchQueue(label: "com.bespoke.app.window-gestures", qos: .userInteractive)
    private let moveQueue = DispatchQueue(label: "com.bespoke.app.window-gestures.move", qos: .userInteractive)
    private let spaceMoveQueue = DispatchQueue(
        label: "com.bespoke.app.window-gestures.space", qos: .userInteractive)
    private let flagLock = UnfairLock()
    private var _isSuppressingScroll = false
    private var _fastPhase: FastPhase = .idle
    private var _tooltipMovePending = false

    private let moveLock = UnfairLock()
    private var _moveGeneration: UInt64 = 0
    private var _pendingMove: MoveRequest?
    private var _moveLoopRunning = false

    private let systemWide: AXUIElement
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    // Accessed strictly on `queue`.
    private var config = WindowGestureConfig()
    private var active = false
    private var cachedScreens: [CGRect] = []
    private var cachedDockPID: pid_t = 0
    private var cachedDockAXApp: AXUIElement?
    private var cachedWindowManagerPID: pid_t = 0
    private var cachedWindowManagerAXApp: AXUIElement?
    private var cancelWorkItem: DispatchWorkItem?
    private var lastSyncedFastPhase: FastPhase = .idle
    private var phase: Phase = .idle {
        didSet {
            let fast: FastPhase
            switch phase {
            case .idle: fast = .idle
            case .ignored: fast = .ignored
            case .tracking: fast = .tracking
            }
            if fast != lastSyncedFastPhase {
                lastSyncedFastPhase = fast
                flagLock.withLock { _fastPhase = fast }
            }
        }
    }
    private let doubleTapDetector = GestureDoubleTapDetector()
    private var savedFrames: [CGWindowID: SavedWindowFrameRecord] = [:]
    private var savedOrder: [CGWindowID] = []

    private enum Phase {
        case idle
        case ignored
        case tracking(Tracking)
    }

    private struct MoveRequest {
        var window: ResolvedWindow
        var start: CGRect
        var end: CGRect
        var animate: Bool
        var generation: UInt64
    }

    private struct Tracking {
        var target: ResolvedTarget
        var startCX: Float
        var startCY: Float
        var startDist: Float
        var startTime: Double
        var startFingers: [Int32: (Float, Float)]
        var settled: Bool
        var pivotCX: Float
        var pivotCY: Float
        var maxMove: Float
        var minPinch: Float
        var maxPinch: Float
        var pinchTracker: GesturePinchTracker
        var gridStepper: WindowGridStepper?
        var currentGesture: WindowGesture?
        var currentResolved: ResolvedWindowGesture
        var lastHeldMods: GestureModifierMask
        var lastAppliedFrame: CGRect
        var didLiveMove: Bool
        var previousSavedRecord: SavedWindowFrameRecord?
        var targetScreenFrame: CGRect?
    }

    private enum ResolvedTarget {
        case window(ResolvedWindow)
        case dockApp(pid: pid_t)
        case missionControlWindow(pid: pid_t, windowID: CGWindowID, axWindow: AXUIElement?)

        var window: ResolvedWindow? {
            if case .window(let w) = self { return w }
            return nil
        }

        var doubleTapKey: CGWindowID {
            switch self {
            case .window(let w):
                return w.windowID
            case .dockApp(let pid):
                return 0x8000_0000 | (UInt32(bitPattern: pid) & 0x7FFF_FFFF)
            case .missionControlWindow(let pid, let wid, _):
                return wid != 0 ? wid : (0x4000_0000 | (UInt32(bitPattern: pid) & 0x3FFF_FFFF))
            }
        }
    }

    private struct ResolvedWindow {
        var pid: pid_t
        var windowID: CGWindowID
        var axWindow: AXUIElement?
        var currentFrame: CGRect
        var visibleScreenFrame: CGRect
        var isResizable: Bool
    }

    init() {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.12)
        self.systemWide = sys
    }

    func configure(config: WindowGestureConfig, active: Bool) {
        queue.async { [self] in
            self.config = config
            self.active = active
            if !active { cancelLocked(restoreWindow: false) }
        }
    }

    func updateVisibleScreens(_ frames: [CGRect]) {
        queue.async { [self] in
            self.cachedScreens = frames
        }
    }

    func reset() {
        queue.async { [self] in
            cancelLocked(restoreWindow: false)
        }
    }

    func handleTapEvent(type: CGEventType, event: CGEvent) -> EventTapAction {
        if event.getIntegerValueField(.eventSourceUserData) == RemapEngine.syntheticEventTag {
            return .pass
        }
        if type == .keyDown {
            let tracking = flagLock.withLock { _fastPhase == .tracking }
            guard tracking else { return .pass }
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if code == kVK_Escape {
                queue.async { [self] in
                    self.abortActiveGestureLocked()
                }
                return .swallow
            }
            return .pass
        }
        return flagLock.withLock({ _isSuppressingScroll }) ? .swallow : .pass
    }

    func handleFrame(_ frame: TouchFrame) {
        let shouldDispatch: Bool = flagLock.withLock {
            switch _fastPhase {
            case .idle:
                var activeCount = 0
                for c in frame.contacts where c.state.isActive {
                    activeCount += 1
                    if activeCount > 2 { return false }
                }
                guard activeCount == 2 else { return false }
                // Mark `.resolving` immediately so 120 Hz touchdown frames don't pile up
                // redundant `queue.async` hit-tests while `resolveTitlebarWindow` runs.
                _fastPhase = .resolving
                return true
            case .resolving:
                // Dispatch if fingers lifted OR a 3rd finger landed so quick taps and 3-finger
                // swipes are never delayed while hit-testing finishes.
                var activeCount = 0
                for c in frame.contacts where c.state.isActive {
                    activeCount += 1
                    if activeCount > 2 { return true }
                }
                return activeCount < 2
            case .ignored:
                // Zero-allocation fast-path during normal 2-finger scroll/pinch outside titlebars:
                // stays completely on the multitouch thread (0 queue.async wakeups) until all fingers lift.
                for c in frame.contacts where c.state.isActive {
                    return false
                }
                return true
            case .tracking:
                return true
            }
        }
        guard shouldDispatch else { return }
        queue.async { [self] in
            processFrameLocked(frame)
        }
    }

    /// Coalesced cursor-position update so WindowGestureTooltip never blasts `@MainActor` at 120 Hz.
    private func scheduleTooltipCursorSync() {
        let shouldDispatch: Bool = flagLock.withLock {
            if _tooltipMovePending { return false }
            _tooltipMovePending = true
            return true
        }
        guard shouldDispatch else { return }
        DispatchQueue.main.async { [weak self] in
            self?.flagLock.withLock { self?._tooltipMovePending = false }
            WindowGestureTooltip.shared.updatePositionToLiveCursor()
        }
    }

    private func setSuppressingScroll(_ value: Bool) {
        flagLock.withLock { _isSuppressingScroll = value }
    }

    private func cancelTimerLocked() {
        cancelWorkItem?.cancel()
        cancelWorkItem = nil
    }

    private func cancelLocked(restoreWindow: Bool) {
        cancelTimerLocked()
        if restoreWindow, case .tracking(let tracking) = phase, tracking.didLiveMove {
            restorePreGestureLocked(tracking)
        }
        phase = .idle
        doubleTapDetector.reset()
        setSuppressingScroll(false)
        DispatchQueue.main.async { WindowGestureTooltip.shared.hide(preserveFlash: false) }
    }

    private func abortActiveGestureLocked() {
        cancelTimerLocked()
        guard case .tracking(let tracking) = phase else { return }
        phase = .ignored
        doubleTapDetector.reset()
        setSuppressingScroll(false)
        let haptics = config.hapticsEnabled
        DispatchQueue.main.async {
            WindowGestureTooltip.shared.hide(preserveFlash: false)
            if haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            }
        }
        if tracking.didLiveMove {
            restorePreGestureLocked(tracking, animate: false)
        }
    }

    private func restorePreGestureLocked(_ tracking: Tracking, animate: Bool? = nil) {
        guard let window = tracking.target.window else { return }
        let winID = window.windowID
        if let prev = tracking.previousSavedRecord {
            savedFrames[winID] = prev
        } else {
            savedFrames.removeValue(forKey: winID)
            savedOrder.removeAll { $0 == winID }
        }
        scheduleWindowMove(
            window: window,
            from: tracking.lastAppliedFrame,
            to: window.currentFrame,
            animate: animate ?? config.animateResize
        )
    }

    private func resolveBindingLocked(
        for gesture: WindowGesture,
        heldModifiers: GestureModifierMask,
        target: ResolvedTarget
    ) -> ResolvedWindowGesture {
        switch target {
        case .window(let win):
            let resolved = config.resolveBinding(for: gesture, heldModifiers: heldModifiers)
            if !win.isResizable && resolved.action.changesWindowSize {
                return .none
            }
            return resolved
        case .dockApp, .missionControlWindow:
            return config.resolveDockBinding(for: gesture, heldModifiers: heldModifiers)
        }
    }

    private func scheduleCancelTimeoutLocked() {
        cancelTimerLocked()
        let timeout = config.cancelTimeoutSeconds
        guard timeout >= 0.15 else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.abortActiveGestureLocked()
        }
        cancelWorkItem = work
        queue.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func processFrameLocked(_ frame: TouchFrame) {
        guard active, !ShortcutCaptureSession.isRecordingAnywhereAtomic else {
            if case .tracking = phase { cancelLocked(restoreWindow: true) }
            return
        }

        let contacts = frame.contacts.filter { $0.state.isActive }

        switch phase {
        case .idle:
            guard contacts.count == 2 else {
                // Reset `.resolving` fast-phase if fingers lifted before hit-test ran.
                lastSyncedFastPhase = .idle
                flagLock.withLock { _fastPhase = .idle }
                return
            }
            guard let cursor = CGEvent(source: nil)?.location,
                let resolved = resolveTarget(at: cursor)
            else {
                phase = .ignored
                return
            }
            let cx = (contacts[0].x + contacts[1].x) * 0.5
            let cy = (contacts[0].y + contacts[1].y) * 0.5
            let dist = max(0.01, hypot(contacts[1].x - contacts[0].x, contacts[1].y - contacts[0].y))
            let startFingers: [Int32: (Float, Float)] = [
                contacts[0].id: (contacts[0].x, contacts[0].y),
                contacts[1].id: (contacts[1].x, contacts[1].y),
            ]
            let initialFrame = resolved.window?.currentFrame ?? .zero
            let prevSaved = resolved.window.flatMap { savedFrames[$0.windowID] }
            phase = .tracking(
                Tracking(
                    target: resolved,
                    startCX: cx,
                    startCY: cy,
                    startDist: dist,
                    startTime: frame.timestamp,
                    startFingers: startFingers,
                    settled: false,
                    pivotCX: cx,
                    pivotCY: cy,
                    maxMove: 0,
                    minPinch: 1,
                    maxPinch: 1,
                    pinchTracker: GesturePinchTracker(),
                    gridStepper: nil,
                    currentGesture: nil,
                    currentResolved: .none,
                    lastHeldMods: GestureModifierMask.from(
                        cgFlags: CGEventSource.flagsState(.combinedSessionState)),
                    lastAppliedFrame: initialFrame,
                    didLiveMove: false,
                    previousSavedRecord: prevSaved,
                    targetScreenFrame: nil
                ))

        case .ignored:
            if contacts.isEmpty { phase = .idle }

        case .tracking(var tracking):
            if contacts.count >= 3 {
                abortActiveGestureLocked()
                return
            }

            if contacts.count < 2 {
                cancelTimerLocked()
                let action = tracking.currentResolved.action
                let target = tracking.target
                let didLiveMove = tracking.didLiveMove
                let lastApplied = tracking.lastAppliedFrame
                phase = contacts.isEmpty ? .idle : .ignored
                setSuppressingScroll(false)

                if action != .none {
                    doubleTapDetector.reset()
                    DispatchQueue.main.async { WindowGestureTooltip.shared.hide(preserveFlash: false) }
                    if action.isLiveGeometric {
                        if didLiveMove, let window = target.window {
                            if action.isScreenMove {
                                // Cross-display moves reset Restore so double-tapping on the new
                                // display centers cleanly instead of yanking back to the old display.
                                clearSavedFrame(for: window.windowID)
                            } else if action != .restoreOrCenter && action != .center {
                                rememberPreSnapFrame(
                                    window.currentFrame, snappedTo: lastApplied, for: window.windowID)
                            }
                            if action.isScreenMove && config.moveCursorWithScreen {
                                let destPoint = CGPoint(
                                    x: lastApplied.midX,
                                    y: min(lastApplied.minY + 18, lastApplied.midY)
                                )
                                CGWarpMouseCursorPosition(destPoint)
                            }
                        }
                    } else {
                        executeDeferredActionLocked(action, on: target)
                    }
                } else {
                    if didLiveMove {
                        restorePreGestureLocked(tracking)
                    }
                    let duration = frame.timestamp - tracking.startTime
                    if doubleTapDetector.noteTapCompleted(
                        windowID: target.doubleTapKey,
                        duration: duration,
                        maxMove: tracking.maxMove,
                        minPinch: tracking.minPinch,
                        maxPinch: tracking.maxPinch,
                        liftTimestamp: frame.timestamp)
                    {
                        let heldMods = GestureModifierMask.from(
                            cgFlags: CGEventSource.flagsState(.combinedSessionState))
                        let dtResolved = resolveBindingLocked(
                            for: .doubleTap, heldModifiers: heldMods, target: target)
                        if dtResolved.action != .none {
                            executeInstantActionLocked(dtResolved, on: target)
                            return
                        }
                    }
                    DispatchQueue.main.async { WindowGestureTooltip.shared.hide(preserveFlash: true) }
                }
                return
            }

            let cx = (contacts[0].x + contacts[1].x) * 0.5
            let cy = (contacts[0].y + contacts[1].y) * 0.5
            let dist = hypot(contacts[1].x - contacts[0].x, contacts[1].y - contacts[0].y)

            // 1-frame capacitive landing settle filter: prevents tiny touchdown ellipse jitter from
            // causing false triggers at high sensitivity while adding zero latency to real flicks.
            if !tracking.settled {
                tracking.settled = true
                if tracking.currentResolved.action == .none,
                    (frame.timestamp - tracking.startTime) < 0.014,
                    hypot(cx - tracking.startCX, cy - tracking.startCY) < 0.022
                {
                    tracking.startCX = cx
                    tracking.startCY = cy
                    tracking.startDist = max(0.01, dist)
                    tracking.pivotCX = cx
                    tracking.pivotCY = cy
                    tracking.startFingers = [
                        contacts[0].id: (contacts[0].x, contacts[0].y),
                        contacts[1].id: (contacts[1].x, contacts[1].y),
                    ]
                    phase = .tracking(tracking)
                    return
                }
            }

            let rawDX = cx - tracking.startCX
            let rawDY = cy - tracking.startCY
            let pinchRatio = dist / tracking.startDist
            let pinchDelta = dist - tracking.startDist
            tracking.maxMove = max(tracking.maxMove, hypot(rawDX, rawDY))
            tracking.minPinch = min(tracking.minPinch, pinchRatio)
            tracking.maxPinch = max(tracking.maxPinch, pinchRatio)

            let heldMods = GestureModifierMask.from(
                cgFlags: CGEventSource.flagsState(.combinedSessionState))
            let newlyPressedMods = heldMods.subtracting(tracking.lastHeldMods)
            tracking.lastHeldMods = heldMods

            // 1. Active Thirds / Sixths connected grid-span drag mode (stays latched until finger lift)
            if var stepper = tracking.gridStepper, let window = tracking.target.window {
                if stepper.update(cx: cx, cy: cy, sensitivity: config.sensitivity) {
                    let nextSpan = stepper.currentSpan
                    tracking.gridStepper = stepper
                    scheduleCancelTimeoutLocked()
                    let targetRect = nextSpan.frame(in: window.visibleScreenFrame)
                    scheduleWindowMove(
                        window: window,
                        from: tracking.lastAppliedFrame,
                        to: targetRect,
                        animate: config.animateResize
                    )
                    tracking.lastAppliedFrame = targetRect
                    tracking.didLiveMove = true
                    emitTooltipAndHaptic(
                        action: stepper.action,
                        normalizedRegion: nil,
                        gridSpan: nextSpan
                    )
                } else {
                    tracking.gridStepper = stepper
                    if config.showTooltips {
                        scheduleTooltipCursorSync()
                    }
                }
                phase = .tracking(tracking)
                return
            }

            // 2. Two-stage Pinch In (Pinch in → stop/rebound → pinch in more → Quit)
            let pinchStage = tracking.pinchTracker.process(
                dist: dist,
                startDist: tracking.startDist,
                timestamp: frame.timestamp,
                sensitivity: config.sensitivity
            )

            // Unified coasting-clamped pivot for BOTH cardinals and quarters so redirecting out
            // of any corner or cardinal to any other gesture responds in a single short flick.
            let dx: Float
            let dy: Float
            if let activeGesture = tracking.currentGesture, tracking.currentResolved.action != .none {
                WindowGestureSteering.advancePivotForCoasting(
                    activeGesture: activeGesture,
                    cx: cx,
                    cy: cy,
                    pivotCX: &tracking.pivotCX,
                    pivotCY: &tracking.pivotCY
                )
                dx = cx - tracking.pivotCX
                dy = cy - tracking.pivotCY
            } else {
                dx = rawDX
                dy = rawDY
            }

            var gesture: WindowGesture?
            if pinchStage == .secondPinch {
                let twice = resolveBindingLocked(
                    for: .pinchInTwice, heldModifiers: heldMods, target: tracking.target)
                gesture = (twice.action != .none) ? .pinchInTwice : .pinchIn
            } else if pinchStage == .firstPinch || pinchStage == .armedForSecond {
                gesture = .pinchIn
            } else if let activeGesture = tracking.currentGesture,
                tracking.currentResolved.action != .none
            {
                let target = tracking.target
                gesture = WindowGestureSteering.steer(
                    activeGesture: activeGesture,
                    rawDX: rawDX,
                    rawDY: rawDY,
                    pivotDX: dx,
                    pivotDY: dy,
                    pinchRatio: pinchRatio,
                    pinchDelta: pinchDelta,
                    sensitivity: config.sensitivity,
                    canResolve: { cand in
                        self.resolveBindingLocked(
                            for: cand, heldModifiers: heldMods, target: target
                        ).action != .none
                    }
                )
            } else {
                let candidate = WindowGestureClassifier.classify(
                    dx: dx, dy: dy, pinchRatio: pinchRatio, pinchDelta: pinchDelta,
                    sensitivity: config.sensitivity)
                if let candidate {
                    // For initial pre-trigger swipes (non-pinch), verify both fingers moved coherently
                    // so uneven taps and 1-finger rolls never misfire at high sensitivity.
                    if candidate != .pinchIn, candidate != .pinchOut,
                        let s0 = tracking.startFingers[contacts[0].id],
                        let s1 = tracking.startFingers[contacts[1].id]
                    {
                        let coherent = WindowGestureClassifier.isCoherentTwoFingerSwipe(
                            dx: dx, dy: dy,
                            f0dx: contacts[0].x - s0.0, f0dy: contacts[0].y - s0.1,
                            f1dx: contacts[1].x - s1.0, f1dy: contacts[1].y - s1.1,
                            sensitivity: config.sensitivity
                        )
                        gesture = coherent ? candidate : nil
                    } else {
                        gesture = candidate
                    }
                }
            }

            // If a modifier key was pressed slightly *after* an unmodified swipe (cardinal or
            // quarter) already started, immediately re-resolve using the active direction.
            if gesture == nil, !newlyPressedMods.isEmpty, let activeGesture = tracking.currentGesture {
                gesture = activeGesture
            }

            let resolved: ResolvedWindowGesture =
                gesture.map {
                    resolveBindingLocked(for: $0, heldModifiers: heldMods, target: tracking.target)
                } ?? .none

            // Latched gesture guard: once engaged, passing across center (nil / .none) NEVER cancels.
            if resolved.action == .none && tracking.currentResolved.action != .none {
                if config.showTooltips {
                    scheduleTooltipCursorSync()
                }
                phase = .tracking(tracking)
                return
            }

            let actionChanged = resolved != tracking.currentResolved
            if resolved.action != .none {
                tracking.currentGesture = gesture
                tracking.currentResolved = resolved
                setSuppressingScroll(true)
            }

            if actionChanged && resolved.action != .none {
                let action = resolved.action
                tracking.pivotCX = cx
                tracking.pivotCY = cy
                scheduleCancelTimeoutLocked()

                var endStateNorm: CGRect?
                var activeGridSpan: WindowGridSpan?

                // Thirds / Sixths connected drag-chaining; Quarters & Cardinals use unified steering
                if let window = tracking.target.window,
                    let stepper = WindowGridStepper(initialAction: action, cx: cx, cy: cy)
                {
                    let initialSpan = stepper.currentSpan
                    tracking.gridStepper = stepper
                    activeGridSpan = initialSpan
                    let targetRect = initialSpan.frame(in: window.visibleScreenFrame)
                    scheduleWindowMove(
                        window: window,
                        from: tracking.lastAppliedFrame,
                        to: targetRect,
                        animate: config.animateResize
                    )
                    tracking.lastAppliedFrame = targetRect
                    tracking.didLiveMove = true
                } else if action.isLiveGeometric, let window = tracking.target.window {
                    if let result = computeLiveTargetLocked(for: resolved, tracking: &tracking) {
                        if !action.isScreenMove {
                            endStateNorm = normalizedRect(result.target, in: result.screenVisible)
                        }
                        scheduleWindowMove(
                            window: window,
                            from: tracking.lastAppliedFrame,
                            to: result.target,
                            animate: config.animateResize
                        )
                        tracking.lastAppliedFrame = result.target
                        tracking.didLiveMove = true
                    }
                } else if tracking.didLiveMove, let window = tracking.target.window {
                    restorePreGestureLocked(tracking)
                    tracking.lastAppliedFrame = window.currentFrame
                    tracking.didLiveMove = false
                }

                emitTooltipAndHaptic(
                    action: action,
                    normalizedRegion: endStateNorm,
                    gridSpan: activeGridSpan
                )
            } else if tracking.currentResolved.action != .none && config.showTooltips {
                scheduleTooltipCursorSync()
            }

            phase = .tracking(tracking)
        }
    }

    private func emitTooltipAndHaptic(
        action: WindowGestureAction,
        normalizedRegion: CGRect?,
        gridSpan: WindowGridSpan?
    ) {
        let showTooltip = config.showTooltips
        let hideCursor = config.hideCursor
        let haptics = config.hapticsEnabled
        let cancelDuration = config.cancelTimeoutSeconds
        DispatchQueue.main.async {
            if showTooltip {
                WindowGestureTooltip.shared.show(
                    action: action,
                    hideCursor: hideCursor,
                    cancelDuration: cancelDuration,
                    normalizedRegion: normalizedRegion,
                    gridSpan: gridSpan
                )
            }
            if haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    private func computeLiveTargetLocked(
        for resolved: ResolvedWindowGesture, tracking: inout Tracking
    ) -> (target: CGRect, screenVisible: CGRect)? {
        guard let win = tracking.target.window else { return nil }
        let action = resolved.action
        if action.isScreenMove {
            guard
                let dest = WindowSnapGeometry.adjacentDisplay(
                    from: win.visibleScreenFrame, in: cachedScreens, direction: action)
            else { return nil }
            tracking.targetScreenFrame = dest
            let target = WindowSnapGeometry.frameOnOtherDisplay(
                currentFrame: win.currentFrame,
                sourceVisible: win.visibleScreenFrame,
                destVisible: dest,
                preserveSize: !win.isResizable
            )
            return (target, dest)
        }
        if action == .restoreOrCenter {
            let restore = WindowRestoreTarget.resolve(
                savedRecord: tracking.previousSavedRecord,
                currentFrame: win.currentFrame,
                visibleFrame: win.visibleScreenFrame
            )
            return (restore.target, win.visibleScreenFrame)
        }
        guard
            let target = WindowSnapGeometry.targetFrame(
                for: action,
                currentFrame: win.currentFrame,
                visibleFrame: win.visibleScreenFrame,
                almostMaxPercent: resolved.almostMaxPercent
            )
        else { return nil }
        return (target, win.visibleScreenFrame)
    }

    private func normalizedRect(_ rect: CGRect, in visible: CGRect) -> CGRect? {
        guard visible.width > 1, visible.height > 1 else { return nil }
        let x = max(0, min(1, (rect.minX - visible.minX) / visible.width))
        let y = max(0, min(1, (rect.minY - visible.minY) / visible.height))
        let w = max(0.10, min(1 - x, rect.width / visible.width))
        let h = max(0.10, min(1 - y, rect.height / visible.height))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Dock & Titlebar Hit-Testing (Zero-Bridging CFArray Inspection)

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
        return CFNumberGetValue(unsafeBitCast(cfNum, to: CFNumber.self), .doubleType, &val)
            ? val : nil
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
        guard let raw = CFDictionaryGetValue(dict, Unmanaged.passUnretained(kCGWindowBounds).toOpaque())
        else { return nil }
        let cfObj = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
        guard CFGetTypeID(cfObj) == CFDictionaryGetTypeID() else { return nil }
        return CGRect(dictionaryRepresentation: unsafeBitCast(cfObj, to: CFDictionary.self))
    }

    private func resolveTarget(at cursor: CGPoint) -> ResolvedTarget? {
        guard
            let cfList = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        else { return nil }

        if config.dockGesturesEnabled, let dockPID = resolveDockApp(at: cursor, windowList: cfList) {
            return .dockApp(pid: dockPID)
        }
        if isMissionControlActive(windowList: cfList) {
            guard config.missionControlGesturesEnabled else { return nil }
            return resolveMissionControlTarget(at: cursor, windowList: cfList)
        }
        if let window = resolveTitlebarWindow(at: cursor, windowList: cfList) {
            return .window(window)
        }
        return nil
    }

    // MARK: - Mission Control / App Exposé Hit-Testing

    private func isMissionControlActive(windowList cfList: CFArray) -> Bool {
        let count = CFArrayGetCount(cfList)
        for i in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(cfList, i) else { continue }
            let info = unsafeBitCast(ptr, to: CFDictionary.self)
            guard let layer = Self.cfInt(info, kCGWindowLayer) else { continue }
            if layer <= 0 { break }
            let alpha = Self.cfDouble(info, kCGWindowAlpha) ?? 1.0
            let owner = Self.cfString(info, kCGWindowOwnerName)
            let name = Self.cfString(info, kCGWindowName)
            guard let bounds = Self.cfBounds(info) else { continue }
            if MissionControlHitPolicy.isMissionControlOverlayWindow(
                owner: owner, name: name, layer: layer, alpha: alpha, bounds: bounds)
            {
                return true
            }
        }
        return false
    }

    private func ensureMissionControlAXApps() -> (wm: (pid_t, AXUIElement)?, dock: (pid_t, AXUIElement)?) {
        var wmRes: (pid_t, AXUIElement)?
        if cachedWindowManagerPID != 0,
            NSRunningApplication(processIdentifier: cachedWindowManagerPID) != nil,
            let ax = cachedWindowManagerAXApp
        {
            wmRes = (cachedWindowManagerPID, ax)
        } else if let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.WindowManager").first
        {
            let pid = app.processIdentifier
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.12)
            cachedWindowManagerPID = pid
            cachedWindowManagerAXApp = ax
            wmRes = (pid, ax)
        }

        var dockRes: (pid_t, AXUIElement)?
        if cachedDockPID != 0,
            NSRunningApplication(processIdentifier: cachedDockPID) != nil,
            let ax = cachedDockAXApp
        {
            dockRes = (cachedDockPID, ax)
        } else if let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dock").first
        {
            let pid = app.processIdentifier
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.12)
            cachedDockPID = pid
            cachedDockAXApp = ax
            dockRes = (pid, ax)
        }
        return (wmRes, dockRes)
    }

    private func resolveMissionControlTarget(
        at cursor: CGPoint, windowList cfList: CFArray
    ) -> ResolvedTarget? {
        let apps = ensureMissionControlAXApps()
        let wmPID = apps.wm?.0 ?? 0
        let dockPID = apps.dock?.0 ?? 0

        let runningCandidates: [DockAppCandidate] = NSWorkspace.shared.runningApplications.map { app in
            DockAppCandidate(
                pid: app.processIdentifier,
                bundleURLPath: app.bundleURL?.standardizedFileURL.path,
                resolvedBundleURLPath: nil,
                bundleIdentifier: app.bundleIdentifier,
                localizedName: app.localizedName,
                isRegularApp: app.activationPolicy == .regular
            )
        }

        // Strategy 1: Direct AX hit-test against WindowManager (macOS 27+), systemWide, then Dock (macOS 26).
        let probeRoots: [AXUIElement] = [apps.wm?.1, systemWide, apps.dock?.1].compactMap { $0 }
        var firstDiagHit: AXUIElement?
        for root in probeRoots {
            var hit: AXUIElement?
            guard
                AXUIElementCopyElementAtPosition(root, Float(cursor.x), Float(cursor.y), &hit)
                    == .success,
                let hitEl = hit
            else { continue }
            if firstDiagHit == nil { firstDiagHit = hitEl }
            if let resolved = resolveMissionControlElementChain(
                hitEl, wmPID: wmPID, dockPID: dockPID,
                windowList: cfList, runningCandidates: runningCandidates)
            {
                return resolved
            }
        }

        // Strategy 2: Bounded AX tree walk over WindowManager / Dock display overview children
        // (handles macOS versions where AXUIElementCopyElementAtPosition lands on an outer group).
        for root in [apps.wm?.1, apps.dock?.1].compactMap({ $0 }) {
            let matches = collectMissionControlThumbnails(at: cursor, under: root)
            for el in matches {
                if let resolved = resolveMissionControlElementChain(
                    el, wmPID: wmPID, dockPID: dockPID,
                    windowList: cfList, runningCandidates: runningCandidates)
                {
                    return resolved
                }
            }
        }

        if let diag = firstDiagHit {
            let role = AXHelpers.string(diag, kAXRoleAttribute as CFString) ?? "?"
            let ident = AXHelpers.string(diag, "AXIdentifier" as CFString) ?? ""
            let title = AXHelpers.string(diag, kAXTitleAttribute as CFString) ?? ""
            let desc = AXHelpers.string(diag, kAXDescriptionAttribute as CFString) ?? ""
            var hitPID: pid_t = 0
            _ = AXUIElementGetPid(diag, &hitPID)
            NSLog(
                "Bespoke: Mission Control hit miss at (%.0f,%.0f) pid=%d role=%@ id=%@ title=%@ desc=%@",
                cursor.x, cursor.y, hitPID, role, ident, title, desc)
        }
        return nil
    }

    private func collectMissionControlThumbnails(
        at cursor: CGPoint, under root: AXUIElement
    ) -> [AXUIElement] {
        var found: [(area: CGFloat, element: AXUIElement)] = []
        var stack: [(el: AXUIElement, depth: Int)] = [(root, 0)]
        var visited = 0

        while let (node, depth) = stack.popLast(), visited < 180 {
            visited += 1
            let ident = AXHelpers.string(node, "AXIdentifier" as CFString)
            let roleDesc = AXHelpers.string(node, kAXRoleDescriptionAttribute as CFString)
            if MissionControlHitPolicy.isSpacesBarElement(
                identifier: ident, roleDescription: roleDesc)
            {
                continue
            }

            if depth > 0, let frame = AXHelpers.frame(of: node), frame.contains(cursor) {
                if frame.width >= 36 && frame.height >= 36 {
                    let isFullDisplay = cachedScreens.contains { screen in
                        frame.width >= screen.width * 0.96 && frame.height >= screen.height * 0.96
                    }
                    if !isFullDisplay {
                        found.append((frame.width * frame.height, node))
                    }
                }
            }

            guard depth < 5 else { continue }
            var childrenObj: AnyObject?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenObj)
                == .success,
                let children = childrenObj as? [AXUIElement]
            {
                for child in children.reversed() {
                    stack.append((child, depth + 1))
                }
            }
        }

        return found.sorted { $0.area < $1.area }.map(\.element)
    }

    private func resolveMissionControlElementChain(
        _ element: AXUIElement,
        wmPID: pid_t,
        dockPID: pid_t,
        windowList cfList: CFArray,
        runningCandidates: [DockAppCandidate]
    ) -> ResolvedTarget? {
        var current: AXUIElement? = element
        for _ in 0..<4 {
            guard let node = current else { break }
            let ident = AXHelpers.string(node, "AXIdentifier" as CFString)
            let roleDesc = AXHelpers.string(node, kAXRoleDescriptionAttribute as CFString)
            if MissionControlHitPolicy.isSpacesBarElement(
                identifier: ident, roleDescription: roleDesc)
            {
                return nil
            }

            // 1. If the hit element itself already belongs to a real app (not WindowManager / Dock).
            var nodePID: pid_t = 0
            if AXUIElementGetPid(node, &nodePID) == .success,
                nodePID != 0, nodePID != wmPID, nodePID != dockPID
            {
                let win = axWindow(containing: node)
                let wid = win.map { AXHelpers.windowID(of: $0) } ?? AXHelpers.windowID(of: node)
                return .missionControlWindow(pid: nodePID, windowID: wid, axWindow: win)
            }

            // 2. Direct AXWindow attribute pointing to the real application window.
            if let linkedWin = AXHelpers.element(node, kAXWindowAttribute as CFString) {
                var targetPID: pid_t = 0
                if AXUIElementGetPid(linkedWin, &targetPID) == .success,
                    targetPID != 0, targetPID != wmPID, targetPID != dockPID
                {
                    let wid = AXHelpers.windowID(of: linkedWin)
                    return .missionControlWindow(pid: targetPID, windowID: wid, axWindow: linkedWin)
                }
            }

            // 3. Explicit window ID attribute (`AXWindowID` / `wid` / `_AXUIElementGetWindow`).
            let candidateWIDs: [CGWindowID] = [
                AXHelpers.uint32(node, "AXWindowID" as CFString) ?? 0,
                AXHelpers.uint32(node, "wid" as CFString) ?? 0,
                AXHelpers.windowID(of: node),
            ]
            for wid in candidateWIDs where wid != 0 {
                if let resolved = resolveWindowByID(
                    wid, excludingPIDs: [wmPID, dockPID], fallbackList: cfList)
                {
                    return resolved
                }
            }

            // 4. macOS 27 `AXIdentifier` (`<bundleID>.space.<id>`) + `AXTitle` / `AXDescription`.
            let bundleID = MissionControlHitPolicy.parseBundleID(fromIdentifier: ident)
            let title = AXHelpers.string(node, kAXTitleAttribute as CFString)
            let desc = AXHelpers.string(node, kAXDescriptionAttribute as CFString)
            if let targetPID = MissionControlHitPolicy.matchRunningAppPID(
                bundleID: bundleID, title: title, description: desc, candidates: runningCandidates)
            {
                let matchedWin = matchMissionControlAXWindow(pid: targetPID, title: title)
                let wid = matchedWin.map { AXHelpers.windowID(of: $0) } ?? 0
                return .missionControlWindow(pid: targetPID, windowID: wid, axWindow: matchedWin)
            }

            current = AXHelpers.element(node, kAXParentAttribute as CFString)
        }
        return nil
    }

    private func resolveWindowByID(
        _ wid: CGWindowID,
        excludingPIDs: Set<pid_t>,
        fallbackList: CFArray
    ) -> ResolvedTarget? {
        func extract(from list: CFArray) -> (pid_t, CGRect)? {
            let count = CFArrayGetCount(list)
            for i in 0..<count {
                guard let ptr = CFArrayGetValueAtIndex(list, i) else { continue }
                let info = unsafeBitCast(ptr, to: CFDictionary.self)
                guard let num = Self.cfInt(info, kCGWindowNumber), CGWindowID(num) == wid,
                    let pidVal = Self.cfInt(info, kCGWindowOwnerPID)
                else { continue }
                let pid = pid_t(pidVal)
                guard !excludingPIDs.contains(pid) else { return nil }
                return (pid, Self.cfBounds(info) ?? .zero)
            }
            return nil
        }

        let found: (pid_t, CGRect)? =
            extract(from: fallbackList)
            ?? CGWindowListCopyWindowInfo([.optionIncludingWindow], wid).flatMap { extract(from: $0) }
        guard let (pid, bounds) = found else { return nil }
        let axWin = matchAXWindow(pid: pid, windowID: wid, bounds: bounds)
        return .missionControlWindow(pid: pid, windowID: wid, axWindow: axWin)
    }

    private func matchMissionControlAXWindow(pid: pid_t, title: String?) -> AXUIElement? {
        let windows = dockCandidateWindows(for: pid)
        if let title, !title.isEmpty {
            if let exact = windows.first(where: {
                AXHelpers.string($0, kAXTitleAttribute as CFString) == title
            }) {
                return exact
            }
            if let partial = windows.first(where: {
                guard let wt = AXHelpers.string($0, kAXTitleAttribute as CFString), !wt.isEmpty
                else { return false }
                return wt.localizedCaseInsensitiveContains(title)
                    || title.localizedCaseInsensitiveContains(wt)
            }) {
                return partial
            }
        }
        return windows.first(where: { !isWindowMinimized($0) }) ?? windows.first
    }

    private func resolveDockApp(at cursor: CGPoint, windowList: CFArray) -> pid_t? {
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        let count = CFArrayGetCount(windowList)
        var dockPID: pid_t?
        for i in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(windowList, i) else { continue }
            let info = unsafeBitCast(ptr, to: CFDictionary.self)
            guard let layer = Self.cfInt(info, kCGWindowLayer) else { continue }
            if layer < dockLevel { break }  // Front-to-back order: no Dock window behind layer 20.
            guard layer == dockLevel else { continue }
            if let alpha = Self.cfDouble(info, kCGWindowAlpha), alpha < 0.05 { continue }
            guard let pidVal = Self.cfInt(info, kCGWindowOwnerPID) else { continue }
            let pid = pid_t(pidVal)
            guard pid == cachedDockPID || Self.cfString(info, kCGWindowOwnerName) == "Dock",
                let bounds = Self.cfBounds(info),
                bounds.insetBy(dx: -48, dy: -48).contains(cursor)
            else { continue }
            dockPID = pid
            break
        }
        guard let dockPID else { return nil }

        let dockApp: AXUIElement
        if cachedDockPID == dockPID, let cached = cachedDockAXApp {
            dockApp = cached
        } else {
            let created = AXUIElementCreateApplication(dockPID)
            AXUIElementSetMessagingTimeout(created, 0.08)
            cachedDockPID = dockPID
            cachedDockAXApp = created
            dockApp = created
        }

        var hit: AXUIElement?
        guard
            AXUIElementCopyElementAtPosition(dockApp, Float(cursor.x), Float(cursor.y), &hit) == .success,
            let rawEl = hit,
            let dockItem = findApplicationDockItem(from: rawEl)
        else { return nil }

        // Reject if a context menu, Spotlight, or another app's overlay covers the Dock icon.
        var sysHit: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(cursor.x), Float(cursor.y), &sysHit)
            == .success,
            let sysEl = sysHit
        {
            var sysPID: pid_t = 0
            if AXUIElementGetPid(sysEl, &sysPID) == .success, sysPID != dockPID {
                return nil
            }
            if isAXMenuElement(sysEl) {
                return nil
            }
        }

        // Only target running applications.
        var runningObj: AnyObject?
        guard
            AXUIElementCopyAttributeValue(
                dockItem, "AXIsApplicationRunning" as CFString, &runningObj) == .success,
            (runningObj as? Bool) == true
        else { return nil }

        var urlObj: AnyObject?
        let itemURL: URL? =
            (AXUIElementCopyAttributeValue(dockItem, kAXURLAttribute as CFString, &urlObj) == .success)
            ? (urlObj as? URL)
            : nil
        let itemTitle = AXHelpers.string(dockItem, kAXTitleAttribute as CFString)

        let stdPath = itemURL?.standardizedFileURL.path
        let itemBundleID = itemURL.flatMap { Bundle(url: $0)?.bundleIdentifier }

        let runningApps = NSWorkspace.shared.runningApplications
        // Fast pass without expensive per-app symlink resolution on disk.
        let fastCandidates: [DockAppCandidate] = runningApps.map { app in
            DockAppCandidate(
                pid: app.processIdentifier,
                bundleURLPath: app.bundleURL?.standardizedFileURL.path,
                resolvedBundleURLPath: nil,
                bundleIdentifier: app.bundleIdentifier,
                localizedName: app.localizedName,
                isRegularApp: app.activationPolicy == .regular
            )
        }
        if let matched = DockAppMatcher.matchPID(
            itemURLPath: stdPath,
            resolvedItemURLPath: nil,
            itemBundleIdentifier: itemBundleID,
            itemTitle: itemTitle,
            candidates: fastCandidates
        ) {
            return matched
        }

        // Fallback pass resolving symlinks only if fast pass missed.
        let resolvedPath = itemURL?.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedCandidates: [DockAppCandidate] = runningApps.map { app in
            DockAppCandidate(
                pid: app.processIdentifier,
                bundleURLPath: app.bundleURL?.standardizedFileURL.path,
                resolvedBundleURLPath: app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path,
                bundleIdentifier: app.bundleIdentifier,
                localizedName: app.localizedName,
                isRegularApp: app.activationPolicy == .regular
            )
        }
        return DockAppMatcher.matchPID(
            itemURLPath: stdPath,
            resolvedItemURLPath: resolvedPath,
            itemBundleIdentifier: itemBundleID,
            itemTitle: itemTitle,
            candidates: resolvedCandidates
        )
    }

    private func findApplicationDockItem(from element: AXUIElement) -> AXUIElement? {
        var current = element
        for _ in 0..<4 {
            if AXHelpers.string(current, kAXRoleAttribute as CFString) == (kAXDockItemRole as String) {
                if AXHelpers.string(current, kAXSubroleAttribute as CFString) == "AXApplicationDockItem" {
                    return current
                }
                return nil
            }
            guard let parent = AXHelpers.element(current, kAXParentAttribute as CFString) else {
                break
            }
            current = parent
        }
        return nil
    }

    private func isAXMenuElement(_ element: AXUIElement) -> Bool {
        var current = element
        for _ in 0..<4 {
            if let role = AXHelpers.string(current, kAXRoleAttribute as CFString) {
                if role == (kAXMenuRole as String)
                    || role == (kAXMenuItemRole as String)
                    || role == (kAXMenuBarRole as String)
                    || role == (kAXMenuBarItemRole as String)
                {
                    return true
                }
                if role == (kAXDockItemRole as String) || role == (kAXListRole as String) {
                    return false
                }
            }
            guard let parent = AXHelpers.element(current, kAXParentAttribute as CFString) else {
                break
            }
            current = parent
        }
        return false
    }

    private func isAXMenuOrPopoverElement(_ element: AXUIElement) -> Bool {
        var current = element
        for _ in 0..<6 {
            if let role = AXHelpers.string(current, kAXRoleAttribute as CFString) {
                if role == (kAXMenuRole as String)
                    || role == (kAXMenuItemRole as String)
                    || role == (kAXMenuBarRole as String)
                    || role == (kAXMenuBarItemRole as String)
                    || role == (kAXPopoverRole as String)
                {
                    return true
                }
                if role == (kAXDockItemRole as String)
                    || role == (kAXListRole as String)
                    || role == (kAXWindowRole as String)
                {
                    return false
                }
            }
            guard let parent = AXHelpers.element(current, kAXParentAttribute as CFString) else {
                break
            }
            current = parent
        }
        return false
    }

    private func axWindow(containing element: AXUIElement) -> AXUIElement? {
        if let win = AXHelpers.element(element, kAXWindowAttribute as CFString) {
            return win
        }
        var current = element
        for _ in 0..<8 {
            if let role = AXHelpers.string(current, kAXRoleAttribute as CFString),
                role == (kAXWindowRole as String)
                    || role == (kAXSheetRole as String)
                    || role == (kAXPopoverRole as String)
                    || role == (kAXDrawerRole as String)
            {
                return current
            }
            guard let parent = AXHelpers.element(current, kAXParentAttribute as CFString) else {
                break
            }
            current = parent
        }
        return nil
    }

    private func resolveTitlebarWindow(
        at cursor: CGPoint, windowList cfList: CFArray
    ) -> ResolvedWindow? {
        let count = CFArrayGetCount(cfList)
        for i in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(cfList, i) else { continue }
            let info = unsafeBitCast(ptr, to: CFDictionary.self)
            guard let layer = Self.cfInt(info, kCGWindowLayer) else { continue }
            let alpha = Self.cfDouble(info, kCGWindowAlpha) ?? 1.0
            let owner = Self.cfString(info, kCGWindowOwnerName)

            if layer > 0 {
                if let bounds = Self.cfBounds(info),
                    WindowTitlebarHitPolicy.isBlockingNotificationOverlay(
                        layer: layer, alpha: alpha, owner: owner, bounds: bounds, cursor: cursor)
                {
                    return nil
                }
                continue
            }
            guard layer == 0, alpha >= 0.05 else { continue }
            if WindowTitlebarHitPolicy.isSystemChromeOwner(owner) { continue }
            guard
                let bounds = Self.cfBounds(info),
                bounds.width >= 120, bounds.height >= 80,
                bounds.contains(cursor),
                let pidVal = Self.cfInt(info, kCGWindowOwnerPID)
            else { continue }
            let pid = pid_t(pidVal)

            let yFromTop = cursor.y - bounds.minY
            guard yFromTop >= -2 && yFromTop <= 58 else { return nil }

            let cgWindowID = CGWindowID(Self.cfInt(info, kCGWindowNumber) ?? 0)

            // Verify via WindowServer's interactive AX hit-test that no Notification banner,
            // Control Center / Spotlight / menu / popover / floating panel is receiving input
            // above this titlebar (click-through notch/HUD overlays pass straight through).
            var sysHit: AXUIElement?
            let hasSysHit =
                AXUIElementCopyElementAtPosition(
                    systemWide, Float(cursor.x), Float(cursor.y), &sysHit) == .success
            if hasSysHit, let sysEl = sysHit {
                var rawPID: pid_t = 0
                let hitPID: pid_t? =
                    AXUIElementGetPid(sysEl, &rawPID) == .success ? rawPID : nil
                let hitWinID: CGWindowID? =
                    axWindow(containing: sysEl).map { AXHelpers.windowID(of: $0) }
                if WindowTitlebarHitPolicy.isObscuredByInteractiveHit(
                    candidatePID: pid,
                    candidateWindowID: cgWindowID,
                    hitPID: hitPID,
                    hitWindowID: hitWinID,
                    hitIsMenuOrPopover: isAXMenuOrPopoverElement(sysEl)
                ) {
                    return nil
                }
            }

            if pid == selfPID {
                guard yFromTop <= 42 else { return nil }
                let winNum = Int(cgWindowID)
                let resizable: Bool = DispatchQueue.main.sync {
                    guard let nsWin = NSApp.windows.first(where: {
                        $0.windowNumber > 0 && $0.windowNumber == winNum
                    }) else { return false }
                    return nsWin.styleMask.contains(.resizable) && nsWin.minSize != nsWin.maxSize
                }
                return ResolvedWindow(
                    pid: pid, windowID: cgWindowID, axWindow: nil,
                    currentFrame: bounds, visibleScreenFrame: visibleFrameCG(for: bounds),
                    isResizable: resizable
                )
            }

            if yFromTop > 44 {
                guard let sysEl = sysHit, isAXTitlebar(element: sysEl) else { return nil }
            }

            let axWin = matchAXWindow(pid: pid, windowID: cgWindowID, bounds: bounds)
            let frame = axWin.flatMap(AXHelpers.frame(of:)) ?? bounds
            var resizable = true
            if let axWin {
                var sizeSettable: DarwinBoolean = false
                if AXUIElementIsAttributeSettable(axWin, kAXSizeAttribute as CFString, &sizeSettable)
                    == .success
                {
                    resizable = sizeSettable.boolValue
                }
            }
            return ResolvedWindow(
                pid: pid,
                windowID: cgWindowID,
                axWindow: axWin,
                currentFrame: frame,
                visibleScreenFrame: visibleFrameCG(for: frame),
                isResizable: resizable
            )
        }
        return nil
    }

    private func isAXTitlebar(element: AXUIElement) -> Bool {
        var current = element
        for _ in 0..<8 {
            if let role = AXHelpers.string(current, kAXRoleAttribute as CFString) {
                if role == "AXTitleBar" || role == (kAXToolbarRole as String) { return true }
                if role == (kAXWindowRole as String) { return false }
            }
            guard let parent = AXHelpers.element(current, kAXParentAttribute as CFString) else {
                break
            }
            current = parent
        }
        return false
    }

    private func matchAXWindow(
        pid: pid_t, windowID: CGWindowID, bounds: CGRect
    ) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        var obj: AnyObject?
        guard
            AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &obj) == .success,
            let windows = obj as? [AXUIElement]
        else { return nil }

        if windowID != 0,
            let matched = windows.first(where: { AXHelpers.windowID(of: $0) == windowID })
        {
            return matched
        }
        for win in windows {
            guard let frame = AXHelpers.frame(of: win) else { continue }
            if abs(frame.origin.x - bounds.origin.x) < 8
                && abs(frame.origin.y - bounds.origin.y) < 8
                && abs(frame.width - bounds.width) < 16
                && abs(frame.height - bounds.height) < 16
            {
                return win
            }
        }
        return windows.count == 1 ? windows.first : nil
    }

    // MARK: - Execution (Instant Double-Tap & Deferred Lifecycle Actions)

    private func executeInstantActionLocked(_ resolved: ResolvedWindowGesture, on target: ResolvedTarget) {
        let action = resolved.action
        let haptics = config.hapticsEnabled
        let showTooltip = config.showTooltips

        if case .window(let window) = target {
            if action == .restoreOrCenter {
                let prevSaved = savedFrames[window.windowID]
                let restore = WindowRestoreTarget.resolve(
                    savedRecord: prevSaved,
                    currentFrame: window.currentFrame,
                    visibleFrame: window.visibleScreenFrame
                )
                if restore.consumedSaved {
                    clearSavedFrame(for: window.windowID)
                }
                let displayAction: WindowGestureAction = restore.didRestore ? .restoreOrCenter : .center

                DispatchQueue.main.async {
                    if showTooltip {
                        WindowGestureTooltip.shared.flash(action: displayAction)
                    }
                    if haptics {
                        NSHapticFeedbackManager.defaultPerformer.perform(
                            .alignment, performanceTime: .now)
                    }
                }
                scheduleWindowMove(
                    window: window,
                    from: window.currentFrame,
                    to: restore.target,
                    animate: config.animateResize
                )
                return
            }

            if action.isLiveGeometric {
                if let targetFrame = WindowSnapGeometry.targetFrame(
                    for: action,
                    currentFrame: window.currentFrame,
                    visibleFrame: window.visibleScreenFrame,
                    almostMaxPercent: resolved.almostMaxPercent
                ) {
                    let endNorm = normalizedRect(targetFrame, in: window.visibleScreenFrame)
                    DispatchQueue.main.async {
                        if showTooltip {
                            WindowGestureTooltip.shared.flash(action: action, normalizedRegion: endNorm)
                        }
                        if haptics {
                            NSHapticFeedbackManager.defaultPerformer.perform(
                                .alignment, performanceTime: .now)
                        }
                    }
                    if action != .center {
                        rememberPreSnapFrame(
                            window.currentFrame, snappedTo: targetFrame, for: window.windowID)
                    } else {
                        clearSavedFrame(for: window.windowID)
                    }
                    scheduleWindowMove(
                        window: window,
                        from: window.currentFrame,
                        to: targetFrame,
                        animate: config.animateResize
                    )
                }
                return
            }
        }

        DispatchQueue.main.async {
            if showTooltip {
                WindowGestureTooltip.shared.flash(action: action)
            }
            if haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
        executeDeferredActionLocked(action, on: target)
    }

    private func executeDeferredActionLocked(_ action: WindowGestureAction, on target: ResolvedTarget) {
        switch target {
        case .dockApp(let pid):
            executeDockActionLocked(action, pid: pid)
        case .missionControlWindow(let pid, let wid, let axWin):
            executeMissionControlActionLocked(action, pid: pid, windowID: wid, axWindow: axWin)
        case .window(let window):
            executeWindowDeferredActionLocked(action, on: window)
        }
    }

    private func executeMissionControlActionLocked(
        _ action: WindowGestureAction,
        pid: pid_t,
        windowID: CGWindowID,
        axWindow: AXUIElement?
    ) {
        if pid == selfPID {
            DispatchQueue.main.async {
                let matched =
                    (windowID != 0
                        ? NSApp.windows.first(where: { $0.windowNumber == Int(windowID) })
                        : nil)
                    ?? NSApp.keyWindow
                    ?? NSApp.windows.first(where: { $0.isVisible })
                switch action {
                case .closeWindow: matched?.performClose(nil)
                case .minimize, .restoreOrMinimize: matched?.miniaturize(nil)
                case .hideApp, .restoreOrHide: NSApp.hide(nil)
                case .quitApp: NSApp.terminate(nil)
                case .toggleFullscreen: matched?.toggleFullScreen(nil)
                default: break
                }
            }
            return
        }

        switch action {
        case .quitApp:
            DispatchQueue.main.async { NSRunningApplication(processIdentifier: pid)?.terminate() }

        case .hideApp, .restoreOrHide:
            hideApplication(pid: pid)

        case .closeWindow:
            if let axWindow,
                let closeBtn = AXHelpers.element(axWindow, kAXCloseButtonAttribute as CFString)
            {
                AXUIElementSetMessagingTimeout(axWindow, 0.20)
                _ = AXUIElementPerformAction(closeBtn, kAXPressAction as CFString)
            } else {
                executeDockActionLocked(.closeWindow, pid: pid)
            }

        case .minimize, .restoreOrMinimize:
            if let axWindow {
                AXUIElementSetMessagingTimeout(axWindow, 0.20)
                if AXUIElementSetAttributeValue(
                    axWindow, kAXMinimizedAttribute as CFString, kCFBooleanTrue) != .success,
                    let minBtn = AXHelpers.element(axWindow, kAXMinimizeButtonAttribute as CFString)
                {
                    _ = AXUIElementPerformAction(minBtn, kAXPressAction as CFString)
                }
            } else {
                executeDockActionLocked(.minimize, pid: pid)
            }

        case .toggleFullscreen:
            if let axWindow {
                performToggleFullscreen(on: axWindow, pid: pid, unminimizeFirst: true)
            } else {
                toggleDockFullscreenLocked(pid: pid)
            }

        default:
            break
        }
    }

    private func executeDockActionLocked(_ action: WindowGestureAction, pid: pid_t) {
        if pid == selfPID {
            DispatchQueue.main.async {
                switch action {
                case .closeWindow: NSApp.keyWindow?.close()
                case .minimize, .restoreOrMinimize:
                    for w in NSApp.windows where w.isVisible && !w.isMiniaturized {
                        w.miniaturize(nil)
                    }
                case .hideApp, .restoreOrHide: NSApp.hide(nil)
                case .quitApp: NSApp.terminate(nil)
                case .toggleFullscreen:
                    (NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }))?
                        .toggleFullScreen(nil)
                default: break
                }
            }
            return
        }

        switch action {
        case .quitApp:
            DispatchQueue.main.async { NSRunningApplication(processIdentifier: pid)?.terminate() }

        case .hideApp, .restoreOrHide:
            hideApplication(pid: pid)

        case .minimize, .restoreOrMinimize:
            let windows = dockCandidateWindows(for: pid)
            let minimizable = windows.filter { win in
                !isWindowMinimized(win)
                    && (AXHelpers.element(win, kAXMinimizeButtonAttribute as CFString) != nil
                        || AXHelpers.string(win, kAXSubroleAttribute as CFString)
                            == (kAXStandardWindowSubrole as String))
            }
            let targets = minimizable.isEmpty ? windows.filter { !isWindowMinimized($0) } : minimizable
            for win in targets {
                AXUIElementSetMessagingTimeout(win, 0.20)
                if AXUIElementSetAttributeValue(
                    win, kAXMinimizedAttribute as CFString, kCFBooleanTrue) != .success,
                    let minBtn = AXHelpers.element(win, kAXMinimizeButtonAttribute as CFString)
                {
                    _ = AXUIElementPerformAction(minBtn, kAXPressAction as CFString)
                }
            }

        case .closeWindow:
            let windows = dockCandidateWindows(for: pid)
            let preferred =
                windows.first(where: {
                    !isWindowMinimized($0)
                        && AXHelpers.element($0, kAXCloseButtonAttribute as CFString) != nil
                })
                ?? windows.first(where: {
                    AXHelpers.element($0, kAXCloseButtonAttribute as CFString) != nil
                })
            if let targetWin = preferred,
                let closeBtn = AXHelpers.element(targetWin, kAXCloseButtonAttribute as CFString)
            {
                AXUIElementSetMessagingTimeout(targetWin, 0.20)
                _ = AXUIElementPerformAction(closeBtn, kAXPressAction as CFString)
            }

        case .toggleFullscreen:
            toggleDockFullscreenLocked(pid: pid)

        default:
            break
        }
    }

    private func toggleDockFullscreenLocked(pid: pid_t) {
        let wasHidden = NSRunningApplication(processIdentifier: pid)?.isHidden == true
        if wasHidden {
            DispatchQueue.main.async {
                guard let app = NSRunningApplication(processIdentifier: pid) else { return }
                app.unhide()
                app.activate()
            }
            queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                guard let self, let win = self.pickDockFullscreenWindow(for: pid) else { return }
                self.performToggleFullscreen(on: win, pid: pid, unminimizeFirst: true)
            }
            return
        }

        guard let win = pickDockFullscreenWindow(for: pid) else { return }
        performToggleFullscreen(on: win, pid: pid, unminimizeFirst: true)
    }

    private func pickDockFullscreenWindow(for pid: pid_t) -> AXUIElement? {
        let windows = dockCandidateWindows(for: pid)
        return windows.first(where: { !isWindowMinimized($0) && supportsFullscreen($0) })
            ?? windows.first(where: { supportsFullscreen($0) })
            ?? windows.first(where: { !isWindowMinimized($0) })
            ?? windows.first
    }

    private func supportsFullscreen(_ win: AXUIElement) -> Bool {
        var val: AnyObject?
        if AXUIElementCopyAttributeValue(win, "AXFullScreen" as CFString, &val) == .success,
            val is Bool
        {
            return true
        }
        return AXHelpers.element(win, kAXFullScreenButtonAttribute as CFString) != nil
    }

    private func performToggleFullscreen(
        on win: AXUIElement, pid: pid_t, unminimizeFirst: Bool
    ) {
        AXUIElementSetMessagingTimeout(win, 0.20)
        if unminimizeFirst && isWindowMinimized(win) {
            _ = AXUIElementSetAttributeValue(
                win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            DispatchQueue.main.async { NSRunningApplication(processIdentifier: pid)?.activate() }
            queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                self?.performToggleFullscreen(on: win, pid: pid, unminimizeFirst: false)
            }
            return
        }

        var val: AnyObject?
        if AXUIElementCopyAttributeValue(win, "AXFullScreen" as CFString, &val) == .success,
            let isFS = val as? Bool
        {
            let targetFS = !isFS
            if targetFS {
                _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                DispatchQueue.main.async { NSRunningApplication(processIdentifier: pid)?.activate() }
            }
            if AXUIElementSetAttributeValue(
                win, "AXFullScreen" as CFString, targetFS as CFBoolean) != .success,
                let fsBtn = AXHelpers.element(win, kAXFullScreenButtonAttribute as CFString)
            {
                _ = AXUIElementPerformAction(fsBtn, kAXPressAction as CFString)
            }
        } else if let fsBtn = AXHelpers.element(win, kAXFullScreenButtonAttribute as CFString) {
            _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            DispatchQueue.main.async { NSRunningApplication(processIdentifier: pid)?.activate() }
            _ = AXUIElementPerformAction(fsBtn, kAXPressAction as CFString)
        }
    }

    /// Collects an app's candidate windows in priority order (focused → main → AXWindows list).
    /// Including `kAXFocusedWindowAttribute` and `kAXMainWindowAttribute` ensures Dock gestures work
    /// even when the app's windows live on another Space where `kAXWindowsAttribute` returns empty.
    private func dockCandidateWindows(for pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var ordered: [AXUIElement] = []

        func appendUnique(_ win: AXUIElement) {
            let wid = AXHelpers.windowID(of: win)
            let exists = ordered.contains { existing in
                if wid != 0 && AXHelpers.windowID(of: existing) == wid { return true }
                return CFEqual(existing, win)
            }
            if !exists { ordered.append(win) }
        }

        if let focused = AXHelpers.element(app, kAXFocusedWindowAttribute as CFString) {
            appendUnique(focused)
        }
        if let main = AXHelpers.element(app, kAXMainWindowAttribute as CFString) {
            appendUnique(main)
        }
        var winsObj: AnyObject?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &winsObj) == .success,
            let wins = winsObj as? [AXUIElement]
        {
            for w in wins { appendUnique(w) }
        }
        return ordered
    }

    private func isWindowMinimized(_ win: AXUIElement) -> Bool {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &val) == .success
        else { return false }
        return (val as? Bool) == true
    }

    private func executeWindowDeferredActionLocked(_ action: WindowGestureAction, on window: ResolvedWindow) {
        if action.isSpaceMove {
            let movingRight = (action == .moveSpaceRight)
            spaceMoveQueue.async { [self] in
                self.moveWindowToAdjacentSpace(window: window, movingRight: movingRight)
            }
            return
        }

        if window.pid == selfPID {
            if action == .restoreOrHide {
                let prevSaved = savedFrames[window.windowID]
                let restore = WindowRestoreTarget.resolve(
                    savedRecord: prevSaved,
                    currentFrame: window.currentFrame,
                    visibleFrame: window.visibleScreenFrame
                )
                if restore.didRestore {
                    clearSavedFrame(for: window.windowID)
                    scheduleWindowMove(
                        window: window, from: window.currentFrame, to: restore.target,
                        animate: config.animateResize)
                    return
                }
                clearSavedFrame(for: window.windowID)
            }
            let winID = Int(window.windowID)
            DispatchQueue.main.async {
                guard let nsWin = NSApp.windows.first(where: {
                    $0.windowNumber > 0 && $0.windowNumber == winID
                }) else { return }
                switch action {
                case .closeWindow: nsWin.close()
                case .minimize, .restoreOrMinimize: nsWin.miniaturize(nil)
                case .hideApp, .restoreOrHide: NSApp.hide(nil)
                case .quitApp: NSApp.terminate(nil)
                default: break
                }
            }
            return
        }

        guard let axWin = window.axWindow else { return }
        AXUIElementSetMessagingTimeout(axWin, 0.20)

        switch action {
        case .minimize:
            _ = AXUIElementSetAttributeValue(
                axWin, kAXMinimizedAttribute as CFString, kCFBooleanTrue)

        case .restoreOrMinimize:
            let prevSaved = savedFrames[window.windowID]
            let restore = WindowRestoreTarget.resolve(
                savedRecord: prevSaved,
                currentFrame: window.currentFrame,
                visibleFrame: window.visibleScreenFrame
            )
            if restore.didRestore {
                clearSavedFrame(for: window.windowID)
                scheduleWindowMove(
                    window: window, from: window.currentFrame, to: restore.target,
                    animate: config.animateResize)
            } else {
                clearSavedFrame(for: window.windowID)
                _ = AXUIElementSetAttributeValue(
                    axWin, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            }

        case .restoreOrHide:
            let prevSaved = savedFrames[window.windowID]
            let restore = WindowRestoreTarget.resolve(
                savedRecord: prevSaved,
                currentFrame: window.currentFrame,
                visibleFrame: window.visibleScreenFrame
            )
            if restore.didRestore {
                clearSavedFrame(for: window.windowID)
                scheduleWindowMove(
                    window: window, from: window.currentFrame, to: restore.target,
                    animate: config.animateResize)
            } else {
                clearSavedFrame(for: window.windowID)
                hideApplication(pid: window.pid)
            }

        case .closeWindow:
            if let closeBtn = AXHelpers.element(axWin, kAXCloseButtonAttribute as CFString) {
                _ = AXUIElementPerformAction(closeBtn, kAXPressAction as CFString)
            }

        case .quitApp:
            let pid = window.pid
            DispatchQueue.main.async { NSRunningApplication(processIdentifier: pid)?.terminate() }

        case .hideApp:
            hideApplication(pid: window.pid)

        case .toggleFullscreen:
            var val: AnyObject?
            if AXUIElementCopyAttributeValue(axWin, "AXFullScreen" as CFString, &val) == .success,
                let isFS = val as? Bool
            {
                _ = AXUIElementSetAttributeValue(
                    axWin, "AXFullScreen" as CFString, (!isFS) as CFBoolean)
            } else if let fsBtn = AXHelpers.element(axWin, kAXFullScreenButtonAttribute as CFString)
            {
                _ = AXUIElementPerformAction(fsBtn, kAXPressAction as CFString)
            }

        default:
            break
        }
    }

    private func hideApplication(pid: pid_t) {
        DispatchQueue.main.async {
            if NSRunningApplication(processIdentifier: pid)?.hide() == true {
                return
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.20)
            _ = AXUIElementSetAttributeValue(app, kAXHiddenAttribute as CFString, kCFBooleanTrue)
        }
    }

    // MARK: - Move Window Between Mission Control Spaces

    private func moveWindowToAdjacentSpace(window: ResolvedWindow, movingRight: Bool) {
        guard hasAdjacentDesktopSpace(for: window.currentFrame, movingRight: movingRight) else {
            return
        }

        // Let WindowGestureTooltip finish ordering out & restoring cursor on the main thread first.
        usleep(28_000)

        let initialSpaceID = currentSpaceID(for: window.currentFrame)

        // Fast, 100% reliable in-process path for Bespoke's own windows (e.g. Bespoke Settings
        // floating over a fullscreen app Space where macOS blocks titlebar-drag Space exits).
        if window.pid == selfPID {
            let detached: Bool = DispatchQueue.main.sync {
                guard let nsWin = NSApp.windows.first(where: {
                    $0.windowNumber > 0 && $0.windowNumber == Int(window.windowID)
                }) else { return false }
                nsWin.orderOut(nil)
                return true
            }
            if detached {
                usleep(25_000)
                SpaceSwitcher.triggerSpaceSwitch(right: movingRight)
                waitForSpaceChange(from: initialSpaceID, windowFrame: window.currentFrame, maxWaitMs: 650)
                usleep(85_000)
                let winID = Int(window.windowID)
                DispatchQueue.main.sync {
                    guard let nsWin = NSApp.windows.first(where: { $0.windowNumber == winID }) else {
                        return
                    }
                    let originalBehavior = nsWin.collectionBehavior
                    var moveBehavior = originalBehavior
                    moveBehavior.remove(.canJoinAllSpaces)
                    moveBehavior.insert(.moveToActiveSpace)
                    nsWin.collectionBehavior = moveBehavior
                    nsWin.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) {
                        nsWin.collectionBehavior = originalBehavior
                    }
                }
                return
            }
        }

        let origCursor = CGEvent(source: nil)?.location
            ?? CGPoint(x: window.currentFrame.midX, y: window.currentFrame.minY + 13)
        let grabPoint = WindowSpaceHelper.titlebarGrabPoint(
            windowFrame: window.currentFrame, cursor: origCursor)

        // Ensure the target window is raised and frontmost so the titlebar grab lands cleanly.
        if let axWin = window.axWindow {
            _ = AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
        }
        let pid = window.pid
        let needsActivate = DispatchQueue.main.sync { () -> Bool in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            if app.isActive { return false }
            app.activate()
            return true
        }
        if needsActivate {
            usleep(30_000)
        }

        // Private event source with ZERO local-event suppression so synthetic mouse drags are never
        // swallowed (CGWarpMouseCursorPosition's default 250ms suppression is avoided completely)
        // and held trigger modifiers (e.g. ⌃) never turn leftMouseDown into Control-click.
        guard let src = CGEventSource(stateID: .privateState) else { return }
        src.localEventsSuppressionInterval = 0

        let needsReposition = hypot(origCursor.x - grabPoint.x, origCursor.y - grabPoint.y) > 2
        if needsReposition {
            if let move = CGEvent(
                mouseEventSource: src, mouseType: .mouseMoved,
                mouseCursorPosition: grabPoint, mouseButton: .left
            ) {
                move.flags = []
                move.post(tap: .cgSessionEventTap)
            }
            usleep(12_000)
        }

        // 1. Grab window titlebar via .cgSessionEventTap with clean flags = [] (never Control-click).
        if let down = CGEvent(
            mouseEventSource: src, mouseType: .leftMouseDown,
            mouseCursorPosition: grabPoint, mouseButton: .left
        ) {
            down.flags = []
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            down.post(tap: .cgSessionEventTap)
        }
        usleep(18_000)

        // 2. Smooth 6pt drag (3 steps × 2pt) exceeds AppKit/Electron's 4-5pt drag threshold so
        //    WindowServer reliably enters live window-drag mode before the Space switch fires.
        for step in 1...3 {
            let pt = CGPoint(x: grabPoint.x + CGFloat(step * 2), y: grabPoint.y)
            if let drag = CGEvent(
                mouseEventSource: src, mouseType: .leftMouseDragged,
                mouseCursorPosition: pt, mouseButton: .left
            ) {
                drag.flags = []
                drag.setIntegerValueField(.mouseEventDeltaX, value: 2)
                drag.post(tap: .cgSessionEventTap)
            }
            usleep(12_000)
        }
        usleep(28_000)

        // 3. Trigger macOS native Space switch via SpaceSwitcher's augmented kCGSEventDockControl
        //    swipe while WindowServer is holding our dragged window (no symbolic-hotkey beep!).
        SpaceSwitcher.triggerSpaceSwitch(right: movingRight)

        // 4. Hold drag until the Space transition commits (up to 650ms), undo the 6pt nudge, and release.
        waitForSpaceChange(from: initialSpaceID, windowFrame: window.currentFrame, maxWaitMs: 650)
        usleep(85_000)
        if let restoreDrag = CGEvent(
            mouseEventSource: src, mouseType: .leftMouseDragged,
            mouseCursorPosition: grabPoint, mouseButton: .left
        ) {
            restoreDrag.flags = []
            restoreDrag.setIntegerValueField(.mouseEventDeltaX, value: -6)
            restoreDrag.post(tap: .cgSessionEventTap)
        }
        usleep(14_000)
        if let up = CGEvent(
            mouseEventSource: src, mouseType: .leftMouseUp,
            mouseCursorPosition: grabPoint, mouseButton: .left
        ) {
            up.flags = []
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            up.post(tap: .cgSessionEventTap)
        }

        if needsReposition {
            usleep(12_000)
            if let back = CGEvent(
                mouseEventSource: src, mouseType: .mouseMoved,
                mouseCursorPosition: origCursor, mouseButton: .left
            ) {
                back.flags = []
                back.post(tap: .cgSessionEventTap)
            }
        }
    }

    private func waitForSpaceChange(from initialID: Int?, windowFrame: CGRect, maxWaitMs: Int) {
        guard let initialID else {
            usleep(260_000)
            return
        }
        var waited = 0
        while waited < maxWaitMs {
            usleep(25_000)
            waited += 25
            if let nowID = currentSpaceID(for: windowFrame), nowID != initialID {
                return
            }
        }
    }

    private func currentSpaceID(for windowFrame: CGRect) -> Int? {
        let cid = windowSpaceMainConnectionID()
        guard let rawDisplays = windowCopyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]],
            !rawDisplays.isEmpty
        else { return nil }

        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        var targetUUID: String?
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(center, 1, &displayID, &count) == .success, count > 0,
            let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        {
            targetUUID = (CFUUIDCreateString(nil, cfUUID) as String).uppercased()
        }

        let matched = rawDisplays.first(where: { d in
            guard let id = (d["Display Identifier"] as? String)?.uppercased() else { return false }
            return targetUUID != nil && id == targetUUID
        }) ?? (rawDisplays.count == 1 ? rawDisplays.first : nil)

        guard
            let currentSpace = matched?["Current Space"] as? [String: Any],
            let currentID = (currentSpace["ManagedSpaceID"] as? NSNumber)?.intValue
        else { return nil }
        return currentID
    }

    private func hasAdjacentDesktopSpace(for windowFrame: CGRect, movingRight: Bool) -> Bool {
        let cid = windowSpaceMainConnectionID()
        guard let rawDisplays = windowCopyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]],
            !rawDisplays.isEmpty
        else {
            return true
        }

        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        var targetUUID: String?
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(center, 1, &displayID, &count) == .success, count > 0,
            let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        {
            targetUUID = (CFUUIDCreateString(nil, cfUUID) as String).uppercased()
        }

        let matchedDisplay: [String: Any]? =
            rawDisplays.first(where: { d in
                guard let id = (d["Display Identifier"] as? String)?.uppercased() else { return false }
                if let targetUUID, id == targetUUID { return true }
                return false
            })
            ?? (rawDisplays.count == 1 ? rawDisplays.first : nil)

        guard
            let display = matchedDisplay,
            let currentSpace = display["Current Space"] as? [String: Any],
            let currentID = (currentSpace["ManagedSpaceID"] as? NSNumber)?.intValue,
            let spacesArr = display["Spaces"] as? [[String: Any]]
        else {
            return true
        }

        let entries: [WindowSpaceHelper.ManagedSpaceEntry] = spacesArr.compactMap { s in
            guard
                let id = (s["ManagedSpaceID"] as? NSNumber)?.intValue,
                let type = (s["type"] as? NSNumber)?.intValue
            else { return nil }
            return WindowSpaceHelper.ManagedSpaceEntry(id: id, type: type)
        }
        guard !entries.isEmpty else { return true }
        return WindowSpaceHelper.hasAdjacentDesktopSpace(
            spaces: entries, currentID: currentID, movingRight: movingRight)
    }

    // MARK: - Coalesced, Time-Bounded (~60ms) Live Window Move

    private func scheduleWindowMove(
        window: ResolvedWindow, from start: CGRect, to end: CGRect, animate: Bool
    ) {
        let shouldLaunchLoop: Bool = moveLock.withLock {
            _moveGeneration &+= 1
            _pendingMove = MoveRequest(
                window: window,
                start: start,
                end: end,
                animate: animate,
                generation: _moveGeneration
            )
            if _moveLoopRunning { return false }
            _moveLoopRunning = true
            return true
        }

        if shouldLaunchLoop {
            moveQueue.async { [self] in
                self.drainMoveLoop()
            }
        }
    }

    private func drainMoveLoop() {
        while true {
            let next: MoveRequest? = moveLock.withLock {
                if let req = _pendingMove {
                    _pendingMove = nil
                    return req
                }
                _moveLoopRunning = false
                return nil
            }
            guard let req = next else { return }
            performMove(req)
        }
    }

    private func performMove(_ req: MoveRequest) {
        if req.window.pid == selfPID {
            let winID = Int(req.window.windowID)
            let endCG = req.end
            let animate = req.animate
            let resizable = req.window.isResizable
            DispatchQueue.main.async {
                guard let nsWin = NSApp.windows.first(where: {
                    $0.windowNumber > 0 && $0.windowNumber == winID
                }) else { return }
                var target = DisplayHelpers.cgToAppKitRect(endCG)
                if !resizable {
                    target.size = nsWin.frame.size
                }
                if animate {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.065
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        nsWin.animator().setFrame(target, display: true)
                    }
                } else {
                    nsWin.setFrame(target, display: true, animate: false)
                }
            }
            return
        }

        guard let axWin = req.window.axWindow else { return }
        AXUIElementSetMessagingTimeout(axWin, 0.08)

        let gen = req.generation
        let start = req.start
        let end = req.end
        let resizable = req.window.isResizable

        if req.animate {
            let totalDuration: CFAbsoluteTime = 0.060
            let frameIntervalTicks = MachTiming.ticks(forNanoseconds: 12_000_000)
            let tStart = CFAbsoluteTimeGetCurrent()
            var nextTick = mach_absolute_time()

            while true {
                if moveLock.withLock({ _moveGeneration }) != gen { return }
                let elapsed = CFAbsoluteTimeGetCurrent() - tStart
                if elapsed >= totalDuration { break }

                let t = CGFloat(min(1.0, elapsed / totalDuration))
                let inv = 1 - t
                let eased = 1 - inv * inv * inv
                let rect = CGRect(
                    x: (start.origin.x + (end.origin.x - start.origin.x) * eased).rounded(),
                    y: (start.origin.y + (end.origin.y - start.origin.y) * eased).rounded(),
                    width: (start.width + (end.width - start.width) * eased).rounded(),
                    height: (start.height + (end.height - start.height) * eased).rounded()
                )
                let callStart = CFAbsoluteTimeGetCurrent()
                if resizable {
                    AXHelpers.setFrame(axWin, rect)
                } else {
                    AXHelpers.setPosition(axWin, rect.origin)
                }
                let callDur = CFAbsoluteTimeGetCurrent() - callStart
                if callDur > 0.018 { break }
                if moveLock.withLock({ _moveGeneration }) != gen { return }

                nextTick = max(nextTick + frameIntervalTicks, mach_absolute_time())
                MachTiming.waitUntil(nextTick)
            }
        }

        if moveLock.withLock({ _moveGeneration }) != gen { return }
        AXHelpers.setPosition(axWin, end.origin)
        if resizable {
            AXHelpers.setSize(axWin, end.size)
            AXHelpers.setPosition(axWin, end.origin)
        }
    }

    private func rememberPreSnapFrame(
        _ preSnap: CGRect, snappedTo snapped: CGRect, for windowID: CGWindowID
    ) {
        guard windowID != 0 else { return }
        if var existing = savedFrames[windowID] {
            // Preserve the original pre-snap size/position across chained snaps, while updating
            // `snappedFrame` so manual 3-finger drags later cleanly invalidate Restore.
            existing.snappedFrame = snapped
            savedFrames[windowID] = existing
            return
        }
        savedFrames[windowID] = SavedWindowFrameRecord(preSnapFrame: preSnap, snappedFrame: snapped)
        savedOrder.append(windowID)
        if savedOrder.count > 64 {
            let oldest = savedOrder.removeFirst()
            savedFrames.removeValue(forKey: oldest)
        }
    }

    private func clearSavedFrame(for windowID: CGWindowID) {
        savedFrames.removeValue(forKey: windowID)
        savedOrder.removeAll { $0 == windowID }
    }

    // MARK: - Display Geometry

    private func visibleFrameCG(for windowFrame: CGRect) -> CGRect {
        guard !cachedScreens.isEmpty else { return CGDisplayBounds(CGMainDisplayID()) }
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        if let containing = cachedScreens.first(where: { $0.contains(center) }) {
            return containing
        }
        return cachedScreens.max(by: { a, b in
            let ia = a.intersection(windowFrame)
            let ib = b.intersection(windowFrame)
            let areaA = ia.isNull ? 0 : ia.width * ia.height
            let areaB = ib.isNull ? 0 : ib.width * ib.height
            return areaA < areaB
        }) ?? cachedScreens[0]
    }
}
