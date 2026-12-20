import AppKit
import Darwin
import DiskArbitration
import IOKit
import QuartzCore

/// Event-driven one-click DMG app installer.
///
/// - Zero timers, zero polling: subscribes to `NSWorkspace.didMountNotification` ONLY when enabled.
/// - Identifies the backing `.dmg` in-process (~2 ms) via DiskArbitration + IOKit (`image-path`),
///   falling back to `hdiutil info -plist` only if needed.
/// - Shows a minimal centered Liquid Glass prompt with only **Dismiss** and **Install** (or **Replace**).
/// - Clicking **Install** closes the prompt immediately and performs a high-priority kernel `copyfile(3)`
///   to `/Applications`, then simultaneously moves the `.dmg` to Trash (~0.4 ms) and ejects the volume
///   in-process via `NSWorkspace.unmountAndEjectDevice` (~100 ms).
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
    private let workQueue = DispatchQueue(
        label: "com.bespoke.app.dmg-installer", qos: .userInteractive)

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
            dismissPanel()
        }
    }

    private func present(session: MountedDMGSession) {
        dismissPanel()
        activeVolumePath = session.volumeURL.standardizedFileURL.path
        let autoTrash = store?.toolsConfig.dmgAutoTrashAfterInstall ?? true
        let controller = DMGInstallerPanelController(
            session: session,
            onInstall: { [weak self] app in
                self?.dismissPanel()
                Self.installInBackground(
                    app: app,
                    volumeURL: session.volumeURL,
                    dmgURL: session.dmgURL,
                    trashDMG: autoTrash
                )
            },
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

    // MARK: - Fast Silent Background Install + Parallel Trash & Native Eject

    private static func installInBackground(
        app: CandidateApp,
        volumeURL: URL,
        dmgURL: URL,
        trashDMG: Bool
    ) {
        DispatchQueue.global(qos: .userInteractive).async {
            let errorMessage = performInstall(
                appURL: app.sourceURL,
                volumeURL: volumeURL,
                dmgURL: dmgURL,
                trashDMG: trashDMG
            )
            if let errorMessage {
                Task { @MainActor in
                    SystemToastHUD.shared.show(
                        text: errorMessage,
                        symbolName: "exclamationmark.triangle.fill",
                        tint: .systemOrange,
                        duration: 2.6
                    )
                }
            }
        }
    }

    private nonisolated static func performInstall(
        appURL: URL,
        volumeURL: URL,
        dmgURL: URL,
        trashDMG: Bool
    ) -> String? {
        let fm = FileManager.default
        let appsDir = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let destURL = appsDir.appendingPathComponent(appURL.lastPathComponent)

        // Safely move any existing copy to Trash before copying the new bundle.
        if fm.fileExists(atPath: destURL.path) {
            do {
                try fm.trashItem(at: destURL, resultingItemURL: nil)
            } catch {
                return "Could not replace \(appURL.deletingPathExtension().lastPathComponent)"
            }
        }

        // Fast in-process kernel copyfile(3) preserving symlinks, xattrs, and permissions.
        if !fastCopyBundle(from: appURL, to: destURL) {
            try? fm.removeItem(at: destURL)
            do {
                try fm.copyItem(at: appURL, to: destURL)
            } catch {
                return "Could not install \(appURL.deletingPathExtension().lastPathComponent)"
            }
        }

        // On APFS/POSIX, trashing the .dmg succeeds immediately (~0.4 ms) without waiting for eject.
        // Run Trash + native in-process NSWorkspace eject simultaneously so Finder closes the DMG
        // window and cleans up as fast as possible.
        if trashDMG, fm.fileExists(atPath: dmgURL.path) {
            DispatchQueue.global(qos: .userInteractive).async {
                try? FileManager.default.trashItem(at: dmgURL, resultingItemURL: nil)
            }
        }

        ejectVolumeFast(volumeURL)
        return nil
    }

    private nonisolated static func fastCopyBundle(from sourceURL: URL, to destinationURL: URL) -> Bool {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let flags = copyfile_flags_t(
            COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_CLONE
        )
        return copyfile(sourceURL.path, destinationURL.path, state, flags) == 0
    }

    private nonisolated static func ejectVolumeFast(_ volumeURL: URL) {
        // Primary: native in-process NSWorkspace eject (~100 ms; also closes Finder's DMG window).
        if (try? NSWorkspace.shared.unmountAndEjectDevice(at: volumeURL)) != nil {
            return
        }
        // Fallback: fast hdiutil detach if NSWorkspace reports busy.
        if !detachVolume(at: volumeURL.path, force: false) {
            _ = detachVolume(at: volumeURL.path, force: true)
        }
    }

    @discardableResult
    private nonisolated static func detachVolume(at path: String, force: Bool) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = force ? ["detach", path, "-force", "-quiet"] : ["detach", path, "-quiet"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: - Fast In-Process Volume & DMG Inspection (~2 ms via DiskArbitration + IOKit)

    private nonisolated static func inspectMountedVolume(_ volumeURL: URL) -> MountedDMGSession? {
        let path = volumeURL.standardizedFileURL.path
        guard path.hasPrefix("/Volumes/") else { return nil }

        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsInternalKey]
        if let vals = try? volumeURL.resourceValues(forKeys: keys) {
            if vals.volumeIsLocal == false || vals.volumeIsInternal == true {
                return nil
            }
        }

        // Fast check: only resolve backing DMG if the volume's top-level directory contains an `.app`.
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

        // Primary: in-process DiskArbitration + IOKit lookup (~2 ms, zero subprocesses).
        // Fallback: `hdiutil info -plist` only if IOKit doesn't expose `image-path`.
        let backingImagePath: String? =
            findBackingDMGPathViaIOKit(volumeURL: volumeURL)
            ?? runHdiutilInfoPlist().flatMap {
                DMGInspectionLogic.findBackingDMG(forMountPoint: path, hdiutilPlistData: $0)?.imagePath
            }
        guard let backingImagePath else { return nil }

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
            dmgURL: URL(fileURLWithPath: backingImagePath),
            apps: apps
        )
    }

    private nonisolated static func findBackingDMGPathViaIOKit(volumeURL: URL) -> String? {
        guard let session = DASessionCreate(kCFAllocatorDefault),
            let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volumeURL as CFURL)
        else { return nil }
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }

        let raw = IORegistryEntrySearchCFProperty(
            media,
            kIOServicePlane,
            "image-path" as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        )
        return DMGInspectionLogic.decodeIOKitImagePath(raw)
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

