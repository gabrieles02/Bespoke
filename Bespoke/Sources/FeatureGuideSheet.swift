import AppKit

/// Interactive frosted-glass onboarding & feature guide sheet with live 60fps
/// procedural wireframe animations explaining what each feature does and how to trigger it.
@MainActor
final class FeatureGuideSheetController {
    struct Slide {
        var title: String
        var body: String
        var scene: WireframeScene
    }

    enum WireframeScene {
        case generalSpotlight
        case generalAccessibility
        case keyboardRemap
        case keyboardShortcuts
        case trackpadSpaces
        case trackpadEdgeSliders
        case windowsTitlebarSwipes
        case windowsGridsModifiers
        case windowsPinchCancel
        case windowsHoverFocus
        case displayExternalBrightness
        case menuBarModes
        case statsPopover
        case powerOverview
        case utilitiesOverview
    }

    private let section: SettingsSection
    private let slides: [Slide]
    private var currentIndex = 0
    private let onDismiss: () -> Void

    private weak var hostWindow: NSWindow?
    private var sheetWindow: KeyableSheetWindow?
    private nonisolated(unsafe) var keyMonitor: Any?
    private nonisolated(unsafe) var clickOutsideMonitor: Any?
    private var didDismiss = false

    private let stepBadge = NSTextField(labelWithString: "")
    private let stageView = WireframeStageView()
    private let slideTitleLabel = NSTextField(wrappingLabelWithString: "")
    private let slideBodyLabel = NSTextField(wrappingLabelWithString: "")
    private let dotsStack = NSStackView()
    private var dotViews: [NSView] = []
    private var backButton: SubtlePillButton?
    private var nextButton: SubtlePillButton?

    init(section: SettingsSection, onDismiss: @escaping () -> Void) {
        self.section = section
        self.slides = Self.slides(for: section)
        self.onDismiss = onDismiss
    }

    deinit {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = clickOutsideMonitor { NSEvent.removeMonitor(monitor) }
    }

    func present(over window: NSWindow) {
        self.hostWindow = window
        let sheetHeight: CGFloat = slides.count > 1 ? 398 : 344
        let sheet = KeyableSheetWindow(
            contentRect: NSRect(x: 0, y: 0, width: 472, height: sheetHeight),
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
        applySlide(index: 0)
        stageView.startAnimating()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.sheetWindow?.isKeyWindow == true else { return event }
            switch event.keyCode {
            case 53: // Esc
                self.dismiss()
                return nil
            case 123: // Left arrow
                if self.currentIndex > 0 { self.applySlide(index: self.currentIndex - 1) }
                return nil
            case 124: // Right arrow
                if self.currentIndex + 1 < self.slides.count {
                    self.applySlide(index: self.currentIndex + 1)
                }
                return nil
            case 36, 76: // Return / Enter
                self.advanceOrDismiss()
                return nil
            default:
                return event
            }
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
        stageView.stopAnimating()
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

    private func advanceOrDismiss() {
        if currentIndex + 1 < slides.count {
            applySlide(index: currentIndex + 1)
        } else {
            dismiss()
        }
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
        let badge = IconBadgeView(
            symbolName: section.symbolName, tint: section.badgeColor, size: 22)
        let headerTitle = NSTextField(
            labelWithString: section == .general ? "Welcome to Bespoke" : "\(section.title) Guide")
        headerTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        headerTitle.textColor = .labelColor

        let headerLeft = NSStackView(views: [badge, headerTitle])
        headerLeft.orientation = .horizontal
        headerLeft.alignment = .centerY
        headerLeft.spacing = 9
        headerLeft.translatesAutoresizingMaskIntoConstraints = false

        stepBadge.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        stepBadge.textColor = .secondaryLabelColor
        stepBadge.isHidden = slides.count <= 1

        let closeBtn = SubtlePillButton(title: "", symbolName: "xmark", role: .neutral)
        closeBtn.toolTip = "Close (Esc)"
        closeBtn.onClick = { [weak self] in self?.dismiss() }

        let headerRight = NSStackView(views: [stepBadge, closeBtn])
        headerRight.orientation = .horizontal
        headerRight.alignment = .centerY
        headerRight.spacing = 10
        headerRight.translatesAutoresizingMaskIntoConstraints = false

        // Stage
        stageView.translatesAutoresizingMaskIntoConstraints = false

        // Copy
        slideTitleLabel.font = .systemFont(ofSize: 14.5, weight: .semibold)
        slideTitleLabel.textColor = .labelColor
        slideTitleLabel.maximumNumberOfLines = 1
        slideTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        slideBodyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        slideBodyLabel.textColor = .secondaryLabelColor
        slideBodyLabel.maximumNumberOfLines = 4
        slideBodyLabel.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(headerLeft)
        root.addSubview(headerRight)
        root.addSubview(stageView)
        root.addSubview(slideTitleLabel)
        root.addSubview(slideBodyLabel)

        var constraints: [NSLayoutConstraint] = [
            headerLeft.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            headerLeft.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),

            headerRight.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            headerRight.centerYAnchor.constraint(equalTo: headerLeft.centerYAnchor),

            stageView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stageView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stageView.topAnchor.constraint(equalTo: headerLeft.bottomAnchor, constant: 14),
            stageView.heightAnchor.constraint(equalToConstant: 204),

            slideTitleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            slideTitleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            slideTitleLabel.topAnchor.constraint(equalTo: stageView.bottomAnchor, constant: 18),

            slideBodyLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            slideBodyLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            slideBodyLabel.topAnchor.constraint(equalTo: slideTitleLabel.bottomAnchor, constant: 7),
        ]

        if slides.count > 1 {
            // Separate footer bar with hairline divider for multi-step guides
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

            dotsStack.orientation = .horizontal
            dotsStack.alignment = .centerY
            dotsStack.spacing = 6
            dotsStack.translatesAutoresizingMaskIntoConstraints = false

            dotViews.removeAll()
            for idx in slides.indices {
                let dot = ClickableDotView { [weak self] in
                    self?.applySlide(index: idx)
                }
                dotViews.append(dot)
                dotsStack.addArrangedSubview(dot)
            }

            let back = SubtlePillButton(title: "Back", symbolName: "chevron.left", role: .neutral)
            back.onClick = { [weak self] in
                guard let self, self.currentIndex > 0 else { return }
                self.applySlide(index: self.currentIndex - 1)
            }
            backButton = back

            let next = SubtlePillButton(title: "Next", symbolName: nil, role: .prominent)
            next.onClick = { [weak self] in self?.advanceOrDismiss() }
            nextButton = next

            let navStack = NSStackView(views: [back, next])
            navStack.orientation = .horizontal
            navStack.alignment = .centerY
            navStack.spacing = 8
            navStack.translatesAutoresizingMaskIntoConstraints = false

            footerBar.addSubview(footerDivider)
            footerBar.addSubview(dotsStack)
            footerBar.addSubview(navStack)
            root.addSubview(footerBar)

            constraints += [
                slideBodyLabel.bottomAnchor.constraint(lessThanOrEqualTo: footerBar.topAnchor, constant: -18),
                footerBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                footerBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                footerBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                footerBar.heightAnchor.constraint(equalToConstant: 54),

                footerDivider.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
                footerDivider.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
                footerDivider.topAnchor.constraint(equalTo: footerBar.topAnchor),
                footerDivider.heightAnchor.constraint(equalToConstant: 1),

                dotsStack.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 22),
                dotsStack.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),

                navStack.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -20),
                navStack.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            ]
        } else {
            constraints.append(
                slideBodyLabel.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -18)
            )
        }

        NSLayoutConstraint.activate(constraints)
    }

    private func applySlide(index: Int) {
        guard index >= 0 && index < slides.count else { return }
        currentIndex = index
        let slide = slides[index]
        slideTitleLabel.stringValue = slide.title
        slideBodyLabel.stringValue = slide.body
        stepBadge.stringValue = "\(index + 1) / \(slides.count)"
        stageView.setScene(slide.scene, accent: section.badgeColor)

        guard slides.count > 1, let backButton else { return }
        backButton.isHidden = index == 0
        let isLast = index == slides.count - 1
        nextButton?.removeFromSuperview()
        let freshNext = SubtlePillButton(
            title: isLast ? "Done" : "Next",
            symbolName: isLast ? "checkmark" : "chevron.right",
            role: .prominent
        )
        freshNext.onClick = { [weak self] in self?.advanceOrDismiss() }
        if let navStack = backButton.superview as? NSStackView {
            navStack.addArrangedSubview(freshNext)
        }
        nextButton = freshNext

        for (i, v) in dotViews.enumerated() {
            (v as? ClickableDotView)?.setActive(i == index, accent: section.badgeColor)
        }
    }

    // MARK: - Slide Content per Section

    private static func slides(for section: SettingsSection) -> [Slide] {
        switch section {
        case .general:
            return [
                Slide(
                    title: "Runs quietly in the background",
                    body: "No Dock icon. Close this window whenever you are done and reopen settings from Spotlight or the menu bar.",
                    scene: .generalSpotlight
                ),
                Slide(
                    title: "Accessibility permission",
                    body: "Allow Bespoke in Accessibility so function row remaps, trackpad gestures, and window controls work in every app.",
                    scene: .generalAccessibility
                ),
            ]

        case .keyboard:
            return [
                Slide(
                    title: "Remap F3, F4, F5, and F6",
                    body: "Click Record next to a key and press a shortcut. Right-click a bound pill or press Delete to clear it.",
                    scene: .keyboardRemap
                ),
                Slide(
                    title: "Run Apple Shortcuts",
                    body: "Click the Shortcuts icon next to any key to run a workflow from Shortcuts.app, or replace plain ⌘Q so you do not quit apps by accident.",
                    scene: .keyboardShortcuts
                ),
            ]

        case .trackpad:
            return [
                Slide(
                    title: "Space switching speed",
                    body: "Adjust how fast three-finger and four-finger swipes move between Spaces, from Native to Instant.",
                    scene: .trackpadSpaces
                ),
                Slide(
                    title: "Edge sliders",
                    body: "Slide one finger along the left or right trackpad edge to adjust brightness or volume. Palms and typing are ignored.",
                    scene: .trackpadEdgeSliders
                ),
            ]

        case .windows:
            return [
                Slide(
                    title: "Titlebar, Dock, and Mission Control",
                    body: "Hover a window titlebar to snap, resize, or move it. Over Dock icons or Mission Control windows, use Close, Quit, Minimize, Hide, and Full Screen.",
                    scene: .windowsTitlebarSwipes
                ),
                Slide(
                    title: "Custom modifiers",
                    body: "Click + on any row to require Shift, Option, or Control for that gesture or grid. Click the preview icon to disable it.",
                    scene: .windowsGridsModifiers
                ),
                Slide(
                    title: "Cancel timeout",
                    body: "Hold your fingers still mid-gesture to abort without moving the window. Type any duration in seconds, or 0 for Off.",
                    scene: .windowsPinchCancel
                ),
                Slide(
                    title: "Focus on hover",
                    body: "Raise any window by resting your cursor on it. Set a delay in milliseconds so quick cursor moves stay put.",
                    scene: .windowsHoverFocus
                ),
            ]

        case .menuBar:
            return [
                Slide(
                    title: "Menu bar icon and controls",
                    body: "Show your battery percentage with Native or Stacked charging styles, show a small icon, or hide it completely. Manage Sound menu inputs and Protection Override below.",
                    scene: .menuBarModes
                ),
                Slide(
                    title: "Stats popover",
                    body: "Pick which hardware stats appear when you click the menu bar icon. Online ping, IP, and speed tests stay off unless you enable them.",
                    scene: .statsPopover
                ),
            ]

        case .power:
            return [
                Slide(
                    title: "Keep awake and battery reminders",
                    body: "Keep your Mac awake normally, or use Closed-Lid Awake with Touch ID and automatic lid, battery, and heat cutoffs. Set persistent low-battery alerts at any percentage.",
                    scene: .powerOverview
                ),
            ]

        case .utilities:
            return [
                Slide(
                    title: "External display brightness",
                    body: "Use your MacBook brightness keys to control whichever supported external display your cursor is on.",
                    scene: .displayExternalBrightness
                ),
                Slide(
                    title: "Cleaning, microphone, Finder, and Dock",
                    body: "Black out displays and lock input for cleaning (press Esc 5 times to unlock), mute your mic system-wide, move Finder files with ⌘X and ⌘V, or install app DMGs in one click.",
                    scene: .utilitiesOverview
                ),
            ]
        }
    }
}

