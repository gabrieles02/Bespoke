import Foundation

/// A single normalized touch contact decoded from `MultitouchSupport.framework`.
struct TouchContact: Sendable {
    enum State: Int32, Sendable {
        case notTracking = 0
        case startInRange = 1
        case hoverInRange = 2
        case makeTouch = 3
        case touching = 4
        case breakTouch = 5
        case lingerInRange = 6
        case outOfRange = 7

        @inline(__always)
        var isActive: Bool {
            self == .makeTouch || self == .touching
        }
    }

    var id: Int32
    var state: State
    /// Normalized trackpad position in `[0, 1]` (x: left→right, y: bottom→top).
    var x: Float
    var y: Float
    var vx: Float
    var vy: Float
    var size: Float
    var majorAxis: Float
    var minorAxis: Float
    var density: Float
}

/// One raw multitouch frame delivered at native trackpad frequency (~90–120 Hz).
struct TouchFrame: Sendable {
    var timestamp: Double
    var contacts: [TouchContact]
}

// MARK: - MultitouchSupport C ABI

private typealias MTDeviceRef = UnsafeMutableRawPointer
private typealias MTFrameCallbackFunction = @convention(c) (
    MTDeviceRef?, UnsafeRawPointer?, Int32, Double, Int32
) -> Int32

@_silgen_name("MTDeviceCreateList")
private func MTDeviceCreateList() -> Unmanaged<CFArray>?

@_silgen_name("MTRegisterContactFrameCallback")
private func MTRegisterContactFrameCallback(
    _ device: MTDeviceRef, _ callback: MTFrameCallbackFunction
)

@_silgen_name("MTUnregisterContactFrameCallback")
private func MTUnregisterContactFrameCallback(
    _ device: MTDeviceRef, _ callback: MTFrameCallbackFunction
)

@_silgen_name("MTDeviceStart")
private func MTDeviceStart(_ device: MTDeviceRef, _ mode: Int32)

@_silgen_name("MTDeviceStop")
private func MTDeviceStop(_ device: MTDeviceRef)

/// Exact C ABI stride of Apple's `MTTouch` struct on 64-bit macOS (96 bytes).
private let mtTouchStride = 96

private func mtFrameTrampoline(
    _: MTDeviceRef?,
    rawTouches: UnsafeRawPointer?,
    count: Int32,
    timestamp: Double,
    _: Int32
) -> Int32 {
    MultitouchStream.shared.dispatch(rawTouches: rawTouches, count: Int(count), timestamp: timestamp)
    return 0
}

/// Shared low-overhead trackpad touch stream used by both Window Gestures and Edge Sliders.
///
/// Opens Multitouch device(s) *only* while at least one consumer is registered,
/// deduplicates consecutive empty frames, and avoids per-frame handler dictionary allocations.
final class MultitouchStream: @unchecked Sendable {
    static let shared = MultitouchStream()

    typealias Handler = @Sendable (TouchFrame) -> Void

    private let lock = UnfairLock()
    private let lifecycleLock = UnfairLock()
    private let keyboardLock = UnfairLock()
    private var entries: [(id: String, handler: Handler)] = []
    private var activeDevices: [AnyObject] = []
    private var running = false
    private var paused = false
    private var lastFrameWasEmpty = true
    private var lastKeyboardActivityTime: CFAbsoluteTime = 0

    private init() {}

    func register(id: String, handler: @escaping Handler) {
        let shouldStart: Bool = lock.withLock {
            if let idx = entries.firstIndex(where: { $0.id == id }) {
                entries[idx] = (id, handler)
            } else {
                entries.append((id, handler))
            }
            return !running && !paused && !entries.isEmpty
        }
        if shouldStart { startDevices() }
    }

    func unregister(id: String) {
        let shouldStop: Bool = lock.withLock {
            entries.removeAll { $0.id == id }
            return running && entries.isEmpty
        }
        if shouldStop { stopDevices() }
    }

    /// Pauses trackpad HID streams during display sleep / screen lock without losing registered handlers.
    func pause() {
        lock.withLock { paused = true }
        stopDevices()
    }

    func restartIfActive() {
        let active: Bool = lock.withLock {
            paused = false
            return !entries.isEmpty
        }
        stopDevices()
        if active { startDevices() }
    }

