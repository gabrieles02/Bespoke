import AppKit
import ApplicationServices
import Darwin

/// 3/4-finger space switching, ported from SpaceGlide.
///
/// Direction (do not "tidy"): a real swipe right carries *positive* progress
/// on every macOS version. On 27 only the *posting* side inverts (right =
/// negative progress). Flipping the reading side too inverts every trackpad
/// swipe — that was strafe's bug. Natural scrolling is applied only when
/// posting, and read live so toggling the system setting needs no restart.
///
/// The tap masks gesture events only. It never calls hidutil: hidutil
/// deadlocks if it runs while a CGEvent tap callback is on the stack.
enum SpaceSwitcher {
    private static let speedLock = NSLock()
    private nonisolated(unsafe) static var _speed: GlideSpeed = .default
    @MainActor private static var grantTimer: Timer?

    nonisolated static var speed: GlideSpeed {
        speedLock.lock(); defer { speedLock.unlock() }
        return _speed
    }

    nonisolated static func setSpeed(_ speed: GlideSpeed) {
        speedLock.lock(); _speed = speed; speedLock.unlock()
    }

    @MainActor
    static func start() {
        if yankGuardNeeded { installYankGuard() }
        apply()
    }

    @MainActor
    static func apply() {
        if Permissions.isAccessibilityTrusted() {
            grantTimer?.invalidate()
            grantTimer = nil
            installSwipeTap()
        } else if grantTimer == nil {
            grantTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                Task { @MainActor in apply() }
            }
        }
    }
}

// MARK: - SkyLight (space bookkeeping only)

private typealias CGSConnectionID = UInt32

@_silgen_name("SLSMainConnectionID")
private func SLSMainConnectionID() -> CGSConnectionID

@_silgen_name("SLSCopyManagedDisplaySpaces")
private func SLSCopyManagedDisplaySpaces(_ cid: CGSConnectionID) -> Unmanaged<CFArray>

@_silgen_name("SLSGetActiveSpace")
private func SLSGetActiveSpace(_ cid: CGSConnectionID) -> UInt64

@_silgen_name("SLSCopySpacesForWindows")
private func SLSCopySpacesForWindows(
    _ cid: CGSConnectionID, _ mask: Int32, _ windows: CFArray
) -> Unmanaged<CFArray>

private let cid = SLSMainConnectionID()

private struct SpaceInfo {
    let ids: [UInt64]
    let currentIndex: Int
    let display: String?
}

private func cursorDisplayUUID() -> String? {
    guard let location = CGEvent(source: nil)?.location else { return nil }
    var displayID = CGDirectDisplayID()
    var matched: UInt32 = 0
    guard CGGetDisplaysWithPoint(location, 1, &displayID, &matched) == .success,
        matched > 0,
        let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
    else { return nil }
    return CFUUIDCreateString(nil, uuid) as String
}