// MARK: - Centered Minimal Liquid Glass Prompt (Install or Dismiss, Then Gone)

@MainActor
private final class DMGInstallerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class DMGInstallerPanelController {
    private let session: DMGInstallerController.MountedDMGSession
    private let onInstall: (DMGInstallerController.CandidateApp) -> Void
    private let onDismiss: () -> Void

    private var selectedIndex: Int = 0
    private var panel: DMGInstallerPanel?
    private var localKeyMonitor: Any?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var appPicker: NSPopUpButton?
    private let installButton = DMGActionPillButton(title: "Install", isPrimary: true)
    private let dismissButton = DMGActionPillButton(title: "Dismiss", isPrimary: false)

    private static let cardWidth: CGFloat = 264

    init(
        session: DMGInstallerController.MountedDMGSession,
        onInstall: @escaping (DMGInstallerController.CandidateApp) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.session = session
        self.onInstall = onInstall
        self.onDismiss = onDismiss
    }

    func show() {
        let m = StatsGlassPanelShell.shadowMargin
        let content = buildContent(width: Self.cardWidth)
        let shell = StatsGlassPanelShell(contentView: content)
        shell.layoutSubtreeIfNeeded()
        let contentFit = content.fittingSize
        let glassSize = NSSize(width: Self.cardWidth, height: max(150, ceil(contentFit.height)))
        let panelSize = NSSize(width: glassSize.width + m * 2, height: glassSize.height + m * 2)

        let p = DMGInstallerPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.hasShadow = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.isRestorable = false
        p.animationBehavior = .none
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        p.contentView = shell

        // Center cleanly in the middle of the active display (cursor screen, else main).
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: (visible.midX - panelSize.width * 0.5).rounded(),
            y: (visible.midY - panelSize.height * 0.5 + 18).rounded()
        )

        p.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        p.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        self.panel = p

