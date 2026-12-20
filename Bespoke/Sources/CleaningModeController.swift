import AppKit
import Carbon.HIToolbox
import CoreGraphics
import QuartzCore

@_silgen_name("CGSMainConnectionID")
private func cleaningCGSMainConnectionID() -> UInt32

@_silgen_name("CGSSetConnectionProperty")
@discardableResult
private func cleaningCGSSetConnectionProperty(
    _ cid: UInt32, _ targetCID: UInt32, _ key: CFString, _ value: CFTypeRef
) -> CGError

private let cleaningEventMask: CGEventMask = {
    let types: [UInt32] = [
        CGEventType.keyDown.rawValue,
        CGEventType.keyUp.rawValue,
        CGEventType.flagsChanged.rawValue,
        UInt32(NSEvent.EventType.systemDefined.rawValue),
        CGEventType.leftMouseDown.rawValue,
        CGEventType.leftMouseUp.rawValue,
        CGEventType.rightMouseDown.rawValue,
        CGEventType.rightMouseUp.rawValue,
        CGEventType.otherMouseDown.rawValue,
        CGEventType.otherMouseUp.rawValue,
        CGEventType.mouseMoved.rawValue,
        CGEventType.leftMouseDragged.rawValue,
        CGEventType.rightMouseDragged.rawValue,
        CGEventType.otherMouseDragged.rawValue,
        CGEventType.scrollWheel.rawValue,
        29,  // CGS gesture
        30,  // CGS dock control
    ]
    var mask: CGEventMask = 0
    for raw in types where raw < 64 {
        mask |= (1 << raw)
    }
    return mask
}()

/// Thread-safe tap state for Cleaning Mode so the `UnifiedEventTap` thread never blocks on main.
private final class CleaningModeTapState: @unchecked Sendable {
    private let lock = UnfairLock()
    private var machine = CleaningUnlockStateMachine(
        unlockKeyCode: kVK_Escape,
        requiredTaps: CleaningUnlockStateMachine.defaultRequiredTaps,
        maxGapSeconds: 2.5
    )

    var onProgress: (@Sendable (Int, Int) -> Void)?
    var onReset: (@Sendable () -> Void)?
    var onUnlocked: (@Sendable () -> Void)?

    func reset() {
        lock.withLock { machine.reset() }
    }

    func expireIfNeeded() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        return lock.withLock { machine.expireIfNeeded(now: now) }
    }

    func handle(type: CGEventType, event: CGEvent) -> EventTapAction {
        if type == .keyDown {
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let now = CFAbsoluteTimeGetCurrent()
            let result = lock.withLock {
                machine.handleKeyDown(keyCode: keyCode, isAutorepeat: isRepeat, timestamp: now)
            }
            switch result {
            case .ignored:
                break
            case .progress(let count, let required):
                let cb = onProgress
                DispatchQueue.main.async { cb?(count, required) }
            case .reset:
                let cb = onReset
                DispatchQueue.main.async { cb?() }
            case .unlocked:
                let cb = onUnlocked
                DispatchQueue.main.async { cb?() }
            }
        }
        return .swallow
    }
}

/// Pure-black full-screen Cleaning Mode across all connected displays.
///
/// - Covers every display at `CGShieldingWindowLevel()` with solid black (`#000000`) so
///   smudges, dust, and fingerprints stand out immediately.
/// - Locks all keyboard, media keys, trackpad clicks/gestures, and cursor movement via
///   `UnifiedEventTap`'s highest-priority `.cleaningMode` slot + pauses `MultitouchStream`.
/// - Unlocks ONLY by pressing `Esc` 5 times in a row (with no other keys pressed in between
///   and ignoring key-repeat from resting a cloth on keys).
/// - Zero RAM / zero surfaces when inactive.
@MainActor
final class CleaningModeController {
    static let shared = CleaningModeController()

    private let tapState = CleaningModeTapState()
    private var overlayWindows: [CleaningOverlayWindow] = []
    private var screenObserver: NSObjectProtocol?
    private var progressExpireWork: DispatchWorkItem?
    private var cursorHidden = false
    private var bgCursorConfigured = false
    private var observers: [UUID: () -> Void] = [:]

    private(set) var isActive: Bool = false

    private init() {
        tapState.onProgress = { count, required in
            Task { @MainActor in
                CleaningModeController.shared.handleProgress(count: count, required: required)
            }
        }
        tapState.onReset = {
            Task { @MainActor in
                CleaningModeController.shared.handleReset()
            }
        }
        tapState.onUnlocked = {
            Task { @MainActor in
                CleaningModeController.shared.deactivate()
            }
        }
    }

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    func toggle() {
        if isActive {
            deactivate()
        } else {
            activate()
        }
    }