// MARK: - Clickable Pagination Dot

@MainActor
private final class ClickableDotView: NSView {
    private let onClick: () -> Void
    private var widthConstraint: NSLayoutConstraint!
    private var isActiveDot = false
    private var isHovered = false
    private var accentColor: NSColor = .controlAccentColor
    private var tracking: NSTrackingArea?

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 3.5
        translatesAutoresizingMaskIntoConstraints = false
        widthConstraint = widthAnchor.constraint(equalToConstant: 7)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 7),
            widthConstraint,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setActive(_ active: Bool, accent: NSColor) {
        isActiveDot = active
        accentColor = accent
        widthConstraint.constant = active ? 18 : 7
        paint()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: -3, dy: -4),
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
        paint()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        paint()
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }

    private func paint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isActiveDot {
            layer?.backgroundColor = accentColor.cgColor
        } else if isHovered {
            layer?.backgroundColor =
                (isDark ? NSColor.white.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.38))
                .cgColor
        } else {
            layer?.backgroundColor =
                (isDark ? NSColor.white.withAlphaComponent(0.22) : NSColor.black.withAlphaComponent(0.18))
                .cgColor
        }
    }
}

// MARK: - Procedural 60fps Animated Wireframe Stage

@MainActor
private final class WireframeStageView: NSView {
    private var scene: FeatureGuideSheetController.WireframeScene = .windowsTitlebarSwipes
    private var accent: NSColor = .controlAccentColor
    private var phase: Double = 0
    private var timer: Timer?
    private var isAnimatingRequested = false
    private var occlusionObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    // Per-stage caches so 30fps wireframe playback does zero offscreen NSImage/grid churn.
    private var cachedGridImage: NSImage?
    private var cachedGridSize: NSSize = .zero
    private var cachedGridIsDark: Bool = true
    private var cachedSymbols: [String: NSImage] = [:]
    private var cachedWindowGestureIcons: [WindowGestureAction: NSImage] = [:]

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        refreshBorderColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let obs = occlusionObserver {
            NotificationCenter.default.removeObserver(obs)
            occlusionObserver = nil
        }
        if newWindow == nil {
            stopAnimating()
            return
        }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileTimer() }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            refreshBorderColor()
            reconcileTimer()
        }
    }

    func setScene(_ scene: FeatureGuideSheetController.WireframeScene, accent: NSColor) {
        self.scene = scene
        self.accent = accent
        self.phase = 0
        needsDisplay = true
    }

    func startAnimating() {
        isAnimatingRequested = true
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            pauseTimer()
            phase = 0.42
            needsDisplay = true
            return
        }
        installWorkspaceObservers()
        reconcileTimer()
    }

    func stopAnimating() {
        isAnimatingRequested = false
        pauseTimer()
        removeWorkspaceObservers()
    }

    private func installWorkspaceObservers() {
        guard sleepObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        sleepObserver = center.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pauseTimer() }
        }
        wakeObserver = center.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileTimer() }
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let obs = sleepObserver { center.removeObserver(obs); sleepObserver = nil }
        if let obs = wakeObserver { center.removeObserver(obs); wakeObserver = nil }
    }

    private func reconcileTimer() {
        guard isAnimatingRequested, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            pauseTimer()
            return
        }
        if let win = window, !win.occlusionState.contains(.visible) {
            pauseTimer()
            return
        }
        guard timer == nil else { return }
        let dt: TimeInterval = 1.0 / 30.0
        let t = Timer.scheduledTimer(withTimeInterval: dt, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.phase += dt
                self.needsDisplay = true
            }
        }
        t.tolerance = 0.004
        timer = t
    }

    private func pauseTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func refreshBorderColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.borderColor =
            (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10))
            .cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cachedGridImage = nil
        cachedSymbols.removeAll()
        refreshBorderColor()
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        // Pre-rendered recessed backdrop + blueprint dot grid (1 blit instead of 264 rect fills/frame)
        if cachedGridImage == nil || cachedGridSize != bounds.size || cachedGridIsDark != isDark {
            cachedGridSize = bounds.size
            cachedGridIsDark = isDark
            if bounds.width > 1 && bounds.height > 1 {
                cachedGridImage = NSImage(size: bounds.size, flipped: true) { rect in
                    (isDark
                        ? NSColor.black.withAlphaComponent(0.32)
                        : NSColor.black.withAlphaComponent(0.055))
                        .setFill()
                    rect.fill()
                    let dotColor = isDark
                        ? NSColor.white.withAlphaComponent(0.06)
                        : NSColor.black.withAlphaComponent(0.06)
                    dotColor.setFill()
                    let step: CGFloat = 18
                    var y: CGFloat = 12
                    while y < rect.height {
                        var x: CGFloat = 14
                        while x < rect.width {
                            NSRect(x: x, y: y, width: 1.5, height: 1.5).fill()
                            x += step
                        }
                        y += step
                    }
                    return true
                }
            }
        }
        cachedGridImage?.draw(in: bounds)

        let ink = isDark ? NSColor.white : NSColor.black
        switch scene {
        case .generalSpotlight: drawGeneralSpotlight(ink: ink)
        case .generalAccessibility: drawGeneralAccessibility(ink: ink)
        case .keyboardRemap: drawKeyboardRemap(ink: ink)
        case .keyboardShortcuts: drawKeyboardShortcuts(ink: ink)
        case .trackpadSpaces: drawTrackpadSpaces(ink: ink)
        case .trackpadEdgeSliders: drawTrackpadEdgeSliders(ink: ink)
        case .windowsTitlebarSwipes: drawWindowsTitlebarSwipes(ink: ink)
        case .windowsGridsModifiers: drawWindowsGridsModifiers(ink: ink)
        case .windowsPinchCancel: drawWindowsPinchCancel(ink: ink)
        case .windowsHoverFocus: drawWindowsHoverFocus(ink: ink)
        case .displayExternalBrightness: drawDisplayExternalBrightness(ink: ink)
        case .menuBarModes: drawMenuBarModes(ink: ink)
        case .statsPopover: drawStatsPopover(ink: ink)
        case .powerOverview: drawPowerOverview(ink: ink)
        case .utilitiesOverview: drawUtilitiesOverview(ink: ink)
        }
    }

    // MARK: - Easing & Primitives

    private func easeInOut(_ t: CGFloat) -> CGFloat {
        let x = max(0, min(1, t))
        return x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private func lerpRect(_ a: NSRect, _ b: NSRect, _ t: CGFloat) -> NSRect {
        NSRect(
            x: lerp(a.minX, b.minX, t),
            y: lerp(a.minY, b.minY, t),
            width: lerp(a.width, b.width, t),
            height: lerp(a.height, b.height, t)
        )
    }

    private func drawPill(
        _ rect: NSRect, fill: NSColor, stroke: NSColor, lineWidth: CGFloat = 1, radius: CGFloat? = nil
    ) {
        let r = radius ?? (rect.height / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = lineWidth
        path.stroke()
    }

    private func drawCenteredText(
        _ text: String, in rect: NSRect, size: CGFloat, weight: NSFont.Weight = .medium, color: NSColor
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let sz = str.size()
        str.draw(at: NSPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2))
    }

    private func drawSymbol(_ name: String, in rect: NSRect, pointSize: CGFloat, color: NSColor) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let key = "\(name)|\(Int((pointSize * 10).rounded()))|\(Int((srgb.redComponent * 255).rounded()))|\(Int((srgb.greenComponent * 255).rounded()))|\(Int((srgb.blueComponent * 255).rounded()))|\(Int((srgb.alphaComponent * 255).rounded()))"
        let tinted: NSImage
        if let hit = cachedSymbols[key] {
            tinted = hit
        } else {
            let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
            else { return }
            let rendered = NSImage(size: img.size, flipped: false) { drawRect in
                img.draw(in: drawRect)
                color.setFill()
                drawRect.fill(using: .sourceAtop)
                return true
            }
            if cachedSymbols.count > 64 { cachedSymbols.removeAll() }
            cachedSymbols[key] = rendered
            tinted = rendered
        }
        let sz = tinted.size
        let dst = NSRect(
            x: rect.midX - sz.width / 2,
            y: rect.midY - sz.height / 2,
            width: sz.width,
            height: sz.height
        )
        tinted.draw(in: dst)
    }

    private func drawMiniWindow(
        _ rect: NSRect, ink: NSColor, active: Bool, accentHighlight: Bool = false, accentStrength: CGFloat? = nil
    ) {
        let strength = accentStrength ?? (accentHighlight ? 1.0 : 0.0)
        let fill = ink.withAlphaComponent(active ? 0.11 : 0.05)
        let border = strength > 0.05
            ? accent.withAlphaComponent(0.20 + 0.72 * strength)
            : ink.withAlphaComponent(active ? 0.34 : 0.16)
        drawPill(rect, fill: fill, stroke: border, lineWidth: strength > 0.35 ? 1.5 : 1, radius: 8)

        // Titlebar separator
        let tbH: CGFloat = min(18, rect.height * 0.25)
        let sep = NSBezierPath()
        sep.move(to: NSPoint(x: rect.minX + 1, y: rect.minY + tbH))
        sep.line(to: NSPoint(x: rect.maxX - 1, y: rect.minY + tbH))
        ink.withAlphaComponent(active ? 0.16 : 0.08).setStroke()
        sep.lineWidth = 1
        sep.stroke()

        // Traffic light dots
        let colors: [NSColor] = active
            ? [.systemRed.withAlphaComponent(0.85), .systemYellow.withAlphaComponent(0.85), .systemGreen.withAlphaComponent(0.85)]
            : [ink.withAlphaComponent(0.18), ink.withAlphaComponent(0.18), ink.withAlphaComponent(0.18)]
        for (i, c) in colors.enumerated() {
            c.setFill()
            let dot = NSRect(x: rect.minX + 8 + CGFloat(i) * 8, y: rect.minY + (tbH - 5) / 2, width: 5, height: 5)
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    private func drawFingerDot(at pt: NSPoint, alpha: CGFloat = 1.0, scale: CGFloat = 1.0) {
        let outerR: CGFloat = 10 * scale
        let innerR: CGFloat = 5.5 * scale
        accent.withAlphaComponent(0.28 * alpha).setFill()
        NSBezierPath(ovalIn: NSRect(x: pt.x - outerR, y: pt.y - outerR, width: outerR * 2, height: outerR * 2)).fill()
        accent.withAlphaComponent(0.95 * alpha).setFill()
        NSBezierPath(ovalIn: NSRect(x: pt.x - innerR, y: pt.y - innerR, width: innerR * 2, height: innerR * 2)).fill()
        NSColor.white.withAlphaComponent(0.85 * alpha).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: pt.x - innerR, y: pt.y - innerR, width: innerR * 2, height: innerR * 2))
        ring.lineWidth = 1.2
        ring.stroke()
    }

    private func drawTapRipple(at pt: NSPoint, progress: CGFloat) {
        guard progress > 0 && progress < 1 else { return }
        let r = lerp(6, 20, progress)
        let a = (1.0 - progress) * 0.85
        accent.withAlphaComponent(a).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
        ring.lineWidth = 1.8 * (1.0 - progress * 0.4)
        ring.stroke()
    }

    private func drawGestureMiniTooltip(
        action: WindowGestureAction,
        centeredAt pt: NSPoint,
        alpha: CGFloat,
        cancelProgress: CGFloat? = nil
    ) {
        guard alpha > 0.02 else { return }
        let pill = NSRect(x: pt.x - 21, y: pt.y - 14, width: 42, height: 28)
        drawPill(
            pill,
            fill: NSColor.black.withAlphaComponent(0.72 * alpha),
            stroke: NSColor.white.withAlphaComponent(0.24 * alpha),
            lineWidth: 1,
            radius: 14
        )
        let icon: NSImage
        if let cached = cachedWindowGestureIcons[action] {
            icon = cached
        } else {
            let rendered = BespokeGlyphs.windowGestureIcon(
                for: action,
                size: CGSize(width: 24, height: 17),
                context: .tooltip
            )
            cachedWindowGestureIcons[action] = rendered
            icon = rendered
        }
        icon.draw(
            in: NSRect(x: pill.midX - 12, y: pill.midY - 8.5, width: 24, height: 17),
            from: .zero,
            operation: .sourceOver,
            fraction: alpha
        )
        if let p = cancelProgress, p > 0 {
            let ring = NSBezierPath(roundedRect: pill.insetBy(dx: -2, dy: -2), xRadius: 16, yRadius: 16)
            accent.withAlphaComponent(0.85 * alpha).setStroke()
            ring.lineWidth = 2
            var pattern: [CGFloat] = [max(4, (1.0 - p) * 140), 200]
            ring.setLineDash(&pattern, count: 2, phase: 0)
            ring.stroke()
        }
    }

    private func drawStageCaption(_ text: String, ink: NSColor) {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let w = ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) + 22
        let pill = NSRect(x: bounds.midX - w / 2, y: bounds.height - 28, width: w, height: 22)
        drawPill(pill, fill: ink.withAlphaComponent(0.08), stroke: ink.withAlphaComponent(0.16))
        drawCenteredText(text, in: pill, size: 11, weight: .medium, color: ink.withAlphaComponent(0.88))
    }

    private func drawCursor(at pt: NSPoint, ink: NSColor) {
        let p = NSBezierPath()
        p.move(to: pt)
        p.line(to: NSPoint(x: pt.x, y: pt.y + 13))
        p.line(to: NSPoint(x: pt.x + 3.5, y: pt.y + 10))
        p.line(to: NSPoint(x: pt.x + 8.5, y: pt.y + 10))
        p.close()
        ink.withAlphaComponent(0.92).setFill()
        p.fill()
    }

    // MARK: - Scene 1: General — Spotlight Access

    private func drawGeneralSpotlight(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 4.0)
        // Mini desktop frame
        let screen = bounds.insetBy(dx: 38, dy: 20)
        drawPill(screen, fill: ink.withAlphaComponent(0.03), stroke: ink.withAlphaComponent(0.14), radius: 10)

        // Keycap prompt ⌘ Space
        let keysAlpha: CGFloat = t < 1.1 ? 1.0 : max(0.25, 1.0 - CGFloat(t - 1.1) * 1.5)
        let keyY = screen.minY + 18
        drawPill(
            NSRect(x: bounds.midX - 58, y: keyY, width: 32, height: 22),
            fill: ink.withAlphaComponent(0.08 * keysAlpha),
            stroke: ink.withAlphaComponent(0.24 * keysAlpha),
            radius: 6
        )
        drawCenteredText("⌘", in: NSRect(x: bounds.midX - 58, y: keyY, width: 32, height: 22), size: 11, color: ink.withAlphaComponent(0.85 * keysAlpha))
        drawPill(
            NSRect(x: bounds.midX - 20, y: keyY, width: 78, height: 22),
            fill: ink.withAlphaComponent(0.08 * keysAlpha),
            stroke: ink.withAlphaComponent(0.24 * keysAlpha),
            radius: 6
        )
        drawCenteredText("Space", in: NSRect(x: bounds.midX - 20, y: keyY, width: 78, height: 22), size: 10.5, color: ink.withAlphaComponent(0.85 * keysAlpha))

        // Spotlight pill typing "Bespoke"
        let openP = easeInOut(CGFloat((t - 0.5) / 0.45))
        if openP > 0.01 {
            let word = "Bespoke"
            let chars = min(word.count, max(0, Int((t - 0.9) * 8.5)))
            let typed = String(word.prefix(chars))
            let bar = NSRect(x: bounds.midX - 110, y: screen.minY + 58, width: 220, height: 34)
            drawPill(
                bar,
                fill: ink.withAlphaComponent(0.09 * openP),
                stroke: accent.withAlphaComponent(0.65 * openP),
                lineWidth: 1.2,
                radius: 17
            )
            drawSymbol(
                "magnifyingglass",
                in: NSRect(x: bar.minX + 12, y: bar.minY, width: 18, height: bar.height),
                pointSize: 12,
                color: ink.withAlphaComponent(0.65 * openP)
            )
            let textAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: ink.withAlphaComponent(0.92 * openP),
            ]
            NSAttributedString(string: typed, attributes: textAttrs)
                .draw(at: NSPoint(x: bar.minX + 36, y: bar.minY + 9))

            if chars >= 4 {
                let resAlpha = easeInOut(CGFloat((t - 1.45) / 0.35))
                let resRect = NSRect(x: bounds.midX - 110, y: bar.maxY + 8, width: 220, height: 34)
                drawPill(
                    resRect,
                    fill: accent.withAlphaComponent(0.18 * resAlpha),
                    stroke: accent.withAlphaComponent(0.5 * resAlpha),
                    radius: 10
                )
                drawCenteredText("Bespoke  ·  Settings", in: resRect, size: 12, weight: .semibold, color: ink.withAlphaComponent(0.95 * resAlpha))
            }
        }
    }

    // MARK: - Scene 2: General — System & App Protection Override

    private func drawGeneralAccessibility(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 3.6)
        let granted = t > 1.0
        let toggleP = easeInOut(CGFloat((t - 0.85) / 0.35))

        // Center card: System & App Protection Override
        let card = NSRect(x: bounds.midX - 144, y: 24, width: 288, height: 48)
        drawPill(
            card,
            fill: ink.withAlphaComponent(0.07),
            stroke: granted ? NSColor.systemGreen.withAlphaComponent(0.6) : ink.withAlphaComponent(0.18),
            lineWidth: 1.2,
            radius: 12
        )
        drawCenteredText(
            "System & App Protection Override",
            in: NSRect(x: card.minX + 12, y: card.minY + 6, width: 204, height: 18),
            size: 11.5,
            weight: .semibold,
            color: ink.withAlphaComponent(0.92)
        )
        drawCenteredText(
            granted ? "Bespoke · Allowed" : "Bespoke · Choose Override",
            in: NSRect(x: card.minX + 12, y: card.minY + 25, width: 204, height: 15),
            size: 10,
            weight: .regular,
            color: granted ? NSColor.systemGreen.withAlphaComponent(0.9) : ink.withAlphaComponent(0.52)
        )

        // Toggle pill
        let sw = NSRect(x: card.maxX - 48, y: card.midY - 10, width: 34, height: 20)
        drawPill(
            sw,
            fill: granted ? NSColor.systemGreen.withAlphaComponent(0.85) : ink.withAlphaComponent(0.16),
            stroke: NSColor.clear
        )
        let knobX = lerp(sw.minX + 2, sw.maxX - 18, toggleP)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: knobX, y: sw.minY + 2, width: 16, height: 16)).fill()

        // Connected feature pills below
        let features = ["Keyboard", "Trackpad", "Windows", "Utilities"]
        let colors: [NSColor] = [
            SettingsSection.keyboard.badgeColor,
            SettingsSection.trackpad.badgeColor,
            SettingsSection.windows.badgeColor,
            SettingsSection.utilities.badgeColor,
        ]
        let totalW: CGFloat = 356
        let startX = bounds.midX - totalW / 2
        let pillW: CGFloat = 80
        let pillY: CGFloat = 136

        for (i, name) in features.enumerated() {
            let px = startX + CGFloat(i) * 92
            let pill = NSRect(x: px, y: pillY, width: pillW, height: 30)
            let lit = easeInOut(CGFloat((t - 1.15 - Double(i) * 0.14) / 0.3))
            let line = NSBezierPath()
            line.move(to: NSPoint(x: card.midX, y: card.maxY))
            line.line(to: NSPoint(x: pill.midX, y: pill.minY))
            (lit > 0.1 ? colors[i].withAlphaComponent(0.55 * lit) : ink.withAlphaComponent(0.12)).setStroke()
            line.lineWidth = 1.4
            line.stroke()

            drawPill(
                pill,
                fill: colors[i].withAlphaComponent(0.08 + 0.16 * lit),
                stroke: colors[i].withAlphaComponent(0.25 + 0.55 * lit),
                lineWidth: 1.2
            )
            drawCenteredText(name, in: pill, size: 11, weight: .semibold, color: ink.withAlphaComponent(0.55 + 0.40 * lit))
        }
    }

    // MARK: - Scene 3: Keyboard — Function Row Remap (F3, F4, F5, F6)

    private func drawKeyboardRemap(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 3.4)
        let press = t > 0.7 && t < 1.55
        let fireP = easeInOut(CGFloat((t - 0.85) / 0.45))

        let keys = [("F3", "Mission"), ("F4", "Spotlight"), ("F5", "Dictation"), ("F6", "DND")]
        let keyW: CGFloat = 76
        let gap: CGFloat = 10
        let totalW = CGFloat(keys.count) * keyW + CGFloat(keys.count - 1) * gap
        let startX = bounds.midX - totalW / 2
        let keyY: CGFloat = 112

        for (i, item) in keys.enumerated() {
            let isTarget = i == 0
            let dy: CGFloat = (isTarget && press) ? 3 : 0
            let rect = NSRect(x: startX + CGFloat(i) * (keyW + gap), y: keyY + dy, width: keyW, height: 50)
            drawPill(
                rect,
                fill: isTarget ? accent.withAlphaComponent(press ? 0.28 : 0.14) : ink.withAlphaComponent(0.06),
                stroke: isTarget ? accent.withAlphaComponent(press ? 0.95 : 0.55) : ink.withAlphaComponent(0.16),
                lineWidth: isTarget ? 1.5 : 1,
                radius: 10
            )
            drawCenteredText(
                item.0,
                in: NSRect(x: rect.minX, y: rect.minY + 7, width: rect.width, height: 18),
                size: 12.5,
                weight: .semibold,
                color: isTarget ? ink.withAlphaComponent(0.95) : ink.withAlphaComponent(0.68)
            )
            drawCenteredText(
                item.1,
                in: NSRect(x: rect.minX, y: rect.minY + 26, width: rect.width, height: 16),
                size: 10,
                weight: .regular,
                color: ink.withAlphaComponent(0.48)
            )
        }

        // Animated output shortcut pill rising above F4
        let f4MidX = startX + keyW / 2
        let outY = lerp(74, 40, fireP)
        let outAlpha: CGFloat = t < 2.6 ? fireP : max(0, 1.0 - CGFloat(t - 2.6) * 2.0)
        if outAlpha > 0.02 {
            let outRect = NSRect(x: f4MidX - 58, y: outY, width: 116, height: 30)
            drawPill(
                outRect,
                fill: accent.withAlphaComponent(0.22 * outAlpha),
                stroke: accent.withAlphaComponent(0.85 * outAlpha),
                lineWidth: 1.4
            )
            drawCenteredText("⌘ ⇧ P", in: outRect, size: 13, weight: .semibold, color: ink.withAlphaComponent(0.95 * outAlpha))
        }
    }

    // MARK: - Scene 4: Keyboard — Shortcuts.app

    private func drawKeyboardShortcuts(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 3.6)
        let expandP = easeInOut(CGFloat((t - 0.6) / 0.5))
        let running = t > 1.5 && t < 2.9

        // Row card preview
        let row = NSRect(x: 42, y: 74, width: bounds.width - 84, height: 58)
        drawPill(row, fill: ink.withAlphaComponent(0.06), stroke: ink.withAlphaComponent(0.14), radius: 12)
        drawCenteredText(
            "Dictation (F5)",
            in: NSRect(x: row.minX + 16, y: row.minY, width: 108, height: row.height),
            size: 12.5,
            weight: .medium,
            color: ink.withAlphaComponent(0.9)
        )

        // Trading widths: keyboard well <-> shortcuts pill
        let kbW = lerp(110, 28, expandP)
        let scW = lerp(28, 132, expandP)
        let rightEdge = row.maxX - 16
        let scRect = NSRect(x: rightEdge - scW, y: row.midY - 14, width: scW, height: 28)
        let kbRect = NSRect(x: scRect.minX - 8 - kbW, y: row.midY - 14, width: kbW, height: 28)

        drawPill(kbRect, fill: ink.withAlphaComponent(0.07), stroke: ink.withAlphaComponent(0.16))
        drawCenteredText(expandP > 0.5 ? "⌘" : "Record", in: kbRect, size: 11.5, color: ink.withAlphaComponent(0.65))

        drawPill(
            scRect,
            fill: accent.withAlphaComponent(0.12 + 0.14 * expandP),
            stroke: accent.withAlphaComponent(0.35 + 0.55 * expandP),
            lineWidth: 1.3
        )
        if expandP > 0.45 {
            drawCenteredText(
                running ? "Focus Mode" : "Focus Mode",
                in: scRect,
                size: 11.5,
                weight: .semibold,
                color: ink.withAlphaComponent(0.92)
            )
        } else {
            drawSymbol(
                "square.on.square",
                in: scRect,
                pointSize: 11,
                color: ink.withAlphaComponent(0.88)
            )
        }
    }

    // MARK: - Scene 5: Trackpad — Space Switching Speed

    private func drawTrackpadSpaces(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 3.2)
        let swipeP = easeInOut(CGFloat((t - 0.5) / 0.7))
        let backP = easeInOut(CGFloat((t - 2.0) / 0.7))
        let progress = swipeP - backP

        // Screen viewport clipping 2 spaces
        let screen = NSRect(x: 68, y: 18, width: bounds.width - 136, height: 96)
        drawPill(screen, fill: ink.withAlphaComponent(0.04), stroke: ink.withAlphaComponent(0.18), radius: 10)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: screen.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8).addClip()
        let offset = -progress * screen.width
        let s1 = NSRect(x: screen.minX + 18 + offset, y: screen.minY + 14, width: screen.width - 36, height: screen.height - 28)
        let s2 = NSRect(x: screen.minX + screen.width + 18 + offset, y: screen.minY + 14, width: screen.width - 36, height: screen.height - 28)
        let s1Active = 1.0 - progress
        let s2Active = progress
        drawMiniWindow(s1, ink: ink, active: s1Active >= 0.5, accentStrength: s1Active)
        drawCenteredText("Space 1", in: s1, size: 11, weight: .medium, color: ink.withAlphaComponent(0.45 + 0.45 * s1Active))
        drawMiniWindow(s2, ink: ink, active: s2Active >= 0.5, accentStrength: s2Active)
        drawCenteredText("Space 2", in: s2, size: 11, weight: .medium, color: ink.withAlphaComponent(0.45 + 0.45 * s2Active))
        NSGraphicsContext.restoreGraphicsState()

        // Trackpad below with 3 fingers swiping
        let pad = NSRect(x: bounds.midX - 76, y: 128, width: 152, height: 68)
        drawPill(pad, fill: ink.withAlphaComponent(0.06), stroke: ink.withAlphaComponent(0.2), radius: 10)
        let fx = lerp(pad.midX + 26, pad.midX - 26, progress)
        for dx in [-14.0, 0.0, 14.0] {
            drawFingerDot(at: NSPoint(x: fx + CGFloat(dx), y: pad.midY))
        }
    }

    // MARK: - Scene 6: Trackpad — Edge Sliders

    private func drawTrackpadEdgeSliders(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 4.4)
        let isLeft = t < 2.2
        let local = t.truncatingRemainder(dividingBy: 2.2)
        let level = easeInOut(CGFloat(local < 1.1 ? local / 1.1 : (2.2 - local) / 1.1))

        let pad = NSRect(x: bounds.midX - 116, y: 52, width: 232, height: 140)
        drawPill(pad, fill: ink.withAlphaComponent(0.05), stroke: ink.withAlphaComponent(0.20), radius: 12)

        // Left & right active strips (with top/bottom corner dead-zones)
        let stripW: CGFloat = 24
        let leftStrip = NSRect(x: pad.minX + 3, y: pad.minY + 14, width: stripW, height: pad.height - 28)
        let rightStrip = NSRect(x: pad.maxX - 3 - stripW, y: pad.minY + 14, width: stripW, height: pad.height - 28)

        drawPill(
            leftStrip,
            fill: (isLeft ? NSColor.systemOrange : ink).withAlphaComponent(isLeft ? 0.24 : 0.07),
            stroke: (isLeft ? NSColor.systemOrange : ink).withAlphaComponent(isLeft ? 0.8 : 0.16),
            radius: 8
        )
        drawPill(
            rightStrip,
            fill: (!isLeft ? accent : ink).withAlphaComponent(!isLeft ? 0.24 : 0.07),
            stroke: (!isLeft ? accent : ink).withAlphaComponent(!isLeft ? 0.8 : 0.16),
            radius: 8
        )

        // Active finger sliding vertically inside the edge strip
        let activeStrip = isLeft ? leftStrip : rightStrip
        let fy = lerp(activeStrip.maxY - 14, activeStrip.minY + 14, level)
        drawFingerDot(at: NSPoint(x: activeStrip.midX, y: fy))

        // Live pill HUD above trackpad
        let hud = NSRect(x: bounds.midX - 96, y: 14, width: 192, height: 26)
        drawPill(hud, fill: ink.withAlphaComponent(0.08), stroke: ink.withAlphaComponent(0.18))
        drawSymbol(
            isLeft ? "sun.max.fill" : "speaker.wave.2.fill",
            in: NSRect(x: hud.minX + 8, y: hud.minY, width: 22, height: hud.height),
            pointSize: 11.5,
            color: ink.withAlphaComponent(0.85)
        )
        let track = NSRect(x: hud.minX + 34, y: hud.midY - 3, width: hud.width - 48, height: 6)
        drawPill(track, fill: ink.withAlphaComponent(0.14), stroke: .clear)
        let fillRect = NSRect(x: track.minX, y: track.minY, width: max(6, track.width * level), height: track.height)
        drawPill(fillRect, fill: isLeft ? .systemOrange : accent, stroke: .clear)
    }

    // MARK: - Scene 7: Windows — Two-Finger Titlebar Swipes + Real Tooltips + Double-Tap Ripples

    private func drawWindowsTitlebarSwipes(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 6.0)
        // Keep desktop strictly above the bottom caption strip so nothing overlaps
        let screen = NSRect(x: 42, y: 12, width: bounds.width - 84, height: 152)
        drawPill(screen, fill: ink.withAlphaComponent(0.03), stroke: ink.withAlphaComponent(0.15), radius: 10)

        let inset = screen.insetBy(dx: 9, dy: 9)
        let centerRect = NSRect(x: inset.midX - 74, y: inset.midY - 38, width: 148, height: 76)
        let maxRect = inset
        let leftRect = NSRect(x: inset.minX, y: inset.minY, width: inset.width / 2 - 4, height: inset.height)

        let winRect: NSRect
        let badge: String
        let tooltipAction: WindowGestureAction
        var tooltipAlpha: CGFloat = 0
        var f1 = NSPoint(x: centerRect.midX - 9, y: centerRect.minY + 9)
        var f2 = NSPoint(x: centerRect.midX + 9, y: centerRect.minY + 9)
        var fingerScale: CGFloat = 1.0
        var fingerAlpha: CGFloat = 1.0
        var tap1Ripple: CGFloat = 0
        var tap2Ripple: CGFloat = 0

        if t < 1.9 {
            let p = easeInOut(CGFloat((t - 0.35) / 0.65))
            winRect = lerpRect(centerRect, maxRect, p)
            let dy = lerp(10, -14, p)
            f1 = NSPoint(x: winRect.midX - 9, y: winRect.minY + 9 + dy * (1 - p * 0.5))
            f2 = NSPoint(x: winRect.midX + 9, y: winRect.minY + 9 + dy * (1 - p * 0.5))
            tooltipAction = .maximize
            tooltipAlpha = t > 0.3 && t < 1.55 ? min(1, CGFloat((t - 0.3) / 0.2)) * min(1, CGFloat((1.55 - t) / 0.25)) : 0
            badge = "Swipe up  ->  Maximize"
        } else if t < 3.8 {
            let p = easeInOut(CGFloat((t - 2.25) / 0.65))
            winRect = lerpRect(maxRect, leftRect, p)
            let dx = lerp(16, -20, p)
            f1 = NSPoint(x: winRect.midX - 9 + dx * (1 - p * 0.5), y: winRect.minY + 9)
            f2 = NSPoint(x: winRect.midX + 9 + dx * (1 - p * 0.5), y: winRect.minY + 9)
            tooltipAction = .leftHalf
            tooltipAlpha = t > 2.2 && t < 3.45 ? min(1, CGFloat((t - 2.2) / 0.2)) * min(1, CGFloat((3.45 - t) / 0.25)) : 0
            badge = "Swipe left  ->  Left Half"
        } else {
            // Double-tap sequence: Tap 1 (3.9..4.15), lift (4.15..4.3), Tap 2 (4.3..4.55), restore (4.55..5.25)
            let p = easeInOut(CGFloat((t - 4.55) / 0.65))
            winRect = lerpRect(leftRect, centerRect, p)
            f1 = NSPoint(x: winRect.midX - 9, y: winRect.minY + 9)
            f2 = NSPoint(x: winRect.midX + 9, y: winRect.minY + 9)
            if t >= 3.9 && t < 4.15 {
                fingerScale = 0.78
                tap1Ripple = CGFloat((t - 3.9) / 0.38)
            } else if t >= 4.15 && t < 4.32 {
                fingerScale = 1.05
                fingerAlpha = 0.45
                tap1Ripple = CGFloat((t - 3.9) / 0.38)
            } else if t >= 4.32 && t < 4.58 {
                fingerScale = 0.78
                tap2Ripple = CGFloat((t - 4.32) / 0.42)
            } else if t >= 4.58 && t < 4.74 {
                tap2Ripple = CGFloat((t - 4.32) / 0.42)
                fingerAlpha = 0.55
            } else {
                fingerAlpha = 0.4
            }
            tooltipAction = .restoreOrCenter
            tooltipAlpha = t > 4.35 && t < 5.6 ? min(1, CGFloat((t - 4.35) / 0.18)) * min(1, CGFloat((5.6 - t) / 0.25)) : 0
            badge = "Double-tap  ->  Restore / Center"
        }

        drawMiniWindow(winRect, ink: ink, active: true, accentHighlight: true)
        drawTapRipple(at: f1, progress: tap1Ripple)
        drawTapRipple(at: f2, progress: tap1Ripple)
        drawTapRipple(at: f1, progress: tap2Ripple)
        drawTapRipple(at: f2, progress: tap2Ripple)
        drawFingerDot(at: f1, alpha: fingerAlpha, scale: fingerScale)
        drawFingerDot(at: f2, alpha: fingerAlpha, scale: fingerScale)

        let tooltipCenter = NSPoint(
            x: min(screen.maxX - 30, max(screen.minX + 30, winRect.midX)),
            y: min(screen.maxY - 22, winRect.midY + 6)
        )
        drawGestureMiniTooltip(action: tooltipAction, centeredAt: tooltipCenter, alpha: tooltipAlpha)
        drawStageCaption(badge, ink: ink)
    }

    // MARK: - Scene 8: Windows — Custom Modifiers on Any Action or Grid

    private func drawWindowsGridsModifiers(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 6.0)
        let screen = NSRect(x: 42, y: 12, width: bounds.width - 84, height: 152)
        drawPill(screen, fill: ink.withAlphaComponent(0.03), stroke: ink.withAlphaComponent(0.15), radius: 10)
        let inset = screen.insetBy(dx: 10, dy: 10)

        if t < 2.0 {
            // Example 1: Shift + Swipe up -> 80% Almost Maximize
            let p = easeInOut(CGFloat((t - 0.3) / 0.6))
            let startW = NSRect(x: inset.midX - 60, y: inset.midY - 32, width: 120, height: 64)
            let almostMax = inset.insetBy(dx: inset.width * 0.10, dy: inset.height * 0.10)
            let win = lerpRect(startW, almostMax, p)
            drawMiniWindow(win, ink: ink, active: true, accentHighlight: true)
            drawGestureMiniTooltip(
                action: .almostMaximize,
                centeredAt: NSPoint(x: win.midX, y: win.midY + 6),
                alpha: 0.95
            )
            drawStageCaption("⇧ + Swipe up  ->  80% Max", ink: ink)
        } else if t < 4.0 {
            // Example 2: Option + Swipe -> Thirds grid
            let colW = (inset.width - 12) / 3
            let activeCol = (t < 3.0) ? 0 : 1
            let actions: [WindowGestureAction] = [.leftThird, .centerThird, .rightThird]
            for col in 0..<3 {
                let cell = NSRect(
                    x: inset.minX + CGFloat(col) * (colW + 6),
                    y: inset.minY,
                    width: colW,
                    height: inset.height
                )
                let isHit = col == activeCol
                drawPill(
                    cell,
                    fill: isHit ? accent.withAlphaComponent(0.20) : ink.withAlphaComponent(0.03),
                    stroke: isHit ? accent.withAlphaComponent(0.85) : ink.withAlphaComponent(0.14),
                    lineWidth: isHit ? 1.5 : 1,
                    radius: 8
                )
                if isHit {
                    drawMiniWindow(cell.insetBy(dx: 4, dy: 4), ink: ink, active: true, accentHighlight: true)
                    drawGestureMiniTooltip(
                        action: actions[col],
                        centeredAt: NSPoint(x: cell.midX, y: cell.midY + 6),
                        alpha: 0.95
                    )
                }
            }
            drawStageCaption("⌥ + Swipe  ->  Thirds grid", ink: ink)
        } else {
            // Example 3: Control + Swipe down -> Minimize
            let p = easeInOut(CGFloat((t - 4.3) / 0.65))
            let startW = NSRect(x: inset.midX - 72, y: inset.midY - 38, width: 144, height: 76)
            let minW = NSRect(x: inset.midX - 34, y: inset.maxY - 32, width: 68, height: 28)
            let win = lerpRect(startW, minW, p)
            drawMiniWindow(win, ink: ink, active: true, accentHighlight: true)
            drawGestureMiniTooltip(
                action: .minimize,
                centeredAt: NSPoint(x: inset.midX, y: inset.minY + 36),
                alpha: 0.95
            )
            drawStageCaption("⌃ + Swipe down  ->  Minimize", ink: ink)
        }
    }

    // MARK: - Scene 9: Windows — Pinch & Cancel Timeout

    private func drawWindowsPinchCancel(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 4.8)
        let screen = NSRect(x: 42, y: 12, width: bounds.width - 84, height: 152)
        drawPill(screen, fill: ink.withAlphaComponent(0.03), stroke: ink.withAlphaComponent(0.15), radius: 10)

        if t < 2.4 {
            let p = easeInOut(CGFloat((t - 0.35) / 0.85))
            let startW = NSRect(x: bounds.midX - 84, y: 28, width: 168, height: 108)
            let endW = NSRect(x: bounds.midX - 36, y: 118, width: 72, height: 34)
            let rect = lerpRect(startW, endW, p)
            drawMiniWindow(rect, ink: ink, active: true, accentHighlight: true)

            let spread = lerp(34, 10, p)
            drawFingerDot(at: NSPoint(x: bounds.midX - spread, y: 78))
            drawFingerDot(at: NSPoint(x: bounds.midX + spread, y: 78))
            drawGestureMiniTooltip(
                action: .minimize,
                centeredAt: NSPoint(x: bounds.midX, y: 46),
                alpha: t > 0.3 && t < 1.9 ? 0.95 : 0
            )
            drawStageCaption("Pinch in  ->  Minimize", ink: ink)
        } else {
            let p = max(0, min(1, CGFloat((t - 2.65) / 1.5)))
            let win = NSRect(x: bounds.midX - 84, y: 28, width: 168, height: 108)
            drawMiniWindow(win, ink: ink, active: true, accentHighlight: false)

            drawFingerDot(at: NSPoint(x: bounds.midX - 10, y: 38), alpha: 0.85)
            drawFingerDot(at: NSPoint(x: bounds.midX + 10, y: 38), alpha: 0.85)
            drawGestureMiniTooltip(
                action: .maximize,
                centeredAt: NSPoint(x: bounds.midX, y: 88),
                alpha: p >= 0.96 ? 0.25 : 0.95,
                cancelProgress: p
            )
            drawStageCaption("Hold still  ->  Cancel timeout", ink: ink)
        }
    }

    // MARK: - Scene 10: Windows — Activate on Hover

    private func drawWindowsHoverFocus(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 3.8)
        let moveP = easeInOut(CGFloat((t - 0.3) / 0.6))
        let fillP = max(0, min(1, CGFloat((t - 1.0) / 0.85)))
        let raised = t >= 1.85

        let winA = NSRect(x: 68, y: 30, width: 186, height: 124)
        let winB = NSRect(x: 184, y: 54, width: 186, height: 124)

        if raised {
            drawMiniWindow(winA, ink: ink, active: false)
            drawMiniWindow(winB, ink: ink, active: true, accentHighlight: true)
        } else {
            drawMiniWindow(winB, ink: ink, active: false)
            drawMiniWindow(winA, ink: ink, active: true)
        }

        let cursorPt = NSPoint(x: lerp(winA.midX, winB.midX + 18, moveP), y: lerp(winA.midY, winB.midY, moveP))
        if fillP > 0 && !raised {
            let arc = NSBezierPath()
            arc.appendArc(
                withCenter: NSPoint(x: cursorPt.x + 4, y: cursorPt.y + 6),
                radius: 14,
                startAngle: -90,
                endAngle: -90 + 360 * fillP,
                clockwise: false
            )
            accent.setStroke()
            arc.lineWidth = 2.2
            arc.lineCapStyle = .round
            arc.stroke()
        }
        drawCursor(at: cursorPt, ink: ink)
    }

    // MARK: - Scene 11: Display — External DDC Brightness

    private func drawDisplayExternalBrightness(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 4.0)
        let moveP = easeInOut(CGFloat((t - 0.35) / 0.7))
        let brightP = easeInOut(CGFloat((t - 1.2) / 1.1))
        let resetP = easeInOut(CGFloat((t - 3.0) / 0.6))
        let level = max(0.25, min(1.0, 0.3 + 0.65 * (brightP - resetP)))

        // Built-in MacBook screen (left)
        let laptop = NSRect(x: 44, y: 84, width: 118, height: 78)
        drawPill(laptop, fill: ink.withAlphaComponent(0.06), stroke: ink.withAlphaComponent(0.22), radius: 8)
        drawCenteredText("Built-in", in: laptop, size: 10.5, color: ink.withAlphaComponent(0.55))

        // External display (right)
        let ext = NSRect(x: 186, y: 28, width: 204, height: 134)
        let extGlow = accent.withAlphaComponent(0.06 + 0.22 * level)
        drawPill(ext, fill: extGlow, stroke: accent.withAlphaComponent(0.35 + 0.55 * moveP), lineWidth: 1.5, radius: 10)
        drawCenteredText(
            "External Display (DDC/CI)",
            in: NSRect(x: ext.minX, y: ext.minY + 18, width: ext.width, height: 22),
            size: 11,
            weight: .medium,
            color: ink.withAlphaComponent(0.85)
        )

        // Brightness bar inside external display
        let bar = NSRect(x: ext.minX + 28, y: ext.maxY - 34, width: ext.width - 56, height: 8)
        drawPill(bar, fill: ink.withAlphaComponent(0.15), stroke: .clear)
        drawPill(NSRect(x: bar.minX, y: bar.minY, width: bar.width * level, height: bar.height), fill: accent, stroke: .clear)

        // Cursor gliding from Built-in -> External
        let cursorPt = NSPoint(x: lerp(laptop.midX, ext.midX, moveP), y: lerp(laptop.midY, ext.midY, moveP))
        drawCursor(at: cursorPt, ink: ink)

        // Brightness key pulse badge at bottom
        let key = NSRect(x: bounds.midX - 38, y: 170, width: 76, height: 24)
        let pulsing = t > 1.15 && t < 2.4
        drawPill(
            key,
            fill: pulsing ? accent.withAlphaComponent(0.26) : ink.withAlphaComponent(0.07),
            stroke: pulsing ? accent : ink.withAlphaComponent(0.18)
        )
        drawSymbol(
            "sun.max.fill",
            in: NSRect(x: key.minX + 12, y: key.minY, width: 16, height: key.height),
            pointSize: 10.5,
            color: ink.withAlphaComponent(0.9)
        )
        drawCenteredText(
            "F2",
            in: NSRect(x: key.minX + 30, y: key.minY, width: 32, height: key.height),
            size: 11,
            weight: .semibold,
            color: ink.withAlphaComponent(0.9)
        )
    }

    // MARK: - Scene 12: Menu Bar — Modes

    private func drawMenuBarModes(ink: NSColor) {
        let t = phase.truncatingRemainder(dividingBy: 4.5)
        let modeIdx = Int(t / 1.5) % 3

        let bar = NSRect(x: 28, y: 42, width: bounds.width - 56, height: 34)
        drawPill(bar, fill: ink.withAlphaComponent(0.08), stroke: ink.withAlphaComponent(0.18), radius: 10)

        // Left Apple-style placeholder dots
        for i in 0..<3 {
            let dot = NSRect(x: bar.minX + 16 + CGFloat(i) * 28, y: bar.midY - 3, width: 18, height: 6)
            drawPill(dot, fill: ink.withAlphaComponent(0.16), stroke: .clear)
        }

        // Right Bespoke menu item morphing across the 3 modes
        let itemText = ["84%  1h 12m", "◈", "Hidden"][modeIdx]
        let itemW: CGFloat = [92, 32, 66][modeIdx]
        let itemRect = NSRect(x: bar.maxX - 16 - itemW, y: bar.midY - 11, width: itemW, height: 22)
        drawPill(
            itemRect,
            fill: modeIdx == 2 ? ink.withAlphaComponent(0.04) : accent.withAlphaComponent(0.24),
            stroke: modeIdx == 2 ? ink.withAlphaComponent(0.16) : accent.withAlphaComponent(0.85)
        )
        drawCenteredText(
            itemText, in: itemRect, size: 11, weight: .semibold,
            color: modeIdx == 2 ? ink.withAlphaComponent(0.45) : ink.withAlphaComponent(0.95)
        )

        // 3 mode pills underneath
        let labels = ["Battery", "Icon", "Hidden"]
        let pillW: CGFloat = 96
        let startX = bounds.midX - (pillW * 3 + 20) / 2
        for (i, title) in labels.enumerated() {
            let r = NSRect(x: startX + CGFloat(i) * (pillW + 10), y: 122, width: pillW, height: 32)
            let active = i == modeIdx
            drawPill(
                r,
                fill: active ? accent.withAlphaComponent(0.20) : ink.withAlphaComponent(0.05),
                stroke: active ? accent.withAlphaComponent(0.85) : ink.withAlphaComponent(0.14)
            )
            drawCenteredText(title, in: r, size: 12, weight: .medium, color: ink.withAlphaComponent(active ? 0.95 : 0.55))
        }
    }

    // MARK: - Scene 13: Stats — Live Telemetry Popover

    private func drawStatsPopover(ink: NSColor) {
        let pop = NSRect(x: bounds.midX - 118, y: 16, width: 236, height: 180)
        drawPill(pop, fill: ink.withAlphaComponent(0.07), stroke: ink.withAlphaComponent(0.20), radius: 12)

        // CPU sparkline card
        let cpuBox = NSRect(x: pop.minX + 12, y: pop.minY + 12, width: pop.width - 24, height: 68)
        drawPill(cpuBox, fill: ink.withAlphaComponent(0.05), stroke: ink.withAlphaComponent(0.12), radius: 8)
        drawCenteredText(
            "CPU",
            in: NSRect(x: cpuBox.minX + 8, y: cpuBox.minY + 4, width: 32, height: 16),
            size: 10,
            weight: .semibold,
            color: accent
        )

        let path = NSBezierPath()
        let pts = 24
        for i in 0..<pts {
            let x = cpuBox.minX + 10 + CGFloat(i) / CGFloat(pts - 1) * (cpuBox.width - 20)
            let wave = sin(phase * 2.4 + Double(i) * 0.45) * 0.35 + sin(phase * 1.1 + Double(i) * 0.9) * 0.2
            let y = cpuBox.maxY - 14 - CGFloat(0.45 + wave) * 28
            if i == 0 { path.move(to: NSPoint(x: x, y: y)) } else { path.line(to: NSPoint(x: x, y: y)) }
        }
        accent.setStroke()
        path.lineWidth = 1.8
        path.stroke()

        // Memory + Battery side-by-side cards
        let halfW = (pop.width - 32) / 2
        let memBox = NSRect(x: pop.minX + 12, y: cpuBox.maxY + 10, width: halfW, height: 78)
        let batBox = NSRect(x: memBox.maxX + 8, y: cpuBox.maxY + 10, width: halfW, height: 78)
        drawPill(memBox, fill: ink.withAlphaComponent(0.05), stroke: ink.withAlphaComponent(0.12), radius: 8)
        drawPill(batBox, fill: ink.withAlphaComponent(0.05), stroke: ink.withAlphaComponent(0.12), radius: 8)

        drawCenteredText("Memory", in: NSRect(x: memBox.minX, y: memBox.minY + 8, width: memBox.width, height: 16), size: 10, color: ink.withAlphaComponent(0.65))
        let memLevel = CGFloat(0.62 + 0.08 * sin(phase * 1.6))
        let memBar = NSRect(x: memBox.minX + 12, y: memBox.midY + 8, width: memBox.width - 24, height: 7)
        drawPill(memBar, fill: ink.withAlphaComponent(0.14), stroke: .clear)
        drawPill(NSRect(x: memBar.minX, y: memBar.minY, width: memBar.width * memLevel, height: memBar.height), fill: .systemPurple, stroke: .clear)

        drawCenteredText("Battery", in: NSRect(x: batBox.minX, y: batBox.minY + 8, width: batBox.width, height: 16), size: 10, color: ink.withAlphaComponent(0.65))
        drawCenteredText("84% · 7.4W", in: NSRect(x: batBox.minX, y: batBox.midY + 2, width: batBox.width, height: 18), size: 11.5, weight: .semibold, color: .systemGreen)
    }

    // MARK: - Scene 14: Power Overview

    private func drawPowerOverview(ink: NSColor) {
        drawThreeFeatureCards(
            ink: ink,
            items: [
                ("cup.and.saucer.fill", "Keep Awake", "Prevent sleep"),
                ("laptopcomputer", "Closed-Lid", "Touch ID + cutoffs"),
                ("battery.25percent", "Low Battery", "Persistent alerts"),
            ]
        )
    }

    // MARK: - Scene 15: Utilities Overview

    private func drawUtilitiesOverview(ink: NSColor) {
        drawThreeFeatureCards(
            ink: ink,
            items: [
                ("lock.display", "Cleaning Mode", "Esc ×5 unlocks"),
                ("mic.slash.fill", "Mute Mic", "System-wide"),
                ("folder.fill", "Finder & DMG", "⌘X/⌘V · 1-click"),
            ]
        )
    }

    private func drawThreeFeatureCards(
        ink: NSColor,
        items: [(symbol: String, title: String, subtitle: String)]
    ) {
        let t = phase.truncatingRemainder(dividingBy: 4.5)
        let activeIdx = Int(t / 1.5) % max(1, items.count)
        let cardW: CGFloat = 114
        let cardH: CGFloat = 118
        let gap: CGFloat = 14
        let startX = bounds.midX - (cardW * 3 + gap * 2) * 0.5
        let y = bounds.midY - cardH * 0.5

        for (i, item) in items.enumerated() {
            let active = (i == activeIdx)
            let rect = NSRect(x: startX + CGFloat(i) * (cardW + gap), y: y, width: cardW, height: cardH)
            drawPill(
                rect,
                fill: active ? accent.withAlphaComponent(0.18) : ink.withAlphaComponent(0.05),
                stroke: active ? accent.withAlphaComponent(0.85) : ink.withAlphaComponent(0.14),
                radius: 12
            )
            drawSymbol(
                item.symbol,
                in: NSRect(x: rect.midX - 18, y: rect.minY + 22, width: 36, height: 32),
                pointSize: 22,
                color: active ? accent : ink.withAlphaComponent(0.55)
            )
            drawCenteredText(
                item.title,
                in: NSRect(x: rect.minX + 6, y: rect.minY + 64, width: rect.width - 12, height: 18),
                size: 11.5,
                weight: .semibold,
                color: ink.withAlphaComponent(active ? 0.95 : 0.72)
            )
            drawCenteredText(
                item.subtitle,
                in: NSRect(x: rect.minX + 6, y: rect.minY + 84, width: rect.width - 12, height: 16),
                size: 10,
                weight: .regular,
                color: ink.withAlphaComponent(active ? 0.72 : 0.45)
            )
        }
    }
}
