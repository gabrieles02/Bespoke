import AppKit
import ApplicationServices
import Darwin

/// 3/4-finger space switching speed control.
///
/// Direction (do not "tidy"): a real swipe right carries *positive* progress
/// on every macOS version. On 27 only the *posting* side inverts (right =
/// negative progress). Natural scrolling is applied only when posting.
///
/// Uses a `.spaceSwitcher` slot on `UnifiedEventTap` and removes it completely when Native.
enum SpaceSwitcher {
    private static let speedLock = UnfairLock()
    private nonisolated(unsafe) static var _speed: GlideSpeed = .default

    nonisolated static var speed: GlideSpeed {
        speedLock.withLock { _speed }
    }

    @MainActor
    static func setSpeed(_ speed: GlideSpeed) {
        let changed: Bool = speedLock.withLock {
            let diff = _speed != speed
            _speed = speed
            return diff
        }
        if changed { apply() }
    }

    @MainActor
    static func start() {
        apply()
    }

    @MainActor
    static func refresh() {
        refreshPostedSignCache()
        resetSwipeState()
        apply()
    }

    @MainActor
    static func apply() {
        guard !speed.isNative, AccessibilityMonitor.shared.isTrusted else {
            resetSwipeState()
            removeYankGuard()
            UnifiedEventTap.shared.removeSlot(.spaceSwitcher)
            return
        }
        if yankGuardNeeded { installYankGuard() }
        UnifiedEventTap.shared.setSlot(
            .spaceSwitcher,
            mask: swipeMask,
            handler: { _, ev in handleSwipeEvent(ev) },
            onDisabled: { resetSwipeState() }
        )
    }

    /// Programmatically triggers a native macOS Space switch (left = `false`, right = `true`)
    /// using the augmented `kCGSEventDockControl` Dock swipe — works reliably on macOS 26/27
    /// (including exiting fullscreen Spaces) without synthetic keyboard hotkey `NSBeep()` failures.
    nonisolated static func triggerSpaceSwitch(right: Bool) {
        postInstant(right: right)
    }
}

// MARK: - SkyLight (space bookkeeping only)

private typealias CGSConnectionID = UInt32

@_silgen_name("SLSMainConnectionID")
private func SLSMainConnectionID() -> CGSConnectionID

@_silgen_name("SLSCopyManagedDisplaySpaces")
private func SLSCopyManagedDisplaySpaces(_ cid: CGSConnectionID) -> Unmanaged<CFArray>?

@_silgen_name("SLSGetActiveSpace")
private func SLSGetActiveSpace(_ cid: CGSConnectionID) -> UInt64

@_silgen_name("SLSCopySpacesForWindows")
private func SLSCopySpacesForWindows(
    _ cid: CGSConnectionID, _ mask: Int32, _ windows: CFArray
) -> Unmanaged<CFArray>?

private let cid = SLSMainConnectionID()

private struct SpaceInfo {
    let ids: [UInt64]
    let currentIndex: Int
    let display: String?
}

private func spaceInfo() -> SpaceInfo? {
    guard
        let displays = SLSCopyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]]
    else { return nil }

    func info(_ display: [String: Any], current: UInt64) -> SpaceInfo? {
        guard let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
        let ids = spaces.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
        guard let idx = ids.firstIndex(of: current) else { return nil }
        return SpaceInfo(
            ids: ids, currentIndex: idx, display: display["Display Identifier"] as? String)
    }

    if displays.count > 1, let uuid = DisplayHelpers.cursorDisplayUUID(),
        let display = displays.first(where: { ($0["Display Identifier"] as? String) == uuid }),
        let current = (display["Current Space"] as? [String: Any])?["id64"] as? NSNumber,
        let result = info(display, current: current.uint64Value)
    {
        return result
    }

    let active = SLSGetActiveSpace(cid)
    for display in displays {
        if let result = info(display, current: active) { return result }
    }
    return nil
}

// MARK: - Version gate

