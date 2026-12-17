import AppKit
import CoreGraphics

private let nxSystemDefined = CGEventType(
    rawValue: UInt32(NSEvent.EventType.systemDefined.rawValue))!
/// Subscribe to BOTH `NX_SYSDEFINED` (native MacBook brightness media keys) AND `keyDown`/`keyUp`
/// (`kVK_F14`/`kVK_F15` + legacy `145`/`144`, emitted by external keyboards and by HUD apps like
/// Alcove that remap consumer brightness usages to F14/F15 via `hidutil`).
private let brightnessEventMask: CGEventMask =
    (1 << UInt64(nxSystemDefined.rawValue))
    | (1 << CGEventType.keyDown.rawValue)
    | (1 << CGEventType.keyUp.rawValue)

/// Brightness keys on the display under the cursor. Built-in stays with macOS;
/// external DDC writes run asynchronously on `ddcQueue`.
enum BrightnessController {
    @MainActor private static var store: SettingsStore?
    @MainActor private static var reconfigInstalled = false

    private static let ddcQueue = DispatchQueue(
        label: "com.bespoke.app.ddc", qos: .userInitiated)
    private static let stateLock = UnfairLock()
    private nonisolated(unsafe) static var enabledFlag = false
    private nonisolated(unsafe) static var sleepingFlag = false
    private nonisolated(unsafe) static var knownDDC: Set<CGDirectDisplayID> = []
    private nonisolated(unsafe) static var failedProbes: [CGDirectDisplayID: CFAbsoluteTime] = [:]
    private nonisolated(unsafe) static var swallowedKeys: Set<BrightnessMediaKey> = []
    private nonisolated(unsafe) static var pending: [Pending] = []
    private nonisolated(unsafe) static var isDraining = false

    // Accessed strictly on `ddcQueue`.
    private nonisolated(unsafe) static var transports: [CGDirectDisplayID: DDCClient.Transport] = [:]
    private nonisolated(unsafe) static var levels: [CGDirectDisplayID: CachedLevel] = [:]
    private nonisolated(unsafe) static var reconfigWorkItems: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private nonisolated(unsafe) static var wakeRetryItems: [DispatchWorkItem] = []

    private static let levelTTL: CFAbsoluteTime = 30.0
    private static let failedProbeCooldown: CFAbsoluteTime = 5.0
    private static let appleVendorID: UInt32 = 0x0610

    private struct CachedLevel {
        var current: Int
        var max: Int
        var timestamp: CFAbsoluteTime
    }

    private struct Pending {
        var displayID: CGDirectDisplayID
        var isUp: Bool
        var fine: Bool
        var count: Int
        var performHaptics: Bool
    }

    @MainActor
    static func start(store: SettingsStore) {
        self.store = store
        store.onExternalBrightnessChange = { refresh() }
        installReconfigurationObserver()
        apply()
        if store.externalBrightnessEnabled && hasEligibleExternalDisplay() {
            ddcQueue.async {
                if !probeOnlineDisplays() {
                    scheduleWakeProbeRetries()
                }
            }
        }
    }

    @MainActor
    static func pauseForSleep() {
        stateLock.withLock {
            sleepingFlag = true
            swallowedKeys.removeAll()
        }
        ddcQueue.async {
            for item in reconfigWorkItems.values { item.cancel() }
            reconfigWorkItems.removeAll()
            for item in wakeRetryItems { item.cancel() }
            wakeRetryItems.removeAll()
        }
    }

    @MainActor
    static func refresh() {
        stateLock.withLock { sleepingFlag = false }
        let enabled = store?.externalBrightnessEnabled == true
        let hasExt = hasEligibleExternalDisplay()
        ddcQueue.async {
            resetCaches()
            if enabled && hasExt {
                if !probeOnlineDisplays() {
                    scheduleWakeProbeRetries()
                }
            }
        }
        apply()
    }

    @MainActor
    static func apply() {
        let enabled = store?.externalBrightnessEnabled == true
        stateLock.withLock {
            enabledFlag = enabled
            if !enabled { swallowedKeys.removeAll() }
        }

        // Remove the event tap slot completely when no non-Apple external display is online
        // (zero per-keystroke IPC when using the MacBook on battery!).
        guard enabled, AccessibilityMonitor.shared.isTrusted, hasEligibleExternalDisplay() else {
            UnifiedEventTap.shared.removeSlot(.brightness)
            return
        }

        UnifiedEventTap.shared.setSlot(
            .brightness,
            mask: brightnessEventMask,
            handler: { type, event in handleTapEvent(type: type, event: event) },
            onDisabled: { stateLock.withLock { swallowedKeys.removeAll() } }
        )
    }

