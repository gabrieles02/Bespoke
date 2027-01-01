import AppKit
import UniformTypeIdentifiers

/// Translucent pure-AppKit Settings window.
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
    private var windowGestureResetButton: SubtlePillButton?
    private var activeGuideSheet: FeatureGuideSheetController?
    private var activeConfirmSheet: ConfirmationSheetController?
    private var activeChangelogSheet: ChangelogSheetController?
    private var updateObserverID: UUID?
    private var accessObserverID: UUID?
    private var protectionObserverID: UUID?
    private var keepAwakeObserverID: UUID?
    private var micMuteObserverID: UUID?
    private weak var keepAwakeToggleRow: SettingsToggleRow?
    private weak var keepAwakeSleepToggleRow: SettingsToggleRow?
    private weak var keepAwakeClosedLidToggleRow: SettingsToggleRow?
    private weak var micMuteToggleRow: SettingsToggleRow?
    private var toolsShortcutFields: [ShortcutRecorderField] = []
    private weak var protectionCard: SettingsCard?
    private weak var protectionLiveActivityRow: SettingsPopupRow?
    private weak var protectionMenuBarToggle: SettingsToggleRow?
    private weak var protectionUAAccessRow: NSView?
    private weak var protectionCCAccessRow: NSView?
    private weak var protectionStatusRow: NSView?
    private weak var protectionStatusDot: NSView?
    private weak var protectionStatusLabel: NSTextField?
    private weak var protectionReapplyButton: SubtlePillButton?
    private weak var protectionSelectedContainer: NSView?
    private weak var protectionClientsListView: ProtectionClientsListView?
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
        if protectionObserverID == nil, ProtectionIndicatorController.isFeatureSupported {
            protectionObserverID = ProtectionIndicatorController.shared.addObserver { [weak self] in
                self?.refreshProtectionControls()
            }
        }
        if keepAwakeObserverID == nil {
            keepAwakeObserverID = KeepAwakeController.shared.addObserver { [weak self] in
                self?.refreshToolsControls()
            }
        }
        if micMuteObserverID == nil {
            micMuteObserverID = MicrophoneMuteController.shared.addObserver { [weak self] in
                self?.refreshToolsControls()
            }
        }
        refreshToolsControls()
        refreshAccessControls()
        refreshUpdateControls(allowTransientToast: false)
        if activeSection == .menuBar, ProtectionIndicatorController.isFeatureSupported {
            ProtectionIndicatorController.shared.refreshStatusForUI()
        }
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
        if activeSection == .menuBar, ProtectionIndicatorController.isFeatureSupported {
            ProtectionIndicatorController.shared.refreshStatusForUI()
        }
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
        if let id = protectionObserverID {
            ProtectionIndicatorController.shared.removeObserver(id)
            protectionObserverID = nil
        }
        if let id = keepAwakeObserverID {
            KeepAwakeController.shared.removeObserver(id)
            keepAwakeObserverID = nil
        }
        if let id = micMuteObserverID {
            MicrophoneMuteController.shared.removeObserver(id)
            micMuteObserverID = nil
        }
        ModifierKeyPill.cancelActiveRecording()
        for pair in pairs.values { pair.stopSilently() }
        pairs.removeAll()
        for field in toolsShortcutFields { field.stopSilently() }
        toolsShortcutFields.removeAll()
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
        addItem(.menuBar)

        addGroupTitle("System")
        addItem(.power)
        addItem(.utilities)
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

        windowGestureResetButton = nil
        let rightActions = NSStackView()
        rightActions.orientation = .horizontal
        rightActions.alignment = .centerY
        rightActions.spacing = 8
        rightActions.translatesAutoresizingMaskIntoConstraints = false

        if activeSection == .windows {
            let resetPill = SubtlePillButton(
                title: "Reset", symbolName: "arrow.counterclockwise", role: .neutral)
            resetPill.toolTip = "Reset all Windows gestures to defaults"
            resetPill.isHidden = !store.windowGestureConfig.enabled
            resetPill.onClick = { [weak self] in self?.resetWindowGestureConfig() }
            rightActions.addArrangedSubview(resetPill)
            windowGestureResetButton = resetPill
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
        for field in toolsShortcutFields { field.stopSilently() }
        toolsShortcutFields.removeAll()
        keepAwakeToggleRow = nil
        keepAwakeSleepToggleRow = nil
        keepAwakeClosedLidToggleRow = nil
        micMuteToggleRow = nil
        accessImage = nil
        accessText = nil
        accessButton = nil
        protectionCard = nil
        protectionLiveActivityRow = nil
        protectionMenuBarToggle = nil
        protectionUAAccessRow = nil
        protectionCCAccessRow = nil
        protectionStatusRow = nil
        protectionStatusDot = nil
        protectionStatusLabel = nil
        protectionReapplyButton = nil
        protectionSelectedContainer = nil
        protectionClientsListView = nil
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
        case .menuBar: buildMenuBarPane(in: page)
        case .power: buildPowerPane(in: page)
        case .utilities: buildUtilitiesPane(in: page)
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

        let autoUpdateRow = SettingsToggleRow(title: "Check for updates automatically")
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
                title: "Release notes",
                buttonTitle: "View",
                symbolName: "list.bullet.rectangle"
            ) { [weak self] in
                self?.openChangelog()
            }
        )
        aboutCard.addRow(
            makeActionLinkRow(
                title: "Send feedback",
                buttonTitle: "Report issue",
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

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5"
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
            title: "Software update",
            buttonTitle: "Check now",
            symbolName: nil
        ) {
            Task { await UpdateService.shared.checkForUpdates(userInitiated: true) }
        }
    }

    private func makeActionLinkRow(
        title: String,
        subtitle: String? = nil,
        buttonTitle: String,
        symbolName: String? = nil,
        buttonRole: SubtlePillButton.Role = .neutral,
        trailingAccessory: NSView? = nil,
        onClick: @escaping () -> Void
    ) -> NSView {
        let container = NSView()
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13)
        titleLbl.textColor = .labelColor

        if let subtitle {
            let textCol = NSStackView()
            textCol.orientation = .vertical
            textCol.alignment = .leading
            textCol.spacing = 2
            textCol.addArrangedSubview(titleLbl)

            let subLbl = NSTextField(wrappingLabelWithString: subtitle)
            subLbl.font = .systemFont(ofSize: 11, weight: .regular)
            subLbl.textColor = .secondaryLabelColor
            subLbl.maximumNumberOfLines = 3
            textCol.addArrangedSubview(subLbl)
            textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(textCol)
        } else {
            row.addArrangedSubview(titleLbl)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        if let trailingAccessory {
            row.addArrangedSubview(trailingAccessory)
        }

        let btn = SubtlePillButton(title: buttonTitle, symbolName: symbolName, role: buttonRole)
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

        let btn = SubtlePillButton(title: "Open Settings", role: .neutral)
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

        let tools = store.toolsConfig
        addSectionHeader("Typing & shortcuts", to: page)
        let typingCard = SettingsCard()

        let capsRow = SettingsToggleRow(title: "Remove Caps Lock delay")
        capsRow.isOn = tools.removeCapsLockDelay
        capsRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.removeCapsLockDelay = on
            self.store.setToolsConfig(next)
        }
        typingCard.addRow(
            capsRow,
            isNewFeature: store.isFeatureRowNew(
                "keyboard.capsLockDelay", inSectionRawValue: SettingsSection.keyboard.rawValue)
        )

        let quitShortcutPill = makeInlineShortcutPill(
            shortcut: tools.quitShortcut,
            boundToolTip: "Click to change quit shortcut. Right-click to reset to ⌘⇧Q."
        ) { [weak self] recorded in
            guard let self else { return recorded }
            let resolved = recorded ?? ToolsConfig.defaultQuitShortcut
            var next = self.store.toolsConfig
            next.quitShortcut = resolved
            self.store.setToolsConfig(next)
            return resolved
        }
        quitShortcutPill.isHidden = !tools.preventAccidentalQuit

        let quitRow = SettingsToggleRow(
            title: "Replace ⌘Q quit shortcut",
            subtitle: "Blocks plain ⌘Q so you don't quit apps by accident.",
            trailingAccessory: quitShortcutPill
        )
        quitRow.isOn = tools.preventAccidentalQuit
        quitRow.onToggle = { [weak self, weak quitShortcutPill] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.preventAccidentalQuit = on
            self.store.setToolsConfig(next)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
            if !on { quitShortcutPill?.recorder.cancelRecording() }
            quitShortcutPill?.isHidden = !on
        }

        typingCard.addRow(
            quitRow,
            isNewFeature: store.isFeatureRowNew(
                "keyboard.preventAccidentalQuit", inSectionRawValue: SettingsSection.keyboard.rawValue)
        )
        addCard(typingCard, to: page)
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

        let enableRow = SettingsToggleRow(
            title: "Trackpad edge sliders",
            subtitle: "Slide one finger along the left or right edge to adjust brightness or volume."
        )
        enableRow.isOn = cfg.enabled
        enableRow.onToggle = { [weak self, weak edgeCard, weak page] on in
            guard let self else { return }
            var next = self.store.edgeSliderConfig
            next.enabled = on
            self.store.setEdgeSliderConfig(next)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                edgeCard?.setSubrowsCollapsed(!on)
                page?.layoutSubtreeIfNeeded()
            }
        }
        edgeCard.addRow(enableRow)

        let functions = EdgeSliderFunction.allCases
        let leftRow = SettingsPopupRow(
            title: "Left edge", items: functions.map(\.title), leadingIndent: 16)
        leftRow.select(index: functions.firstIndex(of: cfg.leftFunction) ?? 0)
        leftRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < functions.count else { return }
            var next = self.store.edgeSliderConfig
            next.leftFunction = functions[idx]
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(leftRow, dividerLeadingInset: 30)

        let rightRow = SettingsPopupRow(
            title: "Right edge", items: functions.map(\.title), leadingIndent: 16)
        rightRow.select(index: functions.firstIndex(of: cfg.rightFunction) ?? 1)
        rightRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < functions.count else { return }
            var next = self.store.edgeSliderConfig
            next.rightFunction = functions[idx]
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(rightRow, dividerLeadingInset: 30)

        let widths = EdgeWidthPreset.allCases
        let widthRow = SettingsPopupRow(
            title: "Strip width", items: widths.map(\.title), leadingIndent: 16)
        widthRow.select(index: widths.firstIndex(of: cfg.edgeWidth) ?? 1)
        widthRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < widths.count else { return }
            var next = self.store.edgeSliderConfig
            next.edgeWidth = widths[idx]
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(widthRow, dividerLeadingInset: 30)

        let sens = EdgeSensitivityPreset.allCases
        let sensRow = SettingsPopupRow(
            title: "Sensitivity", items: sens.map(\.title), leadingIndent: 16)
        sensRow.select(index: sens.firstIndex(of: cfg.sensitivity) ?? 1)
        sensRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < sens.count else { return }
            var next = self.store.edgeSliderConfig
            next.sensitivity = sens[idx]
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(sensRow, dividerLeadingInset: 30)

        let hapticRow = SettingsToggleRow(title: "Haptic feedback", leadingIndent: 16)
        hapticRow.isOn = cfg.hapticsEnabled
        hapticRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.edgeSliderConfig
            next.hapticsEnabled = on
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(hapticRow, dividerLeadingInset: 30)

        let cooldownRow = SettingsNumericSliderRow(
            title: "Typing cooldown",
            sliderMin: 0,
            sliderMax: 700,
            ticks: 8,
            sliderStep: 100,
            leadingIndent: 16,
            inputSpec: .init(unit: "ms", allowDecimals: false, minValue: 0, maxValue: 5000)
        )
        cooldownRow.setValue(Double(cfg.typingCooldownMs))
        cooldownRow.onValueChange = { [weak self] val in
            guard let self else { return }
            var next = self.store.edgeSliderConfig
            next.typingCooldownMs = Int(val.rounded())
            self.store.setEdgeSliderConfig(next)
        }
        edgeCard.addRow(cooldownRow, dividerLeadingInset: 30)
        edgeCard.setSubrowsCollapsed(!cfg.enabled)

        addCard(edgeCard, to: page)
    }

    // MARK: - Pane: Windows

    private final class WeakViewBox {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private func buildWindowsPane(in page: NSStackView) {
        let gestures = store.windowGestureConfig

        // 1. Core Gesture Behavior
        addSectionHeader("Gestures", to: page, isFirst: true)
        let behaviorCard = SettingsCard()
        var windowGestureCollapsibleViews: [WeakViewBox] = []

        let windowGestureToggle = SettingsToggleRow(title: "Window gestures")
        windowGestureToggle.isOn = gestures.enabled
        windowGestureToggle.onToggle = { [weak self, weak behaviorCard, weak page] on in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.enabled = on
            self.store.setWindowGestureConfig(next)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                behaviorCard?.setSubrowsCollapsed(!on)
                for box in windowGestureCollapsibleViews {
                    box.view?.isHidden = !on
                }
                self.windowGestureResetButton?.isHidden = !on
                page?.layoutSubtreeIfNeeded()
            }
        }
        behaviorCard.addRow(windowGestureToggle)

        let dockGesturesToggle = SettingsToggleRow(
            title: "Dock icons",
            subtitle: "Quit, hide, minimize, close, and full screen over running Dock icons.",
            leadingIndent: 16
        )
        dockGesturesToggle.isOn = gestures.dockGesturesEnabled
        dockGesturesToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.dockGesturesEnabled = on
            self.store.setWindowGestureConfig(next)
        }
        behaviorCard.addRow(
            dockGesturesToggle,
            isNewFeature: store.isFeatureRowNew(
                "windows.dockGestures", inSectionRawValue: SettingsSection.windows.rawValue),
            dividerLeadingInset: 30
        )

        let mcGesturesToggle = SettingsToggleRow(
            title: "Mission Control",
            subtitle: "Same actions directly over window thumbnails in Mission Control.",
            leadingIndent: 16
        )
        mcGesturesToggle.isOn = gestures.missionControlGesturesEnabled
        mcGesturesToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.missionControlGesturesEnabled = on
            self.store.setWindowGestureConfig(next)
        }
        behaviorCard.addRow(mcGesturesToggle, dividerLeadingInset: 30)

        let sensRow = SettingsSliderRow(
            title: "Sensitivity",
            min: 0,
            max: Double(GestureSensitivity.allCases.count - 1),
            ticks: GestureSensitivity.allCases.count,
            leadingIndent: 16
        )
        sensRow.setValue(gestures.sensitivity.rawValue, badgeText: gestures.sensitivity.title)
        sensRow.onChange = { [weak self, weak sensRow] idx in
            guard let self, let level = GestureSensitivity(rawValue: idx) else { return }
            var next = self.store.windowGestureConfig
            next.sensitivity = level
            self.store.setWindowGestureConfig(next)
            sensRow?.setValue(level.rawValue, badgeText: level.title)
        }
        behaviorCard.addRow(sensRow, dividerLeadingInset: 30)

        let cancelRow = SettingsNumericSliderRow(
            title: "Cancel timeout",
            sliderMin: 0,
            sliderMax: Double(Self.cancelTimeoutStops.count - 1),
            ticks: Self.cancelTimeoutStops.count,
            stops: Self.cancelTimeoutStops,
            leadingIndent: 16,
            inputSpec: .init(
                unit: "s",
                allowDecimals: true,
                minValue: 0,
                minPositiveValue: 0.15,
                maxValue: 30.0,
                zeroText: "Off"
            )
        )
        cancelRow.setValue(gestures.cancelTimeoutSeconds)
        cancelRow.onValueChange = { [weak self] seconds in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.cancelTimeoutSeconds = seconds
            self.store.setWindowGestureConfig(next)
        }
        behaviorCard.addRow(cancelRow, dividerLeadingInset: 30)

        let tooltipToggle = SettingsToggleRow(title: "Show tooltips", leadingIndent: 16)
        tooltipToggle.isOn = gestures.showTooltips
        tooltipToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.showTooltips = on
            self.store.setWindowGestureConfig(next)
        }
        behaviorCard.addRow(tooltipToggle, dividerLeadingInset: 30)

        let hideCursorToggle = SettingsToggleRow(
            title: "Hide cursor while gesturing", leadingIndent: 16)
        hideCursorToggle.isOn = gestures.hideCursor
        hideCursorToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.hideCursor = on
            self.store.setWindowGestureConfig(next)
        }
        behaviorCard.addRow(hideCursorToggle, dividerLeadingInset: 30)

        let animToggle = SettingsToggleRow(title: "Animate window move", leadingIndent: 16)
        animToggle.isOn = gestures.animateResize
        animToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.animateResize = on
            self.store.setWindowGestureConfig(next)
        }
        behaviorCard.addRow(animToggle, dividerLeadingInset: 30)

        let hapticToggle = SettingsToggleRow(title: "Haptic feedback", leadingIndent: 16)
        hapticToggle.isOn = gestures.hapticsEnabled
        hapticToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.hapticsEnabled = on
            self.store.setWindowGestureConfig(next)
        }
        behaviorCard.addRow(hapticToggle, dividerLeadingInset: 30)
        behaviorCard.setSubrowsCollapsed(!gestures.enabled)
        addCard(behaviorCard, to: page)

        // 2. Snapping (Visual Tooltip Icons + Inline Single-Modifier Pill + Slide-Out Almost Max Slider)
        let snapHeader = addSectionHeader("Snapping", to: page)
        snapHeader.isHidden = !gestures.enabled
        windowGestureCollapsibleViews.append(WeakViewBox(snapHeader))

        let snapCard = SettingsCard()

        func bindRow(
            title: String,
            keyPath: WritableKeyPath<WindowGestureConfig, WindowGestureBinding>,
            options: [WindowGestureAction]
        ) -> WindowGestureActionRow {
            WindowGestureActionRow(
                title: title,
                binding: gestures[keyPath: keyPath],
                options: options
            ) { [weak self] updated in
                guard let self else { return }
                var next = self.store.windowGestureConfig
                next[keyPath: keyPath] = updated
                self.store.setWindowGestureConfig(next)
            }
        }

        func bindGroupRow(
            title: String,
            imageProvider: @escaping (Bool) -> NSImage,
            keyPath: WritableKeyPath<WindowGestureConfig, WindowGestureGroupBinding>
        ) -> WindowGestureGroupRow {
            WindowGestureGroupRow(
                title: title,
                group: gestures[keyPath: keyPath],
                imageProvider: imageProvider
            ) { [weak self] updated in
                guard let self else { return }
                var next = self.store.windowGestureConfig
                next[keyPath: keyPath] = updated
                self.store.setWindowGestureConfig(next)
            }
        }

        snapCard.addRow(bindRow(title: "Double-tap", keyPath: \.doubleTap, options: WindowGestureAction.snapPickerOptions))
        snapCard.addRow(bindRow(title: "Swipe up", keyPath: \.swipeUp, options: WindowGestureAction.snapPickerOptions))
        snapCard.addRow(bindRow(title: "Swipe up", keyPath: \.swipeUpAlt, options: WindowGestureAction.snapPickerOptions))
        snapCard.addRow(bindRow(title: "Swipe left", keyPath: \.swipeLeft, options: WindowGestureAction.snapPickerOptions))
        snapCard.addRow(bindRow(title: "Swipe right", keyPath: \.swipeRight, options: WindowGestureAction.snapPickerOptions))
        snapCard.addRow(
            bindRow(title: "Swipe down", keyPath: \.swipeDown, options: WindowGestureAction.snapPickerOptions),
            isNewFeature: store.isFeatureRowNew(
                "windows.swipeDown", inSectionRawValue: SettingsSection.windows.rawValue)
        )
        snapCard.addRow(
            bindGroupRow(
                title: "Quarters",
                imageProvider: { BespokeGlyphs.windowGridIcon(columns: 2, rows: 2, isDisabled: $0) },
                keyPath: \.quarters
            ))
        snapCard.addRow(
            bindGroupRow(
                title: "Thirds",
                imageProvider: { BespokeGlyphs.windowGridIcon(columns: 3, rows: 1, isDisabled: $0) },
                keyPath: \.thirds
            ))
        snapCard.addRow(
            bindGroupRow(
                title: "Sixths",
                imageProvider: { BespokeGlyphs.windowGridIcon(columns: 3, rows: 2, isDisabled: $0) },
                keyPath: \.sixths
            ))
        snapCard.isHidden = !gestures.enabled
        addCard(snapCard, to: page)
        windowGestureCollapsibleViews.append(WeakViewBox(snapCard))

        // 3. Window & Display Actions
        let actionsHeader = addSectionHeader("Actions", to: page)
        actionsHeader.isHidden = !gestures.enabled
        windowGestureCollapsibleViews.append(WeakViewBox(actionsHeader))
        let actionsCard = SettingsCard()

        actionsCard.addRow(bindRow(title: "Pinch in", keyPath: \.pinchIn, options: WindowGestureAction.windowActionPickerOptions))
        actionsCard.addRow(bindRow(title: "Double pinch in", keyPath: \.pinchInTwice, options: WindowGestureAction.windowActionPickerOptions))
        actionsCard.addRow(bindRow(title: "Pinch out", keyPath: \.pinchOut, options: WindowGestureAction.windowActionPickerOptions))
        actionsCard.addRow(bindRow(title: "Swipe down", keyPath: \.swipeDownAlt, options: WindowGestureAction.windowActionPickerOptions))
        actionsCard.addRow(
            bindGroupRow(
                title: "Move between displays",
                imageProvider: {
                    BespokeGlyphs.windowGestureIcon(
                        for: .moveScreenRight, size: CGSize(width: 28, height: 20),
                        context: .settingsRow, isDisabled: $0)
                },
                keyPath: \.screenMove
            ))
        actionsCard.addRow(
            bindGroupRow(
                title: "Move between spaces",
                imageProvider: {
                    BespokeGlyphs.windowGestureIcon(
                        for: .moveSpaceRight, size: CGSize(width: 28, height: 20),
                        context: .settingsRow, isDisabled: $0)
                },
                keyPath: \.spaceMove
            ))

        let moveCursorRow = SettingsToggleRow(title: "Move cursor with window")
        moveCursorRow.isOn = gestures.moveCursorWithScreen
        moveCursorRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.windowGestureConfig
            next.moveCursorWithScreen = on
            self.store.setWindowGestureConfig(next)
        }
        actionsCard.addRow(moveCursorRow)
        actionsCard.isHidden = !gestures.enabled
        addCard(actionsCard, to: page)
        windowGestureCollapsibleViews.append(WeakViewBox(actionsCard))

        // 5. Focus Follows Mouse
        addSectionHeader("Focus", to: page)
        let hoverCard = SettingsCard()
        let hoverToggle = SettingsToggleRow(title: "Activate window on hover")
        hoverToggle.isOn = store.hoverActivationEnabled

        let delayRow = SettingsNumericSliderRow(
            title: "Delay",
            sliderMin: 0,
            sliderMax: 1000,
            ticks: HoverDelay.allCases.count,
            sliderStep: 50,
            leadingIndent: 16,
            inputSpec: .init(unit: "ms", allowDecimals: false, minValue: 0, maxValue: 5000)
        )
        delayRow.setValue(Double(store.hoverActivationDelayMs))
        delayRow.onValueChange = { [weak self] ms in
            guard let self else { return }
            self.store.setHoverActivationDelayMs(Int(ms.rounded()))
        }

        hoverToggle.onToggle = { [weak self, weak hoverCard, weak delayRow, weak page] on in
            guard let self else { return }
            self.store.setHoverActivationEnabled(on)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
            guard let hoverCard, let delayRow else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                hoverCard.setRow(delayRow, hidden: !on)
                page?.layoutSubtreeIfNeeded()
            }
        }
        hoverCard.addRow(hoverToggle)
        hoverCard.addRow(delayRow, dividerLeadingInset: 30)
        hoverCard.setRow(delayRow, hidden: !store.hoverActivationEnabled)

        let unminRow = SettingsToggleRow(
            title: "Unminimize on app switch",
            subtitle: "Restores a minimized window when the app has none open."
        )
        unminRow.isOn = store.toolsConfig.unminimizeOnAppSwitch
        unminRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.unminimizeOnAppSwitch = on
            self.store.setToolsConfig(next)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
        }
        hoverCard.addRow(
            unminRow,
            isNewFeature: store.isFeatureRowNew(
                "windows.unminimizeOnSwitch", inSectionRawValue: SettingsSection.windows.rawValue)
        )
        addCard(hoverCard, to: page)
    }

    // MARK: - Pane: Menu Bar

    private func buildMenuBarPane(in page: NSStackView) {
        let cfg = store.statsConfig

        addSectionHeader("Bespoke icon", to: page, isFirst: true)
        let barCard = SettingsCard()
        let picker = SettingsCardPicker(options: [
            .init(title: "Battery", glyphImage: BespokeGlyphs.batteryTemplate(size: 24)),
            .init(title: "Icon", glyphImage: BespokeGlyphs.appIconTemplate(size: 24)),
            .init(title: "Hidden", glyphImage: BespokeGlyphs.hiddenTemplate(size: 22)),
        ])
        let modes = MenuBarIconMode.allCases
        picker.select(index: modes.firstIndex(of: cfg.menuBarMode) ?? 0)
        barCard.addRow(picker)

        let chargingPicker = SettingsCardPicker(
            options: [
                .init(title: "Native", glyphImage: BatteryBarGlyph.previewNativeCharging()),
                .init(title: "Stacked", glyphImage: BatteryBarGlyph.previewStackedCharging()),
            ],
            header: "Charging icon",
            glyphSize: NSSize(width: 44, height: 28)
        )
        chargingPicker.select(index: cfg.showChargingTimeInBar ? 1 : 0)
        chargingPicker.onSelect = { [weak self] idx in
            guard let self else { return }
            var next = self.store.statsConfig
            next.showChargingTimeInBar = (idx == 1)
            self.store.setStatsConfig(next)
        }
        barCard.addRow(chargingPicker)
        barCard.setSubrowsCollapsed(cfg.menuBarMode != .battery)
        addCard(barCard, to: page)

        // Merged Stats popover section (hidden when menu bar icon is Hidden)
        let statsHeader = addSectionHeader("Stats popover", to: page)
        let modCard = buildStatsPopoverCard(in: page)
        let hidePopover = (cfg.menuBarMode == .hidden)
        statsHeader.isHidden = hidePopover
        modCard.isHidden = hidePopover

        picker.onSelect = { [weak self, weak barCard, weak statsHeader, weak modCard, weak page] idx in
            guard let self, idx < modes.count else { return }
            let selected = modes[idx]
            var next = self.store.statsConfig
            next.menuBarMode = selected
            self.store.setStatsConfig(next)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                barCard?.setSubrowsCollapsed(selected != .battery)
                let hidden = (selected == .hidden)
                statsHeader?.isHidden = hidden
                modCard?.isHidden = hidden
                page?.layoutSubtreeIfNeeded()
            }
        }

        if ProtectionIndicatorController.isFeatureSupported {
            buildProtectionOverrideSection(in: page)
            ProtectionIndicatorController.shared.refreshStatusForUI()
        }

        addSectionHeader("System menu bar", to: page)
        let controlsCard = SettingsCard()
        let soundInputRow = SettingsToggleRow(
            title: "Show input devices in Sound menu",
            subtitle: "Opens the full audio menu without holding Option."
        )
        soundInputRow.isOn = store.toolsConfig.soundMenuShowsInputDevices
        soundInputRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.soundMenuShowsInputDevices = on
            self.store.setToolsConfig(next)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
        }
        controlsCard.addRow(
            soundInputRow,
            isNewFeature: store.isFeatureRowNew(
                "menuBar.soundInputDevices", inSectionRawValue: SettingsSection.menuBar.rawValue)
        )
        addCard(controlsCard, to: page)
    }

    private func buildStatsPopoverCard(in page: NSStackView) -> SettingsCard {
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
            title: "Online ping, IP, and speed test",
            subtitle: "Runs only while the popover is open. Off keeps Stats offline.",
            leadingIndent: 16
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
                "stats.network", inSectionRawValue: SettingsSection.menuBar.rawValue)
        )
        modCard.addRow(
            onlineRow,
            isNewFeature: store.isFeatureRowNew(
                "stats.onlineNetworkTools", inSectionRawValue: SettingsSection.menuBar.rawValue),
            dividerLeadingInset: 30
        )
        modCard.setRow(onlineRow, hidden: !store.statsConfig.showNetwork)
        addCard(modCard, to: page)
        return modCard
    }

    private func buildProtectionOverrideSection(in page: NSStackView) {
        let cfg = store.protectionIndicatorConfig

        addSectionHeader("Protection Override", to: page)
        let card = SettingsCard()
        protectionCard = card

        let modes = ProtectionLiveActivityMode.allCases
        let liveRow = SettingsPopupRow(
            title: "Live Activity",
            subtitle: "Keep visible for apps or agents you want to watch.",
            items: modes.map(\.title)
        )
        liveRow.select(index: modes.firstIndex(of: cfg.liveActivityMode) ?? 0)
        liveRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < modes.count else { return }
            var next = self.store.protectionIndicatorConfig
            next.liveActivityMode = modes[idx]
            self.store.setProtectionIndicatorConfig(next)
            self.refreshProtectionControls()
        }
        protectionLiveActivityRow = liveRow
        card.addRow(
            liveRow,
            isNewFeature: store.isFeatureRowNew(
                "menuBar.protectionOverride", inSectionRawValue: SettingsSection.menuBar.rawValue)
        )

        // Nested Per-App controls right under Live Activity (shown only in Per app mode)
        let nestedWrap = NSStackView()
        nestedWrap.orientation = .vertical
        nestedWrap.alignment = .leading
        nestedWrap.spacing = 0
        nestedWrap.translatesAutoresizingMaskIntoConstraints = false

        let showForNewRow = SettingsToggleRow(
            title: "Show for new apps",
            leadingIndent: 16
        )
        showForNewRow.isOn = !cfg.hideNewApps
        showForNewRow.onToggle = { [weak self] showForNew in
            guard let self else { return }
            var next = self.store.protectionIndicatorConfig
            next.hideNewApps = !showForNew
            self.store.setProtectionIndicatorConfig(next)
        }
        nestedWrap.addArrangedSubview(showForNewRow)
        showForNewRow.leadingAnchor.constraint(equalTo: nestedWrap.leadingAnchor).isActive = true
        showForNewRow.trailingAnchor.constraint(equalTo: nestedWrap.trailingAnchor).isActive = true

        let nestedSep1 = makeNestedDivider(in: nestedWrap, leftInset: 30)
        nestedWrap.addArrangedSubview(nestedSep1)
        nestedSep1.leadingAnchor.constraint(equalTo: nestedWrap.leadingAnchor, constant: 30).isActive = true
        nestedSep1.trailingAnchor.constraint(equalTo: nestedWrap.trailingAnchor, constant: -14).isActive = true

        let clientsList = ProtectionClientsListView(
            onToggle: { clientID, showLiveActivity in
                ProtectionIndicatorController.shared.setClientHidden(
                    !showLiveActivity, clientID: clientID)
            },
            onRemove: { clientID in
                ProtectionIndicatorController.shared.removeSelectedClient(clientID: clientID)
            }
        )
        clientsList.translatesAutoresizingMaskIntoConstraints = false
        protectionClientsListView = clientsList
        nestedWrap.addArrangedSubview(clientsList)
        clientsList.leadingAnchor.constraint(equalTo: nestedWrap.leadingAnchor).isActive = true
        clientsList.trailingAnchor.constraint(equalTo: nestedWrap.trailingAnchor).isActive = true

        let nestedSep2 = makeNestedDivider(in: nestedWrap, leftInset: 30)
        nestedWrap.addArrangedSubview(nestedSep2)
        nestedSep2.leadingAnchor.constraint(equalTo: nestedWrap.leadingAnchor, constant: 30).isActive = true
        nestedSep2.trailingAnchor.constraint(equalTo: nestedWrap.trailingAnchor, constant: -14).isActive = true

        let addFooter = NSView()
        let addBtn = SubtlePillButton(title: "Add app…", symbolName: "plus", role: .neutral)
        addBtn.onClick = { [weak self] in self?.presentAddProtectionAppPanel() }
        addBtn.translatesAutoresizingMaskIntoConstraints = false
        addFooter.addSubview(addBtn)
        NSLayoutConstraint.activate([
            addBtn.leadingAnchor.constraint(equalTo: addFooter.leadingAnchor, constant: 30),
            addBtn.topAnchor.constraint(equalTo: addFooter.topAnchor, constant: 8),
            addBtn.bottomAnchor.constraint(equalTo: addFooter.bottomAnchor, constant: -8),
        ])
        nestedWrap.addArrangedSubview(addFooter)
        addFooter.leadingAnchor.constraint(equalTo: nestedWrap.leadingAnchor).isActive = true
        addFooter.trailingAnchor.constraint(equalTo: nestedWrap.trailingAnchor).isActive = true

        protectionSelectedContainer = nestedWrap
        card.addRow(nestedWrap, dividerLeadingInset: 30)

        let iconToggle = SettingsToggleRow(
            title: "Hide fallback menu bar icon",
            subtitle: "Hides macOS's fallback icon when a Live Activity is hidden."
        )
        iconToggle.isOn = cfg.hideMenuBarIcon
        iconToggle.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.protectionIndicatorConfig
            next.hideMenuBarIcon = on
            self.store.setProtectionIndicatorConfig(next)
            self.refreshProtectionControls()
        }
        protectionMenuBarToggle = iconToggle
        card.addRow(iconToggle)

        let uaRow = makeProtectionAccessRow(
            title: "Allow access to Live Activity settings",
            buttonTitle: "Allow…"
        ) {
            ProtectionIndicatorController.shared.requestAccess(.universalAccess)
        }
        protectionUAAccessRow = uaRow
        card.addRow(uaRow)

        let ccRow = makeProtectionAccessRow(
            title: "Allow access to Menu Bar settings",
            buttonTitle: "Allow…"
        ) {
            ProtectionIndicatorController.shared.requestAccess(.controlCenter)
        }
        protectionCCAccessRow = ccRow
        card.addRow(ccRow)

        let statusWrap = NSView()
        let statusStack = NSStackView()
        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = 8
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusWrap.addSubview(statusStack)

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
        ])
        protectionStatusDot = dot

        let statusLbl = NSTextField(labelWithString: "")
        statusLbl.font = .systemFont(ofSize: 12)
        statusLbl.textColor = .secondaryLabelColor
        statusLbl.lineBreakMode = .byTruncatingTail
        protectionStatusLabel = statusLbl

        let statusSpacer = NSView()
        statusSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let reapplyBtn = SubtlePillButton(title: "Reapply", role: .neutral)
        reapplyBtn.toolTip = "Re-hide the Protection Override menu bar icon immediately"
        reapplyBtn.onClick = {
            ProtectionIndicatorController.shared.reapplyNow()
        }
        protectionReapplyButton = reapplyBtn

        statusStack.addArrangedSubview(dot)
        statusStack.addArrangedSubview(statusLbl)
        statusStack.addArrangedSubview(statusSpacer)
        statusStack.addArrangedSubview(reapplyBtn)

        NSLayoutConstraint.activate([
            statusStack.leadingAnchor.constraint(equalTo: statusWrap.leadingAnchor, constant: 14),
            statusStack.trailingAnchor.constraint(equalTo: statusWrap.trailingAnchor, constant: -14),
            statusStack.topAnchor.constraint(equalTo: statusWrap.topAnchor, constant: 8),
            statusStack.bottomAnchor.constraint(equalTo: statusWrap.bottomAnchor, constant: -8),
        ])
        protectionStatusRow = statusWrap
        card.addRow(statusWrap)

        addCard(card, to: page)
        refreshProtectionControls()
    }

    private func makeNestedDivider(in view: NSView, leftInset: CGFloat) -> NSView {
        let sep = NSView()
        sep.wantsLayer = true
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        sep.layer?.backgroundColor =
            (isDark
                ? NSColor.white.withAlphaComponent(0.07)
                : NSColor.black.withAlphaComponent(0.07))
            .cgColor
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.heightAnchor.constraint(equalToConstant: 1).isActive = true
        _ = leftInset
        return sep
    }

    private func makeProtectionAccessRow(
        title: String, buttonTitle: String, onClick: @escaping () -> Void
    ) -> NSView {
        let wrap = NSView()
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(row)

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
        ])

        let lbl = NSTextField(labelWithString: title)
        lbl.font = .systemFont(ofSize: 12.5)
        lbl.textColor = .secondaryLabelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let btn = SubtlePillButton(title: buttonTitle, role: .prominent)
        btn.onClick = onClick

        row.addArrangedSubview(dot)
        row.addArrangedSubview(lbl)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(btn)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -8),
        ])
        return wrap
    }

    private func refreshProtectionControls() {
        guard let card = protectionCard else { return }
        let cfg = store.protectionIndicatorConfig
        let snap = ProtectionIndicatorController.shared.snapshot

        let needsUA = cfg.liveActivityMode.hides && !snap.universalAccessWritable
        let needsCC = cfg.hideMenuBarIcon && !snap.controlCenterReadable

        if let uaRow = protectionUAAccessRow { card.setRow(uaRow, hidden: !needsUA) }
        if let ccRow = protectionCCAccessRow { card.setRow(ccRow, hidden: !needsCC) }

        let showStatus = cfg.isActive && !needsUA && !needsCC
        if let statusRow = protectionStatusRow { card.setRow(statusRow, hidden: !showStatus) }

        if showStatus {
            let color: NSColor
            let text: String
            if let err = snap.statusError {
                color = .systemOrange
                text = err
            } else if cfg.hideMenuBarIcon && snap.iconCurrentlyVisible {
                color = .systemOrange
                text = "Menu bar icon is currently visible"
            } else if cfg.liveActivityMode.hides && cfg.hideMenuBarIcon {
                color = .systemGreen
                text = "Hiding Live Activity and menu bar icon"
            } else if cfg.liveActivityMode.hides {
                color = .systemGreen
                text = cfg.liveActivityMode == .allApps
                    ? "Hiding Live Activity for all apps"
                    : "Hiding Live Activity for selected apps"
            } else {
                color = .systemGreen
                text = "Hiding Protection Override menu bar icon"
            }
            protectionStatusDot?.layer?.backgroundColor = color.cgColor
            protectionStatusLabel?.stringValue = text
            protectionReapplyButton?.isHidden = !cfg.hideMenuBarIcon
        }

        let showSelected = (cfg.liveActivityMode == .selectedApps)
        if let nested = protectionSelectedContainer {
            card.setRow(nested, hidden: !showSelected)
        }

        if showSelected, let listView = protectionClientsListView {
            listView.update(clients: snap.clients)
        }
        detailDocument.layoutSubtreeIfNeeded()
    }

    private func presentAddProtectionAppPanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose Application"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ProtectionIndicatorController.shared.addSelectedApp(bundleURL: url)
    }

    // MARK: - Pane: Power

    private func buildPowerPane(in page: NSStackView) {
        let tools = store.toolsConfig

        // 1. Keep awake
        addSectionHeader("Keep awake", to: page, isFirst: true)
        let awakeCard = SettingsCard()

        let awakeShortcutPill = makeInlineShortcutPill(
            shortcut: tools.keepAwakeShortcut,
            emptyToolTip: "Add Keep awake shortcut"
        ) { [weak self] recorded in
            guard let self else { return recorded }
            var next = self.store.toolsConfig
            next.keepAwakeShortcut = recorded
            self.store.setToolsConfig(next)
            if recorded != nil && !AccessibilityMonitor.shared.isTrusted {
                Permissions.ensureAccessibility()
            }
            return recorded
        }

        let awakeToggle = SettingsToggleRow(
            title: "Keep Mac awake",
            trailingAccessory: awakeShortcutPill
        )
        awakeToggle.isOn = KeepAwakeController.shared.isActive
        awakeToggle.onToggle = { [weak self] on in
            guard let self else { return }
            KeepAwakeController.shared.setActive(on, mode: self.store.toolsConfig.keepAwakeMode)
        }
        keepAwakeToggleRow = awakeToggle
        awakeCard.addRow(
            awakeToggle,
            isNewFeature: store.isFeatureRowNew(
                "tools.keepAwake", inSectionRawValue: SettingsSection.power.rawValue)
        )

        let allowDisplaySleepRow = SettingsToggleRow(title: "Allow display to sleep")
        allowDisplaySleepRow.isOn = tools.allowDisplaySleep
        allowDisplaySleepRow.onToggle = { on in
            KeepAwakeController.shared.setAllowDisplaySleep(on)
        }
        keepAwakeSleepToggleRow = allowDisplaySleepRow
        awakeCard.addRow(allowDisplaySleepRow)
        addCard(awakeCard, to: page)

        // 2. Closed-lid awake
        addSectionHeader("Closed-lid awake", to: page)
        let closedLidCard = SettingsCard()

        let closedLidRow = SettingsToggleRow(
            title: "Keep awake with lid closed",
            subtitle: "Requires Touch ID each time. Display turns off when closed."
        )
        closedLidRow.isOn = KeepAwakeController.shared.isClosedLidActive
        closedLidRow.onToggle = { [weak closedLidRow] on in
            if on {
                closedLidRow?.isOn = false
                KeepAwakeController.shared.requestClosedLidActivation(showToast: true)
            } else {
                KeepAwakeController.shared.disableClosedLid(reason: nil, showToast: true)
            }
        }
        keepAwakeClosedLidToggleRow = closedLidRow
        closedLidCard.addRow(closedLidRow)

        let lidOpenRow = SettingsToggleRow(title: "Turn off when lid opens")
        lidOpenRow.isOn = tools.closedLidAutoDisableOnOpen
        lidOpenRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.closedLidAutoDisableOnOpen = on
            self.store.setToolsConfig(next)
        }
        closedLidCard.addRow(lidOpenRow)

        let batteryCutoffs = [15, 20, 25, 30]
        let batteryCutoffRow = SettingsPopupRow(
            title: "Battery cutoff",
            items: batteryCutoffs.map { "\($0)%" }
        )
        batteryCutoffRow.select(
            index: batteryCutoffs.firstIndex(of: tools.closedLidMinBatteryPercent) ?? 1)
        batteryCutoffRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < batteryCutoffs.count else { return }
            var next = self.store.toolsConfig
            next.closedLidMinBatteryPercent = batteryCutoffs[idx]
            self.store.setToolsConfig(next)
        }
        closedLidCard.addRow(batteryCutoffRow)

        let tempCutoffs = [75, 85, 95]
        let tempCutoffRow = SettingsPopupRow(
            title: "Temperature cutoff",
            items: tempCutoffs.map { "\($0) °C" }
        )
        tempCutoffRow.select(
            index: tempCutoffs.firstIndex(of: tools.closedLidMaxCPUTempC) ?? 1)
        tempCutoffRow.onSelectIndex = { [weak self] idx in
            guard let self, idx < tempCutoffs.count else { return }
            var next = self.store.toolsConfig
            next.closedLidMaxCPUTempC = tempCutoffs[idx]
            self.store.setToolsConfig(next)
        }
        closedLidCard.addRow(tempCutoffRow)
        addCard(closedLidCard, to: page)

        // 3. Battery reminders
        addSectionHeader("Battery reminders", to: page)
        let batteryCard = SettingsCard()

        let lowBatteryToggle = SettingsToggleRow(
            title: "Low battery alert",
            subtitle: "Stays on screen until you dismiss it or plug in."
        )
        lowBatteryToggle.isOn = tools.lowBatteryReminderEnabled

        let thresholdsRow = BatteryThresholdsRow(
            thresholds: tools.lowBatteryThresholds,
            leadingIndent: 16,
            onChange: { [weak self] updated in
                guard let self else { return }
                var next = self.store.toolsConfig
                next.lowBatteryThresholds = updated
                self.store.setToolsConfig(next)
            }
        )

        lowBatteryToggle.onToggle = { [weak self, weak batteryCard, weak thresholdsRow, weak page] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.lowBatteryReminderEnabled = on
            self.store.setToolsConfig(next)
            guard let batteryCard, let thresholdsRow else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                batteryCard.setRow(thresholdsRow, hidden: !on)
                page?.layoutSubtreeIfNeeded()
            }
        }

        batteryCard.addRow(lowBatteryToggle)
        batteryCard.addRow(thresholdsRow, dividerLeadingInset: 30)
        batteryCard.setRow(thresholdsRow, hidden: !tools.lowBatteryReminderEnabled)
        addCard(batteryCard, to: page)

        refreshToolsControls()
    }

    // MARK: - Pane: Utilities

    private func buildUtilitiesPane(in page: NSStackView) {
        let tools = store.toolsConfig

        // 1. Display
        addSectionHeader("Display", to: page, isFirst: true)
        let displayCard = SettingsCard()

        let extBrightnessToggle = SettingsToggleRow(title: "Control external display brightness")
        extBrightnessToggle.isOn = store.externalBrightnessEnabled
        extBrightnessToggle.onToggle = { [weak self] on in
            guard let self else { return }
            self.store.setExternalBrightnessEnabled(on)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
        }
        displayCard.addRow(extBrightnessToggle)

        let cleanShortcutPill = makeInlineShortcutPill(
            shortcut: tools.cleaningModeShortcut,
            emptyToolTip: "Add Cleaning mode shortcut"
        ) { [weak self] recorded in
            guard let self else { return recorded }
            var next = self.store.toolsConfig
            next.cleaningModeShortcut = recorded
            self.store.setToolsConfig(next)
            if recorded != nil && !AccessibilityMonitor.shared.isTrusted {
                Permissions.ensureAccessibility()
            }
            return recorded
        }

        displayCard.addRow(
            makeActionLinkRow(
                title: "Cleaning mode",
                subtitle: "Blacks out screens and locks input. Press Esc 5× to unlock.",
                buttonTitle: "Start cleaning",
                symbolName: "lock.display",
                buttonRole: .prominent,
                trailingAccessory: cleanShortcutPill
            ) {
                CleaningModeController.shared.activate()
            },
            isNewFeature: store.isFeatureRowNew(
                "tools.cleaningMode", inSectionRawValue: SettingsSection.utilities.rawValue)
        )
        addCard(displayCard, to: page)

        // 2. Microphone
        addSectionHeader("Microphone", to: page)
        let micCard = SettingsCard()

        let micShortcutPill = makeInlineShortcutPill(
            shortcut: tools.muteMicShortcut,
            emptyToolTip: "Add Mute microphone shortcut"
        ) { [weak self] recorded in
            guard let self else { return recorded }
            var next = self.store.toolsConfig
            next.muteMicShortcut = recorded
            self.store.setToolsConfig(next)
            if recorded != nil && !AccessibilityMonitor.shared.isTrusted {
                Permissions.ensureAccessibility()
            }
            return recorded
        }

        let micToggle = SettingsToggleRow(
            title: "Mute microphone",
            trailingAccessory: micShortcutPill
        )
        micToggle.isOn = MicrophoneMuteController.shared.isMuted
        micToggle.onToggle = { on in
            MicrophoneMuteController.shared.setMuted(on, showToast: false)
        }
        micMuteToggleRow = micToggle
        micCard.addRow(
            micToggle,
            isNewFeature: store.isFeatureRowNew(
                "tools.muteMic", inSectionRawValue: SettingsSection.utilities.rawValue)
        )

        let micIconRow = SettingsToggleRow(title: "Show menu bar icon when muted")
        micIconRow.isOn = tools.showMuteMicMenuBarIcon
        micIconRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.showMuteMicMenuBarIcon = on
            self.store.setToolsConfig(next)
        }
        micCard.addRow(micIconRow)

        let micOverlayRow = SettingsToggleRow(
            title: "Show corner indicator when muted",
            subtitle: "Shows a small indicator in the bottom-right corner while muted."
        )
        micOverlayRow.isOn = tools.showMuteMicOverlay
        micOverlayRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.showMuteMicOverlay = on
            self.store.setToolsConfig(next)
        }
        micCard.addRow(micOverlayRow)
        addCard(micCard, to: page)

        // 3. Finder & apps
        addSectionHeader("Finder & apps", to: page)
        let filesCard = SettingsCard()

        let finderCutRow = SettingsToggleRow(title: "Move files with ⌘X and ⌘V in Finder")
        finderCutRow.isOn = tools.finderCutPasteEnabled
        finderCutRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.finderCutPasteEnabled = on
            self.store.setToolsConfig(next)
            if on && !AccessibilityMonitor.shared.isTrusted { Permissions.ensureAccessibility() }
        }
        filesCard.addRow(
            finderCutRow,
            isNewFeature: store.isFeatureRowNew(
                "tools.finderCutPaste", inSectionRawValue: SettingsSection.utilities.rawValue)
        )

        let dmgRow = SettingsToggleRow(
            title: "One-click DMG installer",
            subtitle: "Offers to install and eject when you open an app disk image."
        )
        dmgRow.isOn = tools.dmgInstallerEnabled

        let dmgTrashRow = SettingsToggleRow(
            title: "Move DMG to Trash after installing",
            leadingIndent: 16
        )
        dmgTrashRow.isOn = tools.dmgAutoTrashAfterInstall
        dmgTrashRow.onToggle = { [weak self] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.dmgAutoTrashAfterInstall = on
            self.store.setToolsConfig(next)
        }

        dmgRow.onToggle = { [weak self, weak filesCard, weak dmgTrashRow, weak page] on in
            guard let self else { return }
            var next = self.store.toolsConfig
            next.dmgInstallerEnabled = on
            self.store.setToolsConfig(next)
            guard let filesCard, let dmgTrashRow else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                filesCard.setRow(dmgTrashRow, hidden: !on)
                page?.layoutSubtreeIfNeeded()
            }
        }

        filesCard.addRow(
            dmgRow,
            isNewFeature: store.isFeatureRowNew(
                "tools.dmgInstaller", inSectionRawValue: SettingsSection.utilities.rawValue)
        )
        filesCard.addRow(dmgTrashRow, dividerLeadingInset: 30)
        filesCard.setRow(dmgTrashRow, hidden: !tools.dmgInstallerEnabled)
        addCard(filesCard, to: page)

        // 4. Dock
        addSectionHeader("Dock", to: page)
        let dockCard = SettingsCard()
        dockCard.addRow(
            makeDockSpacerRow(),
            isNewFeature: store.isFeatureRowNew(
                "tools.dockSpacers", inSectionRawValue: SettingsSection.utilities.rawValue)
        )
        addCard(dockCard, to: page)

        refreshToolsControls()
    }

    private func makeInlineShortcutPill(
        shortcut: KeyShortcut?,
        emptyToolTip: String = "Add keyboard shortcut",
        boundToolTip: String = "Click to change shortcut. Right-click to clear.",
        onCommit: @escaping (KeyShortcut?) -> KeyShortcut?
    ) -> InlineShortcutPill {
        let pill = InlineShortcutPill(
            shortcut: shortcut,
            emptyToolTip: emptyToolTip,
            boundToolTip: boundToolTip,
            onCommit: onCommit
        )
        toolsShortcutFields.append(pill.recorder)
        return pill
    }

    private func makeDockSpacerRow() -> NSView {
        let container = NSView()
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        let textCol = NSStackView()
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 2
        let titleLbl = NSTextField(labelWithString: "Add Dock spacer")
        titleLbl.font = .systemFont(ofSize: 13)
        titleLbl.textColor = .labelColor
        let subLbl = NSTextField(
            wrappingLabelWithString: "Drag the blank tile to position it, or off the Dock to remove.")
        subLbl.font = .systemFont(ofSize: 11, weight: .regular)
        subLbl.textColor = .secondaryLabelColor
        subLbl.maximumNumberOfLines = 2
        textCol.addArrangedSubview(titleLbl)
        textCol.addArrangedSubview(subLbl)
        textCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(textCol)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        let regularBtn = SubtlePillButton(title: "Regular", symbolName: "plus", role: .neutral)
        regularBtn.onClick = { [weak self] in
            if DockSpacerController.addSpacer(small: false) {
                self?.toastView.showTransient(
                    text: "Added Dock spacer",
                    symbolName: "checkmark.circle.fill",
                    tint: .systemGreen
                )
            }
        }

        let smallBtn = SubtlePillButton(title: "Small", symbolName: "plus", role: .neutral)
        smallBtn.onClick = { [weak self] in
            if DockSpacerController.addSpacer(small: true) {
                self?.toastView.showTransient(
                    text: "Added small Dock spacer",
                    symbolName: "checkmark.circle.fill",
                    tint: .systemGreen
                )
            }
        }

        row.addArrangedSubview(regularBtn)
        row.addArrangedSubview(smallBtn)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        return container
    }

    private func refreshToolsControls() {
        keepAwakeToggleRow?.isOn = KeepAwakeController.shared.isActive
        keepAwakeSleepToggleRow?.isOn = store.toolsConfig.allowDisplaySleep
        keepAwakeClosedLidToggleRow?.isOn = KeepAwakeController.shared.isClosedLidActive
        micMuteToggleRow?.isOn = MicrophoneMuteController.shared.isMuted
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
        for field in toolsShortcutFields {
            field.cancelRecording()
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

    @objc private func resetWindowGestureConfig() {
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
            self.store.setWindowGestureConfig(WindowGestureConfig())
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

/// Native AppKit `NSTableView` list for Selected Apps using built-in `NSTableViewRowAction`
/// (native macOS two-finger swipe-left physics, spring resistance, full-swipe haptics, and collapse).
@MainActor
private final class ProtectionClientsListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let rowHeight: CGFloat = 34
    private static let emptyHeight: CGFloat = 34
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("ProtectionClientCell")

    private let onToggle: (String, Bool) -> Void
    private let onRemove: (String) -> Void

    private var clients: [ProtectionOverrideClient] = []
    private var renderedSignature = ""

    private let scrollView = PassthroughVerticalScrollView()
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(
        labelWithString: "No apps detected yet. Add an app below or grant Protection Override to an app.")
    private var heightConstraint: NSLayoutConstraint!

    init(
        onToggle: @escaping (String, Bool) -> Void,
        onRemove: @escaping (String) -> Void
    ) {
        self.onToggle = onToggle
        self.onRemove = onRemove
        super.init(frame: .zero)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Client"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = .zero
        tableView.rowHeight = Self.rowHeight
        tableView.style = .plain
        tableView.gridStyleMask = []
        tableView.usesAutomaticRowHeights = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self

        let ctxMenu = NSMenu()
        let removeItem = NSMenuItem(
            title: "Remove from List", action: #selector(removeClickedRow), keyEquivalent: "")
        removeItem.target = self
        ctxMenu.addItem(removeItem)
        tableView.menu = ctxMenu

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)

        heightConstraint = heightAnchor.constraint(equalToConstant: Self.emptyHeight)
        NSLayoutConstraint.activate([
            heightConstraint,
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(clients newClients: [ProtectionOverrideClient]) {
        let sig = newClients.map { "\($0.id):\($0.isLiveActivityHidden)" }.joined(separator: "|")
        guard sig != renderedSignature else { return }
        renderedSignature = sig
        clients = newClients

        let isEmpty = clients.isEmpty
        emptyLabel.isHidden = !isEmpty
        scrollView.isHidden = isEmpty
        heightConstraint.constant = isEmpty
            ? Self.emptyHeight
            : CGFloat(clients.count) * Self.rowHeight
        tableView.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        clients.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < clients.count else { return nil }
        let client = clients[row]
        let cell =
            (tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self)
                as? ProtectionClientCellView)
            ?? {
                let c = ProtectionClientCellView()
                c.identifier = Self.cellIdentifier
                return c
            }()

        let appPath =
            client.bundlePath
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: client.id)?.path
            ?? (client.id.hasPrefix("/") ? client.id : nil)
        let icon: NSImage
        if let appPath, FileManager.default.fileExists(atPath: appPath) {
            icon = NSWorkspace.shared.icon(forFile: appPath)
        } else {
            icon = NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
        }
        icon.size = NSSize(width: 18, height: 18)

        let clientID = client.id
        cell.configure(
            title: client.displayName,
            icon: icon,
            isLiveActivityEnabled: !client.isLiveActivityHidden,
            showTopDivider: row > 0
        ) { [weak self] showLiveActivity in
            self?.onToggle(clientID, showLiveActivity)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rv = NSTableRowView()
        rv.backgroundColor = .clear
        return rv
    }

    func tableView(
        _ tableView: NSTableView,
        rowActionsForRow row: Int,
        edge: NSTableView.RowActionEdge
    ) -> [NSTableViewRowAction] {
        guard edge == .trailing, row >= 0, row < clients.count else { return [] }
        let client = clients[row]
        let removeAction = NSTableViewRowAction(style: .destructive, title: "Remove") {
            [weak self] _, targetRow in
            guard let self else { return }
            let id = (targetRow >= 0 && targetRow < self.clients.count)
                ? self.clients[targetRow].id
                : client.id
            if targetRow >= 0 && targetRow < self.clients.count {
                self.clients.remove(at: targetRow)
                self.renderedSignature = self.clients
                    .map { "\($0.id):\($0.isLiveActivityHidden)" }.joined(separator: "|")
                self.tableView.removeRows(at: IndexSet(integer: targetRow), withAnimation: .slideUp)
                let isEmpty = self.clients.isEmpty
                self.emptyLabel.isHidden = !isEmpty
                self.scrollView.isHidden = isEmpty
                self.heightConstraint.constant = isEmpty
                    ? Self.emptyHeight
                    : CGFloat(self.clients.count) * Self.rowHeight
            }
            self.onRemove(id)
        }
        removeAction.backgroundColor = .systemRed
        return [removeAction]
    }

    @objc private func removeClickedRow() {
        let row = tableView.clickedRow
        guard row >= 0 && row < clients.count else { return }
        onRemove(clients[row].id)
    }
}

/// Forwards vertical trackpad/wheel scrolling to the outer Settings `NSScrollView` while leaving
/// horizontal two-finger swipes intact for `NSTableView`'s native `NSTableViewRowAction` engine.
@MainActor
private final class PassthroughVerticalScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if !event.hasPreciseScrollingDeltas
            || abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

@MainActor
private final class ProtectionClientCellView: NSTableCellView {
    private let divider = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let toggleSwitch = NSSwitch()
    private var onToggle: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(divider)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
        ])

        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        toggleSwitch.controlSize = .small
        toggleSwitch.target = self
        toggleSwitch.action = #selector(switchChanged)

        row.addArrangedSubview(iconView)
        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(toggleSwitch)

        NSLayoutConstraint.activate([
            divider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            divider.topAnchor.constraint(equalTo: topAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),

            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refreshDividerColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshDividerColor()
    }

    private func refreshDividerColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        divider.layer?.backgroundColor =
            (isDark
                ? NSColor.white.withAlphaComponent(0.07)
                : NSColor.black.withAlphaComponent(0.07))
            .cgColor
    }

    func configure(
        title: String,
        icon: NSImage,
        isLiveActivityEnabled: Bool,
        showTopDivider: Bool,
        onToggle: @escaping (Bool) -> Void
    ) {
        titleLabel.stringValue = title
        iconView.image = icon
        toggleSwitch.state = isLiveActivityEnabled ? .on : .off
        divider.isHidden = !showTopDivider
        self.onToggle = onToggle
    }

    @objc private func switchChanged() {
        onToggle?(toggleSwitch.state == .on)
    }
}

// MARK: - Low Battery Reminder Thresholds Row

@MainActor
private final class BatteryThresholdsRow: NSView {
    private var thresholds: [Int]
    private let onChange: ([Int]) -> Void

    private let chipsStack = NSStackView()
    private let addButton = ThresholdAddButton()

    init(
        thresholds: [Int],
        leadingIndent: CGFloat = 0,
        onChange: @escaping ([Int]) -> Void
    ) {
        self.thresholds = LowBatteryReminderEvaluator.normalizedThresholds(thresholds)
        self.onChange = onChange
        super.init(frame: .zero)

        let titleLabel = NSTextField(labelWithString: "Remind at")
        titleLabel.font = .systemFont(ofSize: leadingIndent > 0 ? 12.5 : 13)
        titleLabel.textColor = leadingIndent > 0 ? .secondaryLabelColor : .labelColor
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        chipsStack.orientation = .horizontal
        chipsStack.alignment = .centerY
        chipsStack.spacing = 6
        chipsStack.translatesAutoresizingMaskIntoConstraints = false

        addButton.onClick = { [weak self] in self?.presentAddMenu() }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [titleLabel, spacer, chipsStack, addButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14 + leadingIndent),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])

        rebuildControls()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func rebuildControls() {
        for view in chipsStack.arrangedSubviews {
            chipsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let canRemove = thresholds.count > 1
        for pct in thresholds {
            let chip = ThresholdChipButton(percent: pct, removable: canRemove) { [weak self] in
                self?.removeThreshold(pct)
            }
            chipsStack.addArrangedSubview(chip)
        }

        let available = LowBatteryReminderEvaluator.presetThresholds.filter {
            !thresholds.contains($0)
        }
        let canAdd = thresholds.count < LowBatteryReminderEvaluator.maxThresholds && !available.isEmpty
        addButton.isHidden = !canAdd
    }

    private func presentAddMenu() {
        let available = LowBatteryReminderEvaluator.presetThresholds.filter {
            !thresholds.contains($0)
        }
        guard !available.isEmpty else { return }
        let menu = NSMenu()
        for pct in available {
            let item = NSMenuItem(
                title: "\(pct)%", action: #selector(addPresetSelected(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            menu.addItem(item)
        }
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: addButton.bounds.height + 4),
            in: addButton
        )
    }

    private func removeThreshold(_ pct: Int) {
        guard thresholds.count > 1 else { return }
        thresholds = LowBatteryReminderEvaluator.normalizedThresholds(
            thresholds.filter { $0 != pct })
        rebuildControls()
        onChange(thresholds)
    }

    @objc private func addPresetSelected(_ sender: NSMenuItem) {
        guard sender.tag > 0 else { return }
        var next = thresholds
        next.append(sender.tag)
        thresholds = LowBatteryReminderEvaluator.normalizedThresholds(next)
        rebuildControls()
        onChange(thresholds)
    }
}

@MainActor
private final class ThresholdAddButton: NSView {
    var onClick: (() -> Void)?
    private var isHovered = false
    private let iconView = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        translatesAutoresizingMaskIntoConstraints = false

        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add reminder")?
            .withSymbolConfiguration(cfg)
        iconView.contentTintColor = .labelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        toolTip = "Add battery reminder"
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func refreshAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base: NSColor = isDark ? .white : .black
        layer?.backgroundColor = base.withAlphaComponent(isHovered ? 0.16 : 0.08).cgColor
        layer?.borderColor = base.withAlphaComponent(isHovered ? 0.24 : 0.12).cgColor
    }
}

@MainActor
private final class ThresholdChipButton: NSView {
    private let removable: Bool
    private let onRemove: () -> Void
    private var isHovered = false
    private let label = NSTextField(labelWithString: "")

    init(percent: Int, removable: Bool, onRemove: @escaping () -> Void) {
        self.removable = removable
        self.onRemove = onRemove
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75

        label.stringValue = removable ? "\(percent)% ×" : "\(percent)%"
        label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        if removable {
            toolTip = "Remove \(percent)% reminder"
        }
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        guard removable else { return }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        guard removable else { return }
        isHovered = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        guard removable else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onRemove()
        }
    }

    override func resetCursorRects() {
        if removable {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func refreshAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base: NSColor = isDark ? .white : .black
        let bgAlpha: CGFloat = isHovered ? 0.16 : 0.08
        let borderAlpha: CGFloat = isHovered ? 0.24 : 0.12
        layer?.backgroundColor = base.withAlphaComponent(bgAlpha).cgColor
        layer?.borderColor = base.withAlphaComponent(borderAlpha).cgColor
    }
}
