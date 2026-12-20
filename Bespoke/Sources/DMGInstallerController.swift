import AppKit
import QuartzCore

/// Event-driven one-click DMG app installer.
///
/// - Zero timers, zero polling: subscribes to `NSWorkspace.didMountNotification` ONLY when enabled.
/// - Runs `hdiutil info -plist` on-demand (~30 ms) only when a newly mounted local volume contains
///   at least one `.app` bundle, confirming it is a mounted `.dmg`/`.img` disk image.
/// - Presents a sleek Hairline Glass panel to install the `.app` into `/Applications` (safely
///   trashing any replaced version), eject the DMG, and optionally move the `.dmg` file to Trash.
@MainActor
final class DMGInstallerController {
    static let shared = DMGInstallerController()

    struct CandidateApp: Sendable {
        var name: String
        var version: String?
        var sourceURL: URL
        var existingVersion: String?
    }

    struct MountedDMGSession: Sendable {
        var volumeURL: URL
        var dmgURL: URL
        var apps: [CandidateApp]
    }

    private weak var store: SettingsStore?
    private var mountObserver: NSObjectProtocol?
    private var unmountObserver: NSObjectProtocol?
    private let workQueue = DispatchQueue(label: "com.bespoke.app.dmg-installer", qos: .utility)

    private var activePanel: DMGInstallerPanelController?
    private var activeVolumePath: String?
    private var isEnabled = false

    private init() {}

    func start(store: SettingsStore) {
        self.store = store
        apply()
    }

    func apply() {
        let shouldEnable = store?.toolsConfig.dmgInstallerEnabled == true
        guard shouldEnable != isEnabled else { return }
        isEnabled = shouldEnable
        if shouldEnable {
            installObservers()
        } else {
            removeObservers()
            dismissPanel()
        }
    }

    func stop() {
        removeObservers()
        dismissPanel()
        isEnabled = false
    }

    private func installObservers() {
        guard mountObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        mountObserver = center.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let volumeURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else {
                return
            }
            MainActor.assumeIsolated {
                self?.handleDidMount(volumeURL: volumeURL)
            }
        }
        unmountObserver = center.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let volumeURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else {
                return
            }
            MainActor.assumeIsolated {
                self?.handleDidUnmount(volumeURL: volumeURL)
            }
        }
    }

    private func removeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let obs = mountObserver { center.removeObserver(obs); mountObserver = nil }
        if let obs = unmountObserver { center.removeObserver(obs); unmountObserver = nil }
    }

    private func handleDidMount(volumeURL: URL) {
        guard isEnabled else { return }

        workQueue.async { [weak self] in
            guard let session = Self.inspectMountedVolume(volumeURL) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.present(session: session)
            }
        }
    }

    private func handleDidUnmount(volumeURL: URL) {
        guard let activeVolumePath else { return }
        if volumeURL.standardizedFileURL.path == activeVolumePath {
            activePanel?.noteVolumeUnmountedExternally()
        }
    }

    private func present(session: MountedDMGSession) {
        dismissPanel()
        activeVolumePath = session.volumeURL.standardizedFileURL.path
        let autoTrash = store?.toolsConfig.dmgAutoTrashAfterInstall ?? true
        let controller = DMGInstallerPanelController(
            session: session,
            autoTrashDMG: autoTrash,
            onDismiss: { [weak self] in
                self?.activePanel = nil
                self?.activeVolumePath = nil
            }
        )
        activePanel = controller
        controller.show()
    }

    private func dismissPanel() {
        activePanel?.closePanel()
        activePanel = nil
        activeVolumePath = nil
    }

    // MARK: - Off-Main Volume & DMG Inspection

    private nonisolated static func inspectMountedVolume(_ volumeURL: URL) -> MountedDMGSession? {
        let path = volumeURL.standardizedFileURL.path
        guard path.hasPrefix("/Volumes/") else { return nil }

        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsInternalKey]
        if let vals = try? volumeURL.resourceValues(forKeys: keys) {
            if vals.volumeIsLocal == false || vals.volumeIsInternal == true {
                return nil
            }
        }

        // Fast check: only run hdiutil if the volume's top-level directory actually contains an `.app`.
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: volumeURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let appURLs = entries.filter { url in
            url.pathExtension.lowercased() == "app"
                && ((try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true)
        }.sorted {
            $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
        }
        guard !appURLs.isEmpty else { return nil }

        guard let plistData = runHdiutilInfoPlist(),
            let mounted = DMGInspectionLogic.findBackingDMG(
                forMountPoint: path, hdiutilPlistData: plistData)
        else { return nil }

        let apps: [CandidateApp] = appURLs.map { appURL in
            let bundle = Bundle(url: appURL)
            let name =
                (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? appURL.deletingPathExtension().lastPathComponent
            let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

            let destURL = URL(fileURLWithPath: "/Applications")
                .appendingPathComponent(appURL.lastPathComponent)
            var existingVer: String? = nil
            if FileManager.default.fileExists(atPath: destURL.path) {
                existingVer =
                    (Bundle(url: destURL)?.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                    as? String) ?? "installed"
            }

            return CandidateApp(
                name: name,
                version: version,
                sourceURL: appURL,
                existingVersion: existingVer
            )
        }

        return MountedDMGSession(
            volumeURL: volumeURL,
            dmgURL: URL(fileURLWithPath: mounted.imagePath),
            apps: apps
        )
    }

    private nonisolated static func runHdiutilInfoPlist() -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["info", "-plist"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, !data.isEmpty else { return nil }
        return data
    }
}

