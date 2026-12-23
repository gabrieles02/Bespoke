import AppKit
import CoreText

/// Owns Bespoke's compact single menu bar status item (Battery pill / paused `||` / charging time,
/// or minimal Bespoke icon, or hidden) and toggles the unified translucent System Stats
/// dashboard panel + left-side hover flyout sub-panel on left-click.
/// Right-clicking the menu bar item opens Bespoke Settings directly.
@MainActor
final class MenuBarStatsController: NSObject {
    private let store: SettingsStore
    private let onOpenSettings: () -> Void

    private var statusItem: NSStatusItem?

    // Lazily allocated ONLY while the Stats dashboard is open, then fully released on close
    // so zero NSGlassEffectView / CoreAnimation / GPU backing stores sit in background RAM.
    private var dashboardPanel: NSPanel?
    private var dashboardShell: StatsGlassPanelShell?
    private var dashboardVC: StatsPopoverViewController?
    private var flyout: StatsFlyoutPanel?

    private var isOpen = false
    private var globalEventMonitor: Any?
    private var localKeyMonitor: Any?
    private var flyoutCloseWork: DispatchWorkItem?
    private var isMouseInsideFlyout = false
    private var hoveredSection: StatsFlyoutSection?
    private var lastRenderKey: StatusItemRenderKey?
    private var calculatingPulseTimer: Timer?
    private var calculatingPulsePhase: Int = 0

    private struct StatusItemRenderKey: Equatable {
        var mode: MenuBarIconMode
        var isPresent: Bool
        var percent: Int
        var externalConnected: Bool
        var isCharging: Bool
        var isChargingPaused: Bool
        var isLowPowerMode: Bool
        var shortTimeToFull: String?
        var formattedRemaining: String?
        var showChargingTimeInBar: Bool
        var pulsePhase: Int
    }

    init(store: SettingsStore, onOpenSettings: @escaping () -> Void) {
        self.store = store
        self.onOpenSettings = onOpenSettings
        super.init()

        store.onStatsChange = { [weak self] in self?.apply() }

        let telemetry = SystemTelemetry.shared
        telemetry.onBatteryUpdate = { [weak self] battery in
            self?.renderStatusItem(battery: battery)
        }
        telemetry.onFullUpdate = { [weak self] snapshot in
            guard let self, self.isOpen else { return }
            self.dashboardVC?.update(with: snapshot)
            self.flyout?.update(snapshot: snapshot)
        }

        telemetry.start(config: store.statsConfig)
        apply(syncTelemetry: false)
    }

