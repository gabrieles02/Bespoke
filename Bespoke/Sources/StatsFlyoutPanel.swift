import AppKit

/// Matching translucent glass hover flyout sub-panel (same `.hudWindow` frosted glass
/// & `SettingsCard` tokens as Bespoke Settings) opening beside the main Stats dashboard.
@MainActor
final class StatsFlyoutPanel {
    var onMouseEntered: (() -> Void)?
    var onMouseExited: (() -> Void)?

    private let panel: NSPanel
    private let shell: StatsGlassPanelShell
    private let hoverHost: FlyoutHoverContainer
    private let contentStack = NSStackView()
    private(set) var activeSection: StatsFlyoutSection?

    private var config = StatsConfig()
    private var lastSnapshot = TelemetrySnapshot()
    private var lastAnchorRectInScreen: NSRect = .zero
    private var lastMainPanelFrame: NSRect = .zero

    // Persisted chart timeframes across hover transitions, popover closes, and relaunches
    private var batteryRange: BatteryChartRange = StatsChartPreferences.batteryRange()
    private var networkRange: StatsChartRange = StatsChartPreferences.networkRange()
    private var isPointerInside = false

    private static let panelWidth: CGFloat = 324

    init() {
        let m = StatsGlassPanelShell.shadowMargin
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth + m * 2, height: 140 + m * 2),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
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

