import AppKit
import Carbon.HIToolbox

/// Reusable translucent pure-AppKit visual primitives for Bespoke Settings:
/// translucent tint layers, icon badges, rounded grouped cards with hairline dividers,
/// switches, pill slider readouts, monochrome glyph tile pickers, and gesture action rows.

// MARK: - Appearance-Adaptive Translucent Wash View

@MainActor
final class TranslucentBackdropView: NSVisualEffectView {
    /// Unified airy translucent glass preset shared across Bespoke Settings and System Stats panels.
    static let uniformDarkTintAlpha: CGFloat = 0.06
    static let uniformLightTintAlpha: CGFloat = 0.14

    private let darkTintAlpha: CGFloat
    private let lightTintAlpha: CGFloat
    private let tintLayer = CALayer()

    init(
        material: NSVisualEffectView.Material = .hudWindow,
        darkTintAlpha: CGFloat = TranslucentBackdropView.uniformDarkTintAlpha,
        lightTintAlpha: CGFloat = TranslucentBackdropView.uniformLightTintAlpha,
        state: NSVisualEffectView.State = .followsWindowActiveState
    ) {
        self.darkTintAlpha = darkTintAlpha
        self.lightTintAlpha = lightTintAlpha
        super.init(frame: .zero)
        self.material = material
        self.blendingMode = .behindWindow
        self.state = state
        wantsLayer = true
        layer?.addSublayer(tintLayer)
        refreshTint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTint()
    }

    private func refreshTint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        tintLayer.backgroundColor =
            (isDark
                ? NSColor.black.withAlphaComponent(darkTintAlpha)
                : NSColor.white.withAlphaComponent(lightTintAlpha))
            .cgColor
    }
}

// MARK: - Colored Rounded-Square SF Symbol Badge (Sidebar & Header)

@MainActor
final class IconBadgeView: NSView {
    private let iconView = NSImageView()

    init(symbolName: String, tint: NSColor, size: CGFloat = 22) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        layer?.cornerRadius = round(size * 0.27)
        layer?.backgroundColor = tint.cgColor

        let cfg = NSImage.SymbolConfiguration(pointSize: size * 0.56, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        iconView.contentTintColor = .white
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

// MARK: - Rounded Inset Settings Card with Hairline Row Separators

@MainActor
final class SettingsCard: NSView {
    private let stack = NSStackView()
    private var dividers: [NSView] = []
    private var dividerBeforeRow: [ObjectIdentifier: NSView] = [:]
    private(set) var newFeatureRows: [NSView] = []
    var onSubrowsCollapsedChanged: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refreshColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    func addRow(_ row: NSView, isNewFeature: Bool = false) {
        if !stack.arrangedSubviews.isEmpty {
            let sep = makeDivider()
            stack.addArrangedSubview(sep)
            sep.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 14).isActive = true
            sep.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -14).isActive = true
            dividers.append(sep)
            dividerBeforeRow[ObjectIdentifier(row)] = sep
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(row)
        row.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
        row.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true

        if isNewFeature {
            newFeatureRows.append(row)
        }
    }

    /// Shows or hides a specific row together with its leading hairline divider.
    func setRow(_ row: NSView, hidden: Bool) {
        row.isHidden = hidden
        dividerBeforeRow[ObjectIdentifier(row)]?.isHidden = hidden
    }

    /// Collapses or expands every row after the first row (along with their hairline separators).
    func setSubrowsCollapsed(_ collapsed: Bool) {
        guard stack.arrangedSubviews.count > 1 else { return }
        for view in stack.arrangedSubviews.dropFirst() {
            view.isHidden = collapsed
        }
        onSubrowsCollapsedChanged?(collapsed)
    }

    private func makeDivider() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        v.layer?.backgroundColor =
            (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.07))
            .cgColor
        return v
    }

    private func refreshColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor =
            (isDark ? NSColor.white.withAlphaComponent(0.055) : NSColor.black.withAlphaComponent(0.035))
            .cgColor
        layer?.borderColor =
            (isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.09))
            .cgColor
        let divColor =
            (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.07))
            .cgColor
        for d in dividers { d.layer?.backgroundColor = divColor }
    }
}

// MARK: - Section Label

@MainActor
func makeSectionHeader(_ text: String, topPadding: CGFloat = 8) -> NSView {
    let wrap = NSView()
    wrap.translatesAutoresizingMaskIntoConstraints = false
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: 13, weight: .medium)
    label.textColor = .secondaryLabelColor
    label.translatesAutoresizingMaskIntoConstraints = false
    wrap.addSubview(label)
    NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
        label.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor),
        label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: topPadding),
        label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
    ])
    return wrap
}

// MARK: - Unclipped Margin "What's New" Accent Dot

@MainActor
final class AdaptiveFeatureDotView: NSView {
    private let diameter: CGFloat

    init(diameter: CGFloat = 7) {
        self.diameter = diameter
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = "New in this update"
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - Hover Info Icon with Popover

@MainActor
final class InfoHoverPopoverButton: NSView {
    private let infoText: String
    private let iconView = NSImageView()
    private var tracking: NSTrackingArea?
    private var popover: NSPopover?
    private var closeWorkItem: DispatchWorkItem?
    private var isHovered = false

    init(infoText: String) {
        self.infoText = infoText
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        translatesAutoresizingMaskIntoConstraints = false

        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .regular)
        iconView.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: "More information")?
            .withSymbolConfiguration(cfg)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .tertiaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 18),
            heightAnchor.constraint(equalToConstant: 18),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: -2, dy: -2),
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        iconView.contentTintColor = .labelColor
        closeWorkItem?.cancel()
        closeWorkItem = nil
        showPopover()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        iconView.contentTintColor = .tertiaryLabelColor
        scheduleClose()
    }

    override func mouseDown(with event: NSEvent) {
        if popover?.isShown == true {
            closePopover()
        } else {
            showPopover()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            closePopover()
        }
    }

    private func showPopover() {
        guard window != nil else { return }
        if popover?.isShown == true { return }

        let pop = NSPopover()
        pop.behavior = .semitransient
        pop.animates = true

        let vc = NSViewController()
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(wrappingLabelWithString: infoText)
        label.font = .systemFont(ofSize: 11.5, weight: .regular)
        label.textColor = .labelColor
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = 248
        label.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            root.widthAnchor.constraint(equalToConstant: 272),
        ])

        vc.view = root
        pop.contentViewController = vc
        pop.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        self.popover = pop
    }

    private func scheduleClose() {
        closeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isHovered else { return }
            self.closePopover()
        }
        closeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    private func closePopover() {
        closeWorkItem?.cancel()
        closeWorkItem = nil
        popover?.performClose(nil)
        popover = nil
    }
}

// MARK: - Toggle Row (`NSSwitch`) with Optional Inline Modifier Key Recorder & Info Popover

@MainActor
final class SettingsToggleRow: NSView {
    let toggle = NSSwitch()
    var onToggle: ((Bool) -> Void)?
    private var leadingImageView: NSImageView?

