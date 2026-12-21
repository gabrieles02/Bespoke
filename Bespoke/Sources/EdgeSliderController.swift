import AppKit
import CoreGraphics
import Foundation

/// Posts native macOS `NX_SUBTYPE_AUX_CONTROL_BUTTONS` media key events (volume / brightness)
/// so macOS and third-party notch HUD utilities respond natively.
enum MediaKeyPoster {
    static let soundUpCode = 0
    static let soundDownCode = 1

    nonisolated static func post(keyCode: Int) {
        postHalf(keyCode: keyCode, keyDown: true)
        postHalf(keyCode: keyCode, keyDown: false)
    }

    private nonisolated static func postHalf(keyCode: Int, keyDown: Bool) {
        let state = keyDown ? 0x0A : 0x0B
        let flags = NSEvent.ModifierFlags(rawValue: UInt(state << 8))
        let data1 = (keyCode << 16) | (state << 8)
        guard
            let nsEvent = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: BrightnessKey.auxControlSubtype,
                data1: data1,
                data2: -1
            ),
            let cgEvent = nsEvent.cgEvent
        else { return }
        cgEvent.setIntegerValueField(.eventSourceUserData, value: RemapEngine.syntheticEventTag)
        cgEvent.post(tap: .cghidEventTap)
    }
}

private let edgeKeyMask: CGEventMask = 1 << CGEventType.keyDown.rawValue
private let edgeMouseMask: CGEventMask =
    (1 << CGEventType.mouseMoved.rawValue)
    | (1 << CGEventType.leftMouseDragged.rawValue)
    | (1 << CGEventType.rightMouseDragged.rawValue)
    | (1 << CGEventType.otherMouseDragged.rawValue)

/// Drives brightness & volume via vertical sliding along the left/right edges of the trackpad.
///
/// Uses `EdgeSliderStateMachine` for multi-layer accidental-touch & palm rejection,
/// freezes cursor movement while actively engaged using background cursor disassociation
/// (`SetsCursorInBackground` + `CGAssociateMouseAndMouseCursorPosition`) combined with
/// `UnifiedEventTap` mouse-move swallowing & anchor warping back to the pre-gesture cursor
/// position, and dispatches media/DDC actions off the real-time HID thread.
enum EdgeSliderController {
    @MainActor private static var store: SettingsStore?
    private static let lock = UnfairLock()
    private static let actionQueue = DispatchQueue(
        label: "com.bespoke.app.edge-slider", qos: .userInteractive)
    private static let machine = EdgeSliderStateMachine()
    private nonisolated(unsafe) static var currentConfig = EdgeSliderConfig()
    private nonisolated(unsafe) static var cursorFrozen = false
    private nonisolated(unsafe) static var candidateCursor: CGPoint?
    private nonisolated(unsafe) static var frozenCursor: CGPoint?
    private nonisolated(unsafe) static var lastEngagedFrameTime: CFAbsoluteTime = 0

    @MainActor
    static func start(store: SettingsStore) {
        self.store = store
        store.onEdgeSliderChange = { apply() }
        apply()
    }

    @MainActor
    static func refresh() {
        resetState()
        apply()
    }

    @MainActor
    static func apply() {
        let config = store?.edgeSliderConfig ?? EdgeSliderConfig()
        let hasAnyFunction = config.leftFunction != .none || config.rightFunction != .none
        let active = config.enabled && hasAnyFunction && AccessibilityMonitor.shared.isTrusted

        let (shouldUnfreeze, releaseAnchor): (Bool, CGPoint?) = lock.withLock {
            currentConfig = config
            if !active {
                machine.reset()
                candidateCursor = nil
                lastEngagedFrameTime = 0
                let was = cursorFrozen
                let anchor = frozenCursor
                cursorFrozen = false
                frozenCursor = nil
                return (was, was ? anchor : nil)
            }
            return (false, nil)
        }
        if shouldUnfreeze {
            unfreezeCursor(at: releaseAnchor)
        }

        if active {
            var mask = edgeMouseMask
            if config.typingCooldownMs > 0 {
                mask |= edgeKeyMask
            }
            UnifiedEventTap.shared.setSlot(
                .edgeSlider,
                mask: mask,
                handler: { type, event in handleTapEvent(type: type, event: event) },
                onDisabled: { resetState() }
            )
            MultitouchStream.shared.register(id: "edge-slider") { frame in
                handleFrame(frame)
            }
        } else {
            MultitouchStream.shared.unregister(id: "edge-slider")
            UnifiedEventTap.shared.removeSlot(.edgeSlider)
        }
    }

