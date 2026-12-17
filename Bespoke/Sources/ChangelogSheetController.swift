import AppKit

/// Frosted-glass in-app Changelog sheet populated from GitHub Releases (with cached/bundled fallback).
@MainActor
final class ChangelogSheetController {
    private weak var hostWindow: NSWindow?
    private var sheetWindow: KeyableSheetWindow?
    private var keyMonitor: Any?
    private var clickOutsideMonitor: Any?
    private var didDismiss = false
    private let onDismiss: () -> Void

    private let listStack = NSStackView()
    private let statusLabel = NSTextField(labelWithString: "")

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    func present(over window: NSWindow) {
        self.hostWindow = window
        let sheet = KeyableSheetWindow(
            contentRect: NSRect(x: 0, y: 0, width: 496, height: 468),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        sheet.isOpaque = false
        sheet.backgroundColor = .clear
        sheet.hasShadow = true
        sheet.isReleasedWhenClosed = false
        self.sheetWindow = sheet

        buildContent(in: sheet)
        renderReleases(UpdateService.shared.releases)
        statusLabel.stringValue = "Checking GitHub Releases…"

        Task { [weak self] in
            let loadedFromNetwork = await UpdateService.shared.refreshChangelog()
            guard let self, self.sheetWindow != nil else { return }
            self.renderReleases(UpdateService.shared.releases)
            self.statusLabel.stringValue =
                loadedFromNetwork ? "Synced with GitHub Releases" : "Showing local release notes"
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.sheetWindow?.isKeyWindow == true else { return event }
            if event.keyCode == 53 { // Esc
                self.dismiss()
                return nil
            }
            return event
        }

        clickOutsideMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, let sheet = self.sheetWindow else { return event }
            if !sheet.frame.contains(NSEvent.mouseLocation) {
                self.dismiss()
                return event.window === self.hostWindow ? nil : event
            }
            return event
        }

        window.beginSheet(sheet) { [weak self] _ in
            self?.cleanup()
        }
    }

    func dismiss() {
        guard !didDismiss else { return }
        didDismiss = true
        guard let hostWindow, let sheetWindow else {
            cleanup()
            return
        }
        hostWindow.endSheet(sheetWindow)
    }