    func activate() {
        guard !isActive else { return }

        guard AccessibilityMonitor.shared.checkNow() else {
            Permissions.ensureAccessibility()
            SystemToastHUD.shared.show(
                text: "Grant Accessibility to use Cleaning Mode",
                symbolName: "lock.shield",
                tint: .systemOrange,
                duration: 2.2
            )
            return
        }

        tapState.reset()
        let state = self.tapState
        let live = UnifiedEventTap.shared.setSlot(
            .cleaningMode,
            mask: cleaningEventMask,
            handler: { type, event in state.handle(type: type, event: event) },
            onDisabled: {
                // Safety: if WindowServer ever disables the tap while locked, never trap the user.
                Task { @MainActor in
                    if !UnifiedEventTap.shared.isLive {
                        CleaningModeController.shared.deactivate()
                    }
                }
            }
        )
        guard live else {
            UnifiedEventTap.shared.removeSlot(.cleaningMode)
            SystemToastHUD.shared.show(
                text: "Could not lock input for Cleaning Mode",
                symbolName: "exclamationmark.triangle.fill",
                tint: .systemOrange,
                duration: 2.2
            )
            return
        }

        isActive = true
        SystemToastHUD.shared.hide()
        WindowGestureTooltip.shared.hide()
        MultitouchStream.shared.pause()
        setCursorHidden(true)
        buildOverlayWindows()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                self.buildOverlayWindows()
            }
        }

        notifyObservers()
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        progressExpireWork?.cancel()
        progressExpireWork = nil

        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }

        UnifiedEventTap.shared.removeSlot(.cleaningMode)
        tapState.reset()
        MultitouchStream.shared.restartIfActive()
        setCursorHidden(false)
        tearDownOverlayWindows()
        notifyObservers()
    }

    // MARK: - Progress Updates

    private func handleProgress(count: Int, required: Int) {
        guard isActive else { return }
        for win in overlayWindows {
            win.overlayView.setProgress(count: count, total: required, didReset: false)
        }
        progressExpireWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive else { return }
            if self.tapState.expireIfNeeded() {
                for win in self.overlayWindows {
                    win.overlayView.setProgress(count: 0, total: required, didReset: false)
                }
            }
        }
        progressExpireWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(2600), execute: work)
    }

    private func handleReset() {
        guard isActive else { return }
        progressExpireWork?.cancel()
        progressExpireWork = nil
        for win in overlayWindows {
            win.overlayView.setProgress(
                count: 0, total: CleaningUnlockStateMachine.defaultRequiredTaps, didReset: true)
        }
    }

    // MARK: - Full-Screen Pure Black Overlays

    private func buildOverlayWindows() {
        tearDownOverlayWindows()
        let screens = NSScreen.screens
        let primaryScreen = NSScreen.main ?? screens.first
        for screen in screens {
            let win = CleaningOverlayWindow(
                screen: screen,
                isPrimary: screen == primaryScreen
            )
            win.alphaValue = 0
            win.orderFrontRegardless()
            overlayWindows.append(win)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for win in overlayWindows {
                win.animator().alphaValue = 1
            }
        }
    }

    private func tearDownOverlayWindows() {
        for win in overlayWindows {
            win.orderOut(nil)
            win.contentView = nil
        }
        overlayWindows.removeAll()
    }

    private func setCursorHidden(_ hide: Bool) {
        guard hide != cursorHidden else { return }
        if hide {
            if !bgCursorConfigured {
                let cid = cleaningCGSMainConnectionID()
                _ = cleaningCGSSetConnectionProperty(
                    cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
                bgCursorConfigured = true
            }
            CGDisplayHideCursor(kCGNullDirectDisplay)
            cursorHidden = true
        } else {
            CGDisplayShowCursor(kCGNullDirectDisplay)
            cursorHidden = false
        }
    }

    private func notifyObservers() {
        for cb in observers.values { cb() }
    }
}

// MARK: - Black Shield Window & Minimal Low-Glare Unlock Guidance

@MainActor
private final class CleaningOverlayWindow: NSWindow {
    let overlayView: CleaningOverlayView

