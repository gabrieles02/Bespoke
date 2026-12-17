import AppKit
import Carbon.HIToolbox

/// Shared chrome for the two wells in a key row. Expanded width is the original
/// recorder pill; compact width is a square of the same height.
enum ActionWellMetrics {
    static let height: CGFloat = 26
    static let expandedWidth: CGFloat = 114
    static let compactWidth: CGFloat = 26
    static let gap: CGFloat = 6
    static let cornerRadius: CGFloat = 13
    static let pairWidth: CGFloat = expandedWidth + gap + compactWidth
    static let animationDuration: TimeInterval = 0.2

    static var animationTiming: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
    }

    @MainActor
    static func paint(_ view: NSView, bound: Bool, emphasized: Bool, hovered: Bool = false) {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        view.layer?.cornerRadius = cornerRadius
        view.layer?.borderWidth = 1
        view.layer?.backgroundColor =
            (bound
                ? NSColor.controlAccentColor.withAlphaComponent(hovered ? 0.24 : 0.16)
                : (isDark
                    ? NSColor.white.withAlphaComponent(hovered ? 0.14 : 0.08)
                    : NSColor.black.withAlphaComponent(hovered ? 0.09 : 0.05))).cgColor
        view.layer?.borderColor =
            (emphasized || bound
                ? NSColor.controlAccentColor.withAlphaComponent(hovered ? 1.0 : 0.85)
                : (isDark
                    ? NSColor.white.withAlphaComponent(hovered ? 0.26 : 0.14)
                    : NSColor.black.withAlphaComponent(hovered ? 0.20 : 0.11))).cgColor
    }
}

/// Shortcuts.app well: square with the app icon when idle, expanded pill with
/// only the shortcut name — same as the chord well, which never shows a ⌘ mark
/// once a shortcut is recorded.
@MainActor
final class ShortcutsWell: NSView {
    var shortcutName: String? { didSet { refresh() } }
    var isCompact = true { didSet { refresh(); relayout() } }
    var onPick: ((String) -> Void)?
    var onClear: (() -> Void)?

    private let iconView = NSImageView()
    private let label: NSTextField = {
        let label = NSTextField(labelWithString: "Choose…")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }()