// MARK: - Translucent One-Click DMG Installer Floating Panel

@MainActor
private final class DMGInstallerPanelController {
    private let session: DMGInstallerController.MountedDMGSession
    private var autoTrashDMG: Bool
    private let onDismiss: () -> Void

    private var selectedIndex: Int = 0
    private var isInstalling = false
    private var isCompleted = false
    private var installedAppURL: URL?
    private var autoCloseWork: DispatchWorkItem?

    private var panel: NSPanel?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private var appPicker: NSPopUpButton?
    private var primaryButton: SubtlePillButton?
    private var secondaryButton: SubtlePillButton?
    private let buttonRow = NSStackView()

    init(
        session: DMGInstallerController.MountedDMGSession,
        autoTrashDMG: Bool,
        onDismiss: @escaping () -> Void
    ) {
        self.session = session
        self.autoTrashDMG = autoTrashDMG
        self.onDismiss = onDismiss
    }

    func show() {
        let width: CGFloat = 336
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 150),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.hasShadow = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.isRestorable = false
        p.animationBehavior = .none
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let root = buildContent(width: width)
        p.contentView = root
        root.layoutSubtreeIfNeeded()
        let fit = root.fittingSize
        let size = NSSize(width: width, height: max(124, ceil(fit.height)))

        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: (visible.maxX - size.width - 18).rounded(),
            y: (visible.maxY - size.height - 18).rounded()
        )

        p.setFrame(NSRect(origin: origin, size: size), display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        self.panel = p

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
        }
    }

    func noteVolumeUnmountedExternally() {
        guard !isInstalling && !isCompleted else { return }
        closePanel()
    }

    func closePanel() {
        autoCloseWork?.cancel()
        autoCloseWork = nil
        guard let p = panel else { return }
        panel = nil
        p.orderOut(nil)
        p.contentView = nil
        onDismiss()
    }

    private func buildContent(width: CGFloat) -> NSView {
        let glass = TranslucentBackdropView(
            material: .hudWindow,
            darkTintAlpha: 0.24,
            lightTintAlpha: 0.34,
            state: .active
        )
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 15
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1
        let isDark = glass.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        glass.layer?.borderColor =
            (isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12))
            .cgColor

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 12
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(mainStack)

        // Header row: icon + title/subtitle + close x
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .top
        headerRow.spacing = 12

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44),
        ])

        let textCol = NSStackView()
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 3

        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.maximumNumberOfLines = 2
        subtitleLabel.preferredMaxLayoutWidth = width - 118

        textCol.addArrangedSubview(titleLabel)
        textCol.addArrangedSubview(subtitleLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let closeBtn = SubtlePillButton(title: "", symbolName: "xmark", role: .neutral)
        closeBtn.toolTip = "Dismiss"
        closeBtn.onClick = { [weak self] in self?.closePanel() }

        headerRow.addArrangedSubview(iconView)
        headerRow.addArrangedSubview(textCol)
        headerRow.addArrangedSubview(spacer)
        headerRow.addArrangedSubview(closeBtn)
        mainStack.addArrangedSubview(headerRow)
        headerRow.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor).isActive = true
        headerRow.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor).isActive = true

        // Multi-app picker only when DMG contains >1 .app bundle
        if session.apps.count > 1 {
            let picker = NSPopUpButton(frame: .zero, pullsDown: false)
            picker.controlSize = .small
            for app in session.apps {
                let label = app.version.map { "\(app.name) (\($0))" } ?? app.name
                picker.addItem(withTitle: label)
            }
            picker.target = self
            picker.action = #selector(appSelectionChanged(_:))
            appPicker = picker
            mainStack.addArrangedSubview(picker)
            picker.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor).isActive = true
            picker.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor).isActive = true
        }

        // Status / progress line (hidden until installing or error)
        let statusRow = NSStackView()
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        statusLabel.font = .systemFont(ofSize: 11.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        statusLabel.preferredMaxLayoutWidth = width - 48
        statusLabel.isHidden = true

        statusRow.addArrangedSubview(spinner)
        statusRow.addArrangedSubview(statusLabel)
        mainStack.addArrangedSubview(statusRow)

        // Action buttons
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8
        rebuildButtons(installed: false)
        mainStack.addArrangedSubview(buttonRow)
        buttonRow.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor).isActive = true
        buttonRow.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor).isActive = true

        NSLayoutConstraint.activate([
            glass.widthAnchor.constraint(equalToConstant: width),
            mainStack.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 16),
            mainStack.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -16),
            mainStack.topAnchor.constraint(equalTo: glass.topAnchor, constant: 14),
            mainStack.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: -14),
        ])

        refreshSelectedAppUI()
        return glass
    }

    private func rebuildButtons(installed: Bool) {
        for v in buttonRow.arrangedSubviews {
            buttonRow.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        buttonRow.addArrangedSubview(sp)

        if installed {
            let doneBtn = SubtlePillButton(title: "Done", role: .neutral)
            doneBtn.onClick = { [weak self] in self?.closePanel() }
            let openBtn = SubtlePillButton(title: "Open App", symbolName: "arrow.up.forward", role: .prominent)
            openBtn.onClick = { [weak self] in
                if let url = self?.installedAppURL {
                    NSWorkspace.shared.openApplication(
                        at: url,
                        configuration: NSWorkspace.OpenConfiguration()
                    )
                }
                self?.closePanel()
            }
            secondaryButton = doneBtn
            primaryButton = openBtn
            buttonRow.addArrangedSubview(doneBtn)
            buttonRow.addArrangedSubview(openBtn)
        } else {
            let dismissBtn = SubtlePillButton(title: "Dismiss", role: .neutral)
            dismissBtn.onClick = { [weak self] in self?.closePanel() }
            let app = session.apps[selectedIndex]
            let actionTitle = app.existingVersion != nil ? "Replace in Applications" : "Install to Applications"
            let installBtn = SubtlePillButton(title: actionTitle, symbolName: "square.and.arrow.down", role: .prominent)
            installBtn.onClick = { [weak self] in self?.beginInstall() }
            secondaryButton = dismissBtn
            primaryButton = installBtn
            buttonRow.addArrangedSubview(dismissBtn)
            buttonRow.addArrangedSubview(installBtn)
        }
    }

    private func refreshSelectedAppUI() {
        let app = session.apps[selectedIndex]
        iconView.image = NSWorkspace.shared.icon(forFile: app.sourceURL.path)
        if let ver = app.version, !ver.isEmpty {
            titleLabel.stringValue = "\(app.name) \(ver)"
        } else {
            titleLabel.stringValue = app.name
        }
        if let existing = app.existingVersion {
            let trashNote = autoTrashDMG ? " · Ejects & trashes DMG" : " · Ejects DMG"
            subtitleLabel.stringValue = "Replaces \(existing) in Applications\(trashNote)"
        } else {
            let trashNote = autoTrashDMG ? "Ejects & moves DMG to Trash" : "Ejects DMG after install"
            subtitleLabel.stringValue = trashNote
        }
    }

    @objc private func appSelectionChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0 && idx < session.apps.count else { return }
        selectedIndex = idx
        refreshSelectedAppUI()
        rebuildButtons(installed: false)
    }

    private func beginInstall() {
        guard !isInstalling && !isCompleted else { return }
        isInstalling = true
        appPicker?.isEnabled = false
        buttonRow.isHidden = true
        statusLabel.isHidden = false
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "Installing to Applications…"
        spinner.startAnimation(nil)

        let app = session.apps[selectedIndex]
        let volumeURL = session.volumeURL
        let dmgURL = session.dmgURL
        let trashDMG = autoTrashDMG

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.installApp(
                appURL: app.sourceURL,
                volumeURL: volumeURL,
                dmgURL: dmgURL,
                trashDMG: trashDMG
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isInstalling = false
                self.spinner.stopAnimation(nil)
                switch result {
                case .success(let outcome):
                    self.isCompleted = true
                    self.installedAppURL = outcome.destinationURL
                    self.statusLabel.textColor = .systemGreen
                    self.statusLabel.stringValue = outcome.summary
                    self.buttonRow.isHidden = false
                    self.rebuildButtons(installed: true)
                    self.scheduleAutoClose()

                case .failure(let err):
                    self.appPicker?.isEnabled = true
                    self.buttonRow.isHidden = false
                    self.statusLabel.textColor = .systemOrange
                    self.statusLabel.stringValue = err.localizedDescription
                }
            }
        }
    }

    private func scheduleAutoClose() {
        autoCloseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.closePanel()
        }
        autoCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(6), execute: work)
    }

    private struct InstallOutcome: Sendable {
        var destinationURL: URL
        var summary: String
    }

    private struct InstallError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private nonisolated static func installApp(
        appURL: URL,
        volumeURL: URL,
        dmgURL: URL,
        trashDMG: Bool
    ) -> Result<InstallOutcome, InstallError> {
        let fm = FileManager.default
        let appsDir = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let destURL = appsDir.appendingPathComponent(appURL.lastPathComponent)

        // Safely move any existing copy to Trash before copying the new bundle.
        if fm.fileExists(atPath: destURL.path) {
            do {
                try fm.trashItem(at: destURL, resultingItemURL: nil)
            } catch {
                return .failure(
                    InstallError(
                        message: "Could not replace existing app (\(error.localizedDescription))."))
            }
        }

        do {
            try fm.copyItem(at: appURL, to: destURL)
        } catch {
            return .failure(
                InstallError(message: "Install failed: \(error.localizedDescription)"))
        }

        // Eject the mounted DMG volume synchronously via hdiutil detach so the file lock releases
        // cleanly before moving the DMG to Trash.
        let detach = Process()
        detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        detach.arguments = ["detach", volumeURL.path, "-quiet"]
        detach.standardOutput = FileHandle.nullDevice
        detach.standardError = FileHandle.nullDevice
        try? detach.run()
        detach.waitUntilExit()

        var trashedDMG = false
        if trashDMG, fm.fileExists(atPath: dmgURL.path) {
            if (try? fm.trashItem(at: dmgURL, resultingItemURL: nil)) != nil {
                trashedDMG = true
            }
        }

        let summary =
            trashedDMG
            ? "Installed to Applications · DMG moved to Trash"
            : "Installed to Applications · DMG ejected"
        return .success(InstallOutcome(destinationURL: destURL, summary: summary))
    }
}
