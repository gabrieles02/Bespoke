import CoreGraphics
import Foundation

private let remapEventMask: CGEventMask =
    (1 << CGEventType.keyDown.rawValue)
    | (1 << CGEventType.keyUp.rawValue)

/// Lock-protected lookup table shared between `@MainActor` (`RemapEngine`) and `UnifiedEventTap`.
private final class RemapTapState: @unchecked Sendable {
    private let lock = UnfairLock()
    private var byAliasKeyCode: [Int: FunctionRowAssignment] = [:]
    private var swallowedKeyCodes: Set<Int> = []

    func set(assignments: [Int: FunctionRowAssignment]) {
        lock.withLock {
            byAliasKeyCode = assignments
            swallowedKeyCodes.removeAll()
        }
    }

    func handle(type: CGEventType, event: CGEvent) -> EventTapAction {
        if event.getIntegerValueField(.eventSourceUserData) == RemapEngine.syntheticEventTag {
            return .pass
        }
        if ShortcutCaptureSession.isRecordingAnywhereAtomic {
            return .pass
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))

        if type == .keyUp {
            let wasSwallowed = lock.withLock { swallowedKeyCodes.remove(keyCode) != nil }
            return wasSwallowed ? .swallow : .pass
        }

        guard type == .keyDown else { return .pass }

        // Only fire the Function Row remap when pressed unmodified so modifier + F4/F5/F6
        // chords (such as `⌥F5` to toggle Mute Microphone) pass cleanly through to Tools shortcuts.
        guard ToolsKeyMatcher.shouldTriggerPlainFunctionRowRemap(flags: event.flags) else {
            return .pass
        }

        let assignment: FunctionRowAssignment? = lock.withLock {
            guard let match = byAliasKeyCode[keyCode] else { return nil }
            swallowedKeyCodes.insert(keyCode)
            return match
        }
        guard let assignment else { return .pass }

        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            switch assignment {
            case .none:
                break
            case .shortcut(let shortcut):
                let tag = RemapEngine.syntheticEventTag
                DispatchQueue.global(qos: .userInteractive).async {
                    shortcut.postSynthesized(tag: tag)
                }
            case .appShortcut(let name):
                AppShortcuts.run(name)
            }
        }
        return .swallow
    }
}

/// Owns the function-row remaps: direct IOKit special→alias mapping plus a `.functionRow`
/// slot on `UnifiedEventTap` that fires immediately on key-down.
@MainActor
final class RemapEngine {
    /// Tag stamped on synthesized events so our taps never re-intercept them.
    nonisolated static let syntheticEventTag: Int64 = 0x4253_504B  // "BSPK"

    private let state = RemapTapState()

    func applyAll(_ store: SettingsStore, forceReapplyHID: Bool = false) {
        sync(store: store, forceReapplyHID: forceReapplyHID)
    }

    func apply(_ key: FunctionRowKey, store: SettingsStore) {
        sync(store: store, forceReapplyHID: false)
    }

    func refresh(_ store: SettingsStore) {
        sync(store: store, forceReapplyHID: true)
    }

    private func sync(store: SettingsStore, forceReapplyHID: Bool) {
        var activeByAlias: [Int: FunctionRowAssignment] = [:]
        for key in FunctionRowKey.allCases {
            let assignment = store.assignment(for: key)
            if assignment != .none {
                activeByAlias[key.aliasKeyCode] = assignment
            }
        }

        let wantTap = !activeByAlias.isEmpty && AccessibilityMonitor.shared.isTrusted
        var tapLive = false
        if wantTap {
            state.set(assignments: activeByAlias)
            let state = self.state
            tapLive = UnifiedEventTap.shared.setSlot(
                .functionRow,
                mask: remapEventMask,
                handler: { type, event in state.handle(type: type, event: event) }
            )
        } else {
            state.set(assignments: [:])
            UnifiedEventTap.shared.removeSlot(.functionRow)
        }

        var batch: [String: HidutilKeyMapping.Pair?] = [:]
        for key in FunctionRowKey.allCases {
            let assignment = store.assignment(for: key)
            if tapLive && assignment != .none {
                batch[key.mappingID] = HidutilKeyMapping.Pair(
                    src: FunctionRowHID.usage(for: key),
                    dst: key.aliasHidutilUsage
                )
            } else {
                batch[key.mappingID] = nil
            }
        }
        HidutilKeyMapping.updateBatch(batch, forceApply: forceReapplyHID)
    }
}
