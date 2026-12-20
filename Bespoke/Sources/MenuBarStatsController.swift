import AppKit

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

    private struct StatusItemRenderKey: Equatable {
        var mode: MenuBarIconMode
        var isPresent: Bool
        var percent: Int
        var isCharging: Bool
        var isChargingPaused: Bool
        var isLowPowerMode: Bool
        var shortTimeToFull: String?
        var formattedRemaining: String?
        var showChargingTimeInBar: Bool
        var showPausedIndicatorInBar: Bool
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

    private func renderStatusItem(battery: BatterySnapshot) {
        guard let button = statusItem?.button else { return }
        let config = store.statsConfig
        if config.menuBarMode == .hidden { return }

        let key = StatusItemRenderKey(
            mode: config.menuBarMode,
            isPresent: battery.isPresent,
            percent: battery.percent,
            isCharging: battery.isCharging,
            isChargingPaused: battery.isChargingPaused,
            isLowPowerMode: battery.isLowPowerMode,
            shortTimeToFull: config.showChargingTimeInBar ? battery.shortTimeToFull : nil,
            formattedRemaining: battery.formattedRemaining,
            showChargingTimeInBar: config.showChargingTimeInBar,
            showPausedIndicatorInBar: config.showPausedIndicatorInBar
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
            if battery.isChargingPaused && config.showPausedIndicatorInBar {
                button.image = BatteryBarGlyph.pausedStacked(
                    percent: battery.percent, lowPowerMode: lpm)
                button.toolTip = "Charging paused (\(battery.percent)%)\(lpmSuffix)"
            } else if battery.isCharging && config.showChargingTimeInBar {
                button.image = BatteryBarGlyph.chargingStacked(
                    percent: battery.percent,
                    timeToFull: battery.shortTimeToFull,
                    lowPowerMode: lpm)
                let rem = battery.formattedRemaining ?? "Calculating…"
                button.toolTip = "Charging \(battery.percent)% (\(rem))\(lpmSuffix)"
            } else {
                button.image = BatteryBarGlyph.filledPill(
                    percent: battery.percent, lowPowerMode: lpm)
                button.toolTip = "Battery \(battery.percent)%\(lpmSuffix)"
            }
        }
    }
}