    func apply(syncTelemetry: Bool = true) {
        let config = store.statsConfig
        if syncTelemetry {
            SystemTelemetry.shared.updateConfig(config)
        }
        dashboardVC?.applyConfig(config)
        flyout?.applyConfig(config)

        if config.menuBarMode == .hidden {
            stopCalculatingPulse()
            closeDashboard()
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
                self.lastRenderKey = nil
            }
            return
        }

        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.target = self
                button.action = #selector(statusItemClicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            statusItem = item
            lastRenderKey = nil
        }
        renderStatusItem(battery: SystemTelemetry.shared.latest.battery)
    }

    func stop() {
        stopCalculatingPulse()
        closeDashboard()
        SystemTelemetry.shared.stop()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
            self.lastRenderKey = nil
        }
    }

    private func ensureDashboardBuilt() {
        guard dashboardPanel == nil else { return }
        let vc = StatsPopoverViewController()
        let fly = StatsFlyoutPanel()

        let m = StatsGlassPanelShell.shadowMargin
        let panel = NSPanel(
            contentRect: NSRect(
                x: 0, y: 0,
                width: StatsPopoverViewController.panelWidth + m * 2,
                height: 420 + m * 2),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let shell = StatsGlassPanelShell(contentView: vc.view)
        panel.contentView = shell

        vc.onOpenSettings = { [weak self] in
            self?.closeDashboard()
            self?.onOpenSettings()
        }
        vc.onStartCleaningMode = { [weak self] in
            self?.closeDashboard()
            DispatchQueue.main.async {
                CleaningModeController.shared.activate()
            }
        }
        vc.onRequestClosedLidAwake = { [weak self] in
            self?.closeDashboard()
            DispatchQueue.main.async {
                KeepAwakeController.shared.requestClosedLidActivation(showToast: true)
            }
        }
        vc.onSizeChanged = { [weak self] in
            guard let self, self.isOpen else { return }
            self.repositionDashboard(animate: false)
        }
        vc.onSectionHoverEntered = { [weak self] section, sectionView in
            self?.handleSectionHoverEntered(section, sectionView: sectionView)
        }
        vc.onSectionHoverExited = { [weak self] section in
            self?.handleSectionHoverExited(section)
        }

        fly.onMouseEntered = { [weak self] in
            self?.isMouseInsideFlyout = true
            self?.flyoutCloseWork?.cancel()
            self?.flyoutCloseWork = nil
        }
        fly.onMouseExited = { [weak self] in
            self?.isMouseInsideFlyout = false
            self?.scheduleFlyoutDismiss()
        }

        self.dashboardVC = vc
        self.dashboardShell = shell
        self.dashboardPanel = panel
        self.flyout = fly
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick =
            event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) == true)
        if isRightClick {
            closeDashboard()
            onOpenSettings()
            return
        }
        if isOpen {
            closeDashboard()
        } else {
            openDashboard()
        }
    }

    private func openDashboard() {
        ensureDashboardBuilt()
        guard let panel = dashboardPanel, let vc = dashboardVC else { return }

        isOpen = true
        hoveredSection = nil
        isMouseInsideFlyout = false
        vc.setActiveHoverSection(nil)
        vc.applyConfig(store.statsConfig)
        flyout?.applyConfig(store.statsConfig)
        vc.update(with: SystemTelemetry.shared.latest)
        SystemTelemetry.shared.setPopoverOpen(true)

        repositionDashboard(animate: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.13
            panel.animator().alphaValue = 1
        }
        installDismissMonitors()
    }

    private func closeDashboard() {
        guard isOpen || dashboardPanel != nil || flyout != nil else { return }
        isOpen = false
        hoveredSection = nil
        isMouseInsideFlyout = false
        flyoutCloseWork?.cancel()
        flyoutCloseWork = nil
        dashboardVC?.setActiveHoverSection(nil)
        flyout?.hide()
        dashboardPanel?.orderOut(nil)
        NetworkSpeedTester.shared.cancel()
        SystemTelemetry.shared.setActiveFlyout(needsProcesses: false, needsDiskProcesses: false)
        SystemTelemetry.shared.setPopoverOpen(false)
        removeDismissMonitors()

        // Release glass panels, view hierarchies, and cached process icons so background RSS stays minimal.
        dashboardVC?.tearDownQuickToolObservers()
        ProcessIconCache.clear()
        flyout = nil
        dashboardPanel?.contentView = nil
        dashboardPanel = nil
        dashboardShell = nil
        dashboardVC = nil
    }

    private func repositionDashboard(animate: Bool) {
        guard let button = statusItem?.button,
            let btnWin = button.window,
            let panel = dashboardPanel,
            let shell = dashboardShell,
            let vc = dashboardVC
        else { return }
        shell.layoutSubtreeIfNeeded()
        let m = StatsGlassPanelShell.shadowMargin
        let fitting = vc.view.fittingSize
        let glassW = StatsPopoverViewController.panelWidth
        let glassH = max(120, ceil(fitting.height))

        let btnRectInWin = button.convert(button.bounds, to: nil)
        let btnRectOnScreen = btnWin.convertToScreen(btnRectInWin)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(btnRectOnScreen.origin) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var glassX = btnRectOnScreen.midX - glassW * 0.5
        glassX = max(visible.minX + 8, min(glassX, visible.maxX - glassW - 8))
        let glassY = max(visible.minY + 8, btnRectOnScreen.minY - glassH - 6)

        panel.setFrame(
            NSRect(
                x: (glassX - m).rounded(),
                y: (glassY - m).rounded(),
                width: glassW + m * 2,
                height: glassH + m * 2
            ),
            display: true,
            animate: animate
        )
    }

    // MARK: - Hover Flyout Coordination

    private func handleSectionHoverEntered(_ section: StatsFlyoutSection, sectionView: NSView) {
        guard isOpen, let panel = dashboardPanel, let vc = dashboardVC, let fly = flyout else {
            return
        }
        flyoutCloseWork?.cancel()
        flyoutCloseWork = nil
        hoveredSection = section
        vc.setActiveHoverSection(section)

        let needsProcs = (section == .cpu || section == .memory || section == .disk)
        SystemTelemetry.shared.setActiveFlyout(
            needsProcesses: needsProcs, needsDiskProcesses: section == .disk)

        let rectInWin = sectionView.convert(sectionView.bounds, to: nil)
        let rectOnScreen = panel.convertToScreen(rectInWin)
        let glassFrame = panel.frame.insetBy(
            dx: StatsGlassPanelShell.shadowMargin,
            dy: StatsGlassPanelShell.shadowMargin)
        fly.show(
            section: section,
            snapshot: SystemTelemetry.shared.latest,
            anchorScreenRect: rectOnScreen,
            mainPanelFrame: glassFrame
        )
    }

    private func handleSectionHoverExited(_ section: StatsFlyoutSection) {
        guard hoveredSection == section else { return }
        hoveredSection = nil
        scheduleFlyoutDismiss()
    }

    private func scheduleFlyoutDismiss() {
        flyoutCloseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let mouse = NSEvent.mouseLocation
            if self.hoveredSection != nil || self.isMouseInsideFlyout
                || (self.flyout?.contains(screenPoint: mouse) == true)
            {
                return
            }
            self.dashboardVC?.setActiveHoverSection(nil)
            self.flyout?.hide()
            SystemTelemetry.shared.setActiveFlyout(needsProcesses: false, needsDiskProcesses: false)
        }
        flyoutCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    // MARK: - Dismiss Monitors (Outside Click + Escape)

    private func installDismissMonitors() {
        if globalEventMonitor == nil {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isOpen else { return }
                    let mouse = NSEvent.mouseLocation
                    if (self.dashboardPanel?.frame.contains(mouse) == true)
                        || (self.flyout?.contains(screenPoint: mouse) == true)
                    {
                        return
                    }
                    if let btn = self.statusItem?.button, let btnWin = btn.window {
                        let btnRect = btnWin.convertToScreen(btn.convert(btn.bounds, to: nil))
                        if btnRect.contains(mouse) { return }
                    }
                    self.closeDashboard()
                }
            }
        }
        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) {
                [weak self] event in
                if event.keyCode == 53 {  // Escape
                    self?.closeDashboard()
                    return nil
                }
                return event
            }
        }
    }

    private func removeDismissMonitors() {
        if let mon = globalEventMonitor {
            NSEvent.removeMonitor(mon)
            globalEventMonitor = nil
        }
        if let mon = localKeyMonitor {
            NSEvent.removeMonitor(mon)
            localKeyMonitor = nil
        }
    }

    // MARK: - Menu Bar Battery / Icon Renderer (Deduplicated to Avoid Redundant CG/WindowServer Churn)

    private func startCalculatingPulseIfNeeded() {
        guard calculatingPulseTimer == nil else { return }
        calculatingPulsePhase = 0
        let timer = Timer(timeInterval: 0.28, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.calculatingPulsePhase = (self.calculatingPulsePhase + 1) % 6
                self.renderStatusItem(battery: SystemTelemetry.shared.latest.battery)
            }
        }
        timer.tolerance = 0.06
        RunLoop.main.add(timer, forMode: .common)
        calculatingPulseTimer = timer
    }

    private func stopCalculatingPulse() {
        calculatingPulseTimer?.invalidate()
        calculatingPulseTimer = nil
        calculatingPulsePhase = 0
    }

    private func renderStatusItem(battery: BatterySnapshot) {
        guard let button = statusItem?.button else { return }
        let config = store.statsConfig
        if config.menuBarMode == .hidden {
            stopCalculatingPulse()
            return
        }

        let isCalculatingStacked =
            config.menuBarMode == .battery
            && battery.isPresent
            && battery.isCharging
            && !battery.isChargingPaused
            && config.showChargingTimeInBar
            && battery.shortTimeToFull == nil

        if isCalculatingStacked {
            startCalculatingPulseIfNeeded()
        } else {
            stopCalculatingPulse()
        }

        let key = StatusItemRenderKey(
            mode: config.menuBarMode,
            isPresent: battery.isPresent,
            percent: battery.percent,
            externalConnected: battery.externalConnected,
            isCharging: battery.isCharging,
            isChargingPaused: battery.isChargingPaused,
            isLowPowerMode: battery.isLowPowerMode,
            shortTimeToFull: config.showChargingTimeInBar ? battery.shortTimeToFull : nil,
            formattedRemaining: battery.formattedRemaining,
            showChargingTimeInBar: config.showChargingTimeInBar,
            pulsePhase: isCalculatingStacked ? calculatingPulsePhase : 0
        )
        guard key != lastRenderKey else { return }
        lastRenderKey = key

        switch config.menuBarMode {
        case .hidden:
            return
        case .appIcon:
            button.image = BespokeGlyphs.appIconTemplate(size: 18)
            button.title = ""
            button.toolTip = "Bespoke"
            return
        case .battery:
            button.title = ""
            let lpm = battery.isLowPowerMode
            let lpmSuffix = lpm ? " · Low Power Mode" : ""
            if !battery.isPresent {
                let img = NSImage(
                    systemSymbolName: "bolt.fill", accessibilityDescription: "AC Power")
                img?.isTemplate = true
                button.image = img
                button.toolTip = "AC Power\(lpmSuffix)"
                return
            }
            if config.showChargingTimeInBar && battery.isChargingPaused {
                button.image = BatteryBarGlyph.pausedStacked(
                    percent: battery.percent, lowPowerMode: lpm)
                button.toolTip = "Charging paused (\(battery.percent)%)\(lpmSuffix)"
            } else if config.showChargingTimeInBar && battery.isCharging {
                button.image = BatteryBarGlyph.chargingStacked(
                    percent: battery.percent,
                    timeToFull: battery.shortTimeToFull,
                    lowPowerMode: lpm,
                    pulsePhase: calculatingPulsePhase)
                let rem = battery.formattedRemaining ?? "Calculating…"
                button.toolTip = "Charging \(battery.percent)% (\(rem))\(lpmSuffix)"
            } else {
                let showBolt = battery.isCharging || battery.externalConnected
                button.image = BatteryBarGlyph.filledPill(
                    percent: battery.percent,
                    chargingBolt: showBolt,
                    lowPowerMode: lpm)
                if battery.isCharging {
                    let rem = battery.formattedRemaining ?? "Calculating…"
                    button.toolTip = "Charging \(battery.percent)% (\(rem))\(lpmSuffix)"
                } else if battery.isChargingPaused {
                    button.toolTip = "Charging paused (\(battery.percent)%)\(lpmSuffix)"
                } else if battery.externalConnected {
                    button.toolTip = "Fully Charged (\(battery.percent)%)\(lpmSuffix)"
                } else {
                    button.toolTip = "Battery \(battery.percent)%\(lpmSuffix)"
                }
            }
        }
    }
}

