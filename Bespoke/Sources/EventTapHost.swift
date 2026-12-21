import AppKit
import CoreGraphics
import Foundation

/// Return action from a `UnifiedEventTap` slot handler.
enum EventTapAction {
    case pass
    case swallow
}

/// Identifies each subsystem that can attach to Bespoke's single unified `CGEventTap`.
enum EventTapSlot: Sendable {
    case cleaningMode
    case tools
    case functionRow
    case brightness
    case windowGestures
    case spaceSwitcher
    case edgeSlider
    case hover
}

private let kNXSystemDefinedRaw: UInt32 = UInt32(NSEvent.EventType.systemDefined.rawValue)
private let kCGSEventGestureRaw: UInt32 = 29
private let kCGSEventDockControlRaw: UInt32 = 30

private func unifiedTapCallback(
    _: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let router = Unmanaged<UnifiedEventTap>.fromOpaque(userInfo).takeUnretainedValue()
    // Drain any Obj-C objects created on this raw Foundation.Thread (e.g. NSEvent(cgEvent:))
    // so the event-tap thread never accumulates autoreleased memory over weeks of uptime.
    return autoreleasepool {
        router.handle(type: type, event: event)
    }
}

/// Single dedicated `.userInteractive` thread + `CFRunLoop` hosting ONE unified `CGEventTap`
/// for the entire process.
///
/// Why one unified tap instead of six separate taps + NSEvent monitors:
/// - 1 Mach port and 1 WindowServer IPC hop per event (instead of 2–3× hops per keystroke/gesture).
/// - Zero locks on the hot dispatch path (slot registration runs on the tap thread itself).
/// - Dynamic `CGEventMask` is the exact OR of *only* enabled subsystems.
/// - Mouse movement routes directly to `HoverWorker` off-main (0 Hz main-thread wakeups).
final class UnifiedEventTap: @unchecked Sendable {
    static let shared = UnifiedEventTap()

    typealias Handler = @Sendable (CGEventType, CGEvent) -> EventTapAction
    typealias DisabledHandler = @Sendable () -> Void

    private struct Registration {
        var mask: CGEventMask
        var handler: Handler
        var onDisabled: DisabledHandler?
    }

    private let ready = DispatchSemaphore(value: 0)
    private var runLoop: CFRunLoop!
    private var thread: Thread!

    // Thread-confined strictly to `thread` (zero locks needed inside callback!).
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var installedMask: CGEventMask = 0

    private var cleaningModeReg: Registration?
    private var toolsReg: Registration?
    private var functionRowReg: Registration?
    private var brightnessReg: Registration?
    private var windowGesturesReg: Registration?
    private var spaceSwitcherReg: Registration?
    private var edgeSliderReg: Registration?
    private var hoverReg: Registration?

    private let liveLock = UnfairLock()
    private var _isLive = false
    private var _batchDepth = 0
    private var _batchDirty = false
    private var _batchForceRecreate = false
    private var _suspended = false