private func macOSMajorVersion() -> Int {
    var buf = [CChar](repeating: 0, count: 32)
    var size = buf.count
    guard sysctlbyname("kern.osproductversion", &buf, &size, nil, 0) == 0 else { return 0 }
    let version = String(decoding: buf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        .prefix(while: { $0 != "\0" })
    guard let major = Int(version.split(separator: ".").first ?? "") else { return 0 }
    return major
}

private let macOSMajor = macOSMajorVersion()
private let needsAugmentation = macOSMajor >= 27

private let postedSignLock = UnfairLock()
private nonisolated(unsafe) var cachedPostedSign: Double = {
    guard needsAugmentation else { return 1 }
    let natural =
        CFPreferencesCopyAppValue(
            "com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication)
        as? Bool ?? true
    return natural ? 1 : -1
}()

private func refreshPostedSignCache() {
    guard needsAugmentation else { return }
    let natural =
        CFPreferencesCopyAppValue(
            "com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication)
        as? Bool ?? true
    postedSignLock.withLock { cachedPostedSign = natural ? 1 : -1 }
}

private func currentPostedSign() -> Double {
    guard needsAugmentation else { return 1 }
    return postedSignLock.withLock { cachedPostedSign }
}

// MARK: - Synthetic Dock-swipe (undocumented CGEventFields)

private func field(_ n: UInt32) -> CGEventField { unsafeBitCast(n, to: CGEventField.self) }
private let fieldCGSEventType = field(55)
private let fieldGestureHIDType = field(110)
private let fieldSwipeMask = field(115)
private let fieldSwipeMotion = field(123)
private let fieldSwipeProgress = field(124)
private let fieldSwipePositionX = field(125)
private let fieldSwipePositionY = field(126)
private let fieldSwipeVelocityX = field(129)
private let fieldSwipeVelocityY = field(130)
private let fieldGesturePhase = field(132)

private let kCGSEventGesture: Int64 = 29
private let kCGSEventDockControl: Int64 = 30
private let kIOHIDEventTypeDockSwipe: Int64 = 23
private let kCGGestureMotionHorizontal: Int64 = 1
private let kRawIOHIDPayloadTag: Int = 4205
private let gestureVelocity = 2000.0
private let bespokeEventTag: Int64 = 0x4253_504B  // 'BSPK'

private enum GesturePhase: Int64 {
    case began = 1, changed = 2, ended = 4, cancelled = 8
}

private func postDockSwipe(_ phase: GesturePhase, right: Bool) {
    guard let ev = CGEvent(source: nil) else { return }
    let progress = 1e-4 * (right ? 1 : -1)
    let velocity = gestureVelocity * (right ? 1 : -1)
    ev.setIntegerValueField(fieldCGSEventType, value: kCGSEventDockControl)
    ev.setIntegerValueField(fieldGestureHIDType, value: kIOHIDEventTypeDockSwipe)
    ev.setIntegerValueField(fieldGesturePhase, value: phase.rawValue)
    ev.setDoubleValueField(fieldSwipeProgress, value: progress)
    ev.setIntegerValueField(fieldSwipeMotion, value: kCGGestureMotionHorizontal)
    ev.setDoubleValueField(fieldSwipeVelocityX, value: velocity)
    ev.setDoubleValueField(fieldSwipeVelocityY, value: velocity)
    ev.setIntegerValueField(.eventSourceUserData, value: bespokeEventTag)
    ev.post(tap: .cgSessionEventTap)
}

private func postDockSwipeCustom(_ phase: GesturePhase, progress: Double, velocity: Double) {
    guard let ev = CGEvent(source: nil) else { return }
    ev.setIntegerValueField(fieldCGSEventType, value: kCGSEventDockControl)
    ev.setIntegerValueField(fieldGestureHIDType, value: kIOHIDEventTypeDockSwipe)
    ev.setIntegerValueField(fieldGesturePhase, value: phase.rawValue)
    ev.setDoubleValueField(fieldSwipeProgress, value: progress)
    ev.setIntegerValueField(fieldSwipeMotion, value: kCGGestureMotionHorizontal)
    ev.setDoubleValueField(fieldSwipeVelocityX, value: velocity)
    ev.setDoubleValueField(fieldSwipeVelocityY, value: velocity)
    ev.setIntegerValueField(.eventSourceUserData, value: bespokeEventTag)
    ev.post(tap: .cgSessionEventTap)
}

private func fixed1616(_ v: Double) -> Int32 {
    let f = Int32(truncatingIfNeeded: Int64(v * 65536.0))
    if f == 0 && v != 0 { return v > 0 ? 1 : -1 }
    return f
}

extension Array where Element == UInt8 {
    fileprivate mutating func le(_ v: UInt16) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }
    fileprivate mutating func le(_ v: UInt32) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }
    fileprivate mutating func le(_ v: UInt64) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }
    fileprivate mutating func le(_ v: Int32) { le(UInt32(bitPattern: v)) }
}

