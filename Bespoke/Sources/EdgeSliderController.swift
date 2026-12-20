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

/// Drives brightness & volume via vertical sliding along the left/right edges of the trackpad.
///
/// Uses `EdgeSliderStateMachine` for multi-layer accidental-touch & palm rejection,
/// freezes cursor movement via `CGAssociateMouseAndMouseCursorPosition(0)` ONLY while actively
/// engaged (zero idle `mouseMoved` event-tap IPC!), and dispatches media/DDC actions off the
/// real-time HID thread.
enum EdgeSliderController {
    @MainActor private static var store: SettingsStore?
    private static let lock = UnfairLock()
    private static let actionQueue = DispatchQueue(
        label: "com.bespoke.app.edge-slider", qos: .userInteractive)
    private static let machine = EdgeSliderStateMachine()
    private nonisolated(unsafe) static var currentConfig = EdgeSliderConfig()
    private nonisolated(unsafe) static var cursorFrozen = false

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

        let shouldUnfreeze: Bool = lock.withLock {
            currentConfig = config
            if !active {
                machine.reset()
                let was = cursorFrozen
                cursorFrozen = false
                return was
            }
            return false
        }
        if shouldUnfreeze {
            CGAssociateMouseAndMouseCursorPosition(1)
        }

        if active {
            if config.typingCooldownMs > 0 {
                UnifiedEventTap.shared.setSlot(
                    .edgeSlider,
                    mask: edgeKeyMask,
                    handler: { type, event in handleTapEvent(type: type, event: event) },
                    onDisabled: { resetState() }
                )
            } else {
                UnifiedEventTap.shared.removeSlot(.edgeSlider)
            }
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
        if type == .keyDown,
            event.getIntegerValueField(.eventSourceUserData) != RemapEngine.syntheticEventTag
        {
            MultitouchStream.shared.noteKeyboardActivity()
        }
        return .pass
    }

    nonisolated static func resetState() {
        let shouldUnfreeze: Bool = lock.withLock {
            machine.reset()
            let was = cursorFrozen
            cursorFrozen = false
            return was
        }
        if shouldUnfreeze {
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    private nonisolated static func handleFrame(_ frame: TouchFrame) {
        if ShortcutCaptureSession.isRecordingAnywhereAtomic {
            resetState()
            return
        }

        let secondsSinceKey = MultitouchStream.shared.secondsSinceLastKeystroke

        let (output, config, freezeDelta): (EdgeSliderOutput, EdgeSliderConfig, Bool?) =
            lock.withLock {
                let cfg = currentConfig
                let wasFrozen = cursorFrozen
                let out = machine.process(
                    frame: frame,
                    secondsSinceKeystroke: secondsSinceKey,
                    config: cfg
                )
                cursorFrozen = out.isEngaged
                let delta: Bool? = (out.isEngaged != wasFrozen) ? out.isEngaged : nil
                return (out, cfg, delta)
            }

        if let freeze = freezeDelta {
            actionQueue.async {
                CGAssociateMouseAndMouseCursorPosition(freeze ? 0 : 1)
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