        installKeyMonitor()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
        }
    }

    func closePanel() {
        if let mon = localKeyMonitor {
            NSEvent.removeMonitor(mon)
            localKeyMonitor = nil
        }
        guard let p = panel else { return }
        panel = nil
        p.orderOut(nil)
        p.contentView = nil
        onDismiss()
    }

    private func installKeyMonitor() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) {
            [weak self] event in
            guard let self, self.panel != nil else { return event }
            if event.keyCode == 53 {  // Esc -> Dismiss
                self.closePanel()
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 {  // Return / Enter -> Install
                self.triggerInstall()
                return nil
            }
            return event
        }
    }

    private func buildContent(width: CGFloat) -> NSView {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .centerX
        mainStack.spacing = 6
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 56),
            iconView.heightAnchor.constraint(equalToConstant: 56),
        ])

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = StatsInk.primary
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.textColor = StatsInk.muted
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byTruncatingTail

        mainStack.addArrangedSubview(iconView)
        mainStack.setCustomSpacing(10, after: iconView)
        mainStack.addArrangedSubview(titleLabel)
        mainStack.addArrangedSubview(subtitleLabel)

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
            mainStack.setCustomSpacing(10, after: subtitleLabel)
            mainStack.addArrangedSubview(picker)
            picker.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor).isActive = true
            picker.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor).isActive = true
        }

        dismissButton.onClick = { [weak self] in self?.closePanel() }
        installButton.onClick = { [weak self] in self?.triggerInstall() }

        let buttonRow = NSStackView(views: [dismissButton, installButton])
        buttonRow.orientation = .horizontal
        buttonRow.distribution = .fillEqually
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        mainStack.setCustomSpacing(16, after: mainStack.arrangedSubviews.last ?? subtitleLabel)
        mainStack.addArrangedSubview(buttonRow)
        buttonRow.leadingAnchor.constraint(equalTo: mainStack.leadingAnchor).isActive = true
        buttonRow.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor).isActive = true

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: width),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])

        refreshSelectedAppUI()
        return root
    }

    private func refreshSelectedAppUI() {
        let app = session.apps[selectedIndex]
        iconView.image = NSWorkspace.shared.icon(forFile: app.sourceURL.path)

        let isReplace = app.existingVersion != nil
        titleLabel.stringValue = isReplace ? "Replace \(app.name)?" : "Install \(app.name)?"
        installButton.setTitle(isReplace ? "Replace" : "Install")

        if let ver = app.version, !ver.isEmpty {
            if let existing = app.existingVersion, existing != "installed" {
                subtitleLabel.stringValue = "\(ver) · replaces \(existing)"
            } else {
                subtitleLabel.stringValue = "Version \(ver)"
            }
            subtitleLabel.isHidden = false
        } else if app.existingVersion != nil {
            subtitleLabel.stringValue = "Already in Applications"
            subtitleLabel.isHidden = false
        } else {
            subtitleLabel.isHidden = true
        }
    }

    @objc private func appSelectionChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0 && idx < session.apps.count else { return }
        selectedIndex = idx
        refreshSelectedAppUI()
    }

    private func triggerInstall() {
        let app = session.apps[selectedIndex]
        onInstall(app)
    }
}

/// Crisp native-style pill button for the centered DMG prompt.
@MainActor
private final class DMGActionPillButton: NSView {
    var onClick: (() -> Void)?

    private let isPrimary: Bool
    private let label = NSTextField(labelWithString: "")
    private var isHovered = false
    private var isPressed = false
    private var tracking: NSTrackingArea?

    init(title: String, isPrimary: Bool) {
        self.isPrimary = isPrimary
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.borderWidth = isPrimary ? 0 : 1
        translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = title
        label.font = .systemFont(ofSize: 13, weight: isPrimary ? .semibold : .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setTitle(_ title: String) {
        label.stringValue = title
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

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        refresh()
        if inside { onClick?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    private func refresh() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isPrimary {
            let base = NSColor.controlAccentColor
            let alpha: CGFloat = isPressed ? 0.78 : (isHovered ? 0.92 : 1.0)
            layer?.backgroundColor = base.withAlphaComponent(alpha).cgColor
            label.textColor = .white
        } else {
            let bg = isDark
                ? NSColor.white.withAlphaComponent(isPressed ? 0.22 : (isHovered ? 0.16 : 0.10))
                : NSColor.black.withAlphaComponent(isPressed ? 0.16 : (isHovered ? 0.11 : 0.06))
            let border = isDark
                ? NSColor.white.withAlphaComponent(0.16)
                : NSColor.black.withAlphaComponent(0.12)
            layer?.backgroundColor = bg.cgColor
            layer?.borderColor = border.cgColor
            label.textColor = StatsInk.primary
        }
    }
}