    private var iconCenterX: NSLayoutConstraint!
    private var labelLeading: NSLayoutConstraint!
    private var labelTrailing: NSLayoutConstraint!
    private var isHovered = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        iconView.image = BespokeGlyphs.shortcutsTemplate(size: 15)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        addSubview(label)
        iconCenterX = iconView.centerXAnchor.constraint(equalTo: centerXAnchor)
        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        labelTrailing = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        label.alignment = .center
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconCenterX,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: ActionWellMetrics.height),
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel("Shortcuts")
        relayout()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        AppShortcuts.loadNames { [weak self] names in
            guard let self, self.window != nil else { return }
            self.popMenu(names: names)
            self.window?.makeFirstResponder(self)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard shortcutName != nil else { return }
        onClear?()
    }

    override func keyDown(with event: NSEvent) {
        let code = Int(event.keyCode)
        if shortcutName != nil, code == kVK_Delete || code == kVK_ForwardDelete {
            onClear?()
            return
        }
        super.keyDown(with: event)
    }

    private func relayout() {
        iconView.isHidden = !isCompact
        iconView.alphaValue = isCompact ? 1 : 0
        labelLeading.isActive = !isCompact
        labelTrailing.isActive = !isCompact
        label.isHidden = isCompact
        label.alphaValue = isCompact ? 0 : 1
    }

    private func refresh() {
        if let shortcutName {
            label.stringValue = shortcutName
            label.textColor = .labelColor
        } else {
            label.stringValue = "Choose…"
            label.textColor = .secondaryLabelColor
        }
        let bound = shortcutName != nil && !isCompact
        iconView.contentTintColor = isHovered ? .labelColor : .secondaryLabelColor
        ActionWellMetrics.paint(self, bound: bound, emphasized: bound, hovered: isHovered)
        toolTip = isCompact ? "Run a Shortcuts.app shortcut" : shortcutName
        setAccessibilityValue(shortcutName)
    }

    private func popMenu(names: [String]) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if shortcutName != nil {
            let none = NSMenuItem(
                title: "Don't Remap",
                action: #selector(clearNow),
                keyEquivalent: "\u{8}")
            none.keyEquivalentModifierMask = []
            none.target = self
            menu.addItem(none)
            menu.addItem(.separator())
        }
        if names.isEmpty {
            let empty = NSMenuItem(title: "No Shortcuts", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for name in names {
                let item = NSMenuItem(
                    title: name, action: #selector(picked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = name
                if name == shortcutName { item.state = .on }
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let open = NSMenuItem(
            title: "Open Shortcuts", action: #selector(openShortcuts), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        // popUp runs its own tracking loop, so Delete never reaches keyDown.
        let assigned = shortcutName != nil
        let clear = onClear
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = Int(event.keyCode)
            guard assigned, code == kVK_Delete || code == kVK_ForwardDelete else { return event }
            menu.cancelTracking()
            DispatchQueue.main.async { clear?() }
            return nil
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if name == shortcutName {
            onClear?()
            return
        }
        onPick?(name)
    }

    @objc private func clearNow() {
        onClear?()
    }

    @objc private func openShortcuts() {
        AppShortcuts.openApp()
    }
}

/// Keyboard-chord well plus Shortcuts well. Total width is constant; the two
/// widths trade 110 ↔ 26 with a short ease so the row doesn't jump.
@MainActor
final class ActionPairView: NSView {
    var onCommit: ((FunctionRowAssignment) -> Void)?

    let recorder = ShortcutRecorderField(frame: .zero)
    private let shortcuts = ShortcutsWell(frame: .zero)
    private var keyboardWidth: NSLayoutConstraint!
    private var shortcutsWidth: NSLayoutConstraint!
    private var shortcutsExpanded = false
    /// Skip the first paint so opening the window doesn't play the swap.
    private var canAnimate = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        recorder.translatesAutoresizingMaskIntoConstraints = false
        shortcuts.translatesAutoresizingMaskIntoConstraints = false
        addSubview(recorder)
        addSubview(shortcuts)
        keyboardWidth = recorder.widthAnchor.constraint(
            equalToConstant: ActionWellMetrics.expandedWidth)
        shortcutsWidth = shortcuts.widthAnchor.constraint(
            equalToConstant: ActionWellMetrics.compactWidth)
        NSLayoutConstraint.activate([
            recorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            recorder.topAnchor.constraint(equalTo: topAnchor),
            recorder.bottomAnchor.constraint(equalTo: bottomAnchor),
            shortcuts.leadingAnchor.constraint(
                equalTo: recorder.trailingAnchor, constant: ActionWellMetrics.gap),
            shortcuts.trailingAnchor.constraint(equalTo: trailingAnchor),
            shortcuts.topAnchor.constraint(equalTo: topAnchor),
            shortcuts.bottomAnchor.constraint(equalTo: bottomAnchor),
            keyboardWidth,
            shortcutsWidth,
            widthAnchor.constraint(equalToConstant: ActionWellMetrics.pairWidth),
            heightAnchor.constraint(equalToConstant: ActionWellMetrics.height),
        ])
        recorder.onCommit = { [weak self] chord in
            guard let self else { return }
            if let chord {
                self.onCommit?(.shortcut(chord))
            } else {
                self.onCommit?(.none)
            }
        }
        recorder.onCancel = { [weak self] in
            guard let self else { return }
            self.shortcutsExpanded = self.shortcuts.shortcutName != nil
            self.applyExpansion(animated: true)
        }
        recorder.onWillRecord = { [weak self] in
            self?.setShortcutsExpanded(false, animated: true)
        }
        shortcuts.onPick = { [weak self] name in
            self?.onCommit?(.appShortcut(name))
        }
        shortcuts.onClear = { [weak self] in
            self?.onCommit?(.none)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func display(_ assignment: FunctionRowAssignment) {
        let expandShortcuts: Bool
        switch assignment {
        case .none:
            recorder.shortcut = nil
            shortcuts.shortcutName = nil
            expandShortcuts = false
        case .shortcut(let chord):
            recorder.shortcut = chord
            shortcuts.shortcutName = nil
            expandShortcuts = false
        case .appShortcut(let name):
            recorder.shortcut = nil
            shortcuts.shortcutName = name
            expandShortcuts = true
        }
        let changed = shortcutsExpanded != expandShortcuts
        shortcutsExpanded = expandShortcuts
        applyExpansion(animated: canAnimate && changed)
        canAnimate = true
    }

    func cancelRecording() { recorder.cancelRecording() }
    func stopSilently() { recorder.stopSilently() }
    var isRecording: Bool { recorder.isRecording }

    private func setShortcutsExpanded(_ expanded: Bool, animated: Bool) {
        guard shortcutsExpanded != expanded else { return }
        shortcutsExpanded = expanded
        applyExpansion(animated: animated)
    }

    private func applyExpansion(animated: Bool) {
        recorder.isCompact = shortcutsExpanded && !recorder.isRecording
        shortcuts.isCompact = !shortcutsExpanded
        let keyboard = shortcutsExpanded ? ActionWellMetrics.compactWidth : ActionWellMetrics.expandedWidth
        let apps = shortcutsExpanded ? ActionWellMetrics.expandedWidth : ActionWellMetrics.compactWidth
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animate = animated && !reduceMotion
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = ActionWellMetrics.animationDuration
                ctx.timingFunction = ActionWellMetrics.animationTiming
                ctx.allowsImplicitAnimation = true
                keyboardWidth.animator().constant = keyboard
                shortcutsWidth.animator().constant = apps
                layoutSubtreeIfNeeded()
            }
        } else {
            keyboardWidth.constant = keyboard
            shortcutsWidth.constant = apps
        }
    }
}