/// Pure CoreGraphics menu bar battery glyph renderer matching native macOS 23×12 pt geometry:
/// - Normal: monochrome template image (`isTemplate = true`).
/// - Low Power Mode: native macOS `#FDD600` yellow fill (with dark digits on light menu bars).
enum BatteryBarGlyph {
    private static func isDarkMenuBar() -> Bool {
        NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private static func nativeLowPowerYellow(isDark: Bool) -> NSColor {
        isDark
            ? NSColor(srgbRed: 0.992, green: 0.839, blue: 0.000, alpha: 1.0)  // #FDD600 native macOS
            : NSColor(srgbRed: 0.955, green: 0.765, blue: 0.000, alpha: 1.0)
    }

    private static func stackedLowPowerYellow(isDark: Bool) -> NSColor {
        isDark
            ? NSColor(srgbRed: 0.992, green: 0.839, blue: 0.000, alpha: 1.0)
            : NSColor(srgbRed: 0.831, green: 0.541, blue: 0.000, alpha: 1.0)
    }

    private static func menuBarInk(isDark: Bool) -> NSColor {
        isDark
            ? NSColor.white.withAlphaComponent(0.95)
            : NSColor.black.withAlphaComponent(0.88)
    }

    private static func roundedSystemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let desc = base.fontDescriptor.withDesign(.rounded),
            let f = NSFont(descriptor: desc, size: size)
        {
            return f
        }
        return base
    }

