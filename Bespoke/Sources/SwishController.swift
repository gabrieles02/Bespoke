import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

@_silgen_name("CGSMainConnectionID")
private func swishSpaceMainConnectionID() -> UInt32

@_silgen_name("CGSCopyManagedDisplaySpaces")
private func swishCopyManagedDisplaySpaces(_ cid: UInt32) -> Unmanaged<CFArray>?

private let swishEventMask: CGEventMask =
    (1 << CGEventType.scrollWheel.rawValue)
    | (1 << UInt64(29))  // kCGSEventGesture
    | (1 << CGEventType.keyDown.rawValue)

/// Titlebar-only two-finger window manager (Swish replacement):
/// - Coalesced, time-bounded (~60ms) live active window movement with zero backlog
/// - Latched active gesture tracking (never cancels mid-swipe across center; only cancels
///   when fingers rest still for `cancelTimeoutSeconds` or on `Esc`)
/// - Connected grid drag-chaining for Thirds (1/3 ↔ 2/3) and Sixths (1/6 ↔ 2/6 ↔ 4/6)
/// - Two-stage Double Pinch In (Pinch in → stop/rebound → pinch in more → Quit)
/// - Hairline Glass cursor-replacing tooltip + 2-finger double-tap Restore / Center
enum SwishController {
    @MainActor private static var store: SettingsStore?
    @MainActor private static var screenObserver: NSObjectProtocol?
    private static let worker = SwishWorker()

    @MainActor
    static func start(store: SettingsStore) {
        self.store = store
        store.onSwishChange = { apply() }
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
        SwishTooltip.shared.hide(preserveFlash: false)
    }

