import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// C entry: steal the event before other apps, then decide on the actor.
private func captureTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<ShortcutCaptureSession>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { session.reenableTap() }
        return Unmanaged.passUnretained(event)
    }

    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let flags = event.flags
    let suppress = MainActor.assumeIsolated {
        session.decide(
            type: type, keyCode: keyCode, flags: flags, isAutorepeat: isAutorepeat)
    }
    return suppress ? nil : Unmanaged.passUnretained(event)
}

/// Records one shortcut while swallowing keystrokes, so the pressed chord is captured
/// instead of executed. The session tap (and its fallback monitors) exist only for the
/// duration of a recording — zero steady-state cost.
@MainActor
final class ShortcutCaptureSession {
    /// A captured chord, or nil when the recording cleared the field (Delete).
    var onCapture: ((KeyShortcut?) -> Void)?
    var onCancel: (() -> Void)?
    /// Live modifier state for the recorder's display while listening.
    var onHeldModifiers: ((NSEvent.ModifierFlags) -> Void)?

    private(set) var heldModifiers: NSEvent.ModifierFlags = [] {
        didSet { if heldModifiers != oldValue { onHeldModifiers?(heldModifiers) } }
    }

    private(set) var isRecording = false

    /// Thread-safe global recording indicator read by taps on `EventTapHost`, `MultitouchStream`, and `HoverWorker`.
    private nonisolated static let recordingLock = UnfairLock()
    private nonisolated(unsafe) static var activeRecordingCount = 0

    nonisolated static var isRecordingAnywhereAtomic: Bool {
        recordingLock.withLock { activeRecordingCount > 0 }
    }

    static var isRecordingAnywhere: Bool { isRecordingAnywhereAtomic }

    /// Clicks inside this view don't dismiss the recording (that's the field itself,
    /// which toggles); a click anywhere else cancels. Set by the recorder field.
    weak var excludedView: NSView?

    private var monitors: [Any] = []
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    /// Swallow the matching key-up so a stolen chord cannot fire after we save.
    private var swallowKeyCode: Int?
    private var inCallback = false
    private var didIncrementRecordingCount = false
    private var didSuspendHidutil = false
    private var teardownWorkItem: DispatchWorkItem?

