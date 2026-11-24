import AppKit
import CoreGraphics

/// Session tap, not HID: a live HID tap deadlocks `hidutil` UserKeyMapping.
private let nxSystemDefined = CGEventType(
    rawValue: UInt32(NSEvent.EventType.systemDefined.rawValue))!
private let brightnessEventMask: CGEventMask = 1 << UInt64(nxSystemDefined.rawValue)

private func brightnessTapCallback(
    _: CGEventTapProxy, type: CGEventType, event: CGEvent,
    _: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { BrightnessController.reenableTap() }
        return Unmanaged.passUnretained(event)
    }
    guard let nsEvent = NSEvent(cgEvent: event) else {
        return Unmanaged.passUnretained(event)
    }
    let subtype = nsEvent.subtype.rawValue
    let data1 = nsEvent.data1
    let modifiers = nsEvent.modifierFlags
    let swallow = MainActor.assumeIsolated {
        BrightnessController.decide(subtype: subtype, data1: data1, modifiers: modifiers)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// Brightness keys on the display under the cursor. Built-in stays with macOS;
/// external DDC writes run off the tap thread and never show a HUD.
enum BrightnessController {
    @MainActor private static var store: SettingsStore?
    @MainActor private static var grantTimer: Timer?
    @MainActor private static var tapPort: CFMachPort?
    @MainActor private static var runLoopSource: CFRunLoopSource?
    @MainActor private static var reconfigInstalled = false
    @MainActor private static var backstopInstalled = false

    private static let ddcQueue = DispatchQueue(label: "com.bespoke.app.ddc")
    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var knownDDC: Set<CGDirectDisplayID> = []
    private nonisolated(unsafe) static var transports: [CGDirectDisplayID: DDCClient.Transport] = [:]
    private nonisolated(unsafe) static var levels: [CGDirectDisplayID: (current: Int, max: Int)] = [:]
    private nonisolated(unsafe) static var busy = false
    private nonisolated(unsafe) static var pending: [Pending] = []

    private struct Pending {
        var displayID: CGDirectDisplayID
        var isUp: Bool
        var fine: Bool
        var count: Int
    }

    @MainActor
    static func start(store: SettingsStore) {
        self.store = store
        store.onExternalBrightnessChange = { apply() }
        installReconfigurationObserver()
        ddcQueue.sync { probeOnlineDisplays() }
        apply()
    }

    @MainActor
    static func refresh() {
        ddcQueue.sync {
            resetCaches()
            probeOnlineDisplays()
        }
        // Timed-out and sleep-stale ports stay in tapPort; apply() would skip
        // install. Drop it so the next installTap is live.
        removeTap()
        apply()
    }

    @MainActor
    static func apply() {
        guard store?.externalBrightnessEnabled == true else {
            grantTimer?.invalidate()
            grantTimer = nil
            removeTap()
            return
        }
        if Permissions.isAccessibilityTrusted() {
            grantTimer?.invalidate()
            grantTimer = nil
            installTap()
        } else if grantTimer == nil {
            grantTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                Task { @MainActor in apply() }
            }
        }
    }

    @MainActor
    fileprivate static func reenableTap() {
        if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: true) }
    }

    @MainActor
    fileprivate static func decide(
        subtype: Int16, data1: Int, modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        let enabled = store?.externalBrightnessEnabled == true
        if !enabled { return false }
        if ShortcutCaptureSession.isRecordingAnywhere { return false }
        let parsed = BrightnessKey.parseAuxControl(subtype: subtype, data1: data1)
        switch BrightnessKey.action(
            key: parsed?.key, keyIsDown: parsed?.isDown ?? false, modifiers: modifiers)
        {
        case .passthrough:
            return false
        case .step(let key, let fine):
            guard let displayID = displayUnderCursor() else { return false }
            guard ExternalBrightnessTarget.intercepts(
                isBuiltin: CGDisplayIsBuiltin(displayID) != 0,
                hasDDC: isKnownWithDDC(displayID),
                enabled: enabled)
            else { return false }
            enqueue(displayID: displayID, isUp: key == .up, fine: fine)
            return true
        }
    }

    @MainActor
    private static func installTap() {
        if let tapPort {
            if CFMachPortIsValid(tapPort) {
                if !CGEvent.tapIsEnabled(tap: tapPort) {
                    CGEvent.tapEnable(tap: tapPort, enable: true)
                }
                if CGEvent.tapIsEnabled(tap: tapPort) { return }
            }
            removeTap()
        }
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: brightnessEventMask,
                callback: brightnessTapCallback,
                userInfo: nil)
        else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return
        }
        tapPort = port
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        if !backstopInstalled {
            backstopInstalled = true
            Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
                Task { @MainActor in apply() }
            }
        }
    }

    @MainActor
    private static func removeTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: false)
            CFMachPortInvalidate(tapPort)
            self.tapPort = nil
        }
    }

    @MainActor
    private static func installReconfigurationObserver() {
        guard !reconfigInstalled else { return }
        reconfigInstalled = true
        CGDisplayRegisterReconfigurationCallback(brightnessDisplayReconfigured, nil)
    }

    private static func displayUnderCursor() -> CGDirectDisplayID? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        var displayID = CGDirectDisplayID()
        var matched: UInt32 = 0
        guard CGGetDisplaysWithPoint(location, 1, &displayID, &matched) == .success,
            matched > 0
        else { return nil }
        return displayID
    }

    private static func isKnownWithDDC(_ displayID: CGDirectDisplayID) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return knownDDC.contains(displayID)
    }

    private static func probeOnlineDisplays() {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return }
        for id in ids.prefix(Int(count)) {
            _ = resolvedTransport(id)
        }
    }

    private static func enqueue(displayID: CGDirectDisplayID, isUp: Bool, fine: Bool) {
        ddcQueue.async {
            if var last = pending.last, last.displayID == displayID, last.isUp == isUp,
                last.fine == fine
            {
                last.count += 1
                pending[pending.count - 1] = last
            } else {
                pending.append(Pending(displayID: displayID, isUp: isUp, fine: fine, count: 1))
            }
            pump()
        }
    }

    private static func pump() {
        guard !busy, !pending.isEmpty else { return }
        let step = pending.removeFirst()
        busy = true
        apply(step)
        busy = false
        pump()
    }

    private static func apply(_ step: Pending) {
        guard let transport = resolvedTransport(step.displayID) else { return }
        let cached = levels[step.displayID]
        let read = cached == nil ? DDCClient.readLuminance(transport) : nil
        var current = cached?.current ?? read?.current ?? 50
        let maximum = cached?.max ?? read?.max ?? 100
        for _ in 0..<step.count {
            current = BrightnessStep.next(
                current: current, maximum: maximum, isUp: step.isUp, fine: step.fine)
        }
        if DDCClient.writeLuminance(transport, value: current) {
            levels[step.displayID] = (current, maximum)
        }
    }

    private static func resolvedTransport(_ displayID: CGDirectDisplayID) -> DDCClient.Transport? {
        if let existing = transports[displayID] { return existing }
        if let transport = DDCClient.transport(for: displayID) {
            transports[displayID] = transport
            cacheLock.lock()
            knownDDC.insert(displayID)
            cacheLock.unlock()
            return transport
        }
        cacheLock.lock()
        knownDDC.remove(displayID)
        cacheLock.unlock()
        return nil
    }

    fileprivate nonisolated static func invalidate(_ displayID: CGDirectDisplayID) {
        ddcQueue.async {
            transports.removeValue(forKey: displayID)
            levels.removeValue(forKey: displayID)
            cacheLock.lock()
            knownDDC.remove(displayID)
            cacheLock.unlock()
            _ = resolvedTransport(displayID)
        }
    }

    private static func resetCaches() {
        transports.removeAll()
        levels.removeAll()
        pending.removeAll()
        cacheLock.lock()
        knownDDC.removeAll()
        cacheLock.unlock()
    }
}

private func brightnessDisplayReconfigured(
    _ display: CGDirectDisplayID,
    _: CGDisplayChangeSummaryFlags,
    _: UnsafeMutableRawPointer?
) {
    BrightnessController.invalidate(display)
}