    init(
        title: String,
        subtitle: String? = nil,
        symbolName: String? = nil,
        leadingImage: NSImage? = nil,
        leadingIndent: CGFloat = 0,
        infoPopoverText: String? = nil,
        modifier: GestureModifierMask? = nil,
        onModifierChange: ((GestureModifierMask) -> Void)? = nil
    ) {
        super.init(frame: .zero)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        if let leadingImage {
            let iv = NSImageView(image: leadingImage)
            iv.imageScaling = .scaleProportionallyDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.widthAnchor.constraint(equalToConstant: 28).isActive = true
            iv.heightAnchor.constraint(equalToConstant: 20).isActive = true
            self.leadingImageView = iv
            row.addArrangedSubview(iv)
        } else if let symbolName {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            icon.contentTintColor = leadingIndent > 0 ? .tertiaryLabelColor : .secondaryLabelColor
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
            row.addArrangedSubview(icon)
        }

        if let modifier, let onModifierChange {
            let modPill = ModifierKeyPill(modifier: modifier, onChange: onModifierChange)
            row.addArrangedSubview(modPill)
        }

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: leadingIndent > 0 ? 12.5 : 13, weight: .regular)
        titleLbl.textColor = leadingIndent > 0 ? .secondaryLabelColor : .labelColor

        if let subtitle {
            let textCol = NSStackView()
            textCol.orientation = .vertical
            textCol.alignment = .leading
            textCol.spacing = 2
            textCol.addArrangedSubview(titleLbl)

            let subLbl = NSTextField(wrappingLabelWithString: subtitle)
            subLbl.font = .systemFont(ofSize: 11, weight: .regular)
            subLbl.textColor = .secondaryLabelColor
            subLbl.maximumNumberOfLines = 2
            textCol.addArrangedSubview(subLbl)
            textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(textCol)
        } else {
            row.addArrangedSubview(titleLbl)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        if let infoPopoverText {
            let infoBtn = InfoHoverPopoverButton(infoText: infoPopoverText)
            row.addArrangedSubview(infoBtn)
        }

        toggle.controlSize = .small
        toggle.target = self
        toggle.action = #selector(switched)
        row.addArrangedSubview(toggle)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14 + leadingIndent),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: leadingIndent > 0 ? 8 : 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: leadingIndent > 0 ? -8 : -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var isOn: Bool {
        get { toggle.state == .on }
        set { toggle.state = newValue ? .on : .off }
    }

    func setLeadingImage(_ image: NSImage) {
        leadingImageView?.image = image
    }

    @objc private func switched() {
        onToggle?(toggle.state == .on)
    }
}

// MARK: - Interactive Single-Modifier Key Pill (`+` when empty, click to press any modifier)

@MainActor
final class ModifierKeyPill: NSView {
    private static weak var activeRecorder: ModifierKeyPill?

    private var modifier: GestureModifierMask
    private let onChange: (GestureModifierMask) -> Void

    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var widthConstraint: NSLayoutConstraint!
    private var isRecording = false
    private var isHovered = false
    private var tracking: NSTrackingArea?
    private var localMonitor: Any?

    static func cancelActiveRecording() {
        activeRecorder?.stopRecording()
    }

    init(modifier: GestureModifierMask, onChange: @escaping (GestureModifierMask) -> Void) {
        self.modifier = modifier.singleKey
        self.onChange = onChange
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add modifier")?
            .withSymbolConfiguration(cfg)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [iconView, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        widthConstraint = widthAnchor.constraint(equalToConstant: 28)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            widthConstraint,
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        paint()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        paint()
    }

    override func mouseDown(with event: NSEvent) {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        stopRecording()
        guard !modifier.isEmpty else { return }
        modifier = []
        refresh()
        onChange([])
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopRecording() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func startRecording() {
        if Self.activeRecorder !== self {
            Self.activeRecorder?.stopRecording()
        }
        Self.activeRecorder = self
        isRecording = true
        refresh()

        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .leftMouseDown]
        ) { [weak self] event in
            guard let self, self.isRecording else { return event }
            switch event.type {
            case .leftMouseDown:
                if event.window === self.window {
                    let pt = self.convert(event.locationInWindow, from: nil)
                    if self.bounds.contains(pt) {
                        return event
                    }
                }
                self.stopRecording()
                return event

            case .keyDown:
                let code = Int(event.keyCode)
                if code == kVK_Escape {
                    self.stopRecording()
                    return nil
                }
                if code == kVK_Delete || code == kVK_ForwardDelete {
                    self.stopRecording()
                    if !self.modifier.isEmpty {
                        self.modifier = []
                        self.refresh()
                        self.onChange([])
                    }
                    return nil
                }
                return nil

            case .flagsChanged:
                let flags = event.modifierFlags.intersection([.control, .option, .shift, .command, .function])
                var picked: GestureModifierMask = []
                if flags.contains(.control) { picked = .control }
                else if flags.contains(.option) { picked = .option }
                else if flags.contains(.shift) { picked = .shift }
                else if flags.contains(.command) { picked = .command }
                else if flags.contains(.function) { picked = .function }
                if !picked.isEmpty {
                    self.stopRecording()
                    self.modifier = picked
                    self.refresh()
                    self.onChange(picked)
                    return nil
                }
                return event

            default:
                return event
            }
        }
    }

    private func stopRecording() {
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
        if Self.activeRecorder === self {
            Self.activeRecorder = nil
        }
        guard isRecording else { return }
        isRecording = false
        refresh()
    }

    private func refresh() {
        if isRecording {
            widthConstraint.constant = 58
            iconView.isHidden = true
            label.isHidden = false
            label.stringValue = "Press…"
            toolTip = "Press a modifier key, Delete to clear, or Esc to cancel"
        } else if modifier.isEmpty {
            widthConstraint.constant = 28
            iconView.isHidden = false
            label.isHidden = true
            label.stringValue = ""
            toolTip = "Add modifier key"
        } else {
            widthConstraint.constant = 28
            iconView.isHidden = true
            label.isHidden = false
            label.stringValue = modifier.shortTitle
            toolTip = "Click to change, Delete or right-click to clear"
        }
        paint()
    }

    private func paint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isRecording {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            label.textColor = .labelColor
        } else if !modifier.isEmpty {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isHovered ? 0.22 : 0.14).cgColor
            layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(isHovered ? 0.72 : 0.45).cgColor
            label.textColor = .labelColor
        } else {
            layer?.backgroundColor =
                (isDark
                    ? NSColor.white.withAlphaComponent(isHovered ? 0.11 : 0.05)
                    : NSColor.black.withAlphaComponent(isHovered ? 0.08 : 0.035))
                .cgColor
            layer?.borderColor =
                (isDark
                    ? NSColor.white.withAlphaComponent(isHovered ? 0.20 : 0.11)
                    : NSColor.black.withAlphaComponent(isHovered ? 0.16 : 0.08))
                .cgColor
            iconView.contentTintColor = isHovered ? .labelColor : .tertiaryLabelColor
        }
    }
}

// MARK: - Slider Row with Static Value Label (Non-Editable Presets)

