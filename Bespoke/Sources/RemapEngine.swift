import Foundation

/// Owns the function-row remaps: hidutil special→alias mapping plus the Carbon
/// release handler that types a chord or runs a Shortcuts.app shortcut.
@MainActor
final class RemapEngine {
    /// Tag stamped on synthesized events so they can be told apart from real keystrokes.
    static let syntheticEventTag: Int64 = 0x4253_504B  // "BSPK"

    private let center = HotKeyCenter()

    func applyAll(_ store: SettingsStore) {
        for key in FunctionRowKey.allCases {
            apply(key, assignment: store.assignment(for: key))
        }
    }

    func apply(_ key: FunctionRowKey, assignment: FunctionRowAssignment) {
        center.unregister(id: key.registrationID)
        switch assignment {
        case .none:
            HidutilKeyMapping.remove(key.mappingID)
        case .shortcut(let shortcut):
            remap(key) { shortcut.postSynthesized(tag: Self.syntheticEventTag) }
        case .appShortcut(let name):
            remap(key) { AppShortcuts.run(name) }
        }
    }

    /// Function-row keys fire on **release**: one action per physical press no matter how long it
    /// is held (Carbon would otherwise re-fire on every autorepeat).
    private func remap(_ key: FunctionRowKey, onRelease: @escaping () -> Void) {
        let shortcut = KeyShortcut(carbonKeyCode: key.aliasKeyCode, carbonModifiers: 0)
        center.register(id: key.registrationID, shortcut: shortcut, onKeyUp: onRelease)
        HidutilKeyMapping.set(
            key.mappingID, src: FunctionRowHID.usage(for: key), dst: key.aliasHidutilUsage)
    }
}