    init(screen: NSScreen, isPrimary: Bool) {
        let view = CleaningOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), isPrimary: isPrimary)
        self.overlayView = view
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        setFrame(screen.frame, display: false)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        isRestorable = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class CleaningOverlayView: NSView {
    private let isPrimary: Bool
    private var dotViews: [NSView] = []
    private let keycapView = NSView()
    private let keycapLabel = NSTextField(labelWithString: "esc")
    private let countLabel = NSTextField(
        labelWithString: "× \(CleaningUnlockStateMachine.defaultRequiredTaps)")
    private let dotsContainer = NSStackView()

    init(frame frameRect: NSRect, isPrimary: Bool) {
        self.isPrimary = isPrimary
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        // Ultra-low luminance so the display stays genuinely dark for spotting dust and smudges.
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .centerX
        container.spacing = 16
        container.translatesAutoresizingMaskIntoConstraints = false
        addSubview(container)

        let title = NSTextField(labelWithString: "Cleaning Mode")
        title.font = .systemFont(ofSize: isPrimary ? 16 : 13, weight: .medium)
        title.textColor = NSColor.white.withAlphaComponent(isPrimary ? 0.38 : 0.22)

        // Tactile Mac `esc` keycap graphic + `× 5`
        let keycapRow = NSStackView()
        keycapRow.orientation = .horizontal
        keycapRow.alignment = .centerY
        keycapRow.spacing = 10

        keycapView.wantsLayer = true
        keycapView.layer?.cornerRadius = 8
        keycapView.layer?.borderWidth = 1.25
        keycapView.layer?.borderColor = NSColor.white.withAlphaComponent(isPrimary ? 0.34 : 0.18).cgColor
        keycapView.layer?.backgroundColor = NSColor.white.withAlphaComponent(isPrimary ? 0.05 : 0.025).cgColor
        keycapView.translatesAutoresizingMaskIntoConstraints = false

        keycapLabel.font = .systemFont(ofSize: isPrimary ? 14 : 12, weight: .medium)
        keycapLabel.textColor = NSColor.white.withAlphaComponent(isPrimary ? 0.62 : 0.32)
        keycapLabel.translatesAutoresizingMaskIntoConstraints = false
        keycapView.addSubview(keycapLabel)

        NSLayoutConstraint.activate([
            keycapView.widthAnchor.constraint(equalToConstant: isPrimary ? 54 : 44),
            keycapView.heightAnchor.constraint(equalToConstant: isPrimary ? 32 : 26),
            keycapLabel.centerXAnchor.constraint(equalTo: keycapView.centerXAnchor),
            keycapLabel.centerYAnchor.constraint(equalTo: keycapView.centerYAnchor),
        ])

        countLabel.font = .monospacedDigitSystemFont(ofSize: isPrimary ? 15 : 12.5, weight: .medium)
        countLabel.textColor = NSColor.white.withAlphaComponent(isPrimary ? 0.46 : 0.24)

        keycapRow.addArrangedSubview(keycapView)
        keycapRow.addArrangedSubview(countLabel)

        dotsContainer.orientation = .horizontal
        dotsContainer.alignment = .centerY
        dotsContainer.spacing = 9
        for _ in 0..<CleaningUnlockStateMachine.defaultRequiredTaps {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.borderWidth = 1.2
            dot.layer?.borderColor = NSColor.white.withAlphaComponent(isPrimary ? 0.28 : 0.16).cgColor
            dot.layer?.backgroundColor = NSColor.clear.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8),
            ])
            dotViews.append(dot)
            dotsContainer.addArrangedSubview(dot)
        }

        container.addArrangedSubview(title)
        container.addArrangedSubview(keycapRow)
        container.setCustomSpacing(14, after: keycapRow)
        container.addArrangedSubview(dotsContainer)

        NSLayoutConstraint.activate([
            container.centerXAnchor.constraint(equalTo: centerXAnchor),
            container.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setProgress(count: Int, total: Int, didReset: Bool) {
        let clamped = max(0, min(dotViews.count, count))
        for (i, dot) in dotViews.enumerated() {
            let filled = i < clamped
            dot.layer?.backgroundColor =
                filled ? NSColor.white.withAlphaComponent(0.84).cgColor : NSColor.clear.cgColor
            dot.layer?.borderColor =
                filled
                ? NSColor.white.withAlphaComponent(0.92).cgColor
                : NSColor.white.withAlphaComponent(isPrimary ? 0.28 : 0.16).cgColor
        }

        let active = clamped > 0
        keycapView.layer?.borderColor = NSColor.white
            .withAlphaComponent(active ? 0.65 : (isPrimary ? 0.34 : 0.18)).cgColor
        keycapView.layer?.backgroundColor = NSColor.white
            .withAlphaComponent(active ? 0.13 : (isPrimary ? 0.05 : 0.025)).cgColor
        keycapLabel.textColor = NSColor.white
            .withAlphaComponent(active ? 0.88 : (isPrimary ? 0.62 : 0.32))

        if clamped > 0 {
            let remaining = max(1, total - clamped)
            countLabel.stringValue = "× \(remaining)"
        } else {
            countLabel.stringValue = "× \(total)"
        }

        if didReset, let layer = dotsContainer.layer {
            let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
            anim.values = [0, -5, 5, -3, 3, 0]
            anim.duration = 0.22
            layer.add(anim, forKey: "resetShake")
        }
    }
}