@MainActor
final class SettingsSliderRow: NSView {
    let slider = NSSlider()
    private let valueLabel = NSTextField(labelWithString: "")
    var onChange: ((Int) -> Void)?

    init(title: String, min: Double, max: Double, ticks: Int) {
        super.init(frame: .zero)
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 8
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13)
        titleLbl.textColor = .labelColor
        topRow.addArrangedSubview(titleLbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topRow.addArrangedSubview(spacer)

        valueLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        topRow.addArrangedSubview(valueLabel)

        slider.minValue = min
        slider.maxValue = max
        slider.numberOfTickMarks = ticks
        slider.allowsTickMarkValuesOnly = ticks > 0
        slider.tickMarkPosition = .below
        slider.isContinuous = true
        slider.controlSize = .regular
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.translatesAutoresizingMaskIntoConstraints = false

        box.addArrangedSubview(topRow)
        box.addArrangedSubview(slider)

        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            box.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            box.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            topRow.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            topRow.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            slider.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setValue(_ value: Int, badgeText: String) {
        slider.integerValue = value
        valueLabel.stringValue = badgeText
        slider.setAccessibilityValueDescription(badgeText)
    }

    @objc private func sliderMoved() {
        onChange?(slider.integerValue)
    }
}

// MARK: - Pill-Shaped Editable Numeric Input

@MainActor
private final class FocusAwareTextField: NSTextField {
    var onBecomeFirstResponder: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onBecomeFirstResponder?() }
        return ok
    }
}

@MainActor
final class NumericPillInput: NSView, NSTextFieldDelegate {
    struct Spec {
        var unit: String
        var allowDecimals: Bool
        var minValue: Double
        var minPositiveValue: Double? = nil
        var maxValue: Double
        var zeroText: String? = nil
    }

    var onCommit: ((Double) -> Void)?

    private let spec: Spec
    private let textField = FocusAwareTextField()
    private let unitLabel = NSTextField(labelWithString: "")
    private var fieldWidthConstraint: NSLayoutConstraint!
    private var currentValue: Double = 0
    private var isEditingText = false
    private var isHovered = false
    private var tracking: NSTrackingArea?
    private var outsideClickMonitor: Any?

    init(spec: Spec) {
        self.spec = spec
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        textField.textColor = .labelColor
        textField.alignment = .center
        textField.lineBreakMode = .byClipping
        textField.usesSingleLineMode = true
        textField.delegate = self
        textField.onBecomeFirstResponder = { [weak self] in
            self?.handleFocusAcquired()
        }
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.setContentHuggingPriority(.required, for: .horizontal)
        textField.setContentCompressionResistancePriority(.required, for: .horizontal)

        unitLabel.stringValue = spec.unit
        unitLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        unitLabel.textColor = .secondaryLabelColor
        unitLabel.translatesAutoresizingMaskIntoConstraints = false
        unitLabel.setContentHuggingPriority(.required, for: .horizontal)
        unitLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = NSStackView(views: [textField, unitLabel])
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(stack)

        fieldWidthConstraint = textField.widthAnchor.constraint(equalToConstant: 24)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            fieldWidthConstraint,
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        toolTip = "Click to type a custom value"
        updateFieldWidth(for: "0")
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setValue(_ value: Double) {
        currentValue = value
        if !isEditingText {
            renderDisplayValue()
        }
    }

    private func renderDisplayValue() {
        if let zeroText = spec.zeroText, currentValue < (spec.minPositiveValue ?? 0.05) {
            textField.stringValue = zeroText
            unitLabel.isHidden = true
            updateFieldWidth(for: zeroText)
            return
        }
        unitLabel.isHidden = false
        let display: String
        if spec.allowDecimals {
            display = Self.formatDecimal(currentValue)
        } else {
            display = "\(Int(currentValue.rounded()))"
        }
        textField.stringValue = display
        updateFieldWidth(for: display)
    }

    private func updateFieldWidth(for text: String) {
        let font = textField.font ?? .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let sample = text.isEmpty ? "0" : text
        let measured = ceil(
            NSAttributedString(string: sample, attributes: [.font: font]).size().width
        )
        // Account for NSTextFieldCell's internal 2pt horizontal text inset (4pt total)
        let desired = min(72, max(18, measured + 4))
        if abs(fieldWidthConstraint.constant - desired) > 0.5 {
            fieldWidthConstraint.constant = desired
        }
    }

    private static func formatDecimal(_ value: Double) -> String {
        let roundedInt = value.rounded()
        if abs(value - roundedInt) < 0.001 {
            return String(format: "%.1f", roundedInt)
        }
        let two = String(format: "%.2f", value)
        return two.hasSuffix("0") ? String(two.dropLast()) : two
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .iBeam)
    }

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

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        paint()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        paint()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(textField)
        textField.currentEditor()?.selectAll(nil)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            removeOutsideClickMonitor()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.isEditingText, let win = self.window else { return event }
            if event.window === win {
                let pt = self.convert(event.locationInWindow, from: nil)
                if self.bounds.contains(pt) {
                    return event
                }
            }
            self.finishEditing(commit: true)
            return event
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func finishEditing(commit: Bool) {
        removeOutsideClickMonitor()
        if commit {
            commitTypedText()
        } else {
            renderDisplayValue()
        }
        isEditingText = false
        window?.makeFirstResponder(nil)
        paint()
    }

    private func handleFocusAcquired() {
        guard !isEditingText else { return }
        isEditingText = true
        installOutsideClickMonitor()
        if let zeroText = spec.zeroText,
            textField.stringValue.caseInsensitiveCompare(zeroText) == .orderedSame
        {
            textField.stringValue = "0"
            unitLabel.isHidden = false
            updateFieldWidth(for: "0")
        } else {
            updateFieldWidth(for: textField.stringValue)
        }
        DispatchQueue.main.async { [weak self] in
            self?.textField.currentEditor()?.selectAll(nil)
        }
        paint()
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        handleFocusAcquired()
    }

    func controlTextDidChange(_ obj: Notification) {
        let live = textField.currentEditor()?.string ?? textField.stringValue
        updateFieldWidth(for: live)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        removeOutsideClickMonitor()
        if isEditingText {
            isEditingText = false
            commitTypedText()
        }
        paint()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            finishEditing(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            finishEditing(commit: false)
            return true
        }
        return false
    }

