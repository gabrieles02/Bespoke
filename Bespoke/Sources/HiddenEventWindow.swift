import AppKit

/// An off-screen, invisible panel that stays ordered in for the life of the process.
///
/// Bespoke is an LSUIElement accessory app: when the settings window is the only
/// window and the user closes it, WindowServer stops delivering unmodified Carbon
/// hotkeys (F19/F20). The Spotlight and Dictation keys then fall through to the
/// system. This panel is the same "a window exists, even if it is not active"
/// condition that already works — without showing UI.
@MainActor
final class HiddenEventWindow {
    private let panel: NSPanel

    init() {
        // `.borderless` is raw value 0. Combining it with `.nonactivatingPanel`
        // drops borderless, AppKit draws a title bar, and Mission Control shows
        // an empty Bespoke window.
        let panel = NSPanel(
            contentRect: NSRect(x: -16000, y: -16000, width: 1, height: 1),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.isRestorable = false
        panel.animationBehavior = .none
        panel.tabbingMode = .disallowed
        panel.level = .normal
        // `managed` / `transient` / `stationary` are mutually exclusive. At
        // `.normal` level the default is `managed` (Mission Control slot).
        // `stationary` keeps the window on screen during Mission Control;
        // `transient` hides it. Combining both with `canJoinAllSpaces` is how
        // the 1×1 panel showed up as a Bespoke card.
        panel.collectionBehavior = [
            .canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary, .auxiliary,
        ]
        panel.isExcludedFromWindowsMenu = true
        panel.sharingType = .none
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func keepOrderedIn() {
        panel.orderFrontRegardless()
    }
}