    private func cleanup() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutsideMonitor = nil
        }
        sheetWindow = nil
        onDismiss()
    }

    // MARK: - Layout

    private func buildContent(in sheet: NSWindow) {
        let root = TranslucentBackdropView(
            material: .hudWindow,
            darkTintAlpha: TranslucentBackdropView.uniformDarkTintAlpha + 0.10,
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

        // Header
        let titleLbl = NSTextField(labelWithString: "Changelog")
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = .labelColor
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let githubBtn = SubtlePillButton(
            title: "GitHub Releases", symbolName: "arrow.up.right", role: .neutral)
        githubBtn.toolTip = "Open all releases on GitHub"
        githubBtn.onClick = {
            NSWorkspace.shared.open(UpdateService.releasesPageURL)
        }

        let closeBtn = SubtlePillButton(title: "", symbolName: "xmark", role: .neutral)
        closeBtn.toolTip = "Close (Esc)"
        closeBtn.onClick = { [weak self] in self?.dismiss() }

        let headerRight = NSStackView(views: [githubBtn, closeBtn])
        headerRight.orientation = .horizontal
        headerRight.alignment = .centerY
        headerRight.spacing = 8
        headerRight.translatesAutoresizingMaskIntoConstraints = false

        // Scrollable release list
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = ChangelogFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 12
        listStack.edgeInsets = NSEdgeInsets(top: 4, left: 20, bottom: 16, right: 20)
        listStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(listStack)

        // Separate footer bar
        let footerBar = NSView()
        footerBar.wantsLayer = true
        footerBar.layer?.backgroundColor =
            (isDark ? NSColor.white.withAlphaComponent(0.03) : NSColor.black.withAlphaComponent(0.025))
            .cgColor
        footerBar.translatesAutoresizingMaskIntoConstraints = false

        let footerDivider = NSView()
        footerDivider.wantsLayer = true
        footerDivider.layer?.backgroundColor =
            (isDark ? NSColor.white.withAlphaComponent(0.09) : NSColor.black.withAlphaComponent(0.08))
            .cgColor
        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        statusLabel.textColor = .tertiaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let doneBtn = SubtlePillButton(title: "Done", role: .prominent)
        doneBtn.onClick = { [weak self] in self?.dismiss() }

        footerBar.addSubview(footerDivider)
        footerBar.addSubview(statusLabel)
        footerBar.addSubview(doneBtn)

        root.addSubview(titleLbl)
        root.addSubview(headerRight)
        root.addSubview(scroll)
        root.addSubview(footerBar)

        NSLayoutConstraint.activate([
            titleLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            titleLbl.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),

            headerRight.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            headerRight.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),

            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),

            listStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            listStack.topAnchor.constraint(equalTo: doc.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),

            footerBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footerBar.heightAnchor.constraint(equalToConstant: 52),

            footerDivider.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            footerDivider.topAnchor.constraint(equalTo: footerBar.topAnchor),
            footerDivider.heightAnchor.constraint(equalToConstant: 1),

            statusLabel.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 20),
            statusLabel.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),

            doneBtn.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -18),
            doneBtn.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
        ])
    }

    private func renderReleases(_ items: [ReleaseNote]) {
        for sub in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        let currentVer = UpdateService.shared.currentVersion
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none

        for (idx, item) in items.enumerated() {
            let card = SettingsCard()
            let content = NSView()
            content.translatesAutoresizingMaskIntoConstraints = false

            let vStack = NSStackView()
            vStack.orientation = .vertical
            vStack.alignment = .leading
            vStack.spacing = 8
            vStack.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(vStack)

            // Release header row
            let header = NSStackView()
            header.orientation = .horizontal
            header.alignment = .centerY
            header.spacing = 7
            header.translatesAutoresizingMaskIntoConstraints = false

            let versionLbl = NSTextField(labelWithString: item.title)
            versionLbl.font = .systemFont(ofSize: 13.5, weight: .semibold)
            versionLbl.textColor = .labelColor
            header.addArrangedSubview(versionLbl)

            let isInstalled = VersionComparator.normalized(item.version) == VersionComparator.normalized(currentVer)
            if idx == 0 {
                header.addArrangedSubview(makeTagPill(
                    isInstalled ? "Current" : "Latest",
                    accent: isInstalled ? .systemGreen : .controlAccentColor
                ))
            } else if isInstalled {
                header.addArrangedSubview(makeTagPill("Installed", accent: .systemGreen))
            }

            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            header.addArrangedSubview(spacer)

            if let date = item.publishedDate {
                let dateLbl = NSTextField(labelWithString: df.string(from: date))
                dateLbl.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
                dateLbl.textColor = .tertiaryLabelColor
                header.addArrangedSubview(dateLbl)
            }

            vStack.addArrangedSubview(header)
            header.leadingAnchor.constraint(equalTo: vStack.leadingAnchor).isActive = true
            header.trailingAnchor.constraint(equalTo: vStack.trailingAnchor).isActive = true

            // Formatted release notes body
            let bodyView = makeFormattedReleaseBody(item.body)
            vStack.addArrangedSubview(bodyView)
            bodyView.leadingAnchor.constraint(equalTo: vStack.leadingAnchor).isActive = true
            bodyView.trailingAnchor.constraint(equalTo: vStack.trailingAnchor).isActive = true

            NSLayoutConstraint.activate([
                vStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
                vStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
                vStack.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
                vStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            ])

            card.addRow(content)
            listStack.addArrangedSubview(card)
            card.leadingAnchor.constraint(equalTo: listStack.leadingAnchor, constant: 20).isActive = true
            card.trailingAnchor.constraint(equalTo: listStack.trailingAnchor, constant: -20).isActive = true
        }
    }

    private func makeTagPill(_ text: String, accent: NSColor) -> NSView {
        let wrap = NSView()
        wrap.wantsLayer = true
        wrap.layer?.cornerRadius = 9
        wrap.layer?.backgroundColor = accent.withAlphaComponent(0.16).cgColor
        wrap.layer?.borderWidth = 1
        wrap.layer?.borderColor = accent.withAlphaComponent(0.38).cgColor
        wrap.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(labelWithString: text)
        lbl.font = .systemFont(ofSize: 10.5, weight: .semibold)
        lbl.textColor = accent
        lbl.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(lbl)

        NSLayoutConstraint.activate([
            wrap.heightAnchor.constraint(equalToConstant: 18),
            lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 7),
            lbl.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -7),
            lbl.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
        ])
        return wrap
    }

    private func makeFormattedReleaseBody(_ markdown: String) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }

        var addedHeading = false
        for raw in lines {
            if raw.isEmpty { continue }
            if raw.hasPrefix("#") {
                let heading = raw.drop(while: { $0 == "#" || $0 == " " })
                let lbl = NSTextField(labelWithString: String(heading))
                lbl.font = .systemFont(ofSize: 12, weight: .semibold)
                lbl.textColor = .labelColor.withAlphaComponent(0.9)
                if addedHeading {
                    let gap = NSView()
                    gap.translatesAutoresizingMaskIntoConstraints = false
                    gap.heightAnchor.constraint(equalToConstant: 4).isActive = true
                    stack.addArrangedSubview(gap)
                }
                stack.addArrangedSubview(lbl)
                addedHeading = true
            } else if raw.hasPrefix("- ") || raw.hasPrefix("* ") {
                let text = cleanInlineMarkdown(String(raw.dropFirst(2)))
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .firstBaseline
                row.spacing = 6
                row.translatesAutoresizingMaskIntoConstraints = false

                let dot = NSTextField(labelWithString: "•")
                dot.font = .systemFont(ofSize: 12, weight: .semibold)
                dot.textColor = .tertiaryLabelColor
                dot.setContentHuggingPriority(.required, for: .horizontal)

                let lbl = NSTextField(wrappingLabelWithString: text)
                lbl.font = .systemFont(ofSize: 12.5, weight: .regular)
                lbl.textColor = .secondaryLabelColor
                lbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

                row.addArrangedSubview(dot)
                row.addArrangedSubview(lbl)
                stack.addArrangedSubview(row)
                row.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 2).isActive = true
                row.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
            } else {
                let lbl = NSTextField(wrappingLabelWithString: cleanInlineMarkdown(raw))
                lbl.font = .systemFont(ofSize: 12.5, weight: .regular)
                lbl.textColor = .secondaryLabelColor
                stack.addArrangedSubview(lbl)
                lbl.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
                lbl.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
            }
        }
        return stack
    }

    private func cleanInlineMarkdown(_ text: String) -> String {
        text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
    }
}

private final class ChangelogFlippedView: NSView {
    override var isFlipped: Bool { true }
}