    isolated deinit {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        teardownWorkItem?.cancel()
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: false)
            CFMachPortInvalidate(tapPort)
        }
        if didIncrementRecordingCount {
            Self.recordingLock.withLock {
                Self.activeRecordingCount = max(0, Self.activeRecordingCount - 1)
            }
        }
        if didSuspendHidutil {
            HidutilKeyMapping.resume()
        }
    }

    func start() {
        stopSilently()
        isRecording = true
        setGlobalRecordingActive(true)
        heldModifiers = NSEvent.modifierFlags.intersection([.command, .option, .control, .shift])
        suspendHidutilIfNeeded()

        let tapInstalled = installTap()
        if !tapInstalled {
            installLocalKeyMonitors()
            resumeHidutilIfNeeded()
        }
        installDismissMonitor()
    }

    /// Commits a capture (nil clears). Tears down, then reports asynchronously if inside tap.
    func commit(_ value: KeyShortcut?) {
        guard isRecording else { return }
        isRecording = false
        let waitingForKeyUp = inCallback && swallowKeyCode != nil && tapPort != nil
        tearDown(keepSwallowUntilKeyUp: waitingForKeyUp)
        heldModifiers = []
        let callback = onCapture
        if inCallback {
            DispatchQueue.main.async { callback?(value) }
        } else {
            callback?(value)
        }
    }

    /// Cancels without reporting a value.
    func cancel() {
        guard isRecording else { return }
        isRecording = false
        let waitingForKeyUp = inCallback && swallowKeyCode != nil && tapPort != nil
        tearDown(keepSwallowUntilKeyUp: waitingForKeyUp)
        heldModifiers = []
        let callback = onCancel
        if inCallback {
            DispatchQueue.main.async { callback?() }
        } else {
            callback?()
        }
    }

    /// Tears down without firing any callback (window closing, field reset).
    func stopSilently() {
        isRecording = false
        tearDown(keepSwallowUntilKeyUp: false)
        heldModifiers = []
    }

    private func tearDown(keepSwallowUntilKeyUp: Bool) {
        setGlobalRecordingActive(false)
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []

        if tapPort == nil {
            swallowKeyCode = nil
            resumeHidutilIfNeeded()
            return
        }

        if keepSwallowUntilKeyUp {
            // Keep the tap alive briefly so the matching key-up of the captured chord is swallowed;
            // fall back to tearing down after 500 ms if key-up never arrives.
            scheduleTapTeardown(afterMilliseconds: 500)
        } else if inCallback {
            swallowKeyCode = nil
            scheduleTapTeardown(afterMilliseconds: 0)
        } else {
            swallowKeyCode = nil
            tearDownTap()
            resumeHidutilIfNeeded()
        }
    }

    private func setGlobalRecordingActive(_ active: Bool) {
        guard active != didIncrementRecordingCount else { return }
        didIncrementRecordingCount = active
        Self.recordingLock.lock()
        Self.activeRecordingCount = max(0, Self.activeRecordingCount + (active ? 1 : -1))
        Self.recordingLock.unlock()
    }

    private func suspendHidutilIfNeeded() {
        guard !didSuspendHidutil else { return }
        didSuspendHidutil = true
        HidutilKeyMapping.suspend()
    }

    private func resumeHidutilIfNeeded() {
        guard didSuspendHidutil else { return }
        didSuspendHidutil = false
        HidutilKeyMapping.resume()
    }

    fileprivate func reenableTap() {
        if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: true) }
    }

    fileprivate func decide(
        type: CGEventType, keyCode: Int, flags: CGEventFlags, isAutorepeat: Bool
    ) -> Bool {
        inCallback = true
        defer { inCallback = false }

        if type == .keyUp {
            if keyCode == swallowKeyCode {
                swallowKeyCode = nil
                scheduleTapTeardown(afterMilliseconds: 0)
                return true
            }
            return false
        }

        guard isRecording else { return false }

        if type == .flagsChanged {
            heldModifiers = Self.modifierFlags(from: flags)
            return false
        }

        guard type == .keyDown else { return false }
        swallowKeyCode = keyCode
        if isAutorepeat { return true }
        handleKeyDown(keyCode: keyCode, flags: Self.modifierFlags(from: flags))
        return true
    }

    private func installTap() -> Bool {
        if !AccessibilityMonitor.shared.isTrusted {
            Permissions.ensureAccessibility()
        }
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: captureTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        tapPort = port
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard CGEvent.tapIsEnabled(tap: port) else {
            tearDownTap()
            return false
        }
        return true
    }

    /// Never invalidate the port from inside its callback — that wedges the event tap.
    private func scheduleTapTeardown(afterMilliseconds delayMs: Int) {
        teardownWorkItem?.cancel()
        // Keep `self` alive across the brief key-up swallow window so the live CGEventTap
        // userInfo pointer can never dangle if the Settings window closes mid-chord.
        let work = DispatchWorkItem { [self] in
            self.tearDownTap()
            self.resumeHidutilIfNeeded()
        }
        teardownWorkItem = work
        if delayMs <= 0 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
        }
    }

    private func tearDownTap() {
        teardownWorkItem?.cancel()
        teardownWorkItem = nil
        swallowKeyCode = nil
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: false)
            CFMachPortInvalidate(tapPort)
            self.tapPort = nil
        }
    }

    /// Fallback when the tap can't install (no Accessibility yet): captures while the
    /// settings window is frontmost.
    private func installLocalKeyMonitors() {
        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown,
            handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handleLocalKeyDown(event) }
                return nil
            })
        {
            monitors.append(monitor)
        }

        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: .flagsChanged,
            handler: { [weak self] event in
                MainActor.assumeIsolated {
                    self?.heldModifiers = event.modifierFlags.intersection([
                        .command, .option, .control, .shift,
                    ])
                }
                return event
            })
        {
            monitors.append(monitor)
        }
    }

    /// A click anywhere outside the recording field cancels the listen.
    private func installDismissMonitor() {
        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown],
            handler: { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.isRecording else { return }
                    if let view = self.excludedView, self.clickIsInside(view, event: event) {
                        return
                    }
                    self.cancel()
                }
                return event
            })
        {
            monitors.append(monitor)
        }
    }

    private func clickIsInside(_ view: NSView, event: NSEvent) -> Bool {
        guard let viewWin = view.window, event.window === viewWin else { return false }
        let point = view.convert(event.locationInWindow, from: nil)
        return view.bounds.contains(point)
    }

    private func handleLocalKeyDown(_ event: NSEvent) {
        guard isRecording else { return }
        swallowKeyCode = nil
        if event.isARepeat { return }
        handleKeyDown(
            keyCode: Int(event.keyCode),
            flags: event.modifierFlags.intersection([.command, .option, .control, .shift]))
    }

    private func handleKeyDown(keyCode: Int, flags: NSEvent.ModifierFlags) {
        let bareKey = flags.isEmpty
        if bareKey, keyCode == kVK_Escape {
            cancel()
            return
        }
        if bareKey, keyCode == kVK_Delete || keyCode == kVK_ForwardDelete {
            commit(nil)
            return
        }
        guard let shortcut = KeyShortcut(keyCode: keyCode, modifierFlags: flags) else { return }
        commit(shortcut)
    }

    private static func modifierFlags(from flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        return result
    }
}