private func generateIOHIDPayload(_ ev: CGEvent) -> [UInt8] {
    let phase = ev.getIntegerValueField(fieldGesturePhase)
    let motion = ev.getIntegerValueField(fieldSwipeMotion)
    let progress = ev.getDoubleValueField(fieldSwipeProgress)
    let posX = ev.getDoubleValueField(fieldSwipePositionX)
    let posY = ev.getDoubleValueField(fieldSwipePositionY)
    let velX = ev.getDoubleValueField(fieldSwipeVelocityX)
    let velY = ev.getDoubleValueField(fieldSwipeVelocityY)
    let mask = ev.getIntegerValueField(fieldSwipeMask)
    let includeVelocity = velX != 0 || velY != 0 || phase == GesturePhase.ended.rawValue

    var p = [UInt8]()
    p.reserveCapacity(includeVelocity ? 96 : 68)
    let ts = ev.timestamp
    p.le(ts != 0 ? ts : mach_absolute_time())
    p.le(UInt64(0))
    p.le(UInt32(0))
    p.le(UInt32(0))
    p.le(UInt32(includeVelocity ? 2 : 1))
    p.le(UInt32(40))
    p.le(UInt32(23))
    p.le(UInt32((UInt32(truncatingIfNeeded: phase) & 0xFF) << 24))
    p.append(0); p.append(0); p.append(0); p.append(0)
    p.le(fixed1616(posX))
    p.le(fixed1616(posY))
    p.le(Int32(0))
    p.le(UInt32(truncatingIfNeeded: mask))
    p.le(UInt16(truncatingIfNeeded: motion))
    p.le(UInt16(3))
    p.le(fixed1616(progress))
    if includeVelocity {
        p.le(UInt32(28))
        p.le(UInt32(9))
        p.le(UInt32(0))
        p.append(1); p.append(0); p.append(0); p.append(0)
        p.le(fixed1616(velX))
        p.le(fixed1616(velY))
        p.le(Int32(0))
    }
    return p
}

private func augment(_ ev: CGEvent) -> CGEvent? {
    guard let cf = ev.data else { return nil }
    var bytes = [UInt8](cf as Data)
    guard bytes.count >= 4, bytes[0] == 0, bytes[1] == 0, bytes[2] == 0, bytes[3] == 2 else {
        return nil
    }
    let payload = generateIOHIDPayload(ev)
    let len = payload.count
    bytes.reserveCapacity(bytes.count + 4 + len)
    bytes.append(UInt8((len >> 8) & 0xFF))
    bytes.append(UInt8(len & 0xFF))
    bytes.append(UInt8((kRawIOHIDPayloadTag >> 8) & 0xFF))
    bytes.append(UInt8(kRawIOHIDPayloadTag & 0xFF))
    bytes.append(contentsOf: payload)
    return CGEvent(withDataAllocator: nil, data: Data(bytes) as CFData)
}

private func makeAugmentedDockEvent(_ phase: GesturePhase, right: Bool) -> CGEvent? {
    guard let ev = CGEvent(source: nil) else { return nil }
    ev.setIntegerValueField(fieldCGSEventType, value: kCGSEventDockControl)
    ev.setIntegerValueField(fieldGestureHIDType, value: kIOHIDEventTypeDockSwipe)
    ev.setIntegerValueField(fieldGesturePhase, value: phase.rawValue)
    ev.setDoubleValueField(
        fieldSwipeProgress, value: (right ? -1e-4 : 1e-4) * currentPostedSign())
    ev.setIntegerValueField(fieldSwipeMotion, value: kCGGestureMotionHorizontal)
    ev.setDoubleValueField(fieldSwipePositionX, value: 0.1)
    if phase == .ended {
        ev.setDoubleValueField(
            fieldSwipeVelocityX, value: (right ? -9999.0 : 9999.0) * currentPostedSign())
    }
    return ev
}

