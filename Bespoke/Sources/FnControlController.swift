import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Darwin

private let fnControlMask: CGEventMask =
    (1 << CGEventType.flagsChanged.rawValue)
    | (1 << CGEventType.keyDown.rawValue)
    | (1 << CGEventType.keyUp.rawValue)

private enum FnControlTapResult {
    case passthrough
    case swallow
    case rewriteFlags(CGEventFlags)
}

private func fnControlTapCallback(
    _: CGEventTapProxy, type: CGEventType, event: CGEvent,
    _: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { FnControlController.reenableTap() }
        return Unmanaged.passUnretained(event)
    }
    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let flags = event.flags
    let result = MainActor.assumeIsolated {
        FnControlController.decide(type: type, keyCode: keyCode, flags: flags)
    }
    switch result {
    case .passthrough:
        return Unmanaged.passUnretained(event)
    case .swallow:
        return nil
    case .rewriteFlags(let next):
        event.flags = next
        return Unmanaged.passUnretained(event)
    }
}

/// Fn → Left Control while a selected app (or a game it launched) is frontmost.
/// Session tap, not HID: a live HID tap deadlocks `hidutil` UserKeyMapping.
enum FnControlController {
    @MainActor private static var store: SettingsStore?
    @MainActor private static var tapPort: CFMachPort?
    @MainActor private static var runLoopSource: CFRunLoopSource?
    @MainActor private static var observers: [NSObjectProtocol] = []
    @MainActor private static var frontmostMatches = false
    @MainActor private static var controlPosted = false
    @MainActor private static var mappingOn = false
    @MainActor private static var commandHeld = false

    private static let mappingID = "fn.control"
    /// Apple keyboard Fn: usage page 0xFF, usage 0x03 (`FnModifierUsage` in ioreg).
    private static let fnUsage: UInt64 = 0xFF00_0000_03
    private static let leftControlUsage: UInt64 = 0x7000_000E0

    @MainActor
    static func start(store: SettingsStore) {
        self.store = store
        store.onFnControlAppsChange = { apply() }
        installWorkspaceObservers()
        apply()
    }

    @MainActor
    static func refresh() {
        apply()
    }

    @MainActor
    static func apply() {
        refreshFrontmost(updateMapping: true)
        let armed = FnAsControl.isArmed(
            enabled: store?.fnControlEnabled ?? false,
            hasApps: !(store?.fnControlApps.isEmpty ?? true))
        guard armed else {
            commandHeld = false
            setFnMapping(false)
            releasePostedControl()
            removeTap()
            return
        }
        Permissions.ensureAccessibility()
        installTap()
        setFnMapping(
            FnAsControl.mappingWanted(
                matchesFrontmost: frontmostMatches, commandDown: commandHeld))
        if !frontmostMatches { releasePostedControl() }
    }

    @MainActor
    fileprivate static func reenableTap() {
        if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: true) }
    }

    @MainActor
    fileprivate static func decide(
        type: CGEventType, keyCode: Int, flags: CGEventFlags
    ) -> FnControlTapResult {
        if type == .flagsChanged {
            // Cache only. hidutil from inside a tap callback deadlocks.
            refreshFrontmost(updateMapping: false)
            noteCommand(flags)
        }
        if type == .keyDown || type == .keyUp {
            let next = FnAsControl.keyFlags(
                flags, matchesFrontmost: frontmostMatches, keyCode: keyCode)
            if next != flags { return .rewriteFlags(next) }
            return .passthrough
        }
        switch FnAsControl.action(
            matchesFrontmost: frontmostMatches,
            keyCode: keyCode,
            isFlagsChanged: type == .flagsChanged,
            flags: flags)
        {
        case .passthrough:
            return .passthrough
        case .controlDown:
            postControl(down: true, preserving: flags)
            return .swallow
        case .controlUp:
            postControl(down: false, preserving: flags)
            return .swallow
        }
    }

    @MainActor
    private static func noteCommand(_ flags: CGEventFlags) {
        let command = FnAsControl.isCommand(flags)
        guard command != commandHeld else { return }
        commandHeld = command
        if command { releasePostedControl() }
        DispatchQueue.main.async {
            setFnMapping(
                FnAsControl.mappingWanted(
                    matchesFrontmost: frontmostMatches, commandDown: commandHeld))
        }
    }

    @MainActor
    private static func refreshFrontmost(updateMapping: Bool) {
        let selected = store?.fnControlApps ?? []
        let app = NSWorkspace.shared.frontmostApplication
        let next =
            app.map { FnControlTarget.matches(identity(of: $0), selected: selected) } ?? false
        if next != frontmostMatches {
            frontmostMatches = next
            if updateMapping,
                FnAsControl.isArmed(
                    enabled: store?.fnControlEnabled ?? false,
                    hasApps: !(store?.fnControlApps.isEmpty ?? true))
            {
                setFnMapping(
                    FnAsControl.mappingWanted(
                        matchesFrontmost: next, commandDown: commandHeld))
            }
            if !next { releasePostedControl() }
        }
    }

    @MainActor
    private static func identity(of app: NSRunningApplication) -> FnControlTarget.AppIdentity {
        var ancestorIDs: [String] = []
        var ancestorPaths: [String] = []
        var pid = parentPID(of: app.processIdentifier)
        var hops = 0
        while let current = pid, hops < 8 {
            hops += 1
            if let parent = NSRunningApplication(processIdentifier: current) {
                if let id = parent.bundleIdentifier, !id.isEmpty { ancestorIDs.append(id) }
                if let path = parent.bundleURL?.path, !path.isEmpty { ancestorPaths.append(path) }
            }
            pid = parentPID(of: current)
        }
        return FnControlTarget.AppIdentity(
            bundleIdentifier: app.bundleIdentifier ?? "",
            bundlePath: app.bundleURL?.path ?? "",
            executablePath: app.executableURL?.path ?? "",
            ancestorBundleIdentifiers: ancestorIDs,
            ancestorBundlePaths: ancestorPaths
        )
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        let written = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size)
        guard written == size else { return nil }
        let ppid = pid_t(info.pbsi_ppid)
        return ppid > 0 && ppid != pid ? ppid : nil
    }

    @MainActor
    private static func setFnMapping(_ on: Bool) {
        guard mappingOn != on else { return }
        mappingOn = on
        if on {
            HidutilKeyMapping.set(mappingID, src: fnUsage, dst: leftControlUsage)
        } else {
            HidutilKeyMapping.remove(mappingID)
        }
    }

    @MainActor
    private static func postControl(down: Bool, preserving flags: CGEventFlags) {
        if down, controlPosted { return }
        if !down, !controlPosted { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        guard
            let posted = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(kVK_Control),
                keyDown: down)
        else { return }
        var next = flags
        next.remove(.maskSecondaryFn)
        if down {
            next.insert(.maskControl)
        } else {
            next.remove(.maskControl)
        }
        posted.flags = next
        posted.setIntegerValueField(.eventSourceUserData, value: RemapEngine.syntheticEventTag)
        posted.post(tap: .cghidEventTap)
        controlPosted = down
    }

    @MainActor
    private static func releasePostedControl() {
        guard controlPosted else { return }
        postControl(down: false, preserving: [])
    }

    @MainActor
    private static func installWorkspaceObservers() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in apply() }
            }
            observers.append(token)
        }
    }

    @MainActor
    private static func installTap() {
        if tapPort != nil { return }
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: fnControlMask,
                callback: fnControlTapCallback,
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
}
