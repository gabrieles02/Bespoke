import AppKit

/// The only UI in the app. Built programmatically in AppKit, shown only when the user
/// opens Bespoke from Spotlight or the Applications folder; closed the rest of the time
/// the app runs headless (no Dock icon, no menu bar icon).
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let store: SettingsStore
    private var pairs: [FunctionRowKey: ActionPairView] = [:]
    private let launchCheckbox = NSButton(checkboxWithTitle: "Launch at login", target: nil, action: nil)
    private let brightnessCheckbox = NSButton(
        checkboxWithTitle: "Control external monitor brightness", target: nil, action: nil)
    private let hoverCheckbox = NSButton(
        checkboxWithTitle: "Activate window on hover", target: nil, action: nil)
    private var fnControlPicker: FnControlAppPicker?
    private let delaySlider = NSSlider()
    private let delayValue = NSTextField(labelWithString: "")
    private let glideSlider = NSSlider()
    private let glideValue = NSTextField(labelWithString: "")
    private let accessImage = NSImageView()
    private let accessText = NSTextField(labelWithString: "")
    private let accessButton = NSButton(title: "Grant Access…", target: nil, action: nil)
    private var lastAccessTrusted: Bool?
    private var contentStack: NSStackView?
    /// Polls the Accessibility grant only while the window is visible so the
    /// row flips the moment the grant changes. Headless operation runs no timers.
    private var accessTimer: Timer?
    /// Settings close used to be the moment remaps died; the app re-asserts them here.
    var onWindowClosed: (() -> Void)?

    init(store: SettingsStore) {
        self.store = store
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 272),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Bespoke"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show() {
        refreshAll()
        guard let window else { return }
        // Refit AFTER refresh: the access row is taller with the grant button
        // visible than with the granted indicator, and the height fit in
        // buildContent() predates refresh. Without this the window keeps the
        // taller size and the surplus sits below Quit as dead padding.
        fitHeightToContent()
        // Initial layout can opportunistically widen the window past the designed
        // 340pt content width; pull it back — every state fits in 340.
        fitWidthToContent()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        accessTimer?.invalidate()
        accessTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) {
            [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshAccessRow() }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshAccessRow()
    }

    func windowDidResignKey(_ notification: Notification) {
        // A recording session tap swallows every keystroke system-wide; never leave one
        // installed behind this window.
        cancelRecordings()
    }

    func windowWillClose(_ notification: Notification) {
        accessTimer?.invalidate()
        accessTimer = nil
        for pair in pairs.values { pair.stopSilently() }
        onWindowClosed?()
    }

    private func makeBrightnessControl() -> NSView {
        brightnessCheckbox.target = self
        brightnessCheckbox.action = #selector(brightnessToggled(_:))
        brightnessCheckbox.font = .systemFont(ofSize: 13)
        brightnessCheckbox.setAccessibilityLabel("Control external monitor brightness")
        return brightnessCheckbox
    }

    /// Hover plus a 0–1000 ms delay slider. The delay is editable while hover
    /// is off so it can be set before turning hover on.
    private func makeHoverGroup() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .centerX
        box.spacing = 6

        hoverCheckbox.target = self
        hoverCheckbox.action = #selector(hoverToggled(_:))
        hoverCheckbox.font = .systemFont(ofSize: 13)
        box.addArrangedSubview(hoverCheckbox)

        delaySlider.minValue = 0
        delaySlider.maxValue = 1000
        delaySlider.numberOfTickMarks = HoverDelay.allCases.count
        delaySlider.allowsTickMarkValuesOnly = true
        delaySlider.tickMarkPosition = .below
        delaySlider.isContinuous = true
        delaySlider.controlSize = .regular
        delaySlider.target = self
        delaySlider.action = #selector(delayChanged(_:))
        delaySlider.setAccessibilityLabel("Hover delay")
        delaySlider.translatesAutoresizingMaskIntoConstraints = false
        delaySlider.widthAnchor.constraint(equalToConstant: 250).isActive = true

        delayValue.font = .systemFont(ofSize: 11)
        delayValue.textColor = .secondaryLabelColor
        delayValue.alignment = .center

        let sliderBox = NSStackView()
        sliderBox.orientation = .vertical
        sliderBox.alignment = .centerX
        sliderBox.spacing = 2
        sliderBox.addArrangedSubview(delaySlider)
        sliderBox.addArrangedSubview(delayValue)
        box.addArrangedSubview(sliderBox)
        return box
    }

    private func refreshHoverControls() {
        hoverCheckbox.state = store.hoverActivationEnabled ? .on : .off
        delaySlider.integerValue = store.hoverActivationDelay.milliseconds
        delayValue.stringValue = store.hoverActivationDelay.title
        delaySlider.setAccessibilityValueDescription(store.hoverActivationDelay.title)
    }

    private func refreshBrightnessControl() {
        brightnessCheckbox.state = store.externalBrightnessEnabled ? .on : .off
    }

    @objc private func brightnessToggled(_ sender: NSButton) {
        let enabled = sender.state == .on
        store.setExternalBrightnessEnabled(enabled)
        if enabled { Permissions.ensureAccessibility() }
        refreshBrightnessControl()
        refreshAccessRow()
    }

    @objc private func hoverToggled(_ sender: NSButton) {
        let enabled = sender.state == .on
        store.setHoverActivationEnabled(enabled)
        if enabled { Permissions.ensureAccessibility() }
        refreshHoverControls()
        refreshAccessRow()
    }

    @objc private func delayChanged(_ sender: NSSlider) {
        let delay = HoverDelay.nearest(sender.integerValue)
        sender.integerValue = delay.milliseconds
        store.setHoverActivationDelay(delay)
        refreshHoverControls()
    }

    // MARK: - Content

    private func buildContent() {
        guard let content = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 14, bottom: 16, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
        ])

        for key in FunctionRowKey.allCases {
            let keyRow = makeKeyRow(for: key)
            stack.addArrangedSubview(keyRow)
            // Fill the row so the field spans like the divider; without this the
            // stack hugs rows to their minimum and leaves dead space on the right.
            pinFullWidth(keyRow, in: stack)
        }

        addSeparator(to: stack)
        centeredRow(makeBrightnessControl(), in: stack)
        let hoverGroup = makeHoverGroup()
        stack.addArrangedSubview(hoverGroup)
        pinFullWidth(hoverGroup, in: stack)
        let picker = FnControlAppPicker(store: store)
        picker.onHeightChange = { [weak self] in self?.fitHeightToContent() }
        fnControlPicker = picker
        stack.addArrangedSubview(picker)
        addSeparator(to: stack)
        let glideGroup = makeGlideGroup()
        stack.addArrangedSubview(glideGroup)
        pinFullWidth(glideGroup, in: stack)
        addSeparator(to: stack)

        makeAccessibilityRow(in: stack)

        launchCheckbox.target = self
        launchCheckbox.action = #selector(launchToggled(_:))
        centeredRow(launchCheckbox, in: stack)

        let quitButton = NSButton(title: "", target: self, action: #selector(quit(_:)))
        quitButton.bezelStyle = .rounded
        // A `.rounded` bezel ignores `contentTintColor` for its title — red text
        // needs an attributed title.
        quitButton.attributedTitle = NSAttributedString(
            string: "Quit Bespoke",
            attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.systemFont(ofSize: 13),
            ])
        centeredRow(quitButton, in: stack)

        contentStack = stack
        fitHeightToContent()
    }

    /// Sizes the window to its content so the bottom padding matches the top exactly.
    /// Width is fixed by design (340pt content); height follows the stack.
    private func fitHeightToContent() {
        guard let window, let stack = contentStack else { return }
        window.layoutIfNeeded()
        var frame = window.frame
        let contentHeight = window.contentRect(forFrameRect: frame).height
        let delta = stack.fittingSize.height - contentHeight
        guard abs(delta) > 0.5 else { return }
        frame.size.height += delta
        frame.origin.y -= delta
        window.setFrame(frame, display: false)
    }

    private func fitWidthToContent() {
        guard let window else { return }
        var frame = window.frame
        let contentWidth = window.contentRect(forFrameRect: frame).width
        let delta = 340 - contentWidth
        guard abs(delta) > 0.5 else { return }
        frame.size.width += delta
        window.setFrame(frame, display: false)
    }

    private func addSeparator(to stack: NSStackView) {
        let divider = NSBox()
        divider.boxType = .separator
        stack.addArrangedSubview(divider)
        divider.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 14).isActive = true
        divider.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -14).isActive = true
    }

    /// Pins a row to the stack's padded width. A width anchor would include the
    /// stack's own edge insets and bleed past the padding — edge pins don't.
    private func pinFullWidth(_ row: NSView, in stack: NSStackView) {
        row.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 42).isActive = true
        row.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -42).isActive = true
    }

    private func makeKeyRow(for key: FunctionRowKey) -> NSView {
        let line = NSStackView()
        line.orientation = .horizontal
        line.spacing = 8
        line.alignment = .centerY
        line.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: key.title)
        title.font = .systemFont(ofSize: 12)
        title.setContentHuggingPriority(.required, for: .horizontal)
        line.addArrangedSubview(title)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        line.addArrangedSubview(spacer)

        let pair = ActionPairView(frame: .zero)
        pair.onCommit = { [weak self] assignment in self?.commit(assignment, for: key) }
        pair.setContentHuggingPriority(.required, for: .horizontal)
        line.addArrangedSubview(pair)
        pairs[key] = pair

        let container = NSView()
        container.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            line.topAnchor.constraint(equalTo: container.topAnchor),
            line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    /// A hugging line wrapped in a full-width container pinned to the stack and
    /// hard-centered — the same pattern the key rows use. Deterministic regardless
    /// of how wide the line's content gets.
    private func centeredRow(_ line: NSView, in stack: NSStackView) {
        let container = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(line)
        NSLayoutConstraint.activate([
            line.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            line.topAnchor.constraint(equalTo: container.topAnchor),
            line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        stack.addArrangedSubview(container)
        pinFullWidth(container, in: stack)
    }

    /// Instant on the left, Native on the right. Same 250pt well as the hover delay.
    private func makeGlideGroup() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .centerX
        box.spacing = 6

        let title = NSTextField(labelWithString: "Space switching speed")
        title.font = .systemFont(ofSize: 13)
        box.addArrangedSubview(title)

        glideSlider.minValue = Double(GlideSpeed.native.rawValue)
        glideSlider.maxValue = Double(GlideSpeed.instant.rawValue)
        glideSlider.numberOfTickMarks = GlideSpeed.allCases.count
        glideSlider.allowsTickMarkValuesOnly = true
        glideSlider.tickMarkPosition = .below
        glideSlider.isContinuous = true
        glideSlider.controlSize = .regular
        glideSlider.target = self
        glideSlider.action = #selector(glideChanged(_:))
        glideSlider.setAccessibilityLabel("Space switching speed")
        glideSlider.translatesAutoresizingMaskIntoConstraints = false
        glideSlider.widthAnchor.constraint(equalToConstant: 250).isActive = true

        glideValue.font = .systemFont(ofSize: 11)
        glideValue.textColor = .secondaryLabelColor
        glideValue.alignment = .center

        let sliderBox = NSStackView()
        sliderBox.orientation = .vertical
        sliderBox.alignment = .centerX
        sliderBox.spacing = 2
        sliderBox.addArrangedSubview(glideSlider)
        sliderBox.addArrangedSubview(glideValue)
        box.addArrangedSubview(sliderBox)
        return box
    }

    /// Accessibility as one centered line — "Accessibility: ✓ Granted", or just
    /// "Accessibility: [Grant Access…]" when not granted.
    private func makeAccessibilityRow(in stack: NSStackView) {
        accessImage.imageScaling = .scaleProportionallyDown
        accessImage.translatesAutoresizingMaskIntoConstraints = false
        accessImage.widthAnchor.constraint(equalToConstant: 16).isActive = true
        accessImage.heightAnchor.constraint(equalToConstant: 16).isActive = true

        accessText.font = .systemFont(ofSize: 12)

        accessButton.target = self
        accessButton.action = #selector(openAccessibility(_:))
        accessButton.setButtonType(.momentaryPushIn)
        accessButton.bezelStyle = .rounded

        let line = NSStackView()
        line.orientation = .horizontal
        line.spacing = 6
        line.alignment = .centerY
        let accessTitle = NSTextField(labelWithString: "Accessibility:")
        accessTitle.font = .systemFont(ofSize: 12)
        line.addArrangedSubview(accessTitle)
        line.addArrangedSubview(accessImage)
        line.addArrangedSubview(accessText)
        line.addArrangedSubview(accessButton)
        centeredRow(line, in: stack)
    }

    // MARK: - State

    private func refreshAll() {
        for key in FunctionRowKey.allCases { refreshRow(for: key) }
        launchCheckbox.state = LaunchAtLogin.isEnabled ? .on : .off
        refreshHoverControls()
        refreshBrightnessControl()
        fnControlPicker?.rebuild()
        refreshGlideControls()
        refreshAccessRow()
    }

    private func refreshRow(for key: FunctionRowKey) {
        pairs[key]?.display(store.assignment(for: key))
    }

    private func cancelRecordings() {
        for key in FunctionRowKey.allCases {
            pairs[key]?.cancelRecording()
            refreshRow(for: key)
        }
    }

    /// Compacted to one centered line: a green checkmark + "Granted", or just
    /// the grant button on its own.
    private func refreshAccessRow() {
        let trusted = Permissions.isAccessibilityTrusted()
        // The row changes height with the grant state (button vs indicator);
        // refit once on flip so neither dead padding nor clipping lingers.
        if lastAccessTrusted != trusted {
            lastAccessTrusted = trusted
            fitHeightToContent()
            SpaceSwitcher.apply()
        }
        if trusted {
            accessImage.image = NSImage(
                systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Granted")
            accessImage.contentTintColor = .systemGreen
            accessImage.isHidden = false
            accessText.stringValue = "Granted"
            accessText.textColor = .systemGreen
            accessText.isHidden = false
            accessButton.isHidden = true
        } else {
            accessImage.isHidden = true
            accessText.isHidden = true
            accessButton.isHidden = false
        }
    }

    // MARK: - Actions

    private func commit(_ assignment: FunctionRowAssignment, for key: FunctionRowKey) {
        if assignment != .none {
            for other in FunctionRowKey.allCases where other != key {
                if store.assignment(for: other) == assignment {
                    store.setAssignment(.none, for: other)
                    refreshRow(for: other)
                }
            }
        }
        store.setAssignment(assignment, for: key)
        if case .shortcut = assignment { Permissions.ensureAccessibility() }
        refreshRow(for: key)
        refreshAccessRow()
    }

    @objc private func launchToggled(_ sender: NSButton) {
        LaunchAtLogin.set(sender.state == .on)
        launchCheckbox.state = LaunchAtLogin.isEnabled ? .on : .off
    }

    private func refreshGlideControls() {
        glideSlider.integerValue = store.glideSpeed.sliderPosition
        glideValue.stringValue = store.glideSpeed.title
        glideSlider.setAccessibilityValueDescription(store.glideSpeed.title)
    }

    @objc private func glideChanged(_ sender: NSSlider) {
        let speed = GlideSpeed.from(sliderPosition: sender.integerValue)
        sender.integerValue = speed.sliderPosition
        store.setGlideSpeed(speed)
        refreshGlideControls()
    }

    @objc private func openAccessibility(_ sender: NSButton) {
        Permissions.openAccessibilitySettings()
    }

    @objc private func quit(_ sender: NSButton) {
        NSApp.terminate(nil)
    }
}