    private init() {
        let t = Thread { [weak self] in
            guard let self else { return }
            let rl = CFRunLoopGetCurrent()!
            var ctx = CFRunLoopSourceContext()
            let sentinel = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx)
            CFRunLoopAddSource(rl, sentinel, .commonModes)
            self.runLoop = rl
            self.ready.signal()
            CFRunLoopRun()
        }
        t.name = "com.bespoke.app.event-tap"
        t.qualityOfService = .userInteractive
        self.thread = t
        t.start()
        ready.wait()
    }

    var isLive: Bool {
        liveLock.withLock { _isLive }
    }

    /// Registers or updates a subsystem slot and reconciles the single Mach port mask.
    /// Returns whether the unified tap is live after reconciliation.
    @discardableResult
    func setSlot(
        _ slot: EventTapSlot,
        mask: CGEventMask,
        handler: @escaping Handler,
        onDisabled: DisabledHandler? = nil
    ) -> Bool {
        syncOnTapThread { [self] in
            let reg = Registration(mask: mask, handler: handler, onDisabled: onDisabled)
            assign(reg, to: slot)
            if _batchDepth > 0 {
                _batchDirty = true
                return isLive
            }
            return reconcileTapLocked(forceRecreate: false)
        }
    }

    /// Removes a subsystem slot and shrinks (or tears down) the Mach port accordingly.
    func removeSlot(_ slot: EventTapSlot) {
        syncOnTapThread { [self] in
            assign(nil, to: slot)
            if _batchDepth > 0 {
                _batchDirty = true
                return
            }
            _ = reconcileTapLocked(forceRecreate: false)
        }
    }

    /// Groups multiple `setSlot`/`removeSlot` calls (e.g. startup or wake) so the single
    /// Mach port is reconciled at most ONCE instead of tearing down/recreating per subsystem.
    func batch(forceRecreate: Bool = false, _ body: () -> Void) {
        syncOnTapThread { [self] in
            _batchDepth += 1
            if forceRecreate { _batchForceRecreate = true }
        }
        body()
        syncOnTapThread { [self] in
            _batchDepth = max(0, _batchDepth - 1)
            if _batchDepth == 0 && (_batchDirty || _batchForceRecreate) {
                let force = _batchForceRecreate
                _batchDirty = false
                _batchForceRecreate = false
                if force { _suspended = false }
                _ = reconcileTapLocked(forceRecreate: force)
            }
        }
    }

    /// Suspends the tap cleanly during display sleep / screen lock without losing slot registrations.
    func suspend() {
        syncOnTapThread { [self] in
            _suspended = true
            removeTapLocked()
        }
    }

    /// Tears down and recreates the single Mach port (e.g. after sleep/wake or WindowServer reset).
    @discardableResult
    func recreateIfNeeded() -> Bool {
        syncOnTapThread { [self] in
            _suspended = false
            return reconcileTapLocked(forceRecreate: true)
        }
    }

    /// Synchronous execution on the tap run loop (returns immediately if already on it).
    private func syncOnTapThread<T: Sendable>(_ block: @escaping @Sendable () -> T) -> T {
        if Thread.current == thread {
            return block()
        }
        let sem = DispatchSemaphore(value: 0)
        var result: T!
        let rl = runLoop!
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) {
            result = block()
            sem.signal()
        }
        CFRunLoopWakeUp(rl)
        sem.wait()
        return result
    }

    private func assign(_ reg: Registration?, to slot: EventTapSlot) {
        switch slot {
        case .cleaningMode: cleaningModeReg = reg
        case .tools: toolsReg = reg
        case .functionRow: functionRowReg = reg
        case .brightness: brightnessReg = reg
        case .windowGestures: windowGesturesReg = reg
        case .spaceSwitcher: spaceSwitcherReg = reg
        case .edgeSlider: edgeSliderReg = reg
        case .hover: hoverReg = reg
        }
    }

    private func desiredMaskLocked() -> CGEventMask {
        var mask: CGEventMask = 0
        if let r = cleaningModeReg { mask |= r.mask }
        if let r = toolsReg { mask |= r.mask }
        if let r = functionRowReg { mask |= r.mask }
        if let r = brightnessReg { mask |= r.mask }
        if let r = windowGesturesReg { mask |= r.mask }
        if let r = spaceSwitcherReg { mask |= r.mask }
        if let r = edgeSliderReg { mask |= r.mask }
        if let r = hoverReg { mask |= r.mask }
        return mask
    }

    private func reconcileTapLocked(forceRecreate: Bool) -> Bool {
        let wanted = desiredMaskLocked()
        if wanted == 0 || _suspended {
            removeTapLocked()
            return false
        }

        if !forceRecreate, let port, installedMask == wanted, CFMachPortIsValid(port) {
            if !CGEvent.tapIsEnabled(tap: port) {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            if CGEvent.tapIsEnabled(tap: port) {
                setLive(true)
                return true
            }
        }

        removeTapLocked()
        return installTapLocked(mask: wanted)
    }

    private func installTapLocked(mask: CGEventMask) -> Bool {
        guard
            let newPort = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: unifiedTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
        else {
            setLive(false)
            return false
        }
        guard let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newPort, 0) else {
            CFMachPortInvalidate(newPort)
            setLive(false)
            return false
        }
        port = newPort
        source = newSource
        installedMask = mask
        CFRunLoopAddSource(runLoop, newSource, .commonModes)
        CGEvent.tapEnable(tap: newPort, enable: true)
        let live = CGEvent.tapIsEnabled(tap: newPort)
        setLive(live)
        if !live {
            NSLog("Bespoke: unified event tap created but could not be enabled")
        }
        return live
    }

    private func removeTapLocked() {
        if let source {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            self.source = nil
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
            self.port = nil
        }
        installedMask = 0
        setLive(false)
    }

    private func setLive(_ value: Bool) {
        liveLock.withLock { _isLive = value }
    }

    // MARK: - Zero-Lock Hot-Path Dispatch (runs strictly on tap thread)

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            var live = false
            if let port, CFMachPortIsValid(port) {
                CGEvent.tapEnable(tap: port, enable: true)
                live = CGEvent.tapIsEnabled(tap: port)
            }
            setLive(live)
            if !live {
                // Re-check Accessibility trust on main so revoked permissions recover cleanly.
                DispatchQueue.main.async {
                    _ = AccessibilityMonitor.shared.checkNow()
                }
            }
            cleaningModeReg?.onDisabled?()
            toolsReg?.onDisabled?()
            functionRowReg?.onDisabled?()
            brightnessReg?.onDisabled?()
            windowGesturesReg?.onDisabled?()
            spaceSwitcherReg?.onDisabled?()
            edgeSliderReg?.onDisabled?()
            hoverReg?.onDisabled?()
            return Unmanaged.passUnretained(event)
        }

        // Cleaning Mode takes absolute priority over every other subsystem while active.
        if let cleaning = cleaningModeReg,
            type.rawValue < 64,
            (cleaning.mask & (1 << type.rawValue)) != 0
        {
            if cleaning.handler(type, event) == .swallow { return nil }
        }

        switch type.rawValue {
        case CGEventType.keyDown.rawValue,
            CGEventType.keyUp.rawValue,
            CGEventType.flagsChanged.rawValue:
            if type == .keyDown, let gestures = windowGesturesReg,
                (gestures.mask & (1 << CGEventType.keyDown.rawValue)) != 0
            {
                if gestures.handler(type, event) == .swallow { return nil }
            }
            if type == .keyDown, let edge = edgeSliderReg {
                _ = edge.handler(type, event)
            }
            if type != .flagsChanged, let bright = brightnessReg {
                if bright.handler(type, event) == .swallow { return nil }
            }
            if type != .flagsChanged, let remap = functionRowReg {
                if remap.handler(type, event) == .swallow { return nil }
            }
            if type == .keyDown, let tools = toolsReg,
                (tools.mask & (1 << CGEventType.keyDown.rawValue)) != 0
            {
                if tools.handler(type, event) == .swallow { return nil }
            }

        case CGEventType.leftMouseDown.rawValue,
            CGEventType.leftMouseUp.rawValue:
            if let tools = toolsReg,
                (tools.mask & (1 << type.rawValue)) != 0
            {
                if tools.handler(type, event) == .swallow { return nil }
            }

        case kNXSystemDefinedRaw:
            if let bright = brightnessReg {
                if bright.handler(type, event) == .swallow { return nil }
            }

        case CGEventType.scrollWheel.rawValue:
            if let gestures = windowGesturesReg {
                if gestures.handler(type, event) == .swallow { return nil }
            }

        case kCGSEventGestureRaw, kCGSEventDockControlRaw:
            if type.rawValue == kCGSEventGestureRaw, let gestures = windowGesturesReg {
                if gestures.handler(type, event) == .swallow { return nil }
            }
            if let space = spaceSwitcherReg {
                if space.handler(type, event) == .swallow { return nil }
            }

        case CGEventType.mouseMoved.rawValue,
            CGEventType.leftMouseDragged.rawValue,
            CGEventType.rightMouseDragged.rawValue,
            CGEventType.otherMouseDragged.rawValue:
            if let edge = edgeSliderReg,
                (edge.mask & (1 << type.rawValue)) != 0
            {
                if edge.handler(type, event) == .swallow { return nil }
            }
            if let hover = hoverReg {
                _ = hover.handler(type, event)
            }

        default:
            break
        }

        return Unmanaged.passUnretained(event)
    }
}