    private nonisolated static func handleTapEvent(
        type: CGEventType, event: CGEvent
    ) -> EventTapAction {
        if type == .keyDown {
            if event.getIntegerValueField(.eventSourceUserData) != RemapEngine.syntheticEventTag {
                MultitouchStream.shared.noteKeyboardActivity()
            }
            return .pass
        }

        // Fast path when idle (99.9% of mouse movement): single lock-guarded state check.
        let lockState: (anchor: CGPoint?, lastTime: CFAbsoluteTime)? = lock.withLock {
            guard cursorFrozen else { return nil }
            return (frozenCursor, lastEngagedFrameTime)
        }
        guard let lockState else { return .pass }

        // Safety watchdog: if MultitouchStream stopped reporting (e.g. Bluetooth trackpad
        // disconnected mid-slide) and mouse events keep arriving, never trap the cursor.
        if CFAbsoluteTimeGetCurrent() - lockState.lastTime > 0.5 {
            resetState()
            return .pass
        }

        if let anchor = lockState.anchor {
            let loc = event.location
            if abs(loc.x - anchor.x) > 0.5 || abs(loc.y - anchor.y) > 0.5 {
                CGWarpMouseCursorPosition(anchor)
            }
        }
        return .swallow
    }

    nonisolated static func resetState() {
        let (shouldUnfreeze, anchor): (Bool, CGPoint?) = lock.withLock {
            machine.reset()
            candidateCursor = nil
            lastEngagedFrameTime = 0
            let was = cursorFrozen
            let pt = frozenCursor
            cursorFrozen = false
            frozenCursor = nil
            return (was, pt)
        }
        if shouldUnfreeze {
            unfreezeCursor(at: anchor)
        }
    }

    private nonisolated static func freezeCursor(at anchor: CGPoint?) {
        CursorControl.enableBackgroundCursorAccess()
        CGAssociateMouseAndMouseCursorPosition(0)
        if let anchor {
            CGWarpMouseCursorPosition(anchor)
        }
    }

    private nonisolated static func unfreezeCursor(at anchor: CGPoint?) {
        if let anchor {
            CGWarpMouseCursorPosition(anchor)
        }
        // Calling CGAssociateMouseAndMouseCursorPosition(1) AFTER CGWarpMouseCursorPosition
        // both re-associates hardware deltas and immediately cancels macOS's 0.25s post-warp
        // local event suppression interval so normal mousing resumes with 0 ms delay.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private enum FreezeTransition {
        case none
        case freeze(CGPoint?)
        case unfreeze(CGPoint?)
    }

    private nonisolated static func handleFrame(_ frame: TouchFrame) {
        if ShortcutCaptureSession.isRecordingAnywhereAtomic {
            resetState()
            return
        }

        let secondsSinceKey = MultitouchStream.shared.secondsSinceLastKeystroke
        let now = CFAbsoluteTimeGetCurrent()

        let (output, config, transition, needsCandidateAnchor):
            (EdgeSliderOutput, EdgeSliderConfig, FreezeTransition, Bool) =
            lock.withLock {
                let cfg = currentConfig
                let wasFrozen = cursorFrozen
                let out = machine.process(
                    frame: frame,
                    secondsSinceKeystroke: secondsSinceKey,
                    config: cfg
                )

                var captureCandidate = false
                let trans: FreezeTransition

                if out.isEngaged {
                    lastEngagedFrameTime = now
                    if !wasFrozen {
                        let anchor = candidateCursor ?? CGEvent(source: nil)?.location
                        cursorFrozen = true
                        frozenCursor = anchor
                        candidateCursor = nil
                        trans = .freeze(anchor)
                    } else {
                        trans = .none
                    }
                } else {
                    if wasFrozen {
                        let releasePt = frozenCursor
                        cursorFrozen = false
                        frozenCursor = nil
                        lastEngagedFrameTime = 0
                        trans = .unfreeze(releasePt)
                    } else {
                        trans = .none
                    }

                    if out.isCandidate {
                        if candidateCursor == nil {
                            captureCandidate = true
                        }
                    } else {
                        candidateCursor = nil
                    }
                }

                return (out, cfg, trans, captureCandidate)
            }

        if needsCandidateAnchor, let pt = CGEvent(source: nil)?.location {
            lock.withLock {
                if !cursorFrozen && candidateCursor == nil {
                    candidateCursor = pt
                }
            }
        }

        switch transition {
        case .none:
            break
        case .freeze(let anchor):
            actionQueue.async {
                freezeCursor(at: anchor)
            }
        case .unfreeze(let anchor):
            actionQueue.async {
                unfreezeCursor(at: anchor)
            }
        }

        guard !output.steps.isEmpty else { return }

        let steps = output.steps
        let haptics = config.hapticsEnabled
        actionQueue.async {
            var performedExternalHaptic = false
            for step in steps {
                switch step.function {
                case .brightness:
                    if BrightnessController.stepCursorDisplay(
                        isUp: step.isUp, fine: false, performHaptics: haptics)
                    {
                        performedExternalHaptic = true
                    }
                case .volume:
                    stepVolume(isUp: step.isUp)
                case .none:
                    break
                }
            }

            if haptics && !performedExternalHaptic {
                DispatchQueue.main.async {
                    NSHapticFeedbackManager.defaultPerformer.perform(
                        .levelChange, performanceTime: .now)
                }
            }
        }
    }

    private nonisolated static func stepVolume(isUp: Bool) {
        MediaKeyPoster.post(
            keyCode: isUp ? MediaKeyPoster.soundUpCode : MediaKeyPoster.soundDownCode)
    }
}