    private func commitTypedText() {
        let raw = textField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let lower = raw.lowercased()

        if let zeroText = spec.zeroText,
            lower == zeroText.lowercased() || lower == "0" || lower == "0.0" || lower == "0s"
        {
            currentValue = 0
            renderDisplayValue()
            onCommit?(0)
            return
        }

        // Strip trailing unit characters if the user typed e.g. "1.5s" or "250ms"
        var numericStr = lower
        if numericStr.hasSuffix(spec.unit.lowercased()) {
            numericStr = String(numericStr.dropLast(spec.unit.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let parsed = Double(numericStr), parsed.isFinite else {
            renderDisplayValue()
            return
        }

        var clamped = min(spec.maxValue, max(spec.minValue, parsed))
        if let minPos = spec.minPositiveValue, clamped > 0 && clamped < minPos {
            clamped = minPos
        }
        if !spec.allowDecimals {
            clamped = clamped.rounded()
        } else {
            clamped = (clamped * 100.0).rounded() / 100.0
        }

        currentValue = clamped
        renderDisplayValue()
        onCommit?(clamped)
    }

    private func paint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isEditingText {
            layer?.borderWidth = 1.5
            layer?.backgroundColor =
                (isDark
                    ? NSColor.black.withAlphaComponent(0.38)
                    : NSColor.white.withAlphaComponent(0.92))
                .cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        } else if isHovered {
            layer?.borderWidth = 1
            layer?.backgroundColor =
                (isDark
                    ? NSColor.black.withAlphaComponent(0.32)
                    : NSColor.white.withAlphaComponent(0.84))
                .cgColor
            layer?.borderColor =
                (isDark
                    ? NSColor.white.withAlphaComponent(0.28)
                    : NSColor.black.withAlphaComponent(0.24))
                .cgColor
        } else {
            layer?.borderWidth = 1
            layer?.backgroundColor =
                (isDark
                    ? NSColor.black.withAlphaComponent(0.24)
                    : NSColor.white.withAlphaComponent(0.70))
                .cgColor
            layer?.borderColor =
                (isDark
                    ? NSColor.white.withAlphaComponent(0.16)
                    : NSColor.black.withAlphaComponent(0.14))
                .cgColor
        }
    }
}

// MARK: - Slider Row with Editable Pill Numeric Input

@MainActor
final class SettingsNumericSliderRow: NSView {
    let slider = NSSlider()
    private let inputPill: NumericPillInput
    private let sliderStops: [Double]?
    private let sliderStep: Double?
    var onValueChange: ((Double) -> Void)?

    init(
        title: String,
        sliderMin: Double,
        sliderMax: Double,
        ticks: Int,
        stops: [Double]? = nil,
        sliderStep: Double? = nil,
        inputSpec: NumericPillInput.Spec
    ) {
        self.sliderStops = stops
        self.sliderStep = sliderStep
        self.inputPill = NumericPillInput(spec: inputSpec)
        super.init(frame: .zero)

        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 8
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13)
        titleLbl.textColor = .labelColor
        topRow.addArrangedSubview(titleLbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topRow.addArrangedSubview(spacer)

        inputPill.onCommit = { [weak self] typed in
            guard let self else { return }
            self.syncSliderPosition(for: typed)
            self.onValueChange?(typed)
        }
        topRow.addArrangedSubview(inputPill)

        if let stops {
            slider.minValue = 0
            slider.maxValue = Double(max(0, stops.count - 1))
            slider.numberOfTickMarks = stops.count
            slider.allowsTickMarkValuesOnly = true
        } else {
            slider.minValue = sliderMin
            slider.maxValue = sliderMax
            slider.numberOfTickMarks = ticks
            slider.allowsTickMarkValuesOnly = ticks > 0
        }
        slider.tickMarkPosition = .below
        slider.isContinuous = true
        slider.controlSize = .regular
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.translatesAutoresizingMaskIntoConstraints = false

        box.addArrangedSubview(topRow)
        box.addArrangedSubview(slider)

        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            box.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            box.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            topRow.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            topRow.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            slider.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setValue(_ value: Double) {
        syncSliderPosition(for: value)
        inputPill.setValue(value)
    }

    private func syncSliderPosition(for value: Double) {
        if let stops = sliderStops, !stops.isEmpty {
            let nearestIdx = stops.enumerated().min(by: {
                abs($0.element - value) < abs($1.element - value)
            })?.offset ?? 0
            slider.integerValue = nearestIdx
        } else {
            slider.doubleValue = min(slider.maxValue, max(slider.minValue, value))
        }
    }

    @objc private func sliderMoved() {
        let value: Double
        if let stops = sliderStops, !stops.isEmpty {
            let idx = max(0, min(stops.count - 1, slider.integerValue))
            value = stops[idx]
        } else if let step = sliderStep, step > 0 {
            value = (slider.doubleValue / step).rounded() * step
        } else {
            value = slider.doubleValue
        }
        inputPill.setValue(value)
        onValueChange?(value)
    }
}

// MARK: - Pill Popup Row

@MainActor
final class SettingsPopupRow: NSView {
    private let items: [String]
    private var selectedIndex: Int = 0
    private let pickerButton = ActionPillButton()
    var onSelectIndex: ((Int) -> Void)?

    init(title: String, items: [String], infoPopoverText: String? = nil) {
        self.items = items
        super.init(frame: .zero)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13)
        titleLbl.textColor = .labelColor
        row.addArrangedSubview(titleLbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        if let infoPopoverText {
            let infoBtn = InfoHoverPopoverButton(infoText: infoPopoverText)
            row.addArrangedSubview(infoBtn)
        }

        if let first = items.first {
            pickerButton.setText(first)
        }
        pickerButton.onClick = { [weak self] in self?.presentMenu() }
        row.addArrangedSubview(pickerButton)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func select(index: Int) {
        guard index >= 0 && index < items.count else { return }
        selectedIndex = index
        pickerButton.setText(items[index])
    }

    private func presentMenu() {
        let menu = NSMenu()
        for (idx, title) in items.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(picked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            if idx == selectedIndex { item.state = .on }
            menu.addItem(item)
        }
        let positioned = selectedIndex < menu.items.count ? menu.items[selectedIndex] : nil
        menu.popUp(
            positioning: positioned,
            at: NSPoint(x: 0, y: pickerButton.bounds.height + 4),
            in: pickerButton
        )
    }

    @objc private func picked(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0 && idx < items.count else { return }
        selectedIndex = idx
        pickerButton.setText(items[idx])
        onSelectIndex?(idx)
    }
}

// MARK: - Clickable Hairline Glass Tooltip Icon Toggle (Click to Enable/Disable Action)

@MainActor
final class GestureIconToggleButton: NSView {
    private let imageView = NSImageView()
    private let imageProvider: (Bool) -> NSImage
    private var isEnabledState: Bool
    private var isHovered = false
    private var tracking: NSTrackingArea?
    private let onToggle: (Bool) -> Void

    init(
        isEnabled: Bool,
        imageProvider: @escaping (Bool) -> NSImage,
        onToggle: @escaping (Bool) -> Void
    ) {
        self.isEnabledState = isEnabled
        self.imageProvider = imageProvider
        self.onToggle = onToggle
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 20))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 28),
            heightAnchor.constraint(equalToConstant: 20),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setEnabled(_ enabled: Bool) {
        isEnabledState = enabled
        refresh()
    }

    func refresh() {
        imageView.image = imageProvider(!isEnabledState)
        updateHoverAlpha()
        toolTip = isEnabledState ? "Click to disable" : "Click to enable"
    }

    private func updateHoverAlpha() {
        alphaValue = isHovered ? 1.0 : (isEnabledState ? 1.0 : 0.78)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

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

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateHoverAlpha()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateHoverAlpha()
    }

    override func mouseDown(with event: NSEvent) {
        isEnabledState.toggle()
        refresh()
        onToggle(isEnabledState)
    }
}

// MARK: - Window Gesture Visual Action Row (Clickable Tooltip Toggle + Modifier Pill + Slide-Out Slider)

@MainActor
final class WindowGestureActionRow: NSView {
    private static let almostMaxStops: [Int] = [60, 65, 70, 75, 80, 85, 90, 95]

    private var iconToggle: GestureIconToggleButton!
    private var modPill: ModifierKeyPill!
    private let titleLbl = NSTextField(labelWithString: "")
    private let pickerButton = ActionPillButton()
    private let sliderDrawer = NSView()
    private let sizeSlider = NSSlider()

    private let options: [WindowGestureAction]
    private var binding: WindowGestureBinding
    private let onUpdate: (WindowGestureBinding) -> Void

    init(
        title: String,
        binding: WindowGestureBinding,
        options: [WindowGestureAction],
        onUpdate: @escaping (WindowGestureBinding) -> Void
    ) {
        self.options = options
        self.binding = binding
        self.onUpdate = onUpdate
        super.init(frame: .zero)

        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 0
        outer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outer)

        let mainRow = NSStackView()
        mainRow.orientation = .horizontal
        mainRow.alignment = .centerY
        mainRow.spacing = 10
        mainRow.translatesAutoresizingMaskIntoConstraints = false

        iconToggle = GestureIconToggleButton(
            isEnabled: binding.enabled,
            imageProvider: { [weak self] disabled in
                let act = self?.binding.action ?? binding.action
                return BespokeGlyphs.windowGestureIcon(
                    for: act, size: CGSize(width: 28, height: 20), context: .settingsRow,
                    isDisabled: disabled
                )
            },
            onToggle: { [weak self] on in
                guard let self else { return }
                self.binding.enabled = on
                self.applyEnabledVisuals()
                self.setSliderExpanded(on && self.binding.action == .almostMaximize)
                self.onUpdate(self.binding)
            }
        )
        mainRow.addArrangedSubview(iconToggle)

        modPill = ModifierKeyPill(modifier: binding.modifier) { [weak self] newMod in
            guard let self else { return }
            self.binding.modifier = newMod.singleKey
            self.onUpdate(self.binding)
        }
        mainRow.addArrangedSubview(modPill)

        titleLbl.stringValue = title
        titleLbl.font = .systemFont(ofSize: 13)
        mainRow.addArrangedSubview(titleLbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        mainRow.addArrangedSubview(spacer)

        pickerButton.setText(binding.action.displayTitle(almostMaxPercent: binding.almostMaxPercent))
        pickerButton.onClick = { [weak self] in self?.presentMenu() }
        mainRow.addArrangedSubview(pickerButton)

        outer.addArrangedSubview(mainRow)

        buildSliderDrawer()
        sliderDrawer.isHidden = !(binding.enabled && binding.action == .almostMaximize)
        outer.addArrangedSubview(sliderDrawer)

        NSLayoutConstraint.activate([
            outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            outer.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            outer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            mainRow.leadingAnchor.constraint(equalTo: outer.leadingAnchor),
            mainRow.trailingAnchor.constraint(equalTo: outer.trailingAnchor),
            sliderDrawer.leadingAnchor.constraint(equalTo: outer.leadingAnchor),
            sliderDrawer.trailingAnchor.constraint(equalTo: outer.trailingAnchor),
        ])
        applyEnabledVisuals()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func applyEnabledVisuals() {
        let on = binding.enabled
        titleLbl.textColor = on ? .labelColor : .tertiaryLabelColor
        modPill.alphaValue = on ? 1.0 : 0.42
        pickerButton.alphaValue = on ? 1.0 : 0.42
    }

    private func buildSliderDrawer() {
        sliderDrawer.translatesAutoresizingMaskIntoConstraints = false

        let drawerRow = NSStackView()
        drawerRow.orientation = .horizontal
        drawerRow.alignment = .centerY
        drawerRow.spacing = 10
        drawerRow.translatesAutoresizingMaskIntoConstraints = false
        sliderDrawer.addSubview(drawerRow)

        let caption = NSTextField(labelWithString: "Size")
        caption.font = .systemFont(ofSize: 11.5, weight: .medium)
        caption.textColor = .secondaryLabelColor
        drawerRow.addArrangedSubview(caption)

        let stops = Self.almostMaxStops
        let idx = stops.enumerated().min(by: {
            abs($0.element - binding.almostMaxPercent) < abs($1.element - binding.almostMaxPercent)
        })?.offset ?? (stops.count - 2)

        sizeSlider.minValue = 0
        sizeSlider.maxValue = Double(stops.count - 1)
        sizeSlider.numberOfTickMarks = stops.count
        sizeSlider.allowsTickMarkValuesOnly = true
        sizeSlider.tickMarkPosition = .below
        sizeSlider.isContinuous = true
        sizeSlider.controlSize = .small
        sizeSlider.integerValue = idx
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeSliderMoved)
        sizeSlider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        drawerRow.addArrangedSubview(sizeSlider)

        NSLayoutConstraint.activate([
            drawerRow.leadingAnchor.constraint(equalTo: sliderDrawer.leadingAnchor, constant: 38),
            drawerRow.trailingAnchor.constraint(equalTo: sliderDrawer.trailingAnchor),
            drawerRow.topAnchor.constraint(equalTo: sliderDrawer.topAnchor, constant: 8),
            drawerRow.bottomAnchor.constraint(equalTo: sliderDrawer.bottomAnchor, constant: -2),
        ])
    }

    private func setSliderExpanded(_ expanded: Bool) {
        let shouldHide = !expanded
        guard sliderDrawer.isHidden != shouldHide else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            sliderDrawer.isHidden = shouldHide
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                ctx.allowsImplicitAnimation = true
                sliderDrawer.isHidden = shouldHide
                window?.contentView?.layoutSubtreeIfNeeded()
            }
        }
    }