    /// Half-rounded battery terminal cap (flat left edge, rounded right corners).
    private static func rightCapPath(in rect: CGRect) -> CGPath {
        let r = min(rect.width, rect.height * 0.5)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
            tangent2End: CGPoint(x: rect.maxX, y: rect.minY + r),
            radius: r
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY),
            radius: r
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }

    /// Crisp Apple-proportioned lightning bolt path normalized into `rect` (non-flipped, Y up).
    private static func boltPath(in rect: CGRect) -> CGPath {
        let pts: [(CGFloat, CGFloat)] = [
            (0.64, 1.00),
            (0.02, 0.42),
            (0.45, 0.42),
            (0.35, 0.00),
            (0.98, 0.58),
            (0.55, 0.58),
        ]
        let p = CGMutablePath()
        for (i, (nx, ny)) in pts.enumerated() {
            let pt = CGPoint(x: rect.minX + nx * rect.width, y: rect.minY + ny * rect.height)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    /// Draws `text` mathematically centered inside `rect` using its exact CoreText glyph ink bounds.
    private static func drawCenteredText(
        _ text: String,
        font: NSFont,
        kern: CGFloat = 0,
        color: NSColor,
        in rect: CGRect,
        yOffset: CGFloat = 0,
        ctx: CGContext
    ) {
        let attr = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .kern: kern,
            ]
        )
        let line = CTLineCreateWithAttributedString(attr)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(
            x: rect.midX - glyphBounds.midX,
            y: rect.midY + yOffset - glyphBounds.midY
        )
        CTLineDraw(line, ctx)
    }

    static func filledPill(
        percent: Int, chargingBolt: Bool = false, lowPowerMode: Bool = false
    ) -> NSImage {
        let clamped = max(0, min(100, percent))
        // Exact native macOS menu bar battery geometry (fixed width even at 100%).
        let bodyWidth: CGFloat = 23.0
        let bodyHeight: CGFloat = 12.0
        let cornerRadius: CGFloat = 3.8
        let capGap: CGFloat = 1.0
        let capWidth: CGFloat = 1.5
        let capHeight: CGFloat = 4.0
        let totalWidth: CGFloat = 26.0
        let canvasHeight: CGFloat = 14.0
        let size = NSSize(width: totalWidth, height: canvasHeight)

        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldSubpixelPositionFonts(true)

            let bodyRect = CGRect(
                x: 0.0,
                y: (canvasHeight - bodyHeight) * 0.5,
                width: bodyWidth,
                height: bodyHeight
            )
            let bodyPath = CGPath(
                roundedRect: bodyRect,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
            let capRect = CGRect(
                x: bodyRect.maxX + capGap,
                y: bodyRect.midY - capHeight * 0.5,
                width: capWidth,
                height: capHeight
            )
            let capPath = rightCapPath(in: capRect)
            let text = "\(clamped)"
            let is100 = clamped == 100
            let fillWidth = bodyRect.width * CGFloat(clamped) / 100.0

            let fontSize: CGFloat
            let kern: CGFloat
            let opticalYShift: CGFloat
            if chargingBolt {
                fontSize = is100 ? 8.9 : 9.6
                kern = is100 ? -0.35 : -0.15
                opticalYShift = 0.0
            } else {
                fontSize = is100 ? 10.2 : 10.4
                kern = is100 ? -0.30 : -0.15
                // +0.35 pt optical lift matches native macOS topGap=4px / botGap=5px identically.
                opticalYShift = 0.35
            }
            let font = roundedSystemFont(size: fontSize, weight: .medium)

            func drawInterior(color: NSColor) {
                let attr = NSAttributedString(
                    string: text,
                    attributes: [
                        .font: font,
                        .foregroundColor: color,
                        .kern: kern,
                    ]
                )
                let line = CTLineCreateWithAttributedString(attr)
                let gb = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                let targetMidY = bodyRect.midY + opticalYShift

                if chargingBolt {
                    let boltH = gb.height * 1.02
                    let boltW = boltH * 0.66
                    let boltGap: CGFloat = is100 ? 0.75 : 1.0
                    let totalW = gb.width + boltGap + boltW
                    let startX = bodyRect.midX - totalW * 0.5

                    ctx.textMatrix = .identity
                    ctx.textPosition = CGPoint(x: startX - gb.minX, y: targetMidY - gb.midY)
                    CTLineDraw(line, ctx)

                    let bRect = CGRect(
                        x: startX + gb.width + boltGap,
                        y: targetMidY - boltH * 0.5,
                        width: boltW,
                        height: boltH
                    )
                    ctx.setFillColor(color.cgColor)
                    ctx.addPath(boltPath(in: bRect))
                    ctx.fillPath()
                } else {
                    ctx.textMatrix = .identity
                    ctx.textPosition = CGPoint(x: bodyRect.midX - gb.midX, y: targetMidY - gb.midY)
                    CTLineDraw(line, ctx)
                }
            }

            if lowPowerMode {
                let isDark = isDarkMenuBar()
                let yellow = nativeLowPowerYellow(isDark: isDark)
                let trackColor = isDark
                    ? NSColor.white.withAlphaComponent(0.36)
                    : NSColor.black.withAlphaComponent(0.22)
                let capColor = isDark
                    ? NSColor.white.withAlphaComponent(0.54)
                    : NSColor.black.withAlphaComponent(0.42)

                if isDark {
                    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                    ctx.saveGState()
                    ctx.addPath(bodyPath)
                    ctx.clip()
                    ctx.setFillColor(trackColor.cgColor)
                    ctx.fill(bodyRect)
                    ctx.setFillColor(yellow.cgColor)
                    ctx.fill(
                        CGRect(
                            x: bodyRect.minX, y: bodyRect.minY,
                            width: fillWidth, height: bodyRect.height))
                    ctx.restoreGState()

                    ctx.setBlendMode(.destinationOut)
                    drawInterior(color: .black)
                    ctx.endTransparencyLayer()
                } else {
                    ctx.saveGState()
                    ctx.addPath(bodyPath)
                    ctx.clip()
                    ctx.setFillColor(trackColor.cgColor)
                    ctx.fill(bodyRect)
                    ctx.setFillColor(yellow.cgColor)
                    ctx.fill(
                        CGRect(
                            x: bodyRect.minX, y: bodyRect.minY,
                            width: fillWidth, height: bodyRect.height))
                    ctx.restoreGState()

                    drawInterior(color: NSColor.black.withAlphaComponent(0.86))
                }

                ctx.setFillColor(capColor.cgColor)
                ctx.addPath(capPath)
                ctx.fillPath()
                return true
            }

            // Normal mode: monochrome template silhouette with punched-out digits (+ optional bolt)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.saveGState()
            ctx.addPath(bodyPath)
            ctx.clip()

            ctx.setFillColor(NSColor.black.withAlphaComponent(0.36).cgColor)
            ctx.fill(bodyRect)

            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(
                CGRect(
                    x: bodyRect.minX, y: bodyRect.minY,
                    width: fillWidth, height: bodyRect.height))
            ctx.restoreGState()

            ctx.setBlendMode(.destinationOut)
            drawInterior(color: .black)
            ctx.endTransparencyLayer()

            ctx.setFillColor(NSColor.black.withAlphaComponent(0.52).cgColor)
            ctx.addPath(capPath)
            ctx.fillPath()
            return true
        }
        image.isTemplate = !lowPowerMode
        return image
    }

    static func pausedStacked(percent: Int, lowPowerMode: Bool = false) -> NSImage {
        let clamped = max(0, min(100, percent))
        let text = "\(clamped)%"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .bold)
        let measureSize = (text as NSString).size(withAttributes: [.font: font])
        let width = max(24, ceil(measureSize.width) + 2)
        let height: CGFloat = 20
        let size = NSSize(width: width, height: height)

        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let isDark = isDarkMenuBar()
            let barColor: NSColor = lowPowerMode
                ? stackedLowPowerYellow(isDark: isDark)
                : .black
            let textColor: NSColor = lowPowerMode ? menuBarInk(isDark: isDark) : .black

            let topRect = CGRect(x: 0, y: 10.6, width: rect.width, height: 8.4)
            let botRect = CGRect(x: 0, y: 1.0, width: rect.width, height: 8.6)

            ctx.setFillColor(barColor.cgColor)
            let barW: CGFloat = 2.1
            let barH: CGFloat = 7.2
            let gap: CGFloat = 2.6
            let centerX = rect.width * 0.5
            let barY = topRect.midY - barH * 0.5
            let leftBar = CGRect(x: centerX - gap * 0.5 - barW, y: barY, width: barW, height: barH)
            let rightBar = CGRect(x: centerX + gap * 0.5, y: barY, width: barW, height: barH)
            ctx.addPath(
                CGPath(roundedRect: leftBar, cornerWidth: 1.05, cornerHeight: 1.05, transform: nil))
            ctx.addPath(
                CGPath(roundedRect: rightBar, cornerWidth: 1.05, cornerHeight: 1.05, transform: nil))
            ctx.fillPath()

            drawCenteredText(text, font: font, color: textColor, in: botRect, ctx: ctx)
            return true
        }
        image.isTemplate = !lowPowerMode
        return image
    }

    static func chargingStacked(
        percent: Int,
        timeToFull: String?,
        lowPowerMode: Bool = false,
        pulsePhase: Int = 0
    ) -> NSImage {
        let clamped = max(0, min(100, percent))
        let botText = "\(clamped)%"
        let topFont = NSFont.monospacedDigitSystemFont(ofSize: 8.6, weight: .semibold)
        let botFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .bold)
        let topWidth = timeToFull.map { ($0 as NSString).size(withAttributes: [.font: topFont]).width } ?? 16
        let botWidth = (botText as NSString).size(withAttributes: [.font: botFont]).width
        let width = max(25, ceil(max(topWidth, botWidth)) + 2)
        let height: CGFloat = 20
        let size = NSSize(width: width, height: height)

        // Smooth 6-step wave across 3 dots while macOS calculates charging estimate.
        let waveAlphas: [[CGFloat]] = [
            [1.00, 0.52, 0.26],
            [0.52, 1.00, 0.52],
            [0.26, 0.52, 1.00],
            [0.26, 0.38, 0.58],
            [0.38, 0.26, 0.38],
            [0.58, 0.38, 0.26],
        ]

        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let isDark = isDarkMenuBar()
            let topColor: NSColor = lowPowerMode
                ? stackedLowPowerYellow(isDark: isDark)
                : .black
            let botColor: NSColor = lowPowerMode ? menuBarInk(isDark: isDark) : .black

            let topRect = CGRect(x: 0, y: 10.6, width: rect.width, height: 8.4)
            let botRect = CGRect(x: 0, y: 1.0, width: rect.width, height: 8.6)

            if let timeToFull {
                drawCenteredText(timeToFull, font: topFont, color: topColor, in: topRect, ctx: ctx)
            } else {
                let alphas = waveAlphas[abs(pulsePhase) % waveAlphas.count]
                let dotR: CGFloat = 1.25
                let spacing: CGFloat = 4.4
                for i in 0..<3 {
                    let cx = rect.width * 0.5 + CGFloat(i - 1) * spacing
                    ctx.setFillColor(topColor.withAlphaComponent(alphas[i]).cgColor)
                    ctx.fillEllipse(
                        in: CGRect(
                            x: cx - dotR, y: topRect.midY - dotR,
                            width: dotR * 2, height: dotR * 2))
                }
            }

            drawCenteredText(botText, font: botFont, color: botColor, in: botRect, ctx: ctx)
            return true
        }
        image.isTemplate = !lowPowerMode
        return image
    }

    /// Vector-scaled template preview of the Native charging battery pill for Settings visual pickers.
    static func previewNativeCharging() -> NSImage {
        let base = filledPill(percent: 74, chargingBolt: true, lowPowerMode: false)
        let scale: CGFloat = 1.45
        let size = NSSize(width: (base.size.width * scale).rounded(), height: (base.size.height * scale).rounded())
        let img = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Vector-scaled template preview of the Stacked charging display for Settings visual pickers.
    static func previewStackedCharging() -> NSImage {
        let base = chargingStacked(percent: 74, timeToFull: "1:12", lowPowerMode: false)
        let scale: CGFloat = 1.3
        let size = NSSize(width: (base.size.width * scale).rounded(), height: (base.size.height * scale).rounded())
        let img = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            return true
        }
        img.isTemplate = true
        return img
    }
}
