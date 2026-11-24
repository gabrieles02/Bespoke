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
    /// Hover-to-activate must not steal focus while a chord is being captured.
    private(set) static var isRecordingAnywhere = false

    /// Clicks inside this view don't dismiss the recording (that's the field itself,
    /// which toggles); a click anywhere else cancels. Set by the recorder field.
    weak var excludedView: NSView?

    private var monitors: [Any] = []
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    /// Swallow the matching key-up so a stolen chord cannot fire after we save.
    private var swallowKeyCode: Int?
    /// True while we are inside the tap callback — the port must not be invalidated here.
    private var inCallback = false
    private var teardownWorkItem: DispatchWorkItem?

    func start() {
        stopSilently()
        isRecording = true
        Self.isRecordingAnywhere = true
        heldModifiers = NSEvent.modifierFlags.intersection([.command, .option, .control, .shift])
        HidutilKeyMapping.suspend()

        let tapInstalled = installTap()
        if !tapInstalled {
            installLocalKeyMonitors()
            HidutilKeyMapping.resume()
        }
        installDismissMonitor()
    }

    /// Commits a capture (nil clears). Tears down, then reports.
    func commit(_ value: KeyShortcut?) {
        guard isRecording else { return }
        isRecording = false
        tearDown()
        heldModifiers = []
        onCapture?(value)
    }

    /// Cancels without reporting a value.
    func cancel() {
        guard isRecording else { return }
        isRecording = false
        tearDown()
        heldModifiers = []
        onCancel?()
    }

    /// Tears down without firing any callback (window closing, field reset).
    func stopSilently() {
        isRecording = false
        tearDown()
        heldModifiers = []
    }

    private func tearDown() {
        Self.isRecordingAnywhere = false
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        swallowKeyCode = nil
        if tapPort == nil {
            HidutilKeyMapping.resume()
            return
        }
        if inCallback {
            scheduleTapTeardown()
        } else {
            tearDownTap()
            HidutilKeyMapping.resume()
        }
    }

    fileprivate func reenableTap() {
        if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: true) }
    }

    fileprivate func decide(
        type: CGEventType, keyCode: Int, flags: CGEventFlags, isAutorepeat: Bool
    ) -> Bool {
        inCallback = true
        defer { inCallback = false }

        if type == .flagsChanged {
            heldModifiers = Self.modifierFlags(from: flags)
            return false
        }

        if type == .keyUp {
            if keyCode == swallowKeyCode {
                swallowKeyCode = nil
                scheduleTapTeardown()
                return true
            }
            return false
        }

        guard type == .keyDown else { return false }
        swallowKeyCode = keyCode
        if isAutorepeat { return true }
        handleKeyDown(keyCode: keyCode, flags: Self.modifierFlags(from: flags))
        return true
    }

    private func installTap() -> Bool {
        Permissions.ensureAccessibility()
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        // Session, not HID: `hidutil` UserKeyMapping deadlocks against a live HID tap.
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
        return CGEvent.tapIsEnabled(tap: port)
    }

    /// Never invalidate the port from inside its callback — that wedges the event tap.
    private func scheduleTapTeardown() {
        teardownWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.tearDownTap()
            HidutilKeyMapping.resume()
        }
        teardownWorkItem = work
        DispatchQueue.main.async(execute: work)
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
    /// settings window is frontmost. System-wide chords still fire in this mode, so
    /// recording prompts for the grant first.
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
                        .command, .option, .control, .shift
                    ])
                }
                return event
            })
        {
            monitors.append(monitor)
        }
    }

    /// A click anywhere outside the recording field cancels the listen — inside the
    /// window or out. Clicks on the field itself are left alone so it can toggle.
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
        guard view.window != nil else { return false }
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