    @objc private func sizeSliderMoved() {
        let stops = Self.almostMaxStops
        let idx = max(0, min(stops.count - 1, sizeSlider.integerValue))
        let pct = stops[idx]
        guard binding.almostMaxPercent != pct else { return }
        binding.almostMaxPercent = pct
        pickerButton.setText(binding.action.displayTitle(almostMaxPercent: pct))
        onUpdate(binding)
    }

    private func presentMenu() {
        ModifierKeyPill.cancelActiveRecording()
        let menu = NSMenu()
        for act in options {
            let item = NSMenuItem(
                title: act.displayTitle(almostMaxPercent: binding.almostMaxPercent),
                action: #selector(picked(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = act.rawValue
            item.image = BespokeGlyphs.windowGestureIcon(
                for: act, size: CGSize(width: 22, height: 16), context: .menuIcon)
            if act == binding.action { item.state = .on }
            menu.addItem(item)
        }
        menu.popUp(
            positioning: menu.items.first { ($0.representedObject as? String) == binding.action.rawValue },
            at: NSPoint(x: 0, y: pickerButton.bounds.height + 4),
            in: pickerButton
        )
    }

    @objc private func picked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let act = WindowGestureAction(rawValue: raw)
        else { return }
        binding.action = act
        binding.enabled = true
        iconToggle.setEnabled(true)
        applyEnabledVisuals()
        pickerButton.setText(act.displayTitle(almostMaxPercent: binding.almostMaxPercent))
        setSliderExpanded(act == .almostMaximize)
        onUpdate(binding)
    }
}