/// Pure CoreGraphics menu bar battery glyph renderer:
/// - Normal: monochrome template images (`isTemplate = true`).
/// - Low Power Mode: adaptive yellow accent so Low Power Mode is visible at a glance in both dark and light menu bars.
enum BatteryBarGlyph {
    private static func isDarkMenuBar() -> Bool {
        NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private static func lowPowerYellow(isDark: Bool) -> NSColor {
        isDark
            ? NSColor(srgbRed: 1.00, green: 0.816, blue: 0.078, alpha: 1.0)  // #FFD014
            : NSColor(srgbRed: 0.831, green: 0.541, blue: 0.000, alpha: 1.0)  // #D48A00
    }

    private static func menuBarInk(isDark: Bool) -> NSColor {
        isDark
            ? NSColor.white.withAlphaComponent(0.95)
            : NSColor.black.withAlphaComponent(0.88)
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

    static func filledPill(percent: Int, lowPowerMode: Bool = false) -> NSImage {
        let clamped = max(0, min(100, percent))
        let bodyWidth: CGFloat = clamped == 100 ? 28.6 : 23.6
        let capGap: CGFloat = 1.0
        let capWidth: CGFloat = 1.9
        let totalWidth: CGFloat = ceil(0.7 + bodyWidth + capGap + capWidth + 0.8)
        let height: CGFloat = 14
        let size = NSSize(width: totalWidth, height: height)

        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let bodyRect = CGRect(x: 0.7, y: 0.7, width: bodyWidth, height: height - 1.4)
            let radius: CGFloat = 3.4
            let bodyPath = CGPath(
                roundedRect: bodyRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            let capRect = CGRect(
                x: bodyRect.maxX + capGap,
                y: bodyRect.midY - 2.4,
                width: capWidth,
                height: 4.8
            )
            let capPath = rightCapPath(in: capRect)
            let fillWidth = bodyRect.width * CGFloat(clamped) / 100.0
            let text = "\(clamped)" as NSString

            if lowPowerMode {
                let isDark = isDarkMenuBar()
                let yellow = lowPowerYellow(isDark: isDark)
                let neutralFill = isDark
                    ? NSColor.white.withAlphaComponent(0.30)
                    : NSColor.black.withAlphaComponent(0.20)
                let digitColor = menuBarInk(isDark: isDark)

                // Calm monochrome charge-level bar inside the battery body
                ctx.saveGState()
                ctx.addPath(bodyPath)
                ctx.clip()
                ctx.setFillColor(neutralFill.cgColor)
                ctx.fill(
                    CGRect(
                        x: bodyRect.minX, y: bodyRect.minY,
                        width: fillWidth, height: bodyRect.height))
                ctx.restoreGState()

                // Crisp yellow battery outline + right terminal cap
                ctx.setStrokeColor(yellow.cgColor)
                ctx.setLineWidth(1.3)
                ctx.addPath(bodyPath)
                ctx.strokePath()

                ctx.setFillColor(yellow.withAlphaComponent(0.95).cgColor)
                ctx.addPath(capPath)
                ctx.fillPath()

                // Crisp monochrome percentage digits centered inside the battery chamber
                let font = NSFont.monospacedDigitSystemFont(
                    ofSize: clamped == 100 ? 9.0 : 9.8, weight: .bold)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: digitColor,
                ]
                let textSize = text.size(withAttributes: attrs)
                let textPoint = NSPoint(
                    x: bodyRect.midX - textSize.width * 0.5,
                    y: bodyRect.midY - textSize.height * 0.5 - 0.5
                )
                text.draw(at: textPoint, withAttributes: attrs)
                return true
            }

            // Normal mode: monochrome filled battery silhouette with punched-out percentage + right cap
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
            let font = NSFont.monospacedDigitSystemFont(
                ofSize: clamped == 100 ? 9.2 : 10.2, weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.black,
            ]
            let textSize = text.size(withAttributes: attrs)
            let textPoint = NSPoint(
                x: bodyRect.midX - textSize.width * 0.5,
                y: bodyRect.midY - textSize.height * 0.5 - 0.5
            )
            text.draw(at: textPoint, withAttributes: attrs)
            ctx.endTransparencyLayer()

            ctx.setFillColor(NSColor.black.withAlphaComponent(clamped >= 99 ? 0.92 : 0.45).cgColor)
            ctx.addPath(capPath)
            ctx.fillPath()
            return true
        }
        image.isTemplate = !lowPowerMode
        return image
    }

    static func pausedStacked(percent: Int, lowPowerMode: Bool = false) -> NSImage {
        let clamped = max(0, min(100, percent))
        let text = "\(clamped)%" as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .bold)
        let measureSize = text.size(withAttributes: [.font: font])
        let width = max(22, ceil(measureSize.width) + 2)
        let size = NSSize(width: width, height: 20)

        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let isDark = isDarkMenuBar()
            let barColor: NSColor = lowPowerMode
                ? (isDark
                    ? lowPowerYellow(isDark: true)
                    : NSColor(srgbRed: 0.85, green: 0.57, blue: 0.00, alpha: 1.0))
                : .black
            let textColor: NSColor = lowPowerMode ? menuBarInk(isDark: isDark) : .black

            ctx.setFillColor(barColor.cgColor)
            let barW: CGFloat = 2.2
            let barH: CGFloat = 7.5
            let gap: CGFloat = 2.6
            let centerX = rect.width * 0.5
            let topY: CGFloat = 11.2
            let leftBar = CGRect(x: centerX - gap * 0.5 - barW, y: topY, width: barW, height: barH)
            let rightBar = CGRect(x: centerX + gap * 0.5, y: topY, width: barW, height: barH)
            ctx.addPath(CGPath(roundedRect: leftBar, cornerWidth: 1.1, cornerHeight: 1.1, transform: nil))
            ctx.addPath(CGPath(roundedRect: rightBar, cornerWidth: 1.1, cornerHeight: 1.1, transform: nil))
            ctx.fillPath()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
            ]
            let textSize = text.size(withAttributes: attrs)
            let textPoint = NSPoint(
                x: (rect.width - textSize.width) * 0.5,
                y: 0.5
            )
            text.draw(at: textPoint, withAttributes: attrs)
            return true
        }
        image.isTemplate = !lowPowerMode
        return image
    }

    static func chargingStacked(percent: Int, timeToFull: String?, lowPowerMode: Bool = false) -> NSImage {
        let clamped = max(0, min(100, percent))
        let topText = (timeToFull ?? "⚡") as NSString
        let botText = "\(clamped)%" as NSString
        let topFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
        let botFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .bold)
        let topMeasure = topText.size(withAttributes: [.font: topFont])
        let botMeasure = botText.size(withAttributes: [.font: botFont])
        let width = max(24, ceil(max(topMeasure.width, botMeasure.width)) + 2)
        let size = NSSize(width: width, height: 20)

        let image = NSImage(size: size, flipped: false) { rect in
            let isDark = isDarkMenuBar()
            let topColor: NSColor = lowPowerMode
                ? (isDark
                    ? lowPowerYellow(isDark: true)
                    : NSColor(srgbRed: 0.85, green: 0.57, blue: 0.00, alpha: 1.0))
                : .black
            let botColor: NSColor = lowPowerMode ? menuBarInk(isDark: isDark) : .black

            let topAttrs: [NSAttributedString.Key: Any] = [
                .font: topFont,
                .foregroundColor: topColor,
            ]
            let botAttrs: [NSAttributedString.Key: Any] = [
                .font: botFont,
                .foregroundColor: botColor,
            ]
            let topSize = topText.size(withAttributes: topAttrs)
            let botSize = botText.size(withAttributes: botAttrs)
            topText.draw(
                at: NSPoint(x: (rect.width - topSize.width) * 0.5, y: 10.0),
                withAttributes: topAttrs)
            botText.draw(
                at: NSPoint(x: (rect.width - botSize.width) * 0.5, y: 0.5),
                withAttributes: botAttrs)
            return true
        }
        image.isTemplate = !lowPowerMode
        return image
    }
}