private func makeAugmentedDockEventCustom(
    _ phase: GesturePhase, progress: Double, velocityX: Double
) -> CGEvent? {
    guard let ev = CGEvent(source: nil) else { return nil }
    ev.setIntegerValueField(fieldCGSEventType, value: kCGSEventDockControl)
    ev.setIntegerValueField(fieldGestureHIDType, value: kIOHIDEventTypeDockSwipe)
    ev.setIntegerValueField(fieldGesturePhase, value: phase.rawValue)
    ev.setDoubleValueField(fieldSwipeProgress, value: progress)
    ev.setIntegerValueField(fieldSwipeMotion, value: kCGGestureMotionHorizontal)
    ev.setDoubleValueField(fieldSwipePositionX, value: 0.1)
    ev.setDoubleValueField(fieldSwipeVelocityX, value: velocityX)
    return ev
}

private func postPair(_ dock: CGEvent) {
    guard let companion = CGEvent(source: nil) else { return }
    companion.setIntegerValueField(.eventSourceUserData, value: bespokeEventTag)
    companion.setIntegerValueField(fieldCGSEventType, value: kCGSEventGesture)
    dock.post(tap: .cgSessionEventTap)
    companion.post(tap: .cgSessionEventTap)
}

private func postAugmented(_ phase: GesturePhase, progress: Double, velocityX: Double) {
    guard let dock = makeAugmentedDockEventCustom(phase, progress: progress, velocityX: velocityX),
        let aug = augment(dock)
    else { return }
    aug.setIntegerValueField(.eventSourceUserData, value: bespokeEventTag)
    postPair(aug)
}

// MARK: - Switch core

private let rampQueue = DispatchQueue(
    label: "com.bespoke.app.space-ramp", qos: .userInteractive)

private nonisolated(unsafe) var predictedIndex: Int?
private nonisolated(unsafe) var predictedDisplay: String?
private nonisolated(unsafe) var predictionTime: CFAbsoluteTime = 0
private let predictionWindow = needsAugmentation ? 0.4 : 0.25

private func postInstant(right: Bool) {
    if needsAugmentation {
        var events: [CGEvent] = []
        events.reserveCapacity(3)
        for phase in [GesturePhase.began, .changed, .ended] {
            guard let dock = makeAugmentedDockEvent(phase, right: right),
                let aug = augment(dock)
            else { return }
            aug.setIntegerValueField(.eventSourceUserData, value: bespokeEventTag)
            events.append(aug)
        }
        events.forEach(postPair)
    } else {
        postDockSwipe(.began, right: right)
        postDockSwipe(.changed, right: right)
        postDockSwipe(.ended, right: right)
    }
}

private func postRamp(right: Bool, durationMs: Double) {
    let steps = GlideSpeed.rampStepCount(forDurationMs: durationMs)
    let tickInterval = MachTiming.ticks(forMicroseconds: durationMs * 1000.0 / Double(steps + 1))
    let peak = GlideSpeed.rampPeakProgress
    let endV = GlideSpeed.rampEndVelocity
    rampQueue.async {
        var deadline = mach_absolute_time()
        if needsAugmentation {
            let sign = currentPostedSign()
            let dir: Double = (right ? -1 : 1) * sign
            postAugmented(.began, progress: 0, velocityX: 0)
            for step in 1...steps {
                deadline += tickInterval
                MachTiming.waitUntil(deadline)
                let t = Double(step) / Double(steps)
                let eased = 0.5 - 0.5 * cos(Double.pi * t)
                let slope = sin(Double.pi * t)
                postAugmented(
                    .changed, progress: dir * peak * eased, velocityX: dir * endV * slope)
            }
            deadline += tickInterval
            MachTiming.waitUntil(deadline)
            postAugmented(.ended, progress: dir * peak, velocityX: dir * endV)
        } else {
            let dir: Double = right ? 1 : -1
            postDockSwipeCustom(.began, progress: 0, velocity: 0)
            for step in 1...steps {
                deadline += tickInterval
                MachTiming.waitUntil(deadline)
                let t = Double(step) / Double(steps)
                let eased = 0.5 - 0.5 * cos(Double.pi * t)
                let slope = sin(Double.pi * t)
                postDockSwipeCustom(
                    .changed, progress: dir * peak * eased, velocity: dir * endV * slope)
            }
            deadline += tickInterval
            MachTiming.waitUntil(deadline)
            postDockSwipeCustom(.ended, progress: dir * peak, velocity: dir * endV)
        }
    }
}

private func postSwitchGesture(right: Bool) {
    let speed = SpaceSwitcher.speed
    if let ms = speed.rampMilliseconds {
        postRamp(right: right, durationMs: ms)
    } else {
        postInstant(right: right)
    }
}