        let hoverHost = FlyoutHoverContainer()
        hoverHost.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 8
        contentStack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        hoverHost.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: hoverHost.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: hoverHost.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: hoverHost.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: hoverHost.bottomAnchor),
            contentStack.widthAnchor.constraint(equalToConstant: Self.panelWidth),
        ])

        let shell = StatsGlassPanelShell(contentView: hoverHost)
        panel.contentView = shell
        self.panel = panel
        self.shell = shell
        self.hoverHost = hoverHost

        hoverHost.onEnter = { [weak self] in
            self?.isPointerInside = true
            self?.onMouseEntered?()
        }
        hoverHost.onExit = { [weak self] in
            self?.isPointerInside = false
            self?.onMouseExited?()
        }

        NetworkSpeedTester.shared.onStateChange = { [weak self] _ in
            guard let self, self.panel.isVisible, self.activeSection == .network else { return }
            self.rebuildContent(for: .network, snapshot: self.lastSnapshot)
            self.reposition(
                anchorScreenRect: self.lastAnchorRectInScreen,
                mainPanelFrame: self.lastMainPanelFrame)
        }
        WiFiResetController.shared.onStateChange = { [weak self] _ in
            guard let self, self.panel.isVisible, self.activeSection == .network else { return }
            self.rebuildContent(for: .network, snapshot: self.lastSnapshot)
            self.reposition(
                anchorScreenRect: self.lastAnchorRectInScreen,
                mainPanelFrame: self.lastMainPanelFrame)
        }
    }

    var isVisible: Bool { panel.isVisible }

    func applyConfig(_ config: StatsConfig) {
        let changed = self.config != config
        self.config = config
        guard changed, panel.isVisible, let section = activeSection else { return }
        rebuildContent(for: section, snapshot: lastSnapshot)
        reposition(anchorScreenRect: lastAnchorRectInScreen, mainPanelFrame: lastMainPanelFrame)
    }

    func contains(screenPoint: NSPoint) -> Bool {
        panel.isVisible && panel.frame.insetBy(dx: -10, dy: -4).contains(screenPoint)
    }

    func show(
        section: StatsFlyoutSection,
        snapshot: TelemetrySnapshot,
        anchorScreenRect: NSRect,
        mainPanelFrame: NSRect
    ) {
        activeSection = section
        lastSnapshot = snapshot
        lastAnchorRectInScreen = anchorScreenRect
        lastMainPanelFrame = mainPanelFrame
        rebuildContent(for: section, snapshot: snapshot)
        reposition(anchorScreenRect: anchorScreenRect, mainPanelFrame: mainPanelFrame)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    func update(snapshot: TelemetrySnapshot) {
        let prevNet = lastSnapshot.network
        lastSnapshot = snapshot
        guard panel.isVisible, let section = activeSection else { return }
        // Don't tear down interactive charts/controls while user is actively scrubbing inside the flyout,
        // EXCEPT when Network connection state actually changes (e.g. during or right after Wi-Fi restart).
        let networkConnectivityChanged =
            section == .network
            && (prevNet.wifiRSSI != snapshot.network.wifiRSSI
                || prevNet.wifiSSID != snapshot.network.wifiSSID
                || prevNet.ipAddress != snapshot.network.ipAddress
                || WiFiResetController.shared.state.isBusy)
        if isPointerInside
            && !networkConnectivityChanged
            && (section == .battery || section == .sensors || section == .network || section == .disk)
        {
            return
        }
        rebuildContent(for: section, snapshot: snapshot)
        reposition(anchorScreenRect: lastAnchorRectInScreen, mainPanelFrame: lastMainPanelFrame)
    }

    func hide() {
        activeSection = nil
        isPointerInside = false
        lastSnapshot = TelemetrySnapshot()
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    private func reposition(anchorScreenRect: NSRect, mainPanelFrame: NSRect) {
        shell.layoutSubtreeIfNeeded()
        let m = StatsGlassPanelShell.shadowMargin
        let fitting = contentStack.fittingSize
        let glassW = Self.panelWidth
        let glassH = max(76, ceil(fitting.height))

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(mainPanelFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 10
        var glassX = mainPanelFrame.minX - glassW - gap
        if glassX < visible.minX + 6 {
            glassX = mainPanelFrame.maxX + gap
        }
        glassX = max(visible.minX + 6, min(glassX, visible.maxX - glassW - 6))

        var glassY = anchorScreenRect.maxY - glassH
        glassY = max(visible.minY + 8, min(glassY, visible.maxY - glassH - 6))

        panel.setFrame(
            NSRect(
                x: (glassX - m).rounded(),
                y: (glassY - m).rounded(),
                width: glassW + m * 2,
                height: glassH + m * 2
            ),
            display: true
        )
    }

    // MARK: - Section Content Builders

    private func rebuildContent(for section: StatsFlyoutSection, snapshot: TelemetrySnapshot) {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        switch section {
        case .battery: buildBatteryFlyout(snapshot.battery)
        case .cpu: buildCPUFlyout(snapshot)
        case .sensors: buildSensorsAndGPUFlyout(snapshot)
        case .memory: buildMemoryFlyout(snapshot)
        case .disk: buildDiskFlyout(snapshot)
        case .network: buildNetworkFlyout(snapshot.network)
        }
    }

    // MARK: - 1. Battery Flyout (Hero Charge Chart + Power + Clean Battery Health Card)

    private func buildBatteryFlyout(_ bat: BatterySnapshot) {
        // 1. Hero Charge History Chart (`1h`, `6h`, `24h`, `7d`) with Charging / On AC / Battery spans
        let histCard = makeInsetCard()
        let ranges = BatteryChartRange.allCases
        let picker = TimeRangePillControl(
            titles: ranges.map(\.label),
            selectedIndex: ranges.firstIndex(of: batteryRange) ?? 2)
        let chart = BatteryChargeChartView()
        chart.heightAnchor.constraint(equalToConstant: 132).isActive = true
        let applyBatteryChart: (BatteryChartRange) -> Void = { [weak self, weak chart] range in
            guard let self, let chart else { return }
            let latestBat = self.lastSnapshot.battery
            chart.update(
                points: latestBat.history,
                range: range,
                livePercent: Double(latestBat.percent),
                liveCharging: latestBat.isCharging,
                liveExternal: latestBat.externalConnected
            )
        }
        picker.onSelectIndex = { [weak self] idx in
            guard let self, idx < ranges.count else { return }
            let nextRange = ranges[idx]
            self.batteryRange = nextRange
            StatsChartPreferences.setBatteryRange(nextRange)
            applyBatteryChart(nextRange)
        }
        addToCard(StatsRowFactory.makeCardTitle("Charge History", trailing: picker), in: histCard)
        applyBatteryChart(batteryRange)
        addToCard(chart, in: histCard)
        addFull(histCard)

        // 2. Power Details Card
        let powerCard = makeInsetCard()
        let statusText: String = {
            if !bat.isPresent { return "AC Only" }
            if bat.isCharging {
                return bat.formattedRemaining.map { "Charging · \($0)" } ?? "Charging"
            }
            if bat.isChargingPaused { return "Charging Paused" }
            if bat.externalConnected { return "Fully Charged" }
            return bat.formattedRemaining.map { "\($0) left" } ?? "On Battery"
        }()
        let statusLbl = NSTextField(labelWithString: statusText)
        statusLbl.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        statusLbl.textColor = bat.isCharging ? StatsPalette.sage : StatsInk.secondary
        addToCard(StatsRowFactory.makeCardTitle("Power", trailing: statusLbl), in: powerCard)

        if bat.externalConnected {
            let adapterText = bat.adapterWatts > 0 ? "\(bat.adapterWatts) W" : "Connected"
            addToCard(StatsRowFactory.makeKeyValueRow(key: "Power Adapter", value: adapterText), in: powerCard)
        } else {
            addToCard(
                StatsRowFactory.makeKeyValueRow(key: "Power Adapter", value: "On Battery", valueColor: StatsInk.secondary),
                in: powerCard)
        }
        let energyModeColor: NSColor = {
            switch bat.energyMode {
            case .lowPower: StatsPalette.amber
            case .highPower: StatsPalette.coral
            case .automatic: StatsInk.secondary
            }
        }()
        addToCard(
            StatsRowFactory.makeKeyValueRow(
                key: "Energy Mode",
                value: bat.energyMode.title,
                valueColor: energyModeColor),
            in: powerCard)
        let batWatts = abs(bat.batteryWatts) < 0.05 ? "0 W" : String(format: "%.1f W", abs(bat.batteryWatts))
        addToCard(StatsRowFactory.makeKeyValueRow(key: "Battery", value: batWatts), in: powerCard)
        addToCard(
            StatsRowFactory.makeKeyValueRow(key: "System", value: String(format: "%.1f W", bat.systemWatts)),
            in: powerCard)
        if let t = bat.temperatureC {
            addToCard(
                StatsRowFactory.makeKeyValueRow(
                    key: "Temperature", value: String(format: "%.0f°", t),
                    valueColor: StatsPalette.tempColor(t)),
                in: powerCard)
        }
        addFull(powerCard)

        // 3. Clean Balanced Battery Health Card
        let healthCard = makeInsetCard()
        let healthColor = bat.healthPercent >= 85 ? StatsPalette.sage : StatsPalette.amber
        let pctVal = NSTextField(
            labelWithString: bat.isPresent ? String(format: "%.0f%%", bat.healthPercent) : "AC")
        pctVal.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        pctVal.textColor = StatsInk.primary
        addToCard(StatsRowFactory.makeCardTitle("Battery Health", trailing: pctVal), in: healthCard)

        let healthBar = HorizontalMeterBar()
        healthBar.heightAnchor.constraint(equalToConstant: 5.5).isActive = true
        healthBar.setFraction(bat.isPresent ? (bat.healthPercent / 100.0) : 1.0, color: healthColor)
        addToCard(healthBar, in: healthCard)

        addToCard(
            StatsRowFactory.makeKeyValueRow(
                key: "Charge Cycles",
                value: bat.isPresent ? "\(bat.cycleCount)" : "—"),
            in: healthCard)
        addFull(healthCard)
    }

    // MARK: - 2. CPU Flyout

    private func buildCPUFlyout(_ snap: TelemetrySnapshot) {
        let procCard = makeInsetCard()
        addToCard(StatsRowFactory.makeCardTitle("Top Processes"), in: procCard)
        if snap.topCPU.isEmpty {
            addEmptyRow("Sampling processes…", in: procCard)
        } else {
            for proc in snap.topCPU {
                addToCard(
                    StatsRowFactory.makeProcessRow(
                        pid: proc.pid,
                        name: proc.name,
                        value: String(format: "%.1f%%", proc.cpuPercent)
                    ),
                    in: procCard)
            }
        }
        addFull(procCard)

        let loadCard = makeInsetCard()
        let loadStr = String(
            format: "%.2f · %.2f · %.2f",
            snap.cpu.loadAverage1m, snap.cpu.loadAverage5m, snap.cpu.loadAverage15m)
        addToCard(StatsRowFactory.makeKeyValueRow(key: "Load (1 / 5 / 15m)", value: loadStr), in: loadCard)
        if snap.cpu.efficiencyCoreCount > 0 {
            addToCard(
                StatsRowFactory.makeKeyValueRow(
                    key: "Efficiency (\(snap.cpu.efficiencyCoreCount) cores)",
                    value: String(format: "%.0f%%", snap.cpu.efficiencyPercent),
                    dotColor: StatsPalette.blue),
                in: loadCard)
            addToCard(
                StatsRowFactory.makeKeyValueRow(
                    key: "Performance (\(snap.cpu.performanceCoreCount) cores)",
                    value: String(format: "%.0f%%", snap.cpu.performancePercent),
                    dotColor: StatsPalette.coral),
                in: loadCard)
        }
        addFull(loadCard)
    }

    // MARK: - 3. Sensors & GPU Flyout

    private func buildSensorsAndGPUFlyout(_ snap: TelemetrySnapshot) {
        let s = snap.sensors
        let tempCard = makeInsetCard()
        addToCard(StatsRowFactory.makeCardTitle("Temperatures"), in: tempCard)

        if s.temperatures.isEmpty {
            addEmptyRow("Reading hardware sensors…", in: tempCard)
        } else {
            for r in s.temperatures {
                let lower = r.name.lowercased()
                let kind: StatsPalette.ThermalSensorKind =
                    lower.contains("ssd") || lower.contains("nand")
                    ? .ssd
                    : (lower.contains("battery") ? .battery : .cpu)
                addToCard(
                    StatsRowFactory.makeKeyValueRow(
                        key: r.name,
                        value: String(format: "%.0f°", r.celsius),
                        valueColor: StatsPalette.tempColor(r.celsius, kind: kind)),
                    in: tempCard)
            }
        }
        addFull(tempCard)

        let powerCard = makeInsetCard()
        addToCard(StatsRowFactory.makeCardTitle("Power & Cooling"), in: powerCard)
        if let sysW = s.systemPowerWatts {
            addToCard(
                StatsRowFactory.makeKeyValueRow(key: "Total System", value: String(format: "%.1f W", sysW)),
                in: powerCard)
        }
        if let dcW = s.dcInPowerWatts {
            addToCard(
                StatsRowFactory.makeKeyValueRow(key: "DC-In", value: String(format: "%.1f W", dcW)),
                in: powerCard)
        }
        if s.fans.isEmpty {
            addToCard(
                StatsRowFactory.makeKeyValueRow(key: "Cooling", value: "Passive (Fanless)", valueColor: StatsInk.secondary),
                in: powerCard)
        } else {
            for fan in s.fans {
                addToCard(StatsRowFactory.makeKeyValueRow(key: fan.name, value: "\(fan.rpm) RPM"), in: powerCard)
                let bar = HorizontalMeterBar()
                bar.heightAnchor.constraint(equalToConstant: 4.5).isActive = true
                bar.setFraction(Double(fan.rpm) / Double(max(1, fan.maxRPM)), color: StatsPalette.blue)
                addToCard(bar, in: powerCard)
            }
        }
        addFull(powerCard)

        if snap.gpu.isAvailable {
            let gpuCard = makeInsetCard()
            let gpuModel = NSTextField(labelWithString: snap.gpu.modelName)
            gpuModel.font = .systemFont(ofSize: 10.5, weight: .medium)
            gpuModel.textColor = StatsInk.secondary
            addToCard(StatsRowFactory.makeCardTitle("Graphics", trailing: gpuModel), in: gpuCard)
            addToCard(
                StatsRowFactory.makeKeyValueRow(
                    key: "Utilization", value: String(format: "%.0f%%", snap.gpu.devicePercent),
                    dotColor: StatsPalette.teal),
                in: gpuCard)
            addToCard(
                StatsRowFactory.makeKeyValueRow(
                    key: "Renderer / Tiler",
                    value: String(format: "%.0f%% / %.0f%%", snap.gpu.rendererPercent, snap.gpu.tilerPercent)),
                in: gpuCard)
            addToCard(
                StatsRowFactory.makeKeyValueRow(
                    key: "In-Use VRAM", value: TelemetryFormat.gigabytes(snap.gpu.inUseMemoryBytes)),
                in: gpuCard)
            if snap.gpu.history.count >= 2 {
                let ceilVal = TelemetryMath.autoPercentCeiling(for: snap.gpu.history)
                let chart = DualAreaSparklineView(
                    primaryColor: StatsPalette.teal,
                    formatter: { _, val, _ in String(format: "GPU %.0f%%", val) }
                )
                chart.heightAnchor.constraint(equalToConstant: 76).isActive = true
                chart.update(
                    primary: snap.gpu.history,
                    maxCeiling: ceilVal,
                    ceilingLabel: String(format: "%.0f%%", ceilVal),
                    leftAxisLabel: "-1m",
                    rightAxisLabel: "now"
                )
                addToCard(chart, in: gpuCard)
            }
            addFull(gpuCard)
        }
    }

    // MARK: - 4. Memory Flyout

    private func buildMemoryFlyout(_ snap: TelemetrySnapshot) {
        let mem = snap.memory
        let breakCard = makeInsetCard()
        addToCard(StatsRowFactory.makeCardTitle("Memory"), in: breakCard)

        let bar = HorizontalMeterBar()
        bar.heightAnchor.constraint(equalToConstant: 5.5).isActive = true
        let total = max(1.0, Double(mem.totalBytes))
        bar.setSegments([
            (Double(mem.appBytes) / total, StatsPalette.blue),
            (Double(mem.wiredBytes) / total, StatsPalette.coral),
            (Double(mem.compressedBytes) / total, StatsPalette.amber),
        ])
        addToCard(bar, in: breakCard)

        addToCard(
            StatsRowFactory.makeKeyValueRow(
                key: "App", value: TelemetryFormat.gigabytes(mem.appBytes), dotColor: StatsPalette.blue),
            in: breakCard)
        addToCard(
            StatsRowFactory.makeKeyValueRow(
                key: "Wired", value: TelemetryFormat.gigabytes(mem.wiredBytes), dotColor: StatsPalette.coral),
            in: breakCard)
        addToCard(
            StatsRowFactory.makeKeyValueRow(
                key: "Compressed", value: TelemetryFormat.gigabytes(mem.compressedBytes), dotColor: StatsPalette.amber),
            in: breakCard)
        addToCard(
            StatsRowFactory.makeKeyValueRow(
                key: "Free", value: TelemetryFormat.gigabytes(mem.freeBytes),
                dotColor: StatsPalette.neutral),
            in: breakCard)
        addFull(breakCard)

        let procCard = makeInsetCard()
        addToCard(StatsRowFactory.makeCardTitle("Top Processes"), in: procCard)
        if snap.topMemory.isEmpty {
            addEmptyRow("Sampling processes…", in: procCard)
        } else {
            for proc in snap.topMemory {
                addToCard(
                    StatsRowFactory.makeProcessRow(
                        pid: proc.pid,
                        name: proc.name,
                        value: TelemetryFormat.megabytesOrGB(proc.memoryBytes)
                    ),
                    in: procCard)
            }
        }
        addFull(procCard)

        let vmCard = makeInsetCard()
        addToCard(
            StatsRowFactory.makeKeyValueRow(key: "Page Ins", value: TelemetryFormat.megabytesOrGB(mem.pageInsBytes)),
            in: vmCard)
        addToCard(
            StatsRowFactory.makeKeyValueRow(key: "Page Outs", value: TelemetryFormat.megabytesOrGB(mem.pageOutsBytes)),
            in: vmCard)
        addToCard(
            StatsRowFactory.makeKeyValueRow(
                key: "Swap", value: TelemetryFormat.megabytesOrGB(mem.swapUsedBytes),
                valueColor: mem.swapUsedBytes > 512 * 1024 * 1024 ? StatsPalette.amber : StatsInk.primary),
            in: vmCard)
        addFull(vmCard)
    }

    // MARK: - 5. Disk Flyout

    private func buildDiskFlyout(_ snap: TelemetrySnapshot) {
        let d = snap.disk
        let ioCard = makeInsetCard()
        let availLbl = NSTextField(labelWithString: "\(TelemetryFormat.gigabytes(d.freeBytes)) free")
        availLbl.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        availLbl.textColor = StatsInk.secondary
        addToCard(StatsRowFactory.makeCardTitle(d.volumeName, trailing: availLbl), in: ioCard)

        let rwRow = NSStackView()
        rwRow.orientation = .horizontal
        rwRow.distribution = .fillEqually
        rwRow.spacing = 8
        rwRow.addArrangedSubview(
            makeRateMetric(value: TelemetryFormat.bytesPerSec(d.readBytesPerSec), label: "Read", color: StatsPalette.teal))
        rwRow.addArrangedSubview(
            makeRateMetric(value: TelemetryFormat.bytesPerSec(d.writeBytesPerSec), label: "Write", color: StatsPalette.coral))
        addToCard(rwRow, in: ioCard)

        let peak = max(64_000, max(d.readHistory.max() ?? 0, d.writeHistory.max() ?? 0) * 1.15)
        let chart = DualAreaSparklineView(
            primaryColor: StatsPalette.teal,
            secondaryColor: StatsPalette.coral,
            formatter: { _, r, w in
                "R \(TelemetryFormat.compactRate(r)) · W \(TelemetryFormat.compactRate(w ?? 0))"
            }
        )
        chart.heightAnchor.constraint(equalToConstant: 84).isActive = true
        chart.update(
            primary: d.readHistory,
            secondary: d.writeHistory,
            maxCeiling: peak,
            ceilingLabel: TelemetryFormat.compactRate(peak),
            leftAxisLabel: "-1m",
            rightAxisLabel: "now"
        )
        addToCard(chart, in: ioCard)
        addToCard(
            StatsRowFactory.makeKeyValueRow(
                key: "Peak R / W",
                value: "\(TelemetryFormat.compactRate(d.peakReadBytesPerSec)) / \(TelemetryFormat.compactRate(d.peakWriteBytesPerSec))"),
            in: ioCard)
        addFull(ioCard)

        let procCard = makeInsetCard()
        let rwCols = NSTextField(labelWithString: "R           W")
        rwCols.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        rwCols.textColor = StatsInk.muted
        addToCard(StatsRowFactory.makeCardTitle("Disk Activity", trailing: rwCols), in: procCard)
        if snap.topDisk.isEmpty {
            addEmptyRow("Sampling disk activity…", in: procCard)
        } else {
            for proc in snap.topDisk {
                addToCard(
                    StatsRowFactory.makeProcessRow(
                        pid: proc.pid,
                        name: proc.name,
                        value: TelemetryFormat.compactRate(proc.diskReadPerSec),
                        secondaryValue: TelemetryFormat.compactRate(proc.diskWritePerSec)
                    ),
                    in: procCard)
            }
        }
        addFull(procCard)
    }

    // MARK: - 6. Network Flyout (Practical Wi-Fi Quality + Built-in Speed Test + IPs)

    private func buildNetworkFlyout(_ net: NetworkSnapshot) {
        // 1. Live Bandwidth + Selectable Timeframe (`1m`, `5m`)
        let bwCard = makeInsetCard()
        let ranges: [StatsChartRange] = [.oneMin, .fiveMin]
        let picker = TimeRangePillControl(
            titles: ranges.map(\.label),
            selectedIndex: ranges.firstIndex(of: networkRange) ?? 0)
        let chart = DualAreaSparklineView(
            primaryColor: StatsPalette.blue,
            secondaryColor: StatsPalette.coral,
            formatter: { _, down, up in
                "↓ \(TelemetryFormat.bytesPerSec(down)) · ↑ \(TelemetryFormat.bytesPerSec(up ?? 0))"
            }
        )
        chart.heightAnchor.constraint(equalToConstant: 84).isActive = true
        let applyNetworkChart: (StatsChartRange) -> Void = { [weak self, weak chart] range in
            guard let self, let chart else { return }
            let hist = self.lastSnapshot.network.history(for: range)
            let peak = max(32_000, max(hist.down.max() ?? 0, hist.up.max() ?? 0) * 1.15)
            chart.update(
                primary: hist.down,
                secondary: hist.up,
                maxCeiling: peak,
                ceilingLabel: TelemetryFormat.bytesPerSec(peak),
                leftAxisLabel: range.startAxisLabel,
                rightAxisLabel: "now"
            )
        }
        picker.onSelectIndex = { [weak self] idx in
            guard let self, idx < ranges.count else { return }
            let nextRange = ranges[idx]
            self.networkRange = nextRange
            StatsChartPreferences.setNetworkRange(nextRange)
            applyNetworkChart(nextRange)
        }
        addToCard(StatsRowFactory.makeCardTitle("Bandwidth", trailing: picker), in: bwCard)

        let rwRow = NSStackView()
        rwRow.orientation = .horizontal
        rwRow.distribution = .fillEqually
        rwRow.spacing = 8
        rwRow.addArrangedSubview(
            makeRateMetric(value: TelemetryFormat.bytesPerSec(net.bytesOutPerSec), label: "Upload", color: StatsPalette.coral))
        rwRow.addArrangedSubview(
            makeRateMetric(value: TelemetryFormat.bytesPerSec(net.bytesInPerSec), label: "Download", color: StatsPalette.blue))
        addToCard(rwRow, in: bwCard)

        applyNetworkChart(networkRange)
        addToCard(chart, in: bwCard)
        addFull(bwCard)

        // 2. Wi-Fi Signal Strength (0–10 scale + 4 signal bars + inline Restart button in header)
        let resetState = WiFiResetController.shared.state
        if net.wifiRSSI != nil || WiFiResetController.shared.hasWiFiInterface {
            let wifiCard = makeInsetCard()

            let resetBtn = SubtlePillButton(title: "", symbolName: "arrow.clockwise", role: .neutral)
            resetBtn.toolTip = "Restart Wi-Fi"
            if resetState.isBusy {
                resetBtn.alphaValue = 0.55
            } else {
                resetBtn.onClick = { WiFiResetController.shared.startResetCycle() }
            }

            if !resetState.isBusy, let rssi = net.wifiRSSI {
                let quality = TelemetryMath.wifiQuality(rssi: rssi, noise: net.wifiNoise)
                let qColor = StatsPalette.wifiScoreColor(quality.scoreOutOf10)

                let trailing = NSStackView()
                trailing.orientation = .horizontal
                trailing.alignment = .centerY
                trailing.spacing = 6
                let bars = WiFiSignalBarsView()
                bars.update(bars: quality.bars, color: qColor)
                let badge = StatusBadgePill(text: "\(quality.scoreOutOf10)/10", color: qColor)
                trailing.addArrangedSubview(bars)
                trailing.addArrangedSubview(badge)
                trailing.addArrangedSubview(resetBtn)

                let title = net.wifiSSID ?? "Wi-Fi"
                addToCard(StatsRowFactory.makeCardTitle(title, trailing: trailing), in: wifiCard)

                let snrPart = quality.snrDb.map { " · SNR \($0) dB" } ?? ""
                addToCard(
                    StatsRowFactory.makeKeyValueRow(
                        key: "Signal", value: "\(rssi) dBm\(snrPart)"),
                    in: wifiCard)
                if let tx = net.wifiTxRateMbps {
                    let band = net.wifiBandLabel.map { " · \($0)" } ?? ""
                    addToCard(
                        StatsRowFactory.makeKeyValueRow(
                            key: "Link Speed", value: String(format: "%.0f Mbps%@", tx, band)),
                        in: wifiCard)
                }
                if let ch = net.wifiChannel {
                    addToCard(StatsRowFactory.makeKeyValueRow(key: "Channel", value: "\(ch)"), in: wifiCard)
                }
                if case .failed(let msg) = resetState {
                    let errLbl = NSTextField(labelWithString: msg)
                    errLbl.font = .systemFont(ofSize: 10.5)
                    errLbl.textColor = StatsPalette.coral
                    addToCard(errLbl, in: wifiCard)
                }
            } else {
                let statusText: String
                let statusColor: NSColor
                switch resetState {
                case .turningOff:
                    statusText = "Turning off…"
                    statusColor = StatsInk.secondary
                case .reconnecting:
                    statusText = "Reconnecting…"
                    statusColor = StatsPalette.blue
                case .failed(let msg):
                    statusText = msg
                    statusColor = StatsPalette.coral
                case .idle:
                    statusText = "Disconnected"
                    statusColor = StatsInk.muted
                }
                let trailing = NSStackView()
                trailing.orientation = .horizontal
                trailing.alignment = .centerY
                trailing.spacing = 6
                let statusLbl = NSTextField(labelWithString: statusText)
                statusLbl.font = .systemFont(ofSize: 11, weight: .medium)
                statusLbl.textColor = statusColor
                trailing.addArrangedSubview(statusLbl)
                trailing.addArrangedSubview(resetBtn)
                addToCard(StatsRowFactory.makeCardTitle("Wi-Fi", trailing: trailing), in: wifiCard)
            }
            addFull(wifiCard)
        }

        // 3. Built-in One-Click Network Speed Test Card (only when Online tools are enabled)
        if config.enableOnlineNetworkTools {
            let speedCard = makeInsetCard()
            let speedState = NetworkSpeedTester.shared.state
            let actionBtn = SubtlePillButton(
                title: NetworkSpeedTester.shared.isRunning ? "Stop" : "Run",
                symbolName: NetworkSpeedTester.shared.isRunning ? "stop.fill" : "speedometer",
                role: .neutral
            )
            actionBtn.onClick = { NetworkSpeedTester.shared.startOrCancel() }
            addToCard(StatsRowFactory.makeCardTitle("Speed Test", trailing: actionBtn), in: speedCard)

            switch speedState {
            case .idle:
                break

            case .testingDownload(let progress, let liveMbps):
                let status = liveMbps > 0
                    ? "Downloading… \(TelemetryFormat.mbps(liveMbps))"
                    : "Testing download…"
                addToCard(
                    StatsRowFactory.makeKeyValueRow(key: status, value: "\(Int(progress * 100))%"),
                    in: speedCard)
                let bar = HorizontalMeterBar()
                bar.heightAnchor.constraint(equalToConstant: 4.5).isActive = true
                bar.setFraction(progress, color: StatsPalette.blue)
                addToCard(bar, in: speedCard)

            case .testingUpload(let downMbps, let progress):
                addToCard(
                    StatsRowFactory.makeKeyValueRow(
                        key: "Download", value: TelemetryFormat.mbps(downMbps), dotColor: StatsPalette.blue),
                    in: speedCard)
                addToCard(
                    StatsRowFactory.makeKeyValueRow(key: "Testing upload…", value: ""),
                    in: speedCard)
                let bar = HorizontalMeterBar()
                bar.heightAnchor.constraint(equalToConstant: 4.5).isActive = true
                bar.setFraction(max(0.25, progress), color: StatsPalette.coral)
                addToCard(bar, in: speedCard)

            case .completed(let result):
                let pingTxt = result.pingMs.map { "\($0) ms" } ?? "—"
                let resRow = NSStackView()
                resRow.orientation = .horizontal
                resRow.distribution = .fillEqually
                resRow.spacing = 6
                resRow.addArrangedSubview(
                    makeRateMetric(
                        value: TelemetryFormat.mbps(result.downloadMbps),
                        label: "Down",
                        color: StatsPalette.blue,
                        fontSize: 12))
                resRow.addArrangedSubview(
                    makeRateMetric(
                        value: TelemetryFormat.mbps(result.uploadMbps),
                        label: "Up",
                        color: StatsPalette.coral,
                        fontSize: 12))
                resRow.addArrangedSubview(
                    makeRateMetric(
                        value: pingTxt,
                        label: "Ping",
                        color: StatsPalette.sage,
                        fontSize: 12))
                addToCard(resRow, in: speedCard)

            case .failed(let msg):
                let errLbl = NSTextField(labelWithString: msg)
                errLbl.font = .systemFont(ofSize: 10.5)
                errLbl.textColor = StatsPalette.coral
                addToCard(errLbl, in: speedCard)
            }
            addFull(speedCard)
        }

        // 4. Click-to-Copy IPs (Public IP shown only when Online tools are enabled)
        let ipCard = makeInsetCard(insets: NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6))
        if config.enableOnlineNetworkTools {
            if let pub = net.publicIP {
                addToCard(CopyableValueRow(title: "Public IP", value: pub), in: ipCard)
            } else {
                addToCard(
                    StatsRowFactory.makeKeyValueRow(key: "Public IP", value: "Resolving…", valueColor: StatsInk.muted),
                    in: ipCard)
            }
        }
        addToCard(CopyableValueRow(title: "Private IP", value: net.ipAddress), in: ipCard)
        addFull(ipCard)
    }

    // MARK: - Card & Layout Helpers (Exact SettingsCard Surface DNA)

    private func makeInsetCard(
        insets: NSEdgeInsets = NSEdgeInsets(top: 9, left: 11, bottom: 9, right: 11)
    ) -> FlyoutGlassCard {
        FlyoutGlassCard(insets: insets)
    }

    private func addToCard(_ view: NSView, in card: FlyoutGlassCard) {
        view.translatesAutoresizingMaskIntoConstraints = false
        card.stack.addArrangedSubview(view)
        let insets = card.stack.edgeInsets
        view.leadingAnchor.constraint(equalTo: card.stack.leadingAnchor, constant: insets.left).isActive = true
        view.trailingAnchor.constraint(equalTo: card.stack.trailingAnchor, constant: -insets.right).isActive = true
    }

    private func addFull(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(view)
        view.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor, constant: 12).isActive = true
        view.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor, constant: -12).isActive = true
    }

    private func addEmptyRow(_ text: String, in card: FlyoutGlassCard) {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = .systemFont(ofSize: 11)
        lbl.textColor = StatsInk.muted
        addToCard(lbl, in: card)
    }

    private func makeRateMetric(
        value: String, label: String, color: NSColor, fontSize: CGFloat = 13
    ) -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .centerX
        box.spacing = 2

        let v = NSTextField(labelWithString: value)
        v.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        v.textColor = StatsInk.primary
        v.lineBreakMode = .byClipping

        let lbl = NSTextField(labelWithString: label)
        let row = StatsRowFactory.makeLegendDot(color: color, text: lbl)
        box.addArrangedSubview(v)
        box.addArrangedSubview(row)
        return box
    }
}

private final class FlyoutGlassCard: NSView {
    let stack = NSStackView()

    init(insets: NSEdgeInsets) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.edgeInsets = insets
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = StatsInk.cardFill.cgColor
            layer?.borderColor = StatsInk.cardBorder.cgColor
        }
    }
}

private final class FlyoutHoverContainer: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    private var tracking: NSTrackingArea?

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

    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}
