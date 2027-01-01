import AppKit

/// A click-to-record shortcut well: click to listen, Esc cancels,
/// bare Delete clears, right-click on a bound chord clears it too. Capture itself runs
/// through `ShortcutCaptureSession`, whose session tap swallows keystrokes while
/// listening so the pressed chord is recorded instead of executed.
@MainActor
final class ShortcutRecorderField: NSView {
    /// Currently bound shortcut, shown when idle.
    var shortcut: KeyShortcut? { didSet { refresh() } }
    /// A capture (or clear via Delete / right-click).
    var onCommit: ((KeyShortcut?) -> Void)?
    /// Esc, or toggling the field while listening.
    var onCancel: (() -> Void)?
    /// Fired just before a click starts a capture, so the parent can expand this well.
    var onWillRecord: (() -> Void)?
    /// Square ⌘ well when Shortcuts.app is the bound action.
    var isCompact = false { didSet { if isCompact != oldValue { refresh() } } }
    var compactToolTip: String = "Record a keyboard shortcut" { didSet { refresh() } }
    var boundToolTip: String? = nil { didSet { refresh() } }

    private let session = ShortcutCaptureSession()
    var isRecording: Bool { session.isRecording }
    private var labelLeading: NSLayoutConstraint!
    private var labelTrailing: NSLayoutConstraint!
    private var labelCenterX: NSLayoutConstraint!
    private var isHovered = false
    private var tracking: NSTrackingArea?

    private let label: NSTextField = {
        let label = NSTextField(labelWithString: "Record")
        label.alignment = .center
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = ActionWellMetrics.cornerRadius
        layer?.borderWidth = 1
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        labelTrailing = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        labelCenterX = label.centerXAnchor.constraint(equalTo: centerXAnchor)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: ActionWellMetrics.height),
            labelLeading,
            labelTrailing,
        ])
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        session.onCapture = { [weak self] value in
            self?.refresh()
            self?.onCommit?(value)
        }
        session.onCancel = { [weak self] in
            self?.refresh()
            self?.onCancel?()
        }
        session.onHeldModifiers = { [weak self] _ in self?.refresh() }
        session.excludedView = self
        setAccessibilityRole(.button)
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
        if isRecording {
            session.cancel()
        } else {
            onWillRecord?()
            session.start()
            refresh()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard shortcut != nil else { return }
        session.stopSilently()
        refresh()
        onCommit?(nil)
    }

    func cancelRecording() {
        session.cancel()
    }

    /// Silent teardown for window close — no callbacks into a half-torn-down controller.
    func stopSilently() {
        session.stopSilently()
        refresh()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { session.stopSilently() }
    }

    private func relayoutLabel() {
        let compact = isCompact && !isRecording
        labelLeading.isActive = !compact
        labelTrailing.isActive = !compact
        labelCenterX.isActive = compact
        label.alignment = compact ? .center : .center
    }

    private func refresh() {
        relayoutLabel()
        let compact = isCompact && !isRecording
        let font = label.font ?? .systemFont(ofSize: 12, weight: .medium)
        let bound = shortcut != nil && !isRecording && !compact

        if isRecording {
            let live = KeyShortcut.modifierSymbols(from: session.heldModifiers).joined()
            label.stringValue = live.isEmpty ? "Listening…" : "\(live)…"
            label.textColor = .secondaryLabelColor
        } else if compact {
            label.stringValue = "⌘"
            label.textColor = isHovered ? .labelColor : .secondaryLabelColor
        } else if let shortcut {
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attr = NSMutableAttributedString(
                attributedString: shortcut.displayAttributedString(
                    font: font, color: .labelColor, appearance: effectiveAppearance)
            )
            attr.addAttribute(
                .paragraphStyle, value: para, range: NSRange(location: 0, length: attr.length))
            label.attributedStringValue = attr
        } else {
            label.stringValue = "Record"
            label.textColor = isHovered ? .labelColor : .secondaryLabelColor
        }
        ActionWellMetrics.paint(self, bound: bound, emphasized: isRecording || bound, hovered: isHovered)
        if isRecording {
            toolTip = "Press a shortcut, or Esc to cancel"
        } else if compact {
            toolTip = compactToolTip
        } else if bound {
            toolTip = boundToolTip
        } else {
            toolTip = nil
        }
        setAccessibilityLabel(compact ? "Keyboard shortcut" : "Record keyboard shortcut")
    }
}