    @MainActor
    static func apply() {
        let config = store?.swishConfig ?? SwishConfig()
        let active = config.enabled && AccessibilityMonitor.shared.isTrusted
        worker.configure(config: config, active: active)
        if active {
            UnifiedEventTap.shared.setSlot(
                .swish,
                mask: swishEventMask,
                handler: { type, event in worker.handleTapEvent(type: type, event: event) },
                onDisabled: { worker.reset() }
            )
            MultitouchStream.shared.register(id: "swish") { frame in
                worker.handleFrame(frame)
            }
        } else {
            MultitouchStream.shared.unregister(id: "swish")
            UnifiedEventTap.shared.removeSlot(.swish)
            SwishTooltip.shared.hide(preserveFlash: false)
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

private final class SwishWorker: @unchecked Sendable {
    private enum FastPhase: UInt8 {
        case idle
        case resolving
        case ignored
        case tracking
    }

    private let queue = DispatchQueue(label: "com.bespoke.app.swish", qos: .userInteractive)
    private let moveQueue = DispatchQueue(label: "com.bespoke.app.swish.move", qos: .userInteractive)
    private let spaceMoveQueue = DispatchQueue(
        label: "com.bespoke.app.swish.space", qos: .userInteractive)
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
    private var config = SwishConfig()
    private var active = false
    private var cachedScreens: [CGRect] = []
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
    private let doubleTapDetector = SwishDoubleTapDetector()
    private var savedFrames: [CGWindowID: SwishSavedFrameRecord] = [:]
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
        var window: ResolvedWindow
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
        var pinchTracker: SwishPinchTracker
        var gridStepper: SwishGridStepper?
        var quarterStepper: SwishQuarterStepper?
        var currentGesture: SwishGesture?
        var currentResolved: SwishResolvedAction
        var lastHeldMods: SwishModifierMask
        var lastAppliedFrame: CGRect
        var didLiveMove: Bool
        var previousSavedRecord: SwishSavedFrameRecord?
        var targetScreenFrame: CGRect?
    }

    private struct ResolvedWindow {
        var pid: pid_t
        var windowID: CGWindowID
        var axWindow: AXUIElement?
        var currentFrame: CGRect
        var visibleScreenFrame: CGRect
    }

    init() {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.12)
        self.systemWide = sys
    }

    func configure(config: SwishConfig, active: Bool) {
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
                // Only dispatch if fingers lifted so we never miss a quick tap release.
                for c in frame.contacts where c.state.isActive {
                    return false
                }
                return true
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

    /// Coalesced cursor-position update so SwishTooltip never blasts `@MainActor` at 120 Hz.
    private func scheduleTooltipCursorSync() {
        let shouldDispatch: Bool = flagLock.withLock {
            if _tooltipMovePending { return false }
            _tooltipMovePending = true
            return true
        }
        guard shouldDispatch else { return }
        DispatchQueue.main.async { [weak self] in
            self?.flagLock.withLock { self?._tooltipMovePending = false }
            SwishTooltip.shared.updatePositionToLiveCursor()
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
        DispatchQueue.main.async { SwishTooltip.shared.hide(preserveFlash: false) }
    }

    private func abortActiveGestureLocked() {
        cancelTimerLocked()
        guard case .tracking(let tracking) = phase else { return }
        phase = .ignored
        doubleTapDetector.reset()
        setSuppressingScroll(false)
        let haptics = config.hapticsEnabled
        DispatchQueue.main.async {
            SwishTooltip.shared.hide(preserveFlash: false)
            if haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            }
        }
        if tracking.didLiveMove {
            restorePreGestureLocked(tracking, animate: false)
        }
    }

    private func restorePreGestureLocked(_ tracking: Tracking, animate: Bool? = nil) {
        let winID = tracking.window.windowID
        if let prev = tracking.previousSavedRecord {
            savedFrames[winID] = prev
        } else {
            savedFrames.removeValue(forKey: winID)
            savedOrder.removeAll { $0 == winID }
        }
        scheduleWindowMove(
            window: tracking.window,
            from: tracking.lastAppliedFrame,
            to: tracking.window.currentFrame,
            animate: animate ?? config.animateResize
        )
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
                let resolved = resolveTitlebarWindow(at: cursor)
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
            phase = .tracking(
                Tracking(
                    window: resolved,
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
                    pinchTracker: SwishPinchTracker(),
                    gridStepper: nil,
                    quarterStepper: nil,
                    currentGesture: nil,
                    currentResolved: .none,
                    lastHeldMods: SwishModifierMask.from(
                        cgFlags: CGEventSource.flagsState(.combinedSessionState)),
                    lastAppliedFrame: resolved.currentFrame,
                    didLiveMove: false,
                    previousSavedRecord: savedFrames[resolved.windowID],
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
                let window = tracking.window
                let didLiveMove = tracking.didLiveMove
                let lastApplied = tracking.lastAppliedFrame
                phase = contacts.isEmpty ? .idle : .ignored
                setSuppressingScroll(false)

                if action != .none {
                    doubleTapDetector.reset()
                    DispatchQueue.main.async { SwishTooltip.shared.hide(preserveFlash: false) }
                    if action.isLiveGeometric {
                        if didLiveMove {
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
                        executeDeferredActionLocked(action, on: window)
                    }
                } else {
                    if didLiveMove {
                        restorePreGestureLocked(tracking)
                    }
                    let duration = frame.timestamp - tracking.startTime
                    if doubleTapDetector.noteTapCompleted(
                        windowID: window.windowID,
                        duration: duration,
                        maxMove: tracking.maxMove,
                        minPinch: tracking.minPinch,
                        maxPinch: tracking.maxPinch,
                        liftTimestamp: frame.timestamp)
                    {
                        let heldMods = SwishModifierMask.from(
                            cgFlags: CGEventSource.flagsState(.combinedSessionState))
                        let dtResolved = config.resolveBinding(
                            for: .doubleTap, heldModifiers: heldMods)
                        if dtResolved.action != .none {
                            executeInstantActionLocked(dtResolved, on: window)
                            return
                        }
                    }
                    DispatchQueue.main.async { SwishTooltip.shared.hide(preserveFlash: true) }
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

            let heldMods = SwishModifierMask.from(
                cgFlags: CGEventSource.flagsState(.combinedSessionState))
            let newlyPressedMods = heldMods.subtracting(tracking.lastHeldMods)
            tracking.lastHeldMods = heldMods

            // 1. Active Thirds / Sixths connected grid-span drag mode (stays latched until finger lift)
            if var stepper = tracking.gridStepper {
                if stepper.update(cx: cx, cy: cy, sensitivity: config.sensitivity) {
                    let nextSpan = stepper.currentSpan
                    tracking.gridStepper = stepper
                    scheduleCancelTimeoutLocked()
                    let targetRect = nextSpan.frame(in: tracking.window.visibleScreenFrame)
                    scheduleWindowMove(
                        window: tracking.window,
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

            // 2. Active Quarters 2×2 corner hopper (effortless corner-to-corner flicks, NEVER Halves!)
            //    If the user presses a modifier key (e.g. ⌃ for Sixths) just after starting the swipe,
            //    seamlessly promote into the modifier's action instead of staying stuck in Quarters.
            if var qStepper = tracking.quarterStepper {
                if !newlyPressedMods.isEmpty {
                    let qGesture: SwishGesture = switch qStepper.currentAction {
                    case .topLeft: .topLeft
                    case .topRight: .topRight
                    case .bottomLeft: .bottomLeft
                    default: .bottomRight
                    }
                    let promoted = config.resolveBinding(for: qGesture, heldModifiers: heldMods)
                    if promoted.action != .none && promoted.action != qStepper.currentAction {
                        tracking.quarterStepper = nil
                        tracking.currentGesture = qGesture
                        tracking.currentResolved = promoted
                        tracking.pivotCX = cx
                        tracking.pivotCY = cy
                        scheduleCancelTimeoutLocked()
                        if let stepper = SwishGridStepper(initialAction: promoted.action, cx: cx, cy: cy) {
                            let initialSpan = stepper.currentSpan
                            tracking.gridStepper = stepper
                            let targetRect = initialSpan.frame(in: tracking.window.visibleScreenFrame)
                            scheduleWindowMove(
                                window: tracking.window,
                                from: tracking.lastAppliedFrame,
                                to: targetRect,
                                animate: config.animateResize
                            )
                            tracking.lastAppliedFrame = targetRect
                            tracking.didLiveMove = true
                            emitTooltipAndHaptic(
                                action: promoted.action,
                                normalizedRegion: nil,
                                gridSpan: initialSpan
                            )
                            phase = .tracking(tracking)
                            return
                        }
                    }
                }

                if qStepper.update(cx: cx, cy: cy, sensitivity: config.sensitivity) {
                    let nextAction = qStepper.currentAction
                    tracking.quarterStepper = qStepper
                    tracking.currentResolved = SwishResolvedAction(
                        action: nextAction, almostMaxPercent: tracking.currentResolved.almostMaxPercent)
                    scheduleCancelTimeoutLocked()
                    if let result = computeLiveTargetLocked(for: tracking.currentResolved, tracking: &tracking) {
                        let endNorm = normalizedRect(result.target, in: result.screenVisible)
                        scheduleWindowMove(
                            window: tracking.window,
                            from: tracking.lastAppliedFrame,
                            to: result.target,
                            animate: config.animateResize
                        )
                        tracking.lastAppliedFrame = result.target
                        tracking.didLiveMove = true
                        emitTooltipAndHaptic(
                            action: nextAction,
                            normalizedRegion: endNorm,
                            gridSpan: nil
                        )
                    }
                } else {
                    tracking.quarterStepper = qStepper
                    if config.showTooltips {
                        scheduleTooltipCursorSync()
                    }
                }
                phase = .tracking(tracking)
                return
            }

            // 3. Two-stage Pinch In (Pinch in → stop/rebound → pinch in more → Quit)
            let pinchStage = tracking.pinchTracker.process(
                dist: dist,
                startDist: tracking.startDist,
                timestamp: frame.timestamp,
                sensitivity: config.sensitivity
            )

            // Edge-clamped dynamic pivot: once a cardinal gesture engages, follow excess coasting
            // so redirecting to another direction takes only a short flick instead of crossing back
            // over the original touchdown origin.
            let dx: Float
            let dy: Float
            if let activeGesture = tracking.currentGesture, tracking.currentResolved.action != .none {
                switch activeGesture {
                case .left:
                    if cx < tracking.pivotCX { tracking.pivotCX = cx }
                case .right:
                    if cx > tracking.pivotCX { tracking.pivotCX = cx }
                case .up:
                    if cy > tracking.pivotCY { tracking.pivotCY = cy }
                case .down:
                    if cy < tracking.pivotCY { tracking.pivotCY = cy }
                default:
                    break
                }
                dx = cx - tracking.pivotCX
                dy = cy - tracking.pivotCY
            } else {
                dx = rawDX
                dy = rawDY
            }

            var gesture: SwishGesture?
            if pinchStage == .secondPinch {
                let twice = config.resolveBinding(for: .pinchInTwice, heldModifiers: heldMods)
                gesture = (twice.action != .none) ? .pinchInTwice : .pinchIn
            } else if pinchStage == .firstPinch || pinchStage == .armedForSecond {
                gesture = .pinchIn
            } else {
                let candidate = SwishGestureClassifier.classify(
                    dx: dx, dy: dy, pinchRatio: pinchRatio, pinchDelta: pinchDelta,
                    sensitivity: config.sensitivity)
                if let candidate {
                    // For initial pre-trigger swipes (non-pinch), verify both fingers moved coherently
                    // so uneven taps and 1-finger rolls never misfire at high sensitivity.
                    if tracking.currentResolved.action == .none,
                        candidate != .pinchIn, candidate != .pinchOut,
                        let s0 = tracking.startFingers[contacts[0].id],
                        let s1 = tracking.startFingers[contacts[1].id]
                    {
                        let coherent = SwishGestureClassifier.isCoherentTwoFingerSwipe(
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

            // If a modifier key was pressed slightly *after* an unmodified cardinal swipe (e.g.
            // Left Half / Minimize) already started, immediately re-resolve using the active direction.
            if gesture == nil, !newlyPressedMods.isEmpty, let activeGesture = tracking.currentGesture {
                gesture = activeGesture
            }

            let resolved: SwishResolvedAction =
                gesture.map { config.resolveBinding(for: $0, heldModifiers: heldMods) } ?? .none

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
                var activeGridSpan: SwishGridSpan?

                // Thirds / Sixths connected drag-chaining; Quarters strict 2×2 corner hopping
                if let stepper = SwishGridStepper(initialAction: action, cx: cx, cy: cy) {
                    let initialSpan = stepper.currentSpan
                    tracking.gridStepper = stepper
                    activeGridSpan = initialSpan
                    let targetRect = initialSpan.frame(in: tracking.window.visibleScreenFrame)
                    scheduleWindowMove(
                        window: tracking.window,
                        from: tracking.lastAppliedFrame,
                        to: targetRect,
                        animate: config.animateResize
                    )
                    tracking.lastAppliedFrame = targetRect
                    tracking.didLiveMove = true
                } else if let qStepper = SwishQuarterStepper(initialAction: action, cx: cx, cy: cy) {
                    tracking.quarterStepper = qStepper
                    if let result = computeLiveTargetLocked(for: resolved, tracking: &tracking) {
                        endStateNorm = normalizedRect(result.target, in: result.screenVisible)
                        scheduleWindowMove(
                            window: tracking.window,
                            from: tracking.lastAppliedFrame,
                            to: result.target,
                            animate: config.animateResize
                        )
                        tracking.lastAppliedFrame = result.target
                        tracking.didLiveMove = true
                    }
                } else if action.isLiveGeometric {
                    if let result = computeLiveTargetLocked(for: resolved, tracking: &tracking) {
                        if !action.isScreenMove {
                            endStateNorm = normalizedRect(result.target, in: result.screenVisible)
                        }
                        scheduleWindowMove(
                            window: tracking.window,
                            from: tracking.lastAppliedFrame,
                            to: result.target,
                            animate: config.animateResize
                        )
                        tracking.lastAppliedFrame = result.target
                        tracking.didLiveMove = true
                    }
                } else if tracking.didLiveMove {
                    restorePreGestureLocked(tracking)
                    tracking.lastAppliedFrame = tracking.window.currentFrame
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
        action: SwishAction,
        normalizedRegion: CGRect?,
        gridSpan: SwishGridSpan?
    ) {
        let showTooltip = config.showTooltips
        let hideCursor = config.hideCursor
        let haptics = config.hapticsEnabled
        let cancelDuration = config.cancelTimeoutSeconds
        DispatchQueue.main.async {
            if showTooltip {
                SwishTooltip.shared.show(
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
        for resolved: SwishResolvedAction, tracking: inout Tracking
    ) -> (target: CGRect, screenVisible: CGRect)? {
        let action = resolved.action
        let win = tracking.window
        if action.isScreenMove {
            guard
                let dest = SwishGeometry.adjacentDisplay(
                    from: win.visibleScreenFrame, in: cachedScreens, direction: action)
            else { return nil }
            tracking.targetScreenFrame = dest
            let target = SwishGeometry.frameOnOtherDisplay(
                currentFrame: win.currentFrame,
                sourceVisible: win.visibleScreenFrame,
                destVisible: dest
            )
            return (target, dest)
        }
        if action == .restoreOrCenter {
            let restore = SwishRestoreTarget.resolve(
                savedRecord: tracking.previousSavedRecord,
                currentFrame: win.currentFrame,
                visibleFrame: win.visibleScreenFrame
            )
            return (restore.target, win.visibleScreenFrame)
        }
        guard
            let target = SwishGeometry.targetFrame(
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

    // MARK: - Titlebar Hit-Testing

    private func resolveTitlebarWindow(at cursor: CGPoint) -> ResolvedWindow? {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }

        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0 else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            guard
                let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                bounds.width >= 120, bounds.height >= 80,
                bounds.contains(cursor),
                let pid = info[kCGWindowOwnerPID as String] as? pid_t
            else { continue }

            let yFromTop = cursor.y - bounds.minY
            guard yFromTop >= -2 && yFromTop <= 58 else { return nil }

            let cgWindowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0

            if pid == selfPID {
                guard yFromTop <= 42 else { return nil }
                return ResolvedWindow(
                    pid: pid, windowID: cgWindowID, axWindow: nil,
                    currentFrame: bounds, visibleScreenFrame: visibleFrameCG(for: bounds)
                )
            }

            if yFromTop > 44 && !isAXTitlebar(at: cursor) { return nil }

            let axWin = matchAXWindow(pid: pid, windowID: cgWindowID, bounds: bounds)
            let frame = axWin.flatMap(AXHelpers.frame(of:)) ?? bounds
            return ResolvedWindow(
                pid: pid,
                windowID: cgWindowID,
                axWindow: axWin,
                currentFrame: frame,
                visibleScreenFrame: visibleFrameCG(for: frame)
            )
        }
        return nil
    }

    private func isAXTitlebar(at point: CGPoint) -> Bool {
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &el)
            == .success,
            var current = el
        else { return false }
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

    private func executeInstantActionLocked(_ resolved: SwishResolvedAction, on window: ResolvedWindow) {
        let action = resolved.action
        let haptics = config.hapticsEnabled
        let showTooltip = config.showTooltips

        if action == .restoreOrCenter {
            let prevSaved = savedFrames[window.windowID]
            let restore = SwishRestoreTarget.resolve(
                savedRecord: prevSaved,
                currentFrame: window.currentFrame,
                visibleFrame: window.visibleScreenFrame
            )
            if restore.consumedSaved {
                clearSavedFrame(for: window.windowID)
            }
            let displayAction: SwishAction = restore.didRestore ? .restoreOrCenter : .center

            DispatchQueue.main.async {
                if showTooltip {
                    SwishTooltip.shared.flash(action: displayAction)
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
            if let target = SwishGeometry.targetFrame(
                for: action,
                currentFrame: window.currentFrame,
                visibleFrame: window.visibleScreenFrame,
                almostMaxPercent: resolved.almostMaxPercent
            ) {
                let endNorm = normalizedRect(target, in: window.visibleScreenFrame)
                DispatchQueue.main.async {
                    if showTooltip {
                        SwishTooltip.shared.flash(action: action, normalizedRegion: endNorm)
                    }
                    if haptics {
                        NSHapticFeedbackManager.defaultPerformer.perform(
                            .alignment, performanceTime: .now)
                    }
                }
                if action != .center {
                    rememberPreSnapFrame(window.currentFrame, snappedTo: target, for: window.windowID)
                } else {
                    clearSavedFrame(for: window.windowID)
                }
                scheduleWindowMove(
                    window: window,
                    from: window.currentFrame,
                    to: target,
                    animate: config.animateResize
                )
            }
            return
        }

        DispatchQueue.main.async {
            if showTooltip {
                SwishTooltip.shared.flash(action: action)
            }
            if haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
        executeDeferredActionLocked(action, on: window)
    }

    private func executeDeferredActionLocked(_ action: SwishAction, on window: ResolvedWindow) {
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
                let restore = SwishRestoreTarget.resolve(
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
            let restore = SwishRestoreTarget.resolve(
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
            let restore = SwishRestoreTarget.resolve(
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

        // Let SwishTooltip finish ordering out & restoring cursor on the main thread first.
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
        let grabPoint = SwishSpaceHelper.titlebarGrabPoint(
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
        let cid = swishSpaceMainConnectionID()
        guard let rawDisplays = swishCopyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]],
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
        let cid = swishSpaceMainConnectionID()
        guard let rawDisplays = swishCopyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]],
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

        let entries: [SwishSpaceHelper.ManagedSpaceEntry] = spacesArr.compactMap { s in
            guard
                let id = (s["ManagedSpaceID"] as? NSNumber)?.intValue,
                let type = (s["type"] as? NSNumber)?.intValue
            else { return nil }
            return SwishSpaceHelper.ManagedSpaceEntry(id: id, type: type)
        }
        guard !entries.isEmpty else { return true }
        return SwishSpaceHelper.hasAdjacentDesktopSpace(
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
            DispatchQueue.main.async {
                guard let nsWin = NSApp.windows.first(where: {
                    $0.windowNumber > 0 && $0.windowNumber == winID
                }) else { return }
                let target = DisplayHelpers.cgToAppKitRect(endCG)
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
                AXHelpers.setFrame(axWin, rect)
                let callDur = CFAbsoluteTimeGetCurrent() - callStart
                if callDur > 0.018 { break }
                if moveLock.withLock({ _moveGeneration }) != gen { return }

                nextTick = max(nextTick + frameIntervalTicks, mach_absolute_time())
                MachTiming.waitUntil(nextTick)
            }
        }

        if moveLock.withLock({ _moveGeneration }) != gen { return }
        AXHelpers.setPosition(axWin, end.origin)
        AXHelpers.setSize(axWin, end.size)
        AXHelpers.setPosition(axWin, end.origin)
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
        savedFrames[windowID] = SwishSavedFrameRecord(preSnapFrame: preSnap, snappedFrame: snapped)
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