// MARK: - Window Gesture Group Row (Quarters / Thirds / Sixths / Screens — Click Tooltip Icon to Toggle)

@MainActor
final class WindowGestureGroupRow: NSView {
    private var iconToggle: GestureIconToggleButton!
    private var modPill: ModifierKeyPill!
    private let titleLbl = NSTextField(labelWithString: "")
    private var group: WindowGestureGroupBinding
    private let onUpdate: (WindowGestureGroupBinding) -> Void

    init(
        title: String,
        group: WindowGestureGroupBinding,
        imageProvider: @escaping (Bool) -> NSImage,
        onUpdate: @escaping (WindowGestureGroupBinding) -> Void
    ) {
        self.group = group
        self.onUpdate = onUpdate
        super.init(frame: .zero)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        iconToggle = GestureIconToggleButton(
            isEnabled: group.enabled,
            imageProvider: imageProvider,
            onToggle: { [weak self] on in
                guard let self else { return }
                self.group.enabled = on
                self.applyEnabledVisuals()
                self.onUpdate(self.group)
            }
        )
        row.addArrangedSubview(iconToggle)

        modPill = ModifierKeyPill(modifier: group.modifier) { [weak self] newMod in
            guard let self else { return }
            self.group.modifier = newMod.singleKey
            self.onUpdate(self.group)
        }
        row.addArrangedSubview(modPill)

        titleLbl.stringValue = title
        titleLbl.font = .systemFont(ofSize: 13)
        row.addArrangedSubview(titleLbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
        ])
        applyEnabledVisuals()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func applyEnabledVisuals() {
        let on = group.enabled
        titleLbl.textColor = on ? .labelColor : .tertiaryLabelColor
        modPill.alphaValue = on ? 1.0 : 0.42
    }
}

/// Compact translucent capsule pill button with subtle chevron for action/modifier menus.
@MainActor
final class ActionPillButton: NSView {
    var onClick: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private var isHovered = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor

        let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        chevron.image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        chevron.contentTintColor = .secondaryLabelColor
        chevron.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [label, chevron])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            heightAnchor.constraint(equalToConstant: 24),
        ])
        refreshColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setText(_ text: String) {
        label.stringValue = text
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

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

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshColors()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor =
            (isDark
                ? NSColor.white.withAlphaComponent(isHovered ? 0.13 : 0.08)
                : NSColor.black.withAlphaComponent(isHovered ? 0.09 : 0.05))
            .cgColor
        layer?.borderColor =
            (isDark
                ? NSColor.white.withAlphaComponent(isHovered ? 0.22 : 0.13)
                : NSColor.black.withAlphaComponent(isHovered ? 0.16 : 0.10))
            .cgColor
    }
}

// MARK: - Monochrome Glyph Card Picker

@MainActor
final class SettingsCardPicker: NSView {
    struct Option {
        var title: String
        var glyphImage: NSImage
    }

    var onSelect: ((Int) -> Void)?
    private var tiles: [TileButton] = []
    private var selectedIndex = 0

    init(
        options: [Option],
        header: String? = nil,
        glyphSize: NSSize = NSSize(width: 26, height: 22)
    ) {
        super.init(frame: .zero)
        let row = NSStackView()
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false

        for (idx, opt) in options.enumerated() {
            let tile = TileButton(option: opt, glyphSize: glyphSize) { [weak self] in
                self?.select(index: idx)
                self?.onSelect?(idx)
            }
            tiles.append(tile)
            row.addArrangedSubview(tile)
        }

        if let header {
            let headerLbl = NSTextField(labelWithString: header)
            headerLbl.font = .systemFont(ofSize: 12, weight: .medium)
            headerLbl.textColor = .secondaryLabelColor
            headerLbl.translatesAutoresizingMaskIntoConstraints = false
            addSubview(headerLbl)
            addSubview(row)
            NSLayoutConstraint.activate([
                headerLbl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                headerLbl.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
                headerLbl.topAnchor.constraint(equalTo: topAnchor, constant: 10),
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                row.topAnchor.constraint(equalTo: headerLbl.bottomAnchor, constant: 8),
                row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            ])
        } else {
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                row.topAnchor.constraint(equalTo: topAnchor, constant: 12),
                row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            ])
        }
        select(index: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func select(index: Int) {
        selectedIndex = index
        for (i, tile) in tiles.enumerated() {
            tile.isChosen = (i == index)
        }
    }

    private final class TileButton: NSView {
        private let onClick: () -> Void
        private let cardBox = NSView()
        private let glyphView = NSImageView()
        private let titleLabel = NSTextField(labelWithString: "")

        var isChosen = false {
            didSet { paint() }
        }

        init(option: Option, glyphSize: NSSize, onClick: @escaping () -> Void) {
            self.onClick = onClick
            super.init(frame: .zero)
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)

            cardBox.wantsLayer = true
            cardBox.layer?.cornerRadius = 10
            cardBox.layer?.borderWidth = 1.5
            cardBox.translatesAutoresizingMaskIntoConstraints = false
            cardBox.heightAnchor.constraint(equalToConstant: 46).isActive = true

            glyphView.image = option.glyphImage
            glyphView.imageScaling = .scaleProportionallyDown
            glyphView.translatesAutoresizingMaskIntoConstraints = false
            cardBox.addSubview(glyphView)
            NSLayoutConstraint.activate([
                glyphView.centerXAnchor.constraint(equalTo: cardBox.centerXAnchor),
                glyphView.centerYAnchor.constraint(equalTo: cardBox.centerYAnchor),
                glyphView.widthAnchor.constraint(equalToConstant: glyphSize.width),
                glyphView.heightAnchor.constraint(equalToConstant: glyphSize.height),
            ])

            titleLabel.stringValue = option.title
            titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
            titleLabel.alignment = .center

            stack.addArrangedSubview(cardBox)
            stack.addArrangedSubview(titleLabel)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
                cardBox.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
                cardBox.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            ])
            paint()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func mouseDown(with event: NSEvent) {
            onClick()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            paint()
        }

        private func paint() {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isChosen {
                cardBox.layer?.backgroundColor =
                    NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                cardBox.layer?.borderColor = NSColor.controlAccentColor.cgColor
                glyphView.contentTintColor = .labelColor
                titleLabel.textColor = .labelColor
            } else {
                cardBox.layer?.backgroundColor =
                    (isDark
                        ? NSColor.black.withAlphaComponent(0.24)
                        : NSColor.black.withAlphaComponent(0.05))
                    .cgColor
                cardBox.layer?.borderColor =
                    (isDark
                        ? NSColor.white.withAlphaComponent(0.10)
                        : NSColor.black.withAlphaComponent(0.08))
                    .cgColor
                glyphView.contentTintColor = .secondaryLabelColor
                titleLabel.textColor = .secondaryLabelColor
            }
        }
    }
}