    private nonisolated static func hasEligibleExternalDisplay() -> Bool {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return false }
        for id in ids.prefix(Int(count)) {
            if CGDisplayIsBuiltin(id) == 0 && CGDisplayVendorNumber(id) != appleVendorID {
                return true
            }
        }
        return false
    }

    private nonisolated static func handleTapEvent(type: CGEventType, event: CGEvent) -> EventTapAction {
        if event.getIntegerValueField(.eventSourceUserData) == RemapEngine.syntheticEventTag {
            return .pass
        }
        if ShortcutCaptureSession.isRecordingAnywhereAtomic { return .pass }

        let parsed: (key: BrightnessMediaKey, isDown: Bool)?
        let modifiers: NSEvent.ModifierFlags

        if type == .keyDown || type == .keyUp {
            // Fast-path reject normal typing before acquiring `stateLock`.
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard let key = BrightnessKey.parseKeyCode(keyCode) else { return .pass }
            guard stateLock.withLock({ enabledFlag }) else { return .pass }
            let flags = event.flags
            // Don't hijack Cmd/Ctrl+F14/F15 user shortcuts.
            if flags.contains(.maskCommand) || flags.contains(.maskControl) {
                return .pass
            }
            var mods: NSEvent.ModifierFlags = []
            if flags.contains(.maskAlternate) { mods.insert(.option) }
            if flags.contains(.maskShift) { mods.insert(.shift) }
            parsed = (key, type == .keyDown)
            modifiers = mods
        } else {
            guard stateLock.withLock({ enabledFlag }) else { return .pass }
            guard let nsEvent = NSEvent(cgEvent: event) else { return .pass }
            parsed = BrightnessKey.parseAuxControl(
                subtype: nsEvent.subtype.rawValue, data1: nsEvent.data1)
            modifiers = nsEvent.modifierFlags
        }

        if let parsed, !parsed.isDown {
            let wasSwallowed = stateLock.withLock { swallowedKeys.remove(parsed.key) != nil }
            return wasSwallowed ? .swallow : .pass
        }

        switch BrightnessKey.action(
            key: parsed?.key, keyIsDown: parsed?.isDown ?? false, modifiers: modifiers)
        {
        case .passthrough:
            return .pass
        case .step(let key, let fine):
            guard let displayID = DisplayHelpers.displayUnderCursor() else { return .pass }
            let isBuiltin = CGDisplayIsBuiltin(displayID) != 0
            let canAttempt = isKnownWithDDC(displayID) || canProbeOnDemand(displayID, isBuiltin: isBuiltin)
            guard
                ExternalBrightnessTarget.intercepts(
                    isBuiltin: isBuiltin,
                    hasDDC: canAttempt,
                    enabled: true)
            else { return .pass }

            stateLock.withLock { _ = swallowedKeys.insert(key) }
            enqueue(displayID: displayID, isUp: key == .up, fine: fine, performHaptics: true)
            return .swallow
        }
    }

    /// Programmatic brightness step (used by Trackpad Edge Sliders): routes to DDC
    /// when the cursor is on a DDC-capable external monitor (returning `true`), else posts
    /// the native macOS media key so macOS and Alcove handle the HUD natively (returning `false`).
    @discardableResult
    nonisolated static func stepCursorDisplay(
        isUp: Bool, fine: Bool = false, performHaptics: Bool = true
    ) -> Bool {
        let extEnabled = stateLock.withLock { enabledFlag }
        let displayID = DisplayHelpers.displayUnderCursor()

        if let displayID {
            let isBuiltin = CGDisplayIsBuiltin(displayID) != 0
            let canAttempt = isKnownWithDDC(displayID) || canProbeOnDemand(displayID, isBuiltin: isBuiltin)
            if ExternalBrightnessTarget.intercepts(
                isBuiltin: isBuiltin,
                hasDDC: canAttempt,
                enabled: extEnabled)
            {
                enqueue(displayID: displayID, isUp: isUp, fine: fine, performHaptics: performHaptics)
                return true
            }
        }

        MediaKeyPoster.post(
            keyCode: isUp ? BrightnessKey.brightnessUpCode : BrightnessKey.brightnessDownCode)
        return false
    }

    @MainActor
    private static func installReconfigurationObserver() {
        guard !reconfigInstalled else { return }
        reconfigInstalled = true
        CGDisplayRegisterReconfigurationCallback(brightnessDisplayReconfigured, nil)
    }

    private nonisolated static func isKnownWithDDC(_ displayID: CGDirectDisplayID) -> Bool {
        stateLock.withLock { knownDDC.contains(displayID) }
    }

    /// True for a non-Apple external monitor that hasn't failed a DDC probe within the last 5 s,
    /// so even after overnight sleep/wake race conditions the very first keypress self-heals.
    private nonisolated static func canProbeOnDemand(
        _ displayID: CGDirectDisplayID, isBuiltin: Bool
    ) -> Bool {
        if isBuiltin { return false }
        if CGDisplayVendorNumber(displayID) == appleVendorID { return false }
        let now = CFAbsoluteTimeGetCurrent()
        return stateLock.withLock {
            guard let failedAt = failedProbes[displayID] else { return true }
            return (now - failedAt) >= failedProbeCooldown
        }
    }

    /// Probes all online non-Apple external displays. Returns `true` when every eligible
    /// external display has a resolved transport (or none are connected).
    @discardableResult
    private nonisolated static func probeOnlineDisplays() -> Bool {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return true }
        var allResolved = true
        for id in ids.prefix(Int(count)) {
            if CGDisplayIsBuiltin(id) != 0 || CGDisplayVendorNumber(id) == appleVendorID {
                continue
            }
            if let transport = resolvedTransport(id) {
                if levels[id] == nil, let read = DDCClient.readLuminance(transport) {
                    levels[id] = CachedLevel(
                        current: read.current, max: read.max, timestamp: CFAbsoluteTimeGetCurrent())
                }
            } else {
                allResolved = false
            }
        }
        return allResolved
    }

    /// External USB-C / DisplayPort / HDMI monitors often take 1–4 seconds after wake
    /// before their `DCPAVServiceProxy` finishes initializing and replies on I2C.
    private nonisolated static func scheduleWakeProbeRetries() {
        for item in wakeRetryItems { item.cancel() }
        wakeRetryItems.removeAll()

        let delaysMs = [600, 1800, 4000]
        for delay in delaysMs {
            let work = DispatchWorkItem {
                guard stateLock.withLock({ enabledFlag }) else { return }
                if probeOnlineDisplays() {
                    for item in wakeRetryItems { item.cancel() }
                    wakeRetryItems.removeAll()
                }
            }
            wakeRetryItems.append(work)
            ddcQueue.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
        }
    }

    private nonisolated static func enqueue(
        displayID: CGDirectDisplayID, isUp: Bool, fine: Bool, performHaptics: Bool
    ) {
        let shouldLaunch: Bool = stateLock.withLock {
            if var last = pending.last, last.displayID == displayID, last.isUp == isUp,
                last.fine == fine
            {
                last.count += 1
                last.performHaptics = last.performHaptics || performHaptics
                pending[pending.count - 1] = last
            } else {
                pending.append(
                    Pending(
                        displayID: displayID, isUp: isUp, fine: fine, count: 1,
                        performHaptics: performHaptics))
            }
            if isDraining { return false }
            isDraining = true
            return true
        }
        if shouldLaunch {
            ddcQueue.async { drainPending() }
        }
    }

    private nonisolated static func drainPending() {
        while true {
            let next: Pending? = stateLock.withLock {
                if pending.isEmpty {
                    isDraining = false
                    return nil
                }
                return pending.removeFirst()
            }
            guard let step = next else { return }
            apply(step)
        }
    }

    private nonisolated static func apply(_ step: Pending) {
        guard var transport = resolvedTransport(step.displayID) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let cached = levels[step.displayID].flatMap { entry in
            (now - entry.timestamp) < levelTTL ? entry : nil
        }

        var read = cached == nil ? DDCClient.readLuminance(transport) : nil
        // If cached transport went stale (e.g. monitor standby/wake without CG reconfig), refresh once.
        if cached == nil && read == nil {
            if let fresh = refreshTransport(step.displayID) {
                transport = fresh
                read = DDCClient.readLuminance(transport)
            }
        }

        var current = cached?.current ?? read?.current ?? 50
        let maximum = cached?.max ?? read?.max ?? 100
        for _ in 0..<step.count {
            current = BrightnessStep.next(
                current: current, maximum: maximum, isUp: step.isUp, fine: step.fine)
        }
        if step.performHaptics {
            DispatchQueue.main.async {
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
        }

        var wrote = DDCClient.writeLuminance(transport, value: current)
        if !wrote, let fresh = refreshTransport(step.displayID) {
            wrote = DDCClient.writeLuminance(fresh, value: current)
        }
        if wrote {
            levels[step.displayID] = CachedLevel(
                current: current, max: maximum, timestamp: CFAbsoluteTimeGetCurrent())
        } else {
            levels.removeValue(forKey: step.displayID)
            if cached == nil && read == nil {
                // Both read and write failed (e.g. non-DDC HDMI TV/capture card): evict and back off
                // so brightness keys stop stalling and pass through cleanly to macOS.
                transports.removeValue(forKey: step.displayID)
                let failTime = CFAbsoluteTimeGetCurrent()
                stateLock.withLock {
                    _ = knownDDC.remove(step.displayID)
                    failedProbes[step.displayID] = failTime
                }
            }
        }
    }

    private nonisolated static func refreshTransport(
        _ displayID: CGDirectDisplayID
    ) -> DDCClient.Transport? {
        transports.removeValue(forKey: displayID)
        levels.removeValue(forKey: displayID)
        return resolvedTransport(displayID)
    }

    private nonisolated static func resolvedTransport(
        _ displayID: CGDirectDisplayID
    ) -> DDCClient.Transport? {
        if let existing = transports[displayID] { return existing }
        if let transport = DDCClient.transport(for: displayID) {
            transports[displayID] = transport
            stateLock.withLock {
                _ = knownDDC.insert(displayID)
                failedProbes.removeValue(forKey: displayID)
            }
            return transport
        }
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.withLock {
            _ = knownDDC.remove(displayID)
            failedProbes[displayID] = now
        }
        return nil
    }

    fileprivate nonisolated static func handleReconfiguration(
        _ displayID: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags
    ) {
        if flags.contains(.beginConfigurationFlag) { return }
        let (isEnabled, isSleeping) = stateLock.withLock { (enabledFlag, sleepingFlag) }
        guard isEnabled && !isSleeping else { return }
        // Re-evaluate whether the brightness event-tap slot should be active whenever displays change.
        DispatchQueue.main.async { apply() }

        let removed = flags.contains(.removeFlag)
        let ineligible = removed
            || CGDisplayIsBuiltin(displayID) != 0
            || CGDisplayVendorNumber(displayID) == appleVendorID

        ddcQueue.async {
            reconfigWorkItems[displayID]?.cancel()
            reconfigWorkItems.removeValue(forKey: displayID)
            transports.removeValue(forKey: displayID)
            levels.removeValue(forKey: displayID)
            stateLock.withLock {
                _ = knownDDC.remove(displayID)
                failedProbes.removeValue(forKey: displayID)
            }
            if ineligible { return }

            let work = DispatchWorkItem {
                reconfigWorkItems.removeValue(forKey: displayID)
                guard stateLock.withLock({ enabledFlag && !sleepingFlag }) else { return }
                if let transport = resolvedTransport(displayID),
                    let read = DDCClient.readLuminance(transport)
                {
                    levels[displayID] = CachedLevel(
                        current: read.current, max: read.max, timestamp: CFAbsoluteTimeGetCurrent())
                } else {
                    scheduleWakeProbeRetries()
                }
            }
            reconfigWorkItems[displayID] = work
            ddcQueue.asyncAfter(deadline: .now() + .milliseconds(500), execute: work)
        }
    }

    private nonisolated static func resetCaches() {
        for item in reconfigWorkItems.values { item.cancel() }
        reconfigWorkItems.removeAll()
        for item in wakeRetryItems { item.cancel() }
        wakeRetryItems.removeAll()
        transports.removeAll()
        levels.removeAll()
        stateLock.withLock {
            pending.removeAll()
            knownDDC.removeAll()
            failedProbes.removeAll()
            swallowedKeys.removeAll()
        }
    }
}

private func brightnessDisplayReconfigured(
    _ display: CGDirectDisplayID,
    _ flags: CGDisplayChangeSummaryFlags,
    _: UnsafeMutableRawPointer?
) {
    BrightnessController.handleReconfiguration(display, flags: flags)
}