    @inline(__always)
    func noteKeyboardActivity() {
        let now = CFAbsoluteTimeGetCurrent()
        keyboardLock.withLock { lastKeyboardActivityTime = now }
    }

    var secondsSinceLastKeystroke: CFAbsoluteTime {
        let last = keyboardLock.withLock { lastKeyboardActivityTime }
        guard last > 0 else { return .greatestFiniteMagnitude }
        return max(0, CFAbsoluteTimeGetCurrent() - last)
    }

    private func startDevices() {
        lifecycleLock.withLock {
            stopDevicesLocked()
            let canStart: Bool = lock.withLock { !paused && !entries.isEmpty }
            guard canStart else { return }
            guard let list = MTDeviceCreateList()?.takeRetainedValue() as? [AnyObject],
                !list.isEmpty
            else { return }
            lock.withLock {
                activeDevices = list
                running = true
                lastFrameWasEmpty = true
            }
            for dev in list {
                let ptr = Unmanaged.passUnretained(dev).toOpaque()
                MTRegisterContactFrameCallback(ptr, mtFrameTrampoline)
                MTDeviceStart(ptr, 0)
            }
        }
    }

    private func stopDevices() {
        lifecycleLock.withLock {
            stopDevicesLocked()
        }
    }

    private func stopDevicesLocked() {
        let devices: [AnyObject] = lock.withLock {
            let d = activeDevices
            activeDevices = []
            running = false
            lastFrameWasEmpty = true
            return d
        }
        for dev in devices {
            let ptr = Unmanaged.passUnretained(dev).toOpaque()
            MTUnregisterContactFrameCallback(ptr, mtFrameTrampoline)
            MTDeviceStop(ptr)
        }
    }

    fileprivate func dispatch(rawTouches: UnsafeRawPointer?, count: Int, timestamp: Double) {
        let safeCount = (rawTouches != nil && count > 0) ? min(count, 16) : 0
        var hasActiveContact = false
        if let base = rawTouches, safeCount > 0 {
            for i in 0..<safeCount {
                let rawState = base.advanced(by: i * mtTouchStride)
                    .loadUnaligned(fromByteOffset: 20, as: Int32.self)
                // Match `TouchContact.State.isActive` strictly (3 = makeTouch, 4 = touching)
                // so hovering fingers near the trackpad never allocate or dispatch at 120 Hz.
                if rawState == 3 || rawState == 4 {
                    hasActiveContact = true
                    break
                }
            }
        }
        let isEmpty = !hasActiveContact
        let snapshot: [(id: String, handler: Handler)]? = lock.withLock {
            guard !entries.isEmpty else { return nil }
            if isEmpty && lastFrameWasEmpty { return nil }
            lastFrameWasEmpty = isEmpty
            return entries
        }
        guard let snapshot else { return }

        var contacts: [TouchContact] = []
        if let base = rawTouches, safeCount > 0, hasActiveContact {
            contacts.reserveCapacity(safeCount)
            for i in 0..<safeCount {
                let p = base.advanced(by: i * mtTouchStride)
                let identifier = p.loadUnaligned(fromByteOffset: 16, as: Int32.self)
                let rawState = p.loadUnaligned(fromByteOffset: 20, as: Int32.self)
                let x = p.loadUnaligned(fromByteOffset: 32, as: Float.self)
                let y = p.loadUnaligned(fromByteOffset: 36, as: Float.self)
                let vx = p.loadUnaligned(fromByteOffset: 40, as: Float.self)
                let vy = p.loadUnaligned(fromByteOffset: 44, as: Float.self)
                let size = p.loadUnaligned(fromByteOffset: 48, as: Float.self)
                let majorAxis = p.loadUnaligned(fromByteOffset: 60, as: Float.self)
                let minorAxis = p.loadUnaligned(fromByteOffset: 64, as: Float.self)
                let density = p.loadUnaligned(fromByteOffset: 92, as: Float.self)
                let state = TouchContact.State(rawValue: rawState) ?? .notTracking
                contacts.append(
                    TouchContact(
                        id: identifier,
                        state: state,
                        x: x,
                        y: y,
                        vx: vx,
                        vy: vy,
                        size: size,
                        majorAxis: majorAxis,
                        minorAxis: minorAxis,
                        density: density
                    )
                )
            }
        }

        let frame = TouchFrame(timestamp: timestamp, contacts: contacts)
        for entry in snapshot {
            entry.handler(frame)
        }
    }
}