// MARK: - Sidebar Item Button

@MainActor
final class SidebarRowButton: NSView {
    let section: SettingsSection
    var onSelect: ((SettingsSection) -> Void)?
    var isSelected = false { didSet { paint() } }
    var showsBadgeDot = false { didSet { badgeDot.isHidden = !showsBadgeDot } }

    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeDot = NSView()

    init(section: SettingsSection) {
        self.section = section
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8

        let badge = IconBadgeView(
            symbolName: section.symbolName, tint: section.badgeColor, size: 22)
        titleLabel.stringValue = section.title
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor

        let row = NSStackView(views: [badge, titleLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        badgeDot.wantsLayer = true
        badgeDot.layer?.cornerRadius = 3.5
        badgeDot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badgeDot.isHidden = true
        badgeDot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badgeDot)

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(lessThanOrEqualTo: badgeDot.leadingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            badgeDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeDot.widthAnchor.constraint(equalToConstant: 7),
            badgeDot.heightAnchor.constraint(equalToConstant: 7),
        ])
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        onSelect?(section)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isSelected {
            layer?.backgroundColor =
                (isDark
                    ? NSColor.white.withAlphaComponent(0.13)
                    : NSColor.black.withAlphaComponent(0.09))
                .cgColor
            titleLabel.textColor = .labelColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            titleLabel.textColor = .labelColor.withAlphaComponent(0.88)
        }
    }
}

enum SettingsSection: Int, CaseIterable {
    case general
    case keyboard
    case trackpad
    case windows
    case display
    case menuBar
    case stats
    case tools

    var title: String {
        switch self {
        case .general: "General"
        case .keyboard: "Keyboard"
        case .trackpad: "Trackpad"
        case .windows: "Windows"
        case .display: "Display"
        case .menuBar: "Menu Bar"
        case .stats: "Stats"
        case .tools: "Tools"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape.fill"
        case .keyboard: "keyboard.fill"
        case .trackpad: "hand.draw.fill"
        case .windows: "macwindow"
        case .display: "sun.max.fill"
        case .menuBar: "menubar.rectangle"
        case .stats: "chart.xyaxis.line"
        case .tools: "wrench.and.screwdriver.fill"
        }
    }

    var badgeColor: NSColor {
        switch self {
        case .general: NSColor(calibratedRed: 0.56, green: 0.56, blue: 0.58, alpha: 1)
        case .keyboard: NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)
        case .trackpad: NSColor(calibratedRed: 0.37, green: 0.36, blue: 0.90, alpha: 1)
        case .windows: NSColor(calibratedRed: 0.75, green: 0.35, blue: 0.95, alpha: 1)
        case .display: NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.04, alpha: 1)
        case .menuBar: NSColor(calibratedRed: 0.19, green: 0.82, blue: 0.35, alpha: 1)
        case .stats: NSColor(calibratedRed: 0.20, green: 0.72, blue: 0.88, alpha: 1)
        case .tools: NSColor(calibratedRed: 0.96, green: 0.45, blue: 0.28, alpha: 1)
        }
    }
}

// MARK: - Subtle Cohesive Glass Pill Button (Quit / Reset / Grant / Guide)

@MainActor
final class SubtlePillButton: NSView {
    enum Role {
        case neutral
        case prominent
        case destructive
        case destructiveConfirm
    }

    var onClick: (() -> Void)?
    private let role: Role
    private let iconView: NSImageView?
    private let label: NSTextField
    private var isHovered = false
    private var isPressed = false
    private var tracking: NSTrackingArea?

    init(title: String, symbolName: String? = nil, role: Role = .neutral) {
        self.role = role
        self.label = NSTextField(labelWithString: title)
        if let symbolName {
            let iv = NSImageView()
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
            iv.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
                .withSymbolConfiguration(cfg)
            iv.translatesAutoresizingMaskIntoConstraints = false
            self.iconView = iv
        } else {
            self.iconView = nil
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        let isIconOnly = title.isEmpty && iconView != nil
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let iconView {
            stack.addArrangedSubview(iconView)
        }
        if !isIconOnly {
            stack.addArrangedSubview(label)
        }
        addSubview(stack)

        if isIconOnly {
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: 24),
                heightAnchor.constraint(equalToConstant: 24),
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        } else {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: iconView != nil ? 10 : 12),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                heightAnchor.constraint(equalToConstant: 24),
            ])
        }
        refreshColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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
        refreshColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        refreshColors()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        refreshColors()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        refreshColors()
        if inside { onClick?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        switch role {
        case .destructive:
            if isPressed {
                layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.24).cgColor
                layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.45).cgColor
                label.textColor = .systemRed
                iconView?.contentTintColor = .systemRed
            } else if isHovered {
                layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.14).cgColor
                layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.32).cgColor
                label.textColor = .systemRed
                iconView?.contentTintColor = .systemRed
            } else {
                layer?.backgroundColor =
                    (isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.045))
                    .cgColor
                layer?.borderColor =
                    (isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.09))
                    .cgColor
                label.textColor = .secondaryLabelColor
                iconView?.contentTintColor = .secondaryLabelColor
            }

        case .destructiveConfirm:
            if isPressed {
                layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.88).cgColor
                layer?.borderColor = NSColor.systemRed.cgColor
                label.textColor = .white
                iconView?.contentTintColor = .white
            } else if isHovered {
                layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.78).cgColor
                layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.95).cgColor
                label.textColor = .white
                iconView?.contentTintColor = .white
            } else {
                layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.62).cgColor
                layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.80).cgColor
                label.textColor = .white
                iconView?.contentTintColor = .white
            }

        case .prominent:
            if isPressed {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
                label.textColor = .labelColor
                iconView?.contentTintColor = .labelColor
            } else if isHovered {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.32).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.68).cgColor
                label.textColor = .labelColor
                iconView?.contentTintColor = .labelColor
            } else {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.40).cgColor
                label.textColor = .labelColor
                iconView?.contentTintColor = .controlAccentColor
            }

        case .neutral:
            if isPressed {
                layer?.backgroundColor =
                    (isDark ? NSColor.white.withAlphaComponent(0.22) : NSColor.black.withAlphaComponent(0.15))
                    .cgColor
                layer?.borderColor =
                    (isDark ? NSColor.white.withAlphaComponent(0.32) : NSColor.black.withAlphaComponent(0.24))
                    .cgColor
                label.textColor = .labelColor
                iconView?.contentTintColor = .labelColor
            } else if isHovered {
                layer?.backgroundColor =
                    (isDark ? NSColor.white.withAlphaComponent(0.15) : NSColor.black.withAlphaComponent(0.10))
                    .cgColor
                layer?.borderColor =
                    (isDark ? NSColor.white.withAlphaComponent(0.26) : NSColor.black.withAlphaComponent(0.18))
                    .cgColor
                label.textColor = .labelColor
                iconView?.contentTintColor = .labelColor
            } else {
                layer?.backgroundColor =
                    (isDark ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.05))
                    .cgColor
                layer?.borderColor =
                    (isDark ? NSColor.white.withAlphaComponent(0.13) : NSColor.black.withAlphaComponent(0.10))
                    .cgColor
                label.textColor = .secondaryLabelColor
                iconView?.contentTintColor = .secondaryLabelColor
            }
        }
    }
}