/// Always runs on `rampQueue` so the `UnifiedEventTap` callback never blocks on SkyLight IPC
/// or synthetic event posting (eliminates `.tapDisabledByTimeout` risk under load).
private func switchSpaceAsync(right: Bool) {
    rampQueue.async {
        let now = CFAbsoluteTimeGetCurrent()
        guard let info = spaceInfo() else {
            postSwitchGesture(right: right)
            return
        }
        var current = info.currentIndex
        if let p = predictedIndex, predictedDisplay == info.display,
            (now - predictionTime) < predictionWindow
        {
            current = p
        }
        let target = current + (right ? 1 : -1)
        guard target >= 0, target < info.ids.count else { return }
        postSwitchGesture(right: right)
        predictedIndex = target
        predictedDisplay = info.display
        predictionTime = now
    }
}

// MARK: - Yank guard (macOS 26 only; 27 handles empty desktops natively)

private let yankGuardQueue = DispatchQueue(label: "com.bespoke.app.yankguard", qos: .utility)

private func spaceHasWindows(_ spaceID: UInt64) -> Bool {
    let selfPID = ProcessInfo.processInfo.processIdentifier
    let list =
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    let ids = list.compactMap { w -> UInt32? in
        guard (w[kCGWindowLayer as String] as? Int) == 0 else { return nil }
        if (w[kCGWindowOwnerPID as String] as? pid_t) == selfPID { return nil }
        if let alpha = w[kCGWindowAlpha as String] as? Double, alpha < 0.05 { return nil }
        return w[kCGWindowNumber as String] as? UInt32
    }
    guard !ids.isEmpty else { return false }
    let spaces =
        SLSCopySpacesForWindows(cid, 0x7, ids as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []
    return spaces.contains { $0.uint64Value == spaceID }
}

private let yankGuardNeeded = macOSMajor < 27
@MainActor private var yankGuardObserver: NSObjectProtocol?

@MainActor
private func installYankGuard() {
    guard yankGuardObserver == nil else { return }
    yankGuardObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { _ in
        Task { @MainActor in
            let hasVisibleWindow = NSApp.windows.contains {
                $0.isVisible && $0.canBecomeKey
            }
            guard !hasVisibleWindow else { return }
            yankGuardQueue.async {
                if !spaceHasWindows(SLSGetActiveSpace(cid)) {
                    DispatchQueue.main.async { NSApp.activate() }
                }
            }
        }
    }
}

@MainActor
private func removeYankGuard() {
    if let obs = yankGuardObserver {
        NSWorkspace.shared.notificationCenter.removeObserver(obs)
        yankGuardObserver = nil
    }
}

private func isRightSwipe(_ direction: Double) -> Bool { direction > 0 }

private func isExposeActive() -> Bool {
    guard
        let cfList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    else { return false }
    let cfDockName: CFString = "Dock" as CFString
    let count = CFArrayGetCount(cfList)
    let ownerKey = Unmanaged.passUnretained(kCGWindowOwnerName).toOpaque()
    let layerKey = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
    var layer18 = 0, layer20 = 0
    for i in 0..<count {
        guard let ptr = CFArrayGetValueAtIndex(cfList, i) else { continue }
        let dict = unsafeBitCast(ptr, to: CFDictionary.self)
        guard let ownerPtr = CFDictionaryGetValue(dict, ownerKey) else { continue }
        let ownerObj = Unmanaged<CFTypeRef>.fromOpaque(ownerPtr).takeUnretainedValue()
        guard CFGetTypeID(ownerObj) == CFStringGetTypeID(),
            CFEqual(ownerObj, cfDockName)
        else { continue }
        guard let layerPtr = CFDictionaryGetValue(dict, layerKey) else { continue }
        let layerObj = Unmanaged<CFTypeRef>.fromOpaque(layerPtr).takeUnretainedValue()
        guard CFGetTypeID(layerObj) == CFNumberGetTypeID() else { continue }
        var layer = 0
        guard CFNumberGetValue(unsafeBitCast(layerObj, to: CFNumber.self), .intType, &layer) else { continue }
        if layer == 18 { layer18 += 1 } else if layer == 20 { layer20 += 1 }
    }
    if layer18 > 0 && layer20 > 0 { return true }
    if needsAugmentation && layer20 > 0 { return true }
    return false
}

// MARK: - Gesture Slot on `UnifiedEventTap`

private let swipeStateLock = UnfairLock()
private nonisolated(unsafe) var swipeTracking = false
private nonisolated(unsafe) var swipeFired = false
private nonisolated(unsafe) var swipeTrackingStarted: CFAbsoluteTime = 0

private let swipeProgressThreshold = 0.015
private let swipeMaxTrackingDuration: CFAbsoluteTime = 3.0

private func resetSwipeState() {
    swipeStateLock.withLock {
        swipeTracking = false
        swipeFired = false
        swipeTrackingStarted = 0
    }
}

private let swipeMask = (CGEventMask(1) << UInt64(kCGSEventGesture))
    | (CGEventMask(1) << UInt64(kCGSEventDockControl))

private func handleSwipeEvent(_ ev: CGEvent) -> EventTapAction {
    let et = ev.getIntegerValueField(fieldCGSEventType)
    if (et == kCGSEventDockControl || et == kCGSEventGesture)
        && ev.getIntegerValueField(.eventSourceUserData) == bespokeEventTag
    {
        return .pass
    }

    if SpaceSwitcher.speed.isNative { return .pass }

    if et == kCGSEventDockControl
        && ev.getIntegerValueField(fieldGestureHIDType) == kIOHIDEventTypeDockSwipe
        && ev.getIntegerValueField(fieldSwipeMotion) == kCGGestureMotionHorizontal
    {
        let phase = ev.getIntegerValueField(fieldGesturePhase)
        switch phase {
        case GesturePhase.began.rawValue:
            if isExposeActive() { return .pass }
            let now = CFAbsoluteTimeGetCurrent()
            swipeStateLock.withLock {
                swipeTracking = true
                swipeFired = false
                swipeTrackingStarted = now
            }
            return .swallow

        case GesturePhase.changed.rawValue:
            let p = ev.getDoubleValueField(fieldSwipeProgress)
            let now = CFAbsoluteTimeGetCurrent()
            let (isTracking, fireDir): (Bool, Bool?) = swipeStateLock.withLock {
                if swipeTracking && (now - swipeTrackingStarted) > swipeMaxTrackingDuration {
                    swipeTracking = false
                    swipeFired = false
                    swipeTrackingStarted = 0
                    return (false, nil)
                }
                guard swipeTracking else { return (false, nil) }
                if !swipeFired && abs(p) >= swipeProgressThreshold {
                    swipeFired = true
                    return (true, isRightSwipe(p))
                }
                return (true, nil)
            }
            if let right = fireDir {
                switchSpaceAsync(right: right)
            }
            return isTracking ? .swallow : .pass

        case GesturePhase.ended.rawValue:
            let now = CFAbsoluteTimeGetCurrent()
            let (wasTracking, wasFired): (Bool, Bool) = swipeStateLock.withLock {
                let expired = swipeTracking && (now - swipeTrackingStarted) > swipeMaxTrackingDuration
                let state = expired ? (false, false) : (swipeTracking, swipeFired)
                swipeTracking = false
                swipeFired = false
                swipeTrackingStarted = 0
                return state
            }
            if wasTracking && !wasFired {
                let v = ev.getDoubleValueField(fieldSwipeVelocityX)
                if v != 0 { switchSpaceAsync(right: isRightSwipe(v)) }
            }
            if needsAugmentation && wasTracking {
                ev.setDoubleValueField(fieldSwipeVelocityX, value: 0)
                ev.setDoubleValueField(fieldSwipeVelocityY, value: 0)
                ev.setDoubleValueField(fieldSwipeProgress, value: 0)
                return .pass
            }
            return wasTracking ? .swallow : .pass

        case GesturePhase.cancelled.rawValue:
            let wasTracking: Bool = swipeStateLock.withLock {
                let t = swipeTracking
                swipeTracking = false
                swipeFired = false
                swipeTrackingStarted = 0
                return t
            }
            return wasTracking ? .swallow : .pass

        default:
            let tracking: Bool = swipeStateLock.withLock { swipeTracking }
            return tracking ? .swallow : .pass
        }
    }

    if et == kCGSEventGesture {
        let tracking: Bool = swipeStateLock.withLock {
            if swipeTracking
                && (CFAbsoluteTimeGetCurrent() - swipeTrackingStarted) > swipeMaxTrackingDuration
            {
                swipeTracking = false
                swipeFired = false
                swipeTrackingStarted = 0
                return false
            }
            return swipeTracking
        }
        return tracking ? .swallow : .pass
    }
    return .pass
}
