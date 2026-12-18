import AppKit

/// Alcove-inspired translucent pure-AppKit Settings window.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let store: SettingsStore
    var onWindowClosed: ((SettingsSection) -> Void)?

    private var activeSection: SettingsSection = .general
    private var sidebarButtons: [SettingsSection: SidebarRowButton] = [:]

    private let detailHeaderContainer = NSView()
    private let detailScroll = NSScrollView()
    private let detailDocument = FlippedClipContentView()
    private let toastView = SettingsToastView()

    // Live-updated controls
    private var pairs: [FunctionRowKey: ActionPairView] = [:]
    private var accessImage: NSImageView?
    private var accessText: NSTextField?
    private var accessButton: SubtlePillButton?
    private var swishResetButton: SubtlePillButton?
    private var activeGuideSheet: FeatureGuideSheetController?
    private var activeConfirmSheet: ConfirmationSheetController?
    private var activeChangelogSheet: ChangelogSheetController?
    private var updateObserverID: UUID?
    private var accessObserverID: UUID?
    private var hasBuiltInitialPane = false
    private var lastToastState: UpdateCheckState = .idle

    private static let cancelTimeoutStops: [Double] = [0.0, 1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5]

    init(store: SettingsStore, initialSection: SettingsSection = .general) {
        self.store = store
        self.activeSection = initialSection
        let windowSize = NSSize(width: 640, height: 640)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = "Bespoke"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.minSize = windowSize
        window.maxSize = windowSize
        super.init(window: window)
        window.delegate = self
        buildShell()
        selectSection(initialSection)
        hasBuiltInitialPane = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show() {
        if !hasBuiltInitialPane {
            rebuildCurrentPane()
            hasBuiltInitialPane = true
        }
        guard let window else { return }
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if accessObserverID == nil {
            accessObserverID = AccessibilityMonitor.shared.addObserver { [weak self] _ in
                self?.refreshAccessControls()
            }
        }
        if updateObserverID == nil {
            updateObserverID = UpdateService.shared.addObserver { [weak self] in
                self?.refreshUpdateControls(allowTransientToast: true)
            }
        }
        refreshAccessControls()
        refreshUpdateControls(allowTransientToast: false)
        refreshSidebarBadges()

        if store.handleAppVersionTransition(currentVersion: UpdateService.shared.currentVersion) {
            // Clear the sidebar dot for whichever section is currently open while keeping its
            // in-page left-margin dots visible until the user navigates away.
            store.markFeatureSectionSeen(rawValue: activeSection.rawValue)
            rebuildCurrentPane(preserveScroll: true)
        }
        refreshSidebarBadges()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshAccessControls()
    }

    func windowDidResignKey(_ notification: Notification) {
        cancelRecordings()
    }

    func windowWillClose(_ notification: Notification) {
        // Leaving the currently viewed page clears any in-page What's New dots shown on it.
        store.markFeatureRowsSeen(inSectionRawValue: activeSection.rawValue)
        activeGuideSheet?.dismiss()
        activeGuideSheet = nil
        activeConfirmSheet?.dismiss(confirmed: false)
        activeConfirmSheet = nil
        activeChangelogSheet?.dismiss()
        activeChangelogSheet = nil
        if let id = accessObserverID {
            AccessibilityMonitor.shared.removeObserver(id)
            accessObserverID = nil
        }
        if let id = updateObserverID {
            UpdateService.shared.removeObserver(id)
            updateObserverID = nil
        }
        ModifierKeyPill.cancelActiveRecording()
        for pair in pairs.values { pair.stopSilently() }
        pairs.removeAll()
        window?.delegate = nil
        let section = activeSection
        let cb = onWindowClosed
        onWindowClosed = nil
        cb?(section)
    }

    // MARK: - Window Shell (Translucent Frosted Sidebar + Detail Pane)

    private func buildShell() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.clear.cgColor

        let sidebar = TranslucentBackdropView(
            material: .hudWindow,
            darkTintAlpha: TranslucentBackdropView.uniformDarkTintAlpha + 0.08,
            lightTintAlpha: 0.14)
        sidebar.translatesAutoresizingMaskIntoConstraints = false

        let detailBg = TranslucentBackdropView(
            material: .hudWindow,
            darkTintAlpha: TranslucentBackdropView.uniformDarkTintAlpha,
            lightTintAlpha: TranslucentBackdropView.uniformLightTintAlpha)
        detailBg.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(sidebar)
        content.addSubview(detailBg)

        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 192),

            detailBg.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            detailBg.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            detailBg.topAnchor.constraint(equalTo: content.topAnchor),
            detailBg.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        buildSidebar(in: sidebar)
        buildDetailHost(in: detailBg)
    }

    private func buildSidebar(in sidebar: NSView) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 46),
        ])

        func addItem(_ section: SettingsSection) {
            let btn = SidebarRowButton(section: section)
            btn.onSelect = { [weak self] s in self?.selectSection(s) }
            sidebarButtons[section] = btn
            stack.addArrangedSubview(btn)
            btn.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
            btn.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }

        func addGroupTitle(_ title: String) {
            let spacer = NSView()
            spacer.translatesAutoresizingMaskIntoConstraints = false
            spacer.heightAnchor.constraint(equalToConstant: 14).isActive = true
            stack.addArrangedSubview(spacer)

            let lbl = NSTextField(labelWithString: title)
            lbl.font = .systemFont(ofSize: 13, weight: .medium)
            lbl.textColor = .secondaryLabelColor
            let wrap = NSView()
            lbl.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 8),
                lbl.topAnchor.constraint(equalTo: wrap.topAnchor),
                lbl.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -1),
            ])
            stack.addArrangedSubview(wrap)
            stack.setCustomSpacing(4, after: wrap)
        }

        addItem(.general)

        addGroupTitle("Input")
        addItem(.keyboard)
        addItem(.trackpad)

        addGroupTitle("Workspace")
        addItem(.windows)
        addItem(.display)

        addGroupTitle("System")
        addItem(.menuBar)
        addItem(.stats)
    }

    private func buildDetailHost(in host: NSView) {
        detailHeaderContainer.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(detailHeaderContainer)

        detailScroll.drawsBackground = false
        detailScroll.borderType = .noBorder
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        detailDocument.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.documentView = detailDocument
        host.addSubview(detailScroll)
        host.addSubview(toastView)

        NSLayoutConstraint.activate([
            detailHeaderContainer.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            detailHeaderContainer.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            detailHeaderContainer.topAnchor.constraint(equalTo: host.topAnchor),
            detailHeaderContainer.heightAnchor.constraint(equalToConstant: 52),

            detailScroll.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            detailScroll.topAnchor.constraint(equalTo: detailHeaderContainer.bottomAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: host.bottomAnchor),

            detailDocument.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            detailDocument.trailingAnchor.constraint(equalTo: detailScroll.contentView.trailingAnchor),
            detailDocument.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),

            toastView.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            toastView.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -16),
        ])
    }

    private func selectSection(_ section: SettingsSection) {
        cancelRecordings()
        if section != activeSection {
            // Clear in-page What's New row dots on the page we are leaving.
            store.markFeatureRowsSeen(inSectionRawValue: activeSection.rawValue)
        }
        activeSection = section
        // Clear the sidebar dot immediately upon entering this page; in-page row dots stay visible until we leave.
        store.markFeatureSectionSeen(rawValue: section.rawValue)
        for (s, btn) in sidebarButtons {
            btn.isSelected = (s == section)
        }
        refreshSidebarBadges()
        rebuildCurrentPane()
    }

    private func rebuildCurrentPane(preserveScroll: Bool = false) {
        let savedScroll = detailScroll.contentView.bounds.origin

        for sub in detailHeaderContainer.subviews { sub.removeFromSuperview() }
        let badge = IconBadgeView(
            symbolName: activeSection.symbolName, tint: activeSection.badgeColor, size: 22)
        let titleLbl = NSTextField(labelWithString: activeSection.title)
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = .labelColor
        let headerRow = NSStackView(views: [badge, titleLbl])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 9
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        detailHeaderContainer.addSubview(headerRow)
        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: detailHeaderContainer.leadingAnchor, constant: 20),
            headerRow.centerYAnchor.constraint(equalTo: detailHeaderContainer.centerYAnchor, constant: 4),
        ])

        swishResetButton = nil
        let rightActions = NSStackView()
        rightActions.orientation = .horizontal
        rightActions.alignment = .centerY
        rightActions.spacing = 8
        rightActions.translatesAutoresizingMaskIntoConstraints = false

        if activeSection == .windows {
            let resetPill = SubtlePillButton(
                title: "Reset", symbolName: "arrow.counterclockwise", role: .neutral)
            resetPill.toolTip = "Reset all Windows gestures to defaults"
            resetPill.isHidden = !store.swishConfig.enabled
            resetPill.onClick = { [weak self] in self?.resetSwishConfig() }
            rightActions.addArrangedSubview(resetPill)
            swishResetButton = resetPill
        }

        let guideTitle = activeSection == .general ? "Tour" : "Guide"
        let guidePill = SubtlePillButton(
            title: guideTitle, symbolName: "play.circle", role: .neutral)
        guidePill.toolTip = "See how \(activeSection.title) works"
        let targetSection = activeSection
        guidePill.onClick = { [weak self] in self?.openGuide(for: targetSection) }
        rightActions.addArrangedSubview(guidePill)

        detailHeaderContainer.addSubview(rightActions)
        NSLayoutConstraint.activate([
            rightActions.trailingAnchor.constraint(
                equalTo: detailHeaderContainer.trailingAnchor, constant: -20),
            rightActions.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
        ])

        pairs.removeAll()
        accessImage = nil
        accessText = nil
        accessButton = nil
        for sub in detailDocument.subviews { sub.removeFromSuperview() }

        let page = NSStackView()
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 12
        page.edgeInsets = NSEdgeInsets(top: 6, left: 20, bottom: 22, right: 20)
        page.translatesAutoresizingMaskIntoConstraints = false
        detailDocument.addSubview(page)
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: detailDocument.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: detailDocument.trailingAnchor),
            page.topAnchor.constraint(equalTo: detailDocument.topAnchor),
            page.bottomAnchor.constraint(equalTo: detailDocument.bottomAnchor),
        ])

        switch activeSection {
        case .general: buildGeneralPane(in: page)
        case .keyboard: buildKeyboardPane(in: page)
        case .trackpad: buildTrackpadPane(in: page)
        case .windows: buildWindowsPane(in: page)
        case .display: buildDisplayPane(in: page)
        case .menuBar: buildMenuBarPane(in: page)
        case .stats: buildStatsPane(in: page)
        }

        if preserveScroll {
            detailDocument.layoutSubtreeIfNeeded()
            detailScroll.contentView.scroll(to: savedScroll)
        } else {
            detailScroll.contentView.scroll(to: .zero)
        }
    }

    private func addCard(_ card: SettingsCard, to page: NSStackView) {
        page.addArrangedSubview(card)
        card.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 20).isActive = true
        card.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -20).isActive = true

        // Place What's New margin dots directly in `detailDocument` (outside `SettingsCard`'s
        // rounded layer bounds) so they sit cleanly in the 20pt left gutter and are never clipped.
        if !card.newFeatureRows.isEmpty {
            var trackedDots: [(row: NSView, dot: AdaptiveFeatureDotView)] = []
            for row in card.newFeatureRows {
                let dot = AdaptiveFeatureDotView(diameter: 7)
                dot.isHidden = row.isHidden
                detailDocument.addSubview(dot)
                NSLayoutConstraint.activate([
                    dot.centerXAnchor.constraint(equalTo: detailDocument.leadingAnchor, constant: 10),
                    dot.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                ])
                trackedDots.append((row, dot))
            }
            card.onSubrowsCollapsedChanged = { _ in
                for pair in trackedDots {
                    pair.dot.isHidden = pair.row.isHidden
                }
            }
        }
    }

    @discardableResult
    private func addSectionHeader(
        _ title: String, to page: NSStackView, isFirst: Bool = false
    ) -> NSView {
        let header = makeSectionHeader(title, topPadding: isFirst ? 2 : 10)
        page.addArrangedSubview(header)
        header.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 20).isActive = true
        header.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -20).isActive = true
        page.setCustomSpacing(6, after: header)
        return header
    }

    // MARK: - Pane: General

    private func buildGeneralPane(in page: NSStackView) {
        let card = SettingsCard()

        let loginRow = SettingsToggleRow(title: "Launch at login")
        loginRow.isOn = LaunchAtLogin.isEnabled
        loginRow.onToggle = { [weak loginRow] enabled in
            LaunchAtLogin.set(enabled)
            loginRow?.isOn = LaunchAtLogin.isEnabled
        }
        card.addRow(loginRow)
        card.addRow(makeAccessibilityCardRow())
        addCard(card, to: page)

        // Updates
        addSectionHeader("Updates", to: page)
        let updatesCard = SettingsCard()

        let autoUpdateRow = SettingsToggleRow(title: "Automatically check for updates")
        autoUpdateRow.isOn = store.autoCheckUpdates
        autoUpdateRow.onToggle = { [weak self] on in
            self?.store.setAutoCheckUpdates(on)
        }
        updatesCard.addRow(autoUpdateRow)
        updatesCard.addRow(makeCheckUpdatesRow())
        addCard(updatesCard, to: page)

        // About & Support
        addSectionHeader("About", to: page)
        let aboutCard = SettingsCard()
        aboutCard.addRow(
            makeActionLinkRow(
                title: "Changelog",
                buttonTitle: "View",
                symbolName: "list.bullet.rectangle"
            ) { [weak self] in
                self?.openChangelog()
            },
            isNewFeature: store.isFeatureRowNew(
                "general.changelog", inSectionRawValue: SettingsSection.general.rawValue)
        )
        aboutCard.addRow(
            makeActionLinkRow(
                title: "Send feedback",
                buttonTitle: "GitHub Issue",
                symbolName: "arrow.up.right"
            ) {
                NSWorkspace.shared.open(UpdateService.shared.feedbackURL)
            }
        )
        addCard(aboutCard, to: page)

        // Footer with high-contrast Bespoke mark + version aligned cleanly with Quit Bespoke
        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false

        let glyph = NSImageView(image: BespokeGlyphs.appIconTemplate(size: 16))
        glyph.contentTintColor = .secondaryLabelColor
        glyph.imageScaling = .scaleProportionallyDown
        glyph.translatesAutoresizingMaskIntoConstraints = false

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3"
        let nameLbl = NSTextField(labelWithString: "Bespoke")
        nameLbl.font = .systemFont(ofSize: 13, weight: .medium)
        nameLbl.textColor = .labelColor

        let versionLbl = NSTextField(labelWithString: "v\(version)")
        versionLbl.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        versionLbl.textColor = .secondaryLabelColor

        let leftStack = NSStackView(views: [glyph, nameLbl, versionLbl])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 6
        leftStack.setCustomSpacing(7, after: glyph)
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let quitPill = SubtlePillButton(title: "Quit", role: .destructive)
        quitPill.onClick = { NSApp.terminate(nil) }

        footer.addSubview(leftStack)
        footer.addSubview(quitPill)

        NSLayoutConstraint.activate([
            glyph.widthAnchor.constraint(equalToConstant: 16),
            glyph.heightAnchor.constraint(equalToConstant: 16),
            leftStack.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 4),
            leftStack.centerYAnchor.constraint(equalTo: quitPill.centerYAnchor),
            quitPill.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            quitPill.topAnchor.constraint(equalTo: footer.topAnchor, constant: 8),
            quitPill.bottomAnchor.constraint(equalTo: footer.bottomAnchor),
        ])

        page.addArrangedSubview(footer)
        footer.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 20).isActive = true
        footer.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -20).isActive = true

        refreshAccessControls()
        refreshUpdateControls(allowTransientToast: false)
    }

    private func makeCheckUpdatesRow() -> NSView {
        makeActionLinkRow(
            title: "Check for updates",
            buttonTitle: "Check Now",
            symbolName: nil
        ) {
            Task { await UpdateService.shared.checkForUpdates(userInitiated: true) }
        }
    }

    private func makeActionLinkRow(
        title: String,
        buttonTitle: String,
        symbolName: String?,
        onClick: @escaping () -> Void
    ) -> NSView {
        let container = NSView()
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13)
        titleLbl.textColor = .labelColor
        row.addArrangedSubview(titleLbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        let btn = SubtlePillButton(title: buttonTitle, symbolName: symbolName, role: .neutral)
        btn.onClick = onClick
        row.addArrangedSubview(btn)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        return container
    }

    private func makeAccessibilityCardRow() -> NSView {
        let container = NSView()
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        let title = NSTextField(labelWithString: "Accessibility")
        title.font = .systemFont(ofSize: 13)
        title.textColor = .labelColor
        row.addArrangedSubview(title)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        let img = NSImageView()
        img.image = NSImage(
            systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Granted")
        img.contentTintColor = .systemGreen
        img.translatesAutoresizingMaskIntoConstraints = false
        img.widthAnchor.constraint(equalToConstant: 16).isActive = true
        img.heightAnchor.constraint(equalToConstant: 16).isActive = true

        let lbl = NSTextField(labelWithString: "Granted")
        lbl.font = .systemFont(ofSize: 12.5, weight: .medium)
        lbl.textColor = .systemGreen

        let btn = SubtlePillButton(title: "Grant permissions", role: .neutral)
        btn.onClick = { [weak self] in self?.openAccessibility() }

        row.addArrangedSubview(img)
        row.addArrangedSubview(lbl)
        row.addArrangedSubview(btn)

        self.accessImage = img
        self.accessText = lbl
        self.accessButton = btn

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        return container
    }

    // MARK: - Pane: Keyboard

    private func buildKeyboardPane(in page: NSStackView) {
        AppShortcuts.preloadNames()
        addSectionHeader("Function row", to: page, isFirst: true)
        let fnCard = SettingsCard()
        for key in FunctionRowKey.allCases {
            fnCard.addRow(makeFunctionKeyRow(for: key))
        }
        addCard(fnCard, to: page)
    }

    private func makeFunctionKeyRow(for key: FunctionRowKey) -> NSView {
        let container = NSView()
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        let title = NSTextField(labelWithString: key.title)
        title.font = .systemFont(ofSize: 13)
        title.textColor = .labelColor
        row.addArrangedSubview(title)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        let pair = ActionPairView(frame: .zero)
        pair.onCommit = { [weak self] assignment in self?.commit(assignment, for: key) }
        pair.display(store.assignment(for: key))
        pairs[key] = pair
        row.addArrangedSubview(pair)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -9),
        ])
        return container
    }

    // MARK: - Pane: Trackpad

    private func buildTrackpadPane(in page: NSStackView) {
        addSectionHeader("Spaces", to: page, isFirst: true)
        let spaceCard = SettingsCard()
        let glideRow = SettingsSliderRow(
            title: "Switching speed",
            min: Double(GlideSpeed.native.rawValue),
            max: Double(GlideSpeed.instant.rawValue),
            ticks: GlideSpeed.allCases.count
        )
        glideRow.setValue(store.glideSpeed.sliderPosition, badgeText: store.glideSpeed.title)
        glideRow.onChange = { [weak self, weak glideRow] pos in
            guard let self else { return }
            let speed = GlideSpeed.from(sliderPosition: pos)
            self.store.setGlideSpeed(speed)
            glideRow?.setValue(speed.sliderPosition, badgeText: speed.title)
        }
        spaceCard.addRow(glideRow)
        addCard(spaceCard, to: page)

        addSectionHeader("Edge sliders", to: page)
        let edgeCard = SettingsCard()
        let cfg = store.edgeSliderConfig

        let enableRow = SettingsToggleRow(title: "Enable edge sliders")
        enableRow.isOn = cfg.enabled
        enableRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.edgeSliderConfig
            next.enabled = on
            self.store.setEdgeSliderConfig(next)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
        }
        edgeCard.addRow(enableRow)

        let functions = EdgeSliderFunction.allCases
        let leftRow = SettingsPopupRow(title: "Left edge", items: functions.map(\.title))
        leftRow.select(index: functions.firstIndex(of: cfg.leftFunction) ?? 0)
        leftRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < functions.count else { return }
            var next = self.store.edgeSliderConfig
            next.leftFunction = functions[idx]
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(leftRow)

        let rightRow = SettingsPopupRow(title: "Right edge", items: functions.map(\.title))
        rightRow.select(index: functions.firstIndex(of: cfg.rightFunction) ?? 1)
        rightRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < functions.count else { return }
            var next = self.store.edgeSliderConfig
            next.rightFunction = functions[idx]
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(rightRow)

        let widths = EdgeWidthPreset.allCases
        let widthRow = SettingsPopupRow(title: "Strip width", items: widths.map(\.title))
        widthRow.select(index: widths.firstIndex(of: cfg.edgeWidth) ?? 1)
        widthRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < widths.count else { return }
            var next = self.store.edgeSliderConfig
            next.edgeWidth = widths[idx]
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(widthRow)

        let sens = EdgeSensitivityPreset.allCases
        let sensRow = SettingsPopupRow(title: "Sensitivity", items: sens.map(\.title))
        sensRow.select(index: sens.firstIndex(of: cfg.sensitivity) ?? 1)
        sensRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < sens.count else { return }
            var next = self.store.edgeSliderConfig
            next.sensitivity = sens[idx]
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(sensRow)

        let hapticRow = SettingsToggleRow(title: "Haptic feedback")
        hapticRow.isOn = cfg.hapticsEnabled
        hapticRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.edgeSliderConfig
            next.hapticsEnabled = on
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(hapticRow)

        let cooldownRow = SettingsNumericSliderRow(
            title: "Typing cooldown",
            sliderMin: 0,
            sliderMax: 700,
            ticks: 8,
            sliderStep: 100,
            inputSpec: .init(unit: "ms", allowDecimals: false, minValue: 0, maxValue: 5000)
        )
        cooldownRow.setValue(Double(cfg.typingCooldownMs))
        cooldownRow.onValueChange = { [weak self] val in
            guard let self else { return }
            var next = self.store.edgeSliderConfig
            next.typingCooldownMs = Int(val.rounded())
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(cooldownRow)

        addCard(edgeCard, to: page)
    }

    // MARK: - Pane: Windows (Reworked Alcove + Swish Visual Design)

    private final class WeakViewBox {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private func buildWindowsPane(in page: NSStackView) {
        let swish = store.swishConfig

        // 1. Core Gesture Behavior
        let behaviorCard = SettingsCard()
        var swishCollapsibleViews: [WeakViewBox] = []

        let swishToggle = SettingsToggleRow(title: "Titlebar gestures")
        swishToggle.isOn = swish.enabled
        swishToggle.onToggle = { [weak self, weak behaviorCard, weak page] on in
            guard let self else { return }
            var next = self.store.swishConfig
            next.enabled = on
            self.store.setSwishConfig(next)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                behaviorCard?.setSubrowsCollapsed(!on)
                for box in swishCollapsibleViews {
                    box.view?.isHidden = !on
                }
                self.swishResetButton?.isHidden = !on
                page?.layoutSubtreeIfNeeded()
            }
        }
        behaviorCard.addRow(swishToggle)

        let sensRow = SettingsSliderRow(
            title: "Sensitivity", min: 0, max: Double(SwishSensitivity.allCases.count - 1),
            ticks: SwishSensitivity.allCases.count)
        sensRow.setValue(swish.sensitivity.rawValue, badgeText: swish.sensitivity.title)
        sensRow.onChange = { [weak self, weak sensRow] idx in
            guard let self, let level = SwishSensitivity(rawValue: idx) else { return }
            var next = self.store.swishConfig
            next.sensitivity = level
            self.store.setSwishConfig(next)
            sensRow?.setValue(level.rawValue, badgeText: level.title)
        }
        behaviorCard.addRow(sensRow)

        let cancelRow = SettingsNumericSliderRow(
            title: "Cancel timeout",
            sliderMin: 0,
            sliderMax: Double(Self.cancelTimeoutStops.count - 1),
            ticks: Self.cancelTimeoutStops.count,
            stops: Self.cancelTimeoutStops,
            inputSpec: .init(
                unit: "s",
                allowDecimals: true,
                minValue: 0,
                minPositiveValue: 0.15,
                maxValue: 30.0,
                zeroText: "Off"
            )
        )
        cancelRow.setValue(swish.cancelTimeoutSeconds)
        cancelRow.onValueChange = { [weak self] seconds in
            guard let self else { return }
            var next = self.store.swishConfig
            next.cancelTimeoutSeconds = seconds
            self.store.setSwishConfig(next)
        }
        behaviorCard.addRow(cancelRow)

        let tooltipToggle = SettingsToggleRow(title: "Show tooltips")
        tooltipToggle.isOn = swish.showTooltips
        tooltipToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.swishConfig
            next.showTooltips = on
            self.store.setSwishConfig(next)
        }
        behaviorCard.addRow(tooltipToggle)

        let hideCursorToggle = SettingsToggleRow(title: "Hide cursor while gesturing")
        hideCursorToggle.isOn = swish.hideCursor
        hideCursorToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.swishConfig
            next.hideCursor = on
            self.store.setSwishConfig(next)
        }
        behaviorCard.addRow(hideCursorToggle)

        let animToggle = SettingsToggleRow(title: "Animate window move")
        animToggle.isOn = swish.animateResize
        animToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.swishConfig
            next.animateResize = on
            self.store.setSwishConfig(next)
        }
        behaviorCard.addRow(animToggle)

        let hapticToggle = SettingsToggleRow(title: "Haptic feedback")
        hapticToggle.isOn = swish.hapticsEnabled
        hapticToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.swishConfig
            next.hapticsEnabled = on
            self.store.setSwishConfig(next)
        }
        behaviorCard.addRow(hapticToggle)
        behaviorCard.setSubrowsCollapsed(!swish.enabled)
        addCard(behaviorCard, to: page)

        // 2. Snapping (Visual Tooltip Icons + Inline Single-Modifier Pill + Slide-Out Almost Max Slider)
        let snapHeader = addSectionHeader("Snapping", to: page)
        snapHeader.isHidden = !swish.enabled
        swishCollapsibleViews.append(WeakViewBox(snapHeader))

        let snapCard = SettingsCard()

        func bindRow(
            title: String,
            keyPath: WritableKeyPath<SwishConfig, SwishActionBinding>,
            options: [SwishAction]
        ) -> SwishActionRow {
            SwishActionRow(
                title: title,
                binding: swish[keyPath: keyPath],
                options: options
            ) { [weak self] updated in
                guard let self else { return }
                var next = self.store.swishConfig
                next[keyPath: keyPath] = updated
                self.store.setSwishConfig(next)
            }
        }

        func bindGroupRow(
            title: String,
            imageProvider: @escaping (Bool) -> NSImage,
            keyPath: WritableKeyPath<SwishConfig, SwishGroupBinding>
        ) -> SwishGroupRow {
            SwishGroupRow(
                title: title,
                group: swish[keyPath: keyPath],
                imageProvider: imageProvider
            ) { [weak self] updated in
                guard let self else { return }
                var next = self.store.swishConfig
                next[keyPath: keyPath] = updated
                self.store.setSwishConfig(next)
            }
        }

        snapCard.addRow(bindRow(title: "Double-tap", keyPath: \.doubleTap, options: SwishAction.snapPickerOptions))
        snapCard.addRow(bindRow(title: "Swipe up", keyPath: \.swipeUp, options: SwishAction.snapPickerOptions))
        snapCard.addRow(bindRow(title: "Swipe up", keyPath: \.swipeUpAlt, options: SwishAction.snapPickerOptions))
        snapCard.addRow(bindRow(title: "Swipe left", keyPath: \.swipeLeft, options: SwishAction.snapPickerOptions))
        snapCard.addRow(bindRow(title: "Swipe right", keyPath: \.swipeRight, options: SwishAction.snapPickerOptions))
        snapCard.addRow(
            bindRow(title: "Swipe down", keyPath: \.swipeDown, options: SwishAction.snapPickerOptions),
            isNewFeature: store.isFeatureRowNew(
                "windows.swipeDown", inSectionRawValue: SettingsSection.windows.rawValue)
        )
        snapCard.addRow(
            bindGroupRow(
                title: "Quarters",
                imageProvider: { BespokeGlyphs.swishGridIcon(columns: 2, rows: 2, isDisabled: $0) },
                keyPath: \.quarters
            ))
        snapCard.addRow(
            bindGroupRow(
                title: "Thirds",
                imageProvider: { BespokeGlyphs.swishGridIcon(columns: 3, rows: 1, isDisabled: $0) },
                keyPath: \.thirds
            ))
        snapCard.addRow(
            bindGroupRow(
                title: "Sixths",
                imageProvider: { BespokeGlyphs.swishGridIcon(columns: 3, rows: 2, isDisabled: $0) },
                keyPath: \.sixths
            ))
        snapCard.isHidden = !swish.enabled
        addCard(snapCard, to: page)
        swishCollapsibleViews.append(WeakViewBox(snapCard))

        // 3. Window & Display Actions
        let actionsHeader = addSectionHeader("Actions", to: page)
        actionsHeader.isHidden = !swish.enabled
        swishCollapsibleViews.append(WeakViewBox(actionsHeader))
        let actionsCard = SettingsCard()

        actionsCard.addRow(bindRow(title: "Pinch in", keyPath: \.pinchIn, options: SwishAction.windowActionPickerOptions))
        actionsCard.addRow(bindRow(title: "Double pinch in", keyPath: \.pinchInTwice, options: SwishAction.windowActionPickerOptions))
        actionsCard.addRow(bindRow(title: "Pinch out", keyPath: \.pinchOut, options: SwishAction.windowActionPickerOptions))
        actionsCard.addRow(bindRow(title: "Swipe down", keyPath: \.swipeDownAlt, options: SwishAction.windowActionPickerOptions))
        actionsCard.addRow(
            bindGroupRow(
                title: "Move between displays",
                imageProvider: {
                    BespokeGlyphs.swishActionIcon(
                        for: .moveScreenRight, size: CGSize(width: 28, height: 20),
                        context: .settingsRow, isDisabled: $0)
                },
                keyPath: \.screenMove
            ))
        actionsCard.addRow(
            bindGroupRow(
                title: "Move between spaces",
                imageProvider: {
                    BespokeGlyphs.swishActionIcon(
                        for: .moveSpaceRight, size: CGSize(width: 28, height: 20),
                        context: .settingsRow, isDisabled: $0)
                },
                keyPath: \.spaceMove
            ))

        let moveCursorRow = SettingsToggleRow(title: "Move cursor with window")
        moveCursorRow.isOn = swish.moveCursorWithScreen
        moveCursorRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.swishConfig
            next.moveCursorWithScreen = on
            self.store.setSwishConfig(next)
        }
        actionsCard.addRow(moveCursorRow)
        actionsCard.isHidden = !swish.enabled
        addCard(actionsCard, to: page)
        swishCollapsibleViews.append(WeakViewBox(actionsCard))

        // 5. Focus Follows Mouse
        addSectionHeader("Focus", to: page)
        let hoverCard = SettingsCard()
        let hoverToggle = SettingsToggleRow(title: "Activate window on hover")
        hoverToggle.isOn = store.hoverActivationEnabled
        hoverToggle.onToggle = { [weak self] on in
            guard let self else { return }
            self.store.setHoverActivationEnabled(on)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
        }
        hoverCard.addRow(hoverToggle)

        let delayRow = SettingsNumericSliderRow(
            title: "Delay",
            sliderMin: 0,
            sliderMax: 1000,
            ticks: HoverDelay.allCases.count,
            sliderStep: 50,
            inputSpec: .init(unit: "ms", allowDecimals: false, minValue: 0, maxValue: 5000)
        )
        delayRow.setValue(Double(store.hoverActivationDelayMs))
        delayRow.onValueChange = { [weak self] ms in
            guard let self else { return }
            self.store.setHoverActivationDelayMs(Int(ms.rounded()))
        }
        hoverCard.addRow(delayRow)
        addCard(hoverCard, to: page)
    }

    // MARK: - Pane: Display

    private func buildDisplayPane(in page: NSStackView) {
        addSectionHeader("External displays", to: page, isFirst: true)
        let card = SettingsCard()
        let toggle = SettingsToggleRow(title: "Control external brightness")
        toggle.isOn = store.externalBrightnessEnabled
        toggle.onToggle = { [weak self] on in
            guard let self else { return }
            self.store.setExternalBrightnessEnabled(on)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
        }
        card.addRow(toggle)
        addCard(card, to: page)
    }

    // MARK: - Pane: Menu Bar

    private func buildMenuBarPane(in page: NSStackView) {
        let cfg = store.statsConfig

        addSectionHeader("Appearance", to: page, isFirst: true)
        let barCard = SettingsCard()
        let picker = SettingsCardPicker(options: [
            .init(title: "Battery", glyphImage: BespokeGlyphs.batteryTemplate(size: 24)),
            .init(title: "Icon", glyphImage: BespokeGlyphs.appIconTemplate(size: 24)),
            .init(title: "Hidden", glyphImage: BespokeGlyphs.hiddenTemplate(size: 22)),
        ])
        let modes = MenuBarIconMode.allCases
        picker.select(index: modes.firstIndex(of: cfg.menuBarMode) ?? 0)
        picker.onSelect = { [weak self] idx in
            guard let self, idx < modes.count else { return }
            var next = self.store.statsConfig
            next.menuBarMode = modes[idx]
            self.store.setStatsConfig(next)
        }
        barCard.addRow(picker)

        let pauseRow = SettingsToggleRow(title: "Charge-limit pause icon")
        pauseRow.isOn = cfg.showPausedIndicatorInBar
        pauseRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.statsConfig
            next.showPausedIndicatorInBar = on
            self.store.setStatsConfig(next)
        }
        barCard.addRow(pauseRow)

        let timeRow = SettingsToggleRow(title: "Charging time")
        timeRow.isOn = cfg.showChargingTimeInBar
        timeRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.statsConfig
            next.showChargingTimeInBar = on
            self.store.setStatsConfig(next)
        }
        barCard.addRow(timeRow)
        addCard(barCard, to: page)
    }

    // MARK: - Pane: Stats (Dedicated iStat Section)

    private func buildStatsPane(in page: NSStackView) {
        addSectionHeader("Popover modules", to: page, isFirst: true)
        let modCard = SettingsCard()

        func addMod(_ title: String, symbol: String, keyPath: WritableKeyPath<StatsConfig, Bool>) {
            let row = SettingsToggleRow(title: title, symbolName: symbol)
            row.isOn = store.statsConfig[keyPath: keyPath]
            row.onToggle = { [weak self] on in
                guard let self else { return }
                var next = self.store.statsConfig
                next[keyPath: keyPath] = on
                self.store.setStatsConfig(next)
            }
            modCard.addRow(row)
        }

        addMod("Battery & Bluetooth", symbol: "bolt.batteryblock", keyPath: \.showBattery)
        addMod("CPU & Cores", symbol: "cpu", keyPath: \.showCPU)
        addMod("Sensors & Temps", symbol: "thermometer.medium", keyPath: \.showSensors)
        addMod("GPU", symbol: "square.stack.3d.up", keyPath: \.showGPU)
        addMod("Memory", symbol: "memorychip", keyPath: \.showMemory)
        addMod("Storage", symbol: "internaldrive", keyPath: \.showDisk)

        let networkRow = SettingsToggleRow(title: "Network & Ping", symbolName: "network")
        networkRow.isOn = store.statsConfig.showNetwork

        let onlineRow = SettingsToggleRow(
            title: "Online speed test, ping & IP",
            symbolName: "arrow.turn.down.right",
            leadingIndent: 18,
            infoPopoverText:
                "Enables live ping (1.1.1.1), public IP lookup (api.ipify.org), and on-demand speed tests (Cloudflare) while the Stats panel is open.\n\nWhen off, Bespoke makes no internet requests except update checks if enabled."
        )
        onlineRow.isOn = store.statsConfig.enableOnlineNetworkTools
        onlineRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.statsConfig
            next.enableOnlineNetworkTools = on
            self.store.setStatsConfig(next)
        }

        networkRow.onToggle = { [weak self, weak modCard, weak onlineRow, weak page] on in
            guard let self else { return }
            var next = self.store.statsConfig
            next.showNetwork = on
            self.store.setStatsConfig(next)
            guard let modCard, let onlineRow else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                modCard.setRow(onlineRow, hidden: !on)
                page?.layoutSubtreeIfNeeded()
            }
        }

        modCard.addRow(
            networkRow,
            isNewFeature: store.isFeatureRowNew(
                "stats.network", inSectionRawValue: SettingsSection.stats.rawValue)
        )
        modCard.addRow(
            onlineRow,
            isNewFeature: store.isFeatureRowNew(
                "stats.onlineNetworkTools", inSectionRawValue: SettingsSection.stats.rawValue)
        )
        modCard.setRow(onlineRow, hidden: !store.statsConfig.showNetwork)
        addCard(modCard, to: page)
    }

    // MARK: - Actions & Refresh

    private func refreshAccessControls() {
        let trusted = AccessibilityMonitor.shared.checkNow()
        accessImage?.isHidden = !trusted
        accessText?.isHidden = !trusted
        accessButton?.isHidden = trusted
    }

    private func refreshSidebarBadges() {
        let hasUpdate: Bool
        if case .updateAvailable = UpdateService.shared.state {
            hasUpdate = true
        } else {
            hasUpdate = false
        }
        let unseen = store.unseenFeatureSectionRawValues
        for (section, btn) in sidebarButtons {
            let showDot = unseen.contains(section.rawValue) || (section == .general && hasUpdate)
            btn.showsBadgeDot = showDot
        }
    }

    private func refreshUpdateControls(allowTransientToast: Bool) {
        let state = UpdateService.shared.state
        refreshSidebarBadges()

        let stateChanged = state != lastToastState
        lastToastState = state

        switch state {
        case .idle, .checking:
            break

        case .upToDate:
            if allowTransientToast && stateChanged && UpdateService.shared.lastResultWasUserInitiated {
                toastView.showTransient(
                    text: "You're up to date",
                    symbolName: "checkmark.circle.fill",
                    tint: .systemGreen
                )
            }

        case .updateAvailable(let release):
            toastView.showPersistentUpdate(text: "Update available") {
                Task { await UpdateService.shared.installUpdate(release) }
            }

        case .installing(let msg):
            toastView.showInstalling(text: msg)

        case .failed(let msg):
            if allowTransientToast && stateChanged && UpdateService.shared.lastResultWasUserInitiated {
                toastView.showTransient(
                    text: msg,
                    symbolName: "exclamationmark.triangle.fill",
                    tint: .systemOrange,
                    duration: 3.4
                )
            }
        }
    }

    private func openChangelog() {
        guard let hostWindow = window else { return }
        activeChangelogSheet?.dismiss()
        cancelRecordings()
        let sheet = ChangelogSheetController { [weak self] in
            self?.activeChangelogSheet = nil
        }
        activeChangelogSheet = sheet
        sheet.present(over: hostWindow)
    }

    private func cancelRecordings() {
        ModifierKeyPill.cancelActiveRecording()
        for key in FunctionRowKey.allCases {
            pairs[key]?.cancelRecording()
            pairs[key]?.display(store.assignment(for: key))
        }
    }

    private func commit(_ assignment: FunctionRowAssignment, for key: FunctionRowKey) {
        if assignment != .none {
            for other in FunctionRowKey.allCases where other != key {
                if store.assignment(for: other) == assignment {
                    store.setAssignment(.none, for: other)
                    pairs[other]?.display(.none)
                }
            }
        }
        store.setAssignment(assignment, for: key)
        if assignment != .none && !AccessibilityMonitor.shared.isTrusted {
            Permissions.ensureAccessibility()
        }
        pairs[key]?.display(assignment)
        refreshAccessControls()
    }

    @objc private func resetSwishConfig() {
        guard let hostWindow = window else { return }
        cancelRecordings()
        let confirm = ConfirmationSheetController(
            title: "Reset Windows gestures?",
            message: "All titlebar gestures, modifiers, snapping actions, sensitivity, and timeout settings will go back to their defaults.",
            confirmTitle: "Reset",
            isDestructive: true
        ) { [weak self] confirmed in
            guard let self else { return }
            self.activeConfirmSheet = nil
            guard confirmed else { return }
            self.store.setSwishConfig(SwishConfig())
            self.rebuildCurrentPane(preserveScroll: true)
        }
        activeConfirmSheet = confirm
        confirm.present(over: hostWindow)
    }

    private func openGuide(for section: SettingsSection) {
        guard let hostWindow = window else { return }
        activeGuideSheet?.dismiss()
        cancelRecordings()
        let guide = FeatureGuideSheetController(section: section) { [weak self] in
            self?.activeGuideSheet = nil
        }
        activeGuideSheet = guide
        guide.present(over: hostWindow)
    }

    @objc private func openAccessibility() {
        if !Permissions.ensureAccessibility() {
            Permissions.openAccessibilitySettings()
        }
    }
}

// MARK: - Helpers

private final class FlippedClipContentView: NSView {
    override var isFlipped: Bool { true }
}