private func spaceInfo() -> SpaceInfo? {
    let displays = SLSCopyManagedDisplaySpaces(cid).takeRetainedValue() as! [[String: Any]]

    func info(_ display: [String: Any], current: UInt64) -> SpaceInfo? {
        guard let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
        let ids = spaces.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
        guard let idx = ids.firstIndex(of: current) else { return nil }
        return SpaceInfo(
            ids: ids, currentIndex: idx, display: display["Display Identifier"] as? String)
    }

    if displays.count > 1, let uuid = cursorDisplayUUID(),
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

private func currentPostedSign() -> Double {
    guard needsAugmentation else { return 1 }
    let natural =
        CFPreferencesCopyAppValue(
            "com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication)
        as? Bool ?? true
    return natural ? 1 : -1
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
    // 1e-4 not FLT_TRUE_MIN: the subnormal flushes to zero (sign lost) on
    // Apple Silicon and the switch goes the wrong way.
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

private let rampTickInfo: (numer: UInt64, denom: UInt64) = {
    var i = mach_timebase_info_data_t()
    mach_timebase_info(&i)
    return (UInt64(i.numer), UInt64(i.denom))
}()

private func usToTicks(_ us: Double) -> UInt64 {
    UInt64(us * 1000.0) * rampTickInfo.denom / rampTickInfo.numer
}

private func sleepUntilDeadline(_ deadline: UInt64) {
    let now = mach_absolute_time()
    guard deadline > now else { return }
    let usLeft = (deadline - now) * rampTickInfo.numer / rampTickInfo.denom / 1000
    if usLeft > 2000 { usleep(UInt32(usLeft - 1500)) }
    while mach_absolute_time() < deadline {}
}

// MARK: - Switch core

private let rampQueue = DispatchQueue(label: "com.bespoke.app.space-ramp", qos: .userInteractive)

private nonisolated(unsafe) var predictedIndex: Int?
private nonisolated(unsafe) var predictedDisplay: String?
private nonisolated(unsafe) var predictionTime = Date.distantPast
private let predictionWindow = needsAugmentation ? 0.4 : 0.25

private func postInstant(right: Bool) {
    if needsAugmentation {
        var events: [CGEvent] = []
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
    let tickInterval = usToTicks(durationMs * 1000.0 / Double(steps + 1))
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
                sleepUntilDeadline(deadline)
                let t = Double(step) / Double(steps)
                let eased = 0.5 - 0.5 * cos(Double.pi * t)
                let slope = sin(Double.pi * t)
                postAugmented(
                    .changed, progress: dir * peak * eased, velocityX: dir * endV * slope)
            }
            deadline += tickInterval
            sleepUntilDeadline(deadline)
            postAugmented(.ended, progress: dir * peak, velocityX: dir * endV)
        } else {
            let dir: Double = right ? 1 : -1
            postDockSwipeCustom(.began, progress: 0, velocity: 0)
            for step in 1...steps {
                deadline += tickInterval
                sleepUntilDeadline(deadline)
                let t = Double(step) / Double(steps)
                let eased = 0.5 - 0.5 * cos(Double.pi * t)
                let slope = sin(Double.pi * t)
                postDockSwipeCustom(
                    .changed, progress: dir * peak * eased, velocity: dir * endV * slope)
            }
            deadline += tickInterval
            sleepUntilDeadline(deadline)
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

private func switchSpace(right: Bool) {
    guard let info = spaceInfo() else {
        postSwitchGesture(right: right)
        return
    }
    var current = info.currentIndex
    if let p = predictedIndex, predictedDisplay == info.display,
        Date().timeIntervalSince(predictionTime) < predictionWindow
    {
        current = p
    }
    let target = current + (right ? 1 : -1)
    guard target >= 0, target < info.ids.count else { return }
    postSwitchGesture(right: right)
    predictedIndex = target
    predictedDisplay = info.display
    predictionTime = Date()
}

// MARK: - Yank guard (macOS 26 only; 27 handles empty desktops natively)

private func spaceHasWindows(_ spaceID: UInt64) -> Bool {
    let list =
        CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    let ids = list.compactMap { w -> UInt32? in
        guard (w[kCGWindowLayer as String] as? Int) == 0 else { return nil }
        return w[kCGWindowNumber as String] as? UInt32
    }
    guard !ids.isEmpty else { return false }
    let spaces =
        SLSCopySpacesForWindows(cid, 0x7, ids as CFArray).takeRetainedValue() as? [NSNumber] ?? []
    return spaces.contains { $0.uint64Value == spaceID }
}

private let yankGuardNeeded = macOSMajor < 27

private nonisolated(unsafe) var yankGuardInstalled = false

private func installYankGuard() {
    guard !yankGuardInstalled else { return }
    yankGuardInstalled = true
    NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { _ in
        Task { @MainActor in
            if !spaceHasWindows(SLSGetActiveSpace(cid)) {
                NSApp.activate()
            }
        }
    }
}

private func isRightSwipe(_ direction: Double) -> Bool { direction > 0 }

private func isExposeActive() -> Bool {
    guard
        let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return false }
    var layer18 = 0, layer20 = 0
    for w in windows {
        guard (w[kCGWindowOwnerName as String] as? String) == "Dock" else { continue }
        guard let layer = w[kCGWindowLayer as String] as? Int else { continue }
        if layer == 18 { layer18 += 1 } else if layer == 20 { layer20 += 1 }
    }
    if layer18 > 0 && layer20 > 0 { return true }
    if needsAugmentation && layer20 > 0 { return true }
    return false
}

// MARK: - Gesture tap

private nonisolated(unsafe) var swipeTracking = false
private nonisolated(unsafe) var swipeFired = false
private nonisolated(unsafe) var swipeTap: CFMachPort?

private func resetSwipeState() {
    swipeTracking = false
    swipeFired = false
}

private let swipeCallback: CGEventTapCallBack = { _, type, ev, _ in
    let pass = Unmanaged.passUnretained(ev)

    if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
        resetSwipeState()
        if AXIsProcessTrusted(), let t = swipeTap { CGEvent.tapEnable(tap: t, enable: true) }
        return pass
    }

    let et = ev.getIntegerValueField(fieldCGSEventType)
    if (et == kCGSEventDockControl || et == kCGSEventGesture)
        && ev.getIntegerValueField(.eventSourceUserData) == bespokeEventTag
    {
        return pass
    }

    if SpaceSwitcher.speed.isNative { return pass }

    if et == kCGSEventDockControl
        && ev.getIntegerValueField(fieldGestureHIDType) == kIOHIDEventTypeDockSwipe
        && ev.getIntegerValueField(fieldSwipeMotion) == kCGGestureMotionHorizontal
    {
        let phase = ev.getIntegerValueField(fieldGesturePhase)
        switch phase {
        case GesturePhase.began.rawValue:
            if isExposeActive() { return pass }
            swipeTracking = true
            swipeFired = false
            return nil
        case GesturePhase.changed.rawValue:
            if swipeTracking && !swipeFired {
                let p = ev.getDoubleValueField(fieldSwipeProgress)
                if p != 0 {
                    swipeFired = true
                    switchSpace(right: isRightSwipe(p))
                }
            }
            return swipeTracking ? nil : pass
        case GesturePhase.ended.rawValue:
            let wasTracking = swipeTracking
            if swipeTracking && !swipeFired {
                let v = ev.getDoubleValueField(fieldSwipeVelocityX)
                if v != 0 { switchSpace(right: isRightSwipe(v)) }
            }
            resetSwipeState()
            if needsAugmentation && wasTracking {
                ev.setDoubleValueField(fieldSwipeVelocityX, value: 0)
                ev.setDoubleValueField(fieldSwipeVelocityY, value: 0)
                ev.setDoubleValueField(fieldSwipeProgress, value: 0)
                return pass
            }
            return wasTracking ? nil : pass
        case GesturePhase.cancelled.rawValue:
            resetSwipeState()
            return nil
        default:
            return swipeTracking ? nil : pass
        }
    }

    if et == kCGSEventGesture && swipeTracking { return nil }
    return pass
}

private let swipeMask = (CGEventMask(1) << UInt64(kCGSEventGesture))
    | (CGEventMask(1) << UInt64(kCGSEventDockControl))

private nonisolated(unsafe) var swipeBackstopInstalled = false

private func installSwipeTap() {
    if swipeTap == nil,
        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: swipeMask,
            callback: swipeCallback, userInfo: nil)
    {
        swipeTap = tap
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }
    guard !swipeBackstopInstalled else { return }
    swipeBackstopInstalled = true
    Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
        if AXIsProcessTrusted(), let t = swipeTap, !CGEvent.tapIsEnabled(tap: t) {
            CGEvent.tapEnable(tap: t, enable: true)
        }
    }
}