// MARK: - Keyable Borderless Sheet Window (Enables Hover Tracking & Keyboard Shortcuts)

@MainActor
final class KeyableSheetWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Styled Frosted-Glass Confirmation Sheet

@MainActor
final class ConfirmationSheetController {
    private weak var hostWindow: NSWindow?
    private var sheetWindow: KeyableSheetWindow?
    private nonisolated(unsafe) var keyMonitor: Any?
    private nonisolated(unsafe) var clickOutsideMonitor: Any?
    private var didFinish = false
    private let onComplete: (Bool) -> Void

    init(
        title: String,
        message: String,
        confirmTitle: String,
        isDestructive: Bool = true,
        onComplete: @escaping (Bool) -> Void
    ) {
        self.onComplete = onComplete
        let sheet = KeyableSheetWindow(
            contentRect: NSRect(x: 0, y: 0, width: 372, height: 148),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        sheet.isOpaque = false
        sheet.backgroundColor = .clear
        sheet.hasShadow = true
        sheet.isReleasedWhenClosed = false
        self.sheetWindow = sheet

        let root = TranslucentBackdropView(
            material: .hudWindow,
            darkTintAlpha: TranslucentBackdropView.uniformDarkTintAlpha + 0.12,
            lightTintAlpha: 0.24,
            state: .active
        )
        root.wantsLayer = true
        root.layer?.cornerRadius = 16
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        let isDark = root.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        root.layer?.borderColor =
            (isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12))
            .cgColor
        sheet.contentView = root

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleLbl.textColor = .labelColor
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let msgLbl = NSTextField(wrappingLabelWithString: message)
        msgLbl.font = .systemFont(ofSize: 12.5, weight: .regular)
        msgLbl.textColor = .secondaryLabelColor
        msgLbl.maximumNumberOfLines = 3
        msgLbl.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = SubtlePillButton(title: "Cancel", role: .neutral)
        cancelBtn.onClick = { [weak self] in self?.finish(confirmed: false) }

        let confirmBtn = SubtlePillButton(
            title: confirmTitle,
            role: isDestructive ? .destructiveConfirm : .prominent
        )
        confirmBtn.onClick = { [weak self] in self?.finish(confirmed: true) }

        let actions = NSStackView(views: [cancelBtn, confirmBtn])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(titleLbl)
        root.addSubview(msgLbl)
        root.addSubview(actions)

        NSLayoutConstraint.activate([
            titleLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            titleLbl.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),

            msgLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            msgLbl.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            msgLbl.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 8),

            actions.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            actions.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
    }

    func present(over window: NSWindow) {
        guard let sheetWindow else { return }
        hostWindow = window
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.sheetWindow?.isKeyWindow == true else { return event }
            if event.keyCode == 53 { // Esc
                self.finish(confirmed: false)
                return nil
            }
            return event
        }
        clickOutsideMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, let sheet = self.sheetWindow else { return event }
            if !sheet.frame.contains(NSEvent.mouseLocation) {
                self.finish(confirmed: false)
                return event.window === self.hostWindow ? nil : event
            }
            return event
        }
        window.beginSheet(sheetWindow) { [weak self] _ in
            self?.teardown()
        }
    }

    func dismiss(confirmed: Bool = false) {
        finish(confirmed: confirmed)
    }

    deinit {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = clickOutsideMonitor { NSEvent.removeMonitor(monitor) }
    }

    private func finish(confirmed: Bool) {
        guard !didFinish else { return }
        didFinish = true
        let cb = onComplete
        if let hostWindow, let sheetWindow {
            hostWindow.endSheet(sheetWindow)
        } else {
            teardown()
        }
        cb(confirmed)
    }

    private func teardown() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutsideMonitor = nil
        }
        sheetWindow = nil
    }
}

// MARK: - Floating Bottom-Center Update Toast (Transient or Persistent Hover-to-Expand)

@MainActor
final class SettingsToastView: NSView {
    private let backdrop = TranslucentBackdropView(
        material: .hudWindow,
        darkTintAlpha: 0.24,
        lightTintAlpha: 0.36,
        state: .active
    )
    private let dotView = NSView()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let actionButton = SubtlePillButton(title: "Install Update", role: .prominent)
    private let stack = NSStackView()

    private var isPersistentUpdate = false
    private var isHovered = false
    private var onInstallAction: (() -> Void)?
    private var tracking: NSTrackingArea?
    private var dismissWorkItem: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 17
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        alphaValue = 0

        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.widthAnchor.constraint(equalToConstant: 7).isActive = true
        dotView.heightAnchor.constraint(equalToConstant: 7).isActive = true

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 14).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 14).isActive = true

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor

        actionButton.isHidden = true
        actionButton.onClick = { [weak self] in self?.onInstallAction?() }

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(dotView)
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(actionButton)
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        paintBorder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func showTransient(text: String, symbolName: String, tint: NSColor, duration: TimeInterval = 2.8) {
        dismissWorkItem?.cancel()
        isPersistentUpdate = false
        onInstallAction = nil
        dotView.isHidden = true
        iconView.isHidden = false
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        iconView.contentTintColor = tint
        label.stringValue = text
        actionButton.isHidden = true
        reveal()

        let work = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func showPersistentUpdate(text: String = "Update available", onInstall: @escaping () -> Void) {
        dismissWorkItem?.cancel()
        isPersistentUpdate = true
        onInstallAction = onInstall
        dotView.isHidden = false
        iconView.isHidden = true
        label.stringValue = text
        actionButton.isHidden = !isHovered
        reveal()
    }

    func showInstalling(text: String = "Installing update…") {
        dismissWorkItem?.cancel()
        isPersistentUpdate = false
        onInstallAction = nil
        dotView.isHidden = false
        iconView.isHidden = true
        label.stringValue = text
        actionButton.isHidden = true
        reveal()
    }

    func hide() {
        dismissWorkItem?.cancel()
        guard !isHidden else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            self.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor [weak self] in
                guard let self, self.alphaValue < 0.05 else { return }
                self.isHidden = true
            }
        })
    }

    private func reveal() {
        paintBorder()
        isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            self.animator().alphaValue = 1
        }
    }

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

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        guard isPersistentUpdate else { return }
        setExpanded(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        guard isPersistentUpdate else { return }
        setExpanded(false)
    }

    private func setExpanded(_ expanded: Bool) {
        let shouldHide = !expanded
        guard actionButton.isHidden != shouldHide else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            actionButton.isHidden = shouldHide
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                ctx.allowsImplicitAnimation = true
                actionButton.isHidden = shouldHide
                superview?.layoutSubtreeIfNeeded()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintBorder()
    }

    private func paintBorder() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.borderColor =
            (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.14))
            .cgColor
    }
}
