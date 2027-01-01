import AppKit

/// Unified translucent Hairline Glass System Stats dashboard matching Bespoke Settings'
/// exact frosted material, card borders, muted palette, and generous spacing.
/// Hovering any section smoothly opens its matching left-side inspection flyout.
@MainActor
final class StatsPopoverViewController: NSViewController {
    var onOpenSettings: (() -> Void)?
    var onStartCleaningMode: (() -> Void)?
    var onRequestClosedLidAwake: (() -> Void)?
    var onSectionHoverEntered: ((StatsFlyoutSection, NSView) -> Void)?
    var onSectionHoverExited: ((StatsFlyoutSection) -> Void)?
    var onSizeChanged: (() -> Void)?

    private var config = StatsConfig()
    private var lastSnapshot = TelemetrySnapshot()
    private var lastRenderedAccessories: [BluetoothBattery]?
    private var cpuRange: StatsChartRange = StatsChartPreferences.cpuRange()

    private let stack = NSStackView()
    private var hoverSections: [StatsFlyoutSection: HoverSectionView] = [:]

    // 1. Battery & Bluetooth Accessories
    private let batterySection = HoverSectionView(section: .battery)
    private let accessoriesStack = NSStackView()
    private let noAccessoriesLabel = NSTextField(labelWithString: "Hover for health, power & charge history")

    // 2. CPU + Selectable Timeframe Chart (`1m · 5m · 15m`) + E/P Core Rings
    private let cpuSection = HoverSectionView(section: .cpu)
    private let cpuSummaryLabel = NSTextField(labelWithString: "0%")
    private let cpuRangePicker = TimeRangePillControl(
        titles: StatsChartRange.allCases.map(\.label),
        selectedIndex: StatsChartRange.allCases.firstIndex(of: StatsChartPreferences.cpuRange()) ?? 1)
    private let cpuSparkline = DualAreaSparklineView(
        primaryColor: StatsPalette.blue,
        secondaryColor: StatsPalette.coral,
        stacked: true,
        formatter: { _, u, s in
            let tot = min(100, u + (s ?? 0))
            return String(format: "%.0f%%  (U %.0f · S %.0f)", tot, u, s ?? 0)
        }
    )
    private let cpuUserLegend = NSTextField(labelWithString: "User 0%")
    private let cpuSysLegend = NSTextField(labelWithString: "System 0%")
    private let coreStrip = CoreRingsStripView()
    private let effLegend = NSTextField(labelWithString: "Efficiency 0%")
    private let perfLegend = NSTextField(labelWithString: "Performance 0%")

    // 3. Thermal & GPU Overview (4 airy rings)
    private let sensorsSection = HoverSectionView(section: .sensors)
    private let cpuTempRing = CircularRingGauge(size: .compact, subtitle: "CPU", color: StatsPalette.blue)
    private let ssdTempRing = CircularRingGauge(size: .compact, subtitle: "SSD", color: StatsPalette.teal)
    private let batTempRing = CircularRingGauge(size: .compact, subtitle: "Battery", color: StatsPalette.sage)
    private let gpuRing = CircularRingGauge(size: .compact, subtitle: "GPU", color: StatsPalette.teal)

    // 4. Memory Pressure & Multi-Segment Usage Dual Rings
    private let memorySection = HoverSectionView(section: .memory)
    private let memoryHeaderDetail = NSTextField(labelWithString: "—")
    private let pressureRing = CircularRingGauge(size: .large, subtitle: "Pressure", color: StatsPalette.blue)
    private let memoryRing = CircularRingGauge(size: .large, subtitle: "Used", color: StatsPalette.blue)

    // 5. Storage Row
    private let diskSection = HoverSectionView(
        section: .disk, insets: NSEdgeInsets(top: 9, left: 13, bottom: 9, right: 13))
    private let diskNameLabel = NSTextField(labelWithString: "Macintosh HD")
    private let diskAvailLabel = NSTextField(labelWithString: "—")
    private let diskRateLabel = NSTextField(labelWithString: "")
    private let diskBar = HorizontalMeterBar()

    // 6. Network Row (ping + live rates; 0-10 signal score lives in the nested Wi-Fi flyout)
    private let netSection = HoverSectionView(
        section: .network, insets: NSEdgeInsets(top: 9, left: 13, bottom: 9, right: 13))
    private let netStatusDot = AdaptiveDotView(color: StatsPalette.sage, diameter: 7)
    private let netTitleLabel = NSTextField(labelWithString: "Wi-Fi")
    private let netRateLabel = NSTextField(labelWithString: "")
    private let netPingLabel = NSTextField(labelWithString: "—")

    // 7. Quick Tools Strip (Awake [split display-sleep toggle] · Mute Mic · Clean)
    private let quickAwakeButton = KeepAwakeSplitPillButton()
    private let quickMicButton = QuickToolPillButton(
        title: "Mute Mic", symbolName: "mic.fill", activeSymbolName: "mic.slash.fill",
        activeTint: .systemRed)
    private let quickCleanButton = QuickToolPillButton(
        title: "Clean", symbolName: "lock.display", activeSymbolName: "lock.display",
        activeTint: .controlAccentColor)
    private var quickAwakeObserverID: UUID?
    private var quickMicObserverID: UUID?

    // 8. Footer (Uptime + Settings glass pill)
    private let uptimeLabel = NSTextField(labelWithString: "—")

    static let panelWidth: CGFloat = 342

    override func loadView() {
        let root = DashboardRootView()
        root.onRightClick = { [weak self] in self?.onOpenSettings?() }
        root.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.panelWidth),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        buildBatterySection()
        buildCPUSection()
        buildSensorsAndGPUSection()
        buildMemorySection()
        buildDiskSection()
        buildNetworkSection()
        buildQuickToolsBar()
        buildFooter()

        for section in [
            batterySection, cpuSection, sensorsSection, memorySection, diskSection, netSection,
        ] {
            hoverSections[section.sectionID] = section
            section.onHoverEntered = { [weak self] sec, view in
                self?.onSectionHoverEntered?(sec, view)
            }
            section.onHoverExited = { [weak self] sec in
                self?.onSectionHoverExited?(sec)
            }
        }

        self.view = root
    }

    func setActiveHoverSection(_ section: StatsFlyoutSection?) {
        for (id, view) in hoverSections {
            view.isActiveHover = (id == section)
        }
    }

    func applyConfig(_ config: StatsConfig) {
        self.config = config
        batterySection.isHidden = !config.showBattery
        cpuSection.isHidden = !config.showCPU
        sensorsSection.isHidden = !(config.showSensors || config.showGPU)
        cpuTempRing.isHidden = !config.showSensors
        ssdTempRing.isHidden = !config.showSensors
        batTempRing.isHidden = !config.showSensors
        gpuRing.isHidden = !config.showGPU
        memorySection.isHidden = !config.showMemory
        diskSection.isHidden = !config.showDisk
        netSection.isHidden = !config.showNetwork
        onSizeChanged?()
    }

    func update(with snap: TelemetrySnapshot) {
        lastSnapshot = snap
        if config.showBattery {
            updateBattery(snap.battery)
        }
        if config.showCPU {
            updateCPU(snap.cpu)
        }
        if config.showSensors || config.showGPU {
            updateSensorsAndGPU(snap.sensors, gpu: snap.gpu, battery: snap.battery)
        }
        if config.showMemory {
            updateMemory(snap.memory)
        }
        if config.showDisk {
            updateDisk(snap.disk)
        }
        if config.showNetwork {
            updateNetwork(snap.network)
        }
        uptimeLabel.stringValue = TelemetryMath.formatUptime(snap.uptimeSeconds)
    }

    // MARK: - Live Section Updaters

    private func updateBattery(_ bat: BatterySnapshot) {
        let nextAccessories = Array(bat.accessories.prefix(3))
        if lastRenderedAccessories == nextAccessories {
            return
        }
        lastRenderedAccessories = nextAccessories

        let prevCount = accessoriesStack.arrangedSubviews.count
        for v in accessoriesStack.arrangedSubviews {
            accessoriesStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        if nextAccessories.isEmpty {
            accessoriesStack.isHidden = true
            noAccessoriesLabel.isHidden = false
        } else {
            accessoriesStack.isHidden = false
            noAccessoriesLabel.isHidden = true
            for acc in nextAccessories {
                let item = NSStackView()
                item.orientation = .vertical
                item.alignment = .leading
                item.spacing = 4

                let head = NSStackView()
                head.orientation = .horizontal
                head.alignment = .centerY
                head.spacing = 6

                let symName = StatsRowFactory.accessorySymbolName(for: acc.name, part: acc.part)
                let icon = NSImageView()
                let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
                icon.image = NSImage(systemSymbolName: symName, accessibilityDescription: acc.name)?
                    .withSymbolConfiguration(cfg)
                icon.contentTintColor = StatsInk.secondary
                icon.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    icon.widthAnchor.constraint(equalToConstant: 15),
                    icon.heightAnchor.constraint(equalToConstant: 14),
                ])

                let name = NSTextField(labelWithString: acc.name)
                name.font = .systemFont(ofSize: 11.5, weight: .medium)
                name.textColor = StatsInk.primary
                name.lineBreakMode = .byTruncatingTail
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

                let sp = NSView()
                sp.setContentHuggingPriority(.defaultLow, for: .horizontal)

                let chargeColor = StatsPalette.batteryLevelColor(acc.percent)
                let pct = NSTextField(labelWithString: "\(acc.percent)%")
                pct.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
                pct.textColor = acc.percent <= 30 ? chargeColor : StatsInk.secondary

                head.addArrangedSubview(icon)
                head.addArrangedSubview(name)
                head.addArrangedSubview(sp)
                head.addArrangedSubview(pct)

                let bar = HorizontalMeterBar()
                bar.heightAnchor.constraint(equalToConstant: 4.5).isActive = true
                bar.setFraction(Double(acc.percent) / 100.0, color: chargeColor)

                item.addArrangedSubview(head)
                item.addArrangedSubview(bar)
                head.leadingAnchor.constraint(equalTo: item.leadingAnchor).isActive = true
                head.trailingAnchor.constraint(equalTo: item.trailingAnchor).isActive = true
                bar.leadingAnchor.constraint(equalTo: item.leadingAnchor).isActive = true
                bar.trailingAnchor.constraint(equalTo: item.trailingAnchor).isActive = true

                accessoriesStack.addArrangedSubview(item)
                item.leadingAnchor.constraint(equalTo: accessoriesStack.leadingAnchor).isActive = true
                item.trailingAnchor.constraint(equalTo: accessoriesStack.trailingAnchor).isActive = true
            }
        }
        if prevCount != accessoriesStack.arrangedSubviews.count {
            onSizeChanged?()
        }
    }

    private func updateCPU(_ cpu: CPUSnapshot) {
        cpuSummaryLabel.stringValue = String(format: "%.0f%%", cpu.totalPercent)

        let series = cpu.history(for: cpuRange)
        let totals = zip(series.user, series.system).map { min(100, $0 + $1) }
        let ceiling = TelemetryMath.autoPercentCeiling(for: totals, floor: 25)
        cpuSparkline.update(
            primary: series.user,
            secondary: series.system,
            maxCeiling: ceiling,
            ceilingLabel: String(format: "%.0f%%", ceiling),
            leftAxisLabel: cpuRange.startAxisLabel,
            rightAxisLabel: "now"
        )

        cpuUserLegend.stringValue = String(format: "User %.0f%%", cpu.userPercent)
        cpuSysLegend.stringValue = String(format: "System %.0f%%", cpu.systemPercent)

        coreStrip.update(loads: cpu.perCoreLoads, efficiencyCount: cpu.efficiencyCoreCount)
        if cpu.efficiencyCoreCount > 0 {
            effLegend.stringValue = String(format: "Efficiency %.0f%%", cpu.efficiencyPercent)
            perfLegend.stringValue = String(format: "Performance %.0f%%", cpu.performancePercent)
        } else {
            effLegend.stringValue = String(format: "%d cores", cpu.perCoreLoads.count)
            perfLegend.stringValue = String(format: "Load %.2f", cpu.loadAverage1m)
        }
    }

    private func updateSensorsAndGPU(
        _ sensors: SensorsSnapshot, gpu: GPUSnapshot, battery: BatterySnapshot
    ) {
        let cpuT = sensors.cpuTempC
        cpuTempRing.update(
            progress: (cpuT ?? 0) / 105.0,
            valueText: TelemetryFormat.temp(cpuT),
            color: StatsPalette.tempColor(cpuT, kind: .cpu)
        )
        let ssdT = sensors.ssdTempC
        ssdTempRing.update(
            progress: (ssdT ?? 0) / 75.0,
            valueText: TelemetryFormat.temp(ssdT),
            color: StatsPalette.tempColor(ssdT, kind: .ssd)
        )
        let batT = sensors.batteryTempC ?? battery.temperatureC
        batTempRing.update(
            progress: (batT ?? 0) / 50.0,
            valueText: TelemetryFormat.temp(batT),
            color: StatsPalette.tempColor(batT, kind: .battery)
        )
        gpuRing.update(
            progress: gpu.devicePercent / 100.0,
            valueText: String(format: "%.0f%%", gpu.devicePercent),
            color: StatsPalette.teal
        )
    }

    private func updateMemory(_ mem: MemorySnapshot) {
        memoryHeaderDetail.stringValue =
            "\(TelemetryFormat.gigabytes(mem.usedBytes)) / \(TelemetryFormat.gigabytes(mem.totalBytes))"
        pressureRing.update(
            progress: mem.pressurePercent / 100.0,
            valueText: String(format: "%.0f%%", mem.pressurePercent),
            color: StatsPalette.pressureColor(mem.pressurePercent),
            gradient: { StatsPalette.pressureGradientColor(at: $0) }
        )
        let total = max(1.0, Double(mem.totalBytes))
        memoryRing.update(
            segments: [
                (Double(mem.appBytes) / total, StatsPalette.blue),
                (Double(mem.wiredBytes) / total, StatsPalette.coral),
                (Double(mem.compressedBytes) / total, StatsPalette.amber),
            ],
            valueText: String(format: "%.0f%%", mem.usedPercent)
        )
    }

    private func updateDisk(_ disk: DiskSnapshot) {
        diskNameLabel.stringValue = disk.volumeName
        diskAvailLabel.stringValue = "\(TelemetryFormat.gigabytes(disk.freeBytes)) available"
        diskRateLabel.stringValue = String(format: "%.0f%% used", disk.usedPercent)
        diskBar.setFraction(
            disk.usedPercent / 100.0,
            color: StatsPalette.storageUsedColor(disk.usedPercent))
    }

    private func updateNetwork(_ net: NetworkSnapshot) {
        let isOnline = net.ipAddress != "Offline"
        if !isOnline {
            netStatusDot.setColor(StatsPalette.wifiScoreColor(0))
        } else if let rssi = net.wifiRSSI {
            let quality = TelemetryMath.wifiQuality(rssi: rssi, noise: net.wifiNoise)
            netStatusDot.setColor(StatsPalette.wifiScoreColor(quality.scoreOutOf10))
        } else {
            netStatusDot.setColor(StatsPalette.wifiScoreColor(10))
        }

        if net.wifiRSSI != nil {
            netTitleLabel.stringValue = net.wifiSSID ?? "Wi-Fi"
        } else {
            netTitleLabel.stringValue = isOnline ? net.interfaceName : "Offline"
        }

        let totalNet = net.bytesInPerSec + net.bytesOutPerSec
        if totalNet >= 1_000 {
            netRateLabel.stringValue =
                "↑ \(TelemetryFormat.bytesPerSec(net.bytesOutPerSec))  ↓ \(TelemetryFormat.bytesPerSec(net.bytesInPerSec))"
        } else {
            netRateLabel.stringValue = ""
        }

        if config.enableOnlineNetworkTools {
            netPingLabel.isHidden = false
            if let ms = net.pingMs {
                netPingLabel.stringValue = "\(ms) ms"
                netPingLabel.textColor = ms < 60 ? StatsInk.primary : StatsPalette.amber
            } else {
                netPingLabel.stringValue = isOnline ? "…" : "—"
                netPingLabel.textColor = StatsInk.muted
            }
        } else {
            netPingLabel.isHidden = true
            netPingLabel.stringValue = ""
        }
    }

    // MARK: - Section Builders

    private func buildBatterySection() {
        addToSection(
            StatsRowFactory.makeCardTitle("Devices & Power"),
            in: batterySection)

        accessoriesStack.orientation = .vertical
        accessoriesStack.alignment = .leading
        accessoriesStack.spacing = 7
        accessoriesStack.isHidden = true
        addToSection(accessoriesStack, in: batterySection)

        noAccessoriesLabel.font = .systemFont(ofSize: 11)
        noAccessoriesLabel.textColor = StatsInk.muted
        addToSection(noAccessoriesLabel, in: batterySection)

        addFullWidth(batterySection)
    }

    private func buildCPUSection() {
        let head = NSStackView()
        head.orientation = .horizontal
        head.alignment = .centerY
        head.spacing = 6

        let title = NSTextField(labelWithString: "CPU")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = StatsInk.primary

        cpuSummaryLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        cpuSummaryLabel.textColor = StatsInk.secondary

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let ranges = StatsChartRange.allCases
        cpuRangePicker.onSelectIndex = { [weak self] idx in
            guard let self, idx < ranges.count else { return }
            let nextRange = ranges[idx]
            self.cpuRange = nextRange
            StatsChartPreferences.setCPURange(nextRange)
            self.updateCPU(self.lastSnapshot.cpu)
        }

        head.addArrangedSubview(title)
        head.addArrangedSubview(cpuSummaryLabel)
        head.addArrangedSubview(sp)
        head.addArrangedSubview(cpuRangePicker)
        addToSection(head, in: cpuSection)

        cpuSparkline.heightAnchor.constraint(equalToConstant: 84).isActive = true
        addToSection(cpuSparkline, in: cpuSection)

        let legendRow = NSStackView()
        legendRow.orientation = .horizontal
        legendRow.alignment = .centerY
        let sp1 = NSView()
        sp1.setContentHuggingPriority(.defaultLow, for: .horizontal)
        legendRow.addArrangedSubview(StatsRowFactory.makeLegendDot(color: StatsPalette.blue, text: cpuUserLegend))
        legendRow.addArrangedSubview(sp1)
        legendRow.addArrangedSubview(StatsRowFactory.makeLegendDot(color: StatsPalette.coral, text: cpuSysLegend))
        addToSection(legendRow, in: cpuSection)

        addToSection(coreStrip, in: cpuSection)

        let clusterRow = NSStackView()
        clusterRow.orientation = .horizontal
        clusterRow.alignment = .centerY
        let sp2 = NSView()
        sp2.setContentHuggingPriority(.defaultLow, for: .horizontal)
        clusterRow.addArrangedSubview(StatsRowFactory.makeLegendDot(color: StatsPalette.blue, text: effLegend))
        clusterRow.addArrangedSubview(sp2)
        clusterRow.addArrangedSubview(StatsRowFactory.makeLegendDot(color: StatsPalette.coral, text: perfLegend))
        addToSection(clusterRow, in: cpuSection)

        addFullWidth(cpuSection)
    }

    private func buildSensorsAndGPUSection() {
        let head = NSStackView()
        head.orientation = .horizontal
        head.alignment = .centerY
        head.spacing = 7

        let title = NSTextField(labelWithString: "Thermal")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = StatsInk.primary

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)

        head.addArrangedSubview(title)
        head.addArrangedSubview(sp)
        addToSection(head, in: sensorsSection)

        let row = NSStackView(views: [cpuTempRing, ssdTempRing, batTempRing, gpuRing])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .equalSpacing
        row.spacing = 6
        addToSection(row, in: sensorsSection)

        addFullWidth(sensorsSection)
    }

    private func buildMemorySection() {
        memoryHeaderDetail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        memoryHeaderDetail.textColor = StatsInk.secondary
        addToSection(
            StatsRowFactory.makeCardTitle("Memory", trailing: memoryHeaderDetail),
            in: memorySection)

        let ringsRow = NSStackView(views: [pressureRing, memoryRing])
        ringsRow.orientation = .horizontal
        ringsRow.alignment = .centerY
        ringsRow.spacing = 32

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        ringsRow.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(ringsRow)
        NSLayoutConstraint.activate([
            ringsRow.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            ringsRow.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
            ringsRow.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -2),
        ])
        addToSection(container, in: memorySection)
        addFullWidth(memorySection)
    }

    private func buildDiskSection() {
        let top = NSStackView()
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 8

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        icon.image = NSImage(systemSymbolName: "internaldrive.fill", accessibilityDescription: "Disk")?
            .withSymbolConfiguration(cfg)
        icon.contentTintColor = StatsInk.secondary
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])

        let textCol = NSStackView()
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 1

        diskNameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        diskNameLabel.textColor = StatsInk.primary
        diskAvailLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        diskAvailLabel.textColor = StatsInk.secondary
        textCol.addArrangedSubview(diskNameLabel)
        textCol.addArrangedSubview(diskAvailLabel)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)

        diskRateLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        diskRateLabel.textColor = StatsInk.secondary
        diskRateLabel.alignment = .right

        top.addArrangedSubview(icon)
        top.addArrangedSubview(textCol)
        top.addArrangedSubview(sp)
        top.addArrangedSubview(diskRateLabel)
        addToSection(top, in: diskSection)

        diskBar.heightAnchor.constraint(equalToConstant: 5).isActive = true
        addToSection(diskBar, in: diskSection)
        addFullWidth(diskSection)
    }

    private func buildNetworkSection() {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7

        netTitleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        netTitleLabel.textColor = StatsInk.primary

        netRateLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        netRateLabel.textColor = StatsInk.secondary

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)

        netPingLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        netPingLabel.textColor = StatsInk.primary
        netPingLabel.alignment = .right

        row.addArrangedSubview(netStatusDot)
        row.addArrangedSubview(netTitleLabel)
        row.addArrangedSubview(netRateLabel)
        row.addArrangedSubview(sp)
        row.addArrangedSubview(netPingLabel)
        addToSection(row, in: netSection)
        addFullWidth(netSection)
    }

    func tearDownQuickToolObservers() {
        if let id = quickAwakeObserverID {
            KeepAwakeController.shared.removeObserver(id)
            quickAwakeObserverID = nil
        }
        if let id = quickMicObserverID {
            MicrophoneMuteController.shared.removeObserver(id)
            quickMicObserverID = nil
        }
    }

    func refreshQuickTools() {
        quickAwakeButton.update(
            isActive: KeepAwakeController.shared.isActive,
            allowDisplaySleep: KeepAwakeController.shared.activeMode == .systemOnly,
            closedLid: KeepAwakeController.shared.isClosedLidActive
        )
        quickMicButton.isActive = MicrophoneMuteController.shared.isMuted
        quickMicButton.setTitle(MicrophoneMuteController.shared.isMuted ? "Muted" : "Mute Mic")
    }

    private func buildQuickToolsBar() {
        let bar = NSStackView(views: [quickAwakeButton, quickMicButton, quickCleanButton])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.distribution = .fillEqually
        bar.spacing = 6

        quickAwakeButton.onToggleActive = {
            KeepAwakeController.shared.toggle(showToast: false)
        }
        quickAwakeButton.onSelectMode = { mode in
            KeepAwakeController.shared.setAllowDisplaySleep(mode == .systemOnly)
            if KeepAwakeController.shared.isClosedLidActive {
                KeepAwakeController.shared.setActive(true, mode: mode, showToast: false)
            }
        }
        quickAwakeButton.onToggleClosedLid = { [weak self] in
            if KeepAwakeController.shared.isClosedLidActive {
                KeepAwakeController.shared.disableClosedLid(reason: nil, showToast: true)
            } else {
                self?.onRequestClosedLidAwake?()
            }
        }
        quickMicButton.onClick = {
            MicrophoneMuteController.shared.toggle(showToast: false)
        }
        quickCleanButton.onClick = { [weak self] in
            self?.onStartCleaningMode?()
        }

        quickAwakeObserverID = KeepAwakeController.shared.addObserver { [weak self] in
            self?.refreshQuickTools()
        }
        quickMicObserverID = MicrophoneMuteController.shared.addObserver { [weak self] in
            self?.refreshQuickTools()
        }
        refreshQuickTools()
        addFullWidth(bar)
    }

    private func buildFooter() {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 0, right: 2)

        let lbl = NSTextField(labelWithString: "Uptime")
        lbl.font = .systemFont(ofSize: 10.5, weight: .medium)
        lbl.textColor = StatsInk.muted

        uptimeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        uptimeLabel.textColor = StatsInk.secondary

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let settingsPill = SubtlePillButton(title: "Settings", symbolName: "gearshape", role: .neutral)
        settingsPill.onClick = { [weak self] in self?.onOpenSettings?() }

        row.addArrangedSubview(lbl)
        row.addArrangedSubview(uptimeLabel)
        row.addArrangedSubview(sp)
        row.addArrangedSubview(settingsPill)
        addFullWidth(row)
    }

    // MARK: - Layout Helpers

    private func addToSection(_ child: NSView, in section: HoverSectionView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        section.contentStack.addArrangedSubview(child)
        let insets = section.contentStack.edgeInsets
        child.leadingAnchor.constraint(equalTo: section.contentStack.leadingAnchor, constant: insets.left)
            .isActive = true
        child.trailingAnchor.constraint(equalTo: section.contentStack.trailingAnchor, constant: -insets.right)
            .isActive = true
    }

    private func addFullWidth(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 12).isActive = true
        view.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -12).isActive = true
    }
}

private final class DashboardRootView: NSView {
    var onRightClick: (() -> Void)?

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }
}

/// Split Quick Tool pill for Keep Awake:
/// - Left main segment toggles Keep Awake ON/OFF (with the live Display + Coffee glyph).
/// - Right compact mode segment toggles **Keep Display Awake** (sun) vs **Allow Display to Sleep** (moon).
@MainActor
private final class KeepAwakeSplitPillButton: NSView {
    var onToggleActive: (() -> Void)?
    var onSelectMode: ((KeepAwakeMode) -> Void)?
    var onToggleClosedLid: (() -> Void)?

    private var isActive = false
    private var allowDisplaySleep = false
    private var closedLid = false
    private var hoverZone: HoverZone = .none
    private var pressedZone: HoverZone = .none
    private var tracking: NSTrackingArea?

    private enum HoverZone { case none, main, mode }

    private let mainArea = NSView()
    private let divider = NSView()
    private let modeArea = NSView()
    private let glyphView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Awake")
    private let modeIconView = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false

        mainArea.wantsLayer = true
        mainArea.translatesAutoresizingMaskIntoConstraints = false

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false

        modeArea.wantsLayer = true
        modeArea.translatesAutoresizingMaskIntoConstraints = false

        glyphView.imageScaling = .scaleProportionallyDown
        glyphView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            glyphView.widthAnchor.constraint(equalToConstant: 19),
            glyphView.heightAnchor.constraint(equalToConstant: 12),
        ])

        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail

        let mainRow = NSStackView(views: [glyphView, titleLabel])
        mainRow.orientation = .horizontal
        mainRow.alignment = .centerY
        mainRow.spacing = 4
        mainRow.translatesAutoresizingMaskIntoConstraints = false
        mainArea.addSubview(mainRow)

        modeIconView.imageScaling = .scaleProportionallyDown
        modeIconView.translatesAutoresizingMaskIntoConstraints = false
        modeArea.addSubview(modeIconView)

        addSubview(mainArea)
        addSubview(divider)
        addSubview(modeArea)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),

            mainArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            mainArea.topAnchor.constraint(equalTo: topAnchor),
            mainArea.bottomAnchor.constraint(equalTo: bottomAnchor),

            divider.leadingAnchor.constraint(equalTo: mainArea.trailingAnchor),
            divider.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            divider.widthAnchor.constraint(equalToConstant: 1),

            modeArea.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            modeArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            modeArea.topAnchor.constraint(equalTo: topAnchor),
            modeArea.bottomAnchor.constraint(equalTo: bottomAnchor),
            modeArea.widthAnchor.constraint(equalToConstant: 24),

            mainRow.centerXAnchor.constraint(equalTo: mainArea.centerXAnchor),
            mainRow.centerYAnchor.constraint(equalTo: mainArea.centerYAnchor),
            mainRow.leadingAnchor.constraint(greaterThanOrEqualTo: mainArea.leadingAnchor, constant: 4),
            mainRow.trailingAnchor.constraint(lessThanOrEqualTo: mainArea.trailingAnchor, constant: -4),

            modeIconView.centerXAnchor.constraint(equalTo: modeArea.centerXAnchor),
            modeIconView.centerYAnchor.constraint(equalTo: modeArea.centerYAnchor),
            modeIconView.widthAnchor.constraint(equalToConstant: 12),
            modeIconView.heightAnchor.constraint(equalToConstant: 12),
        ])
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(isActive: Bool, allowDisplaySleep: Bool, closedLid: Bool = false) {
        self.isActive = isActive
        self.allowDisplaySleep = allowDisplaySleep
        self.closedLid = closedLid
        refresh()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func zone(for event: NSEvent) -> HoverZone {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return .none }
        return pt.x >= divider.frame.minX ? .mode : .main
    }

    override func mouseEntered(with event: NSEvent) {
        hoverZone = zone(for: event)
        refresh()
    }

    override func mouseMoved(with event: NSEvent) {
        let next = zone(for: event)
        if next != hoverZone {
            hoverZone = next
            refresh()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverZone = .none
        pressedZone = .none
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        pressedZone = zone(for: event)
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        let upZone = zone(for: event)
        let started = pressedZone
        pressedZone = .none
        refresh()
        guard upZone == started else { return }
        switch upZone {
        case .main: onToggleActive?()
        case .mode: showModeMenu()
        case .none: break
        }
    }

    private func showModeMenu() {
        let menu = NSMenu()
        for mode in KeepAwakeMode.allCases {
            let item = NSMenuItem(
                title: mode.title,
                action: #selector(pickMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            let selected = !closedLid && ((mode == .systemOnly) == allowDisplaySleep)
            item.state = selected ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let lidItem = NSMenuItem(
            title: closedLid ? "Keep Awake with Lid Closed" : "Keep Awake with Lid Closed…",
            action: #selector(pickClosedLid),
            keyEquivalent: ""
        )
        lidItem.target = self
        lidItem.state = closedLid ? .on : .off
        menu.addItem(lidItem)

        let anchor = NSPoint(x: modeArea.frame.minX, y: 0)
        menu.popUp(positioning: nil, at: anchor, in: self)
    }

    @objc private func pickMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let mode = KeepAwakeMode(rawValue: raw)
        else { return }
        onSelectMode?(mode)
    }

    @objc private func pickClosedLid() {
        onToggleClosedLid?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    private func refresh() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let accent = NSColor.systemOrange

        glyphView.image = KeepAwakeGlyph.menuBarIcon(
            allowDisplaySleep: allowDisplaySleep,
            closedLid: closedLid,
            size: NSSize(width: 19, height: 12)
        )
        titleLabel.stringValue = closedLid ? "Lid On" : "Awake"

        let modeSym =
            closedLid ? "laptopcomputer" : (allowDisplaySleep ? "moon.zzz.fill" : "sun.max.fill")
        let modeCfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        modeIconView.image = NSImage(systemSymbolName: modeSym, accessibilityDescription: nil)?
            .withSymbolConfiguration(modeCfg)

        mainArea.toolTip =
            closedLid ? "Turn Off Closed-Lid Awake" : (isActive ? "Turn Off Keep Awake" : "Keep Mac Awake")
        modeArea.toolTip = "Choose Keep Awake mode"

        if isActive {
            layer?.backgroundColor = accent.withAlphaComponent(0.18).cgColor
            layer?.borderColor = accent.withAlphaComponent(0.55).cgColor
            divider.layer?.backgroundColor = accent.withAlphaComponent(0.32).cgColor
            mainArea.layer?.backgroundColor =
                (pressedZone == .main ? accent.withAlphaComponent(0.18)
                : hoverZone == .main ? accent.withAlphaComponent(0.08) : .clear).cgColor
            modeArea.layer?.backgroundColor =
                (pressedZone == .mode ? accent.withAlphaComponent(0.22)
                : hoverZone == .mode ? accent.withAlphaComponent(0.12) : .clear).cgColor
            glyphView.contentTintColor = accent
            titleLabel.textColor = .labelColor
            modeIconView.contentTintColor = accent
        } else {
            let baseBg = isDark
                ? NSColor.white.withAlphaComponent(0.055)
                : NSColor.black.withAlphaComponent(0.035)
            let hoverTint = isDark
                ? NSColor.white.withAlphaComponent(0.06)
                : NSColor.black.withAlphaComponent(0.05)
            let pressTint = isDark
                ? NSColor.white.withAlphaComponent(0.11)
                : NSColor.black.withAlphaComponent(0.09)
            layer?.backgroundColor = baseBg.cgColor
            layer?.borderColor =
                (isDark
                    ? NSColor.white.withAlphaComponent(hoverZone != .none ? 0.18 : 0.10)
                    : NSColor.black.withAlphaComponent(hoverZone != .none ? 0.15 : 0.08))
                .cgColor
            divider.layer?.backgroundColor =
                (isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.09))
                .cgColor
            mainArea.layer?.backgroundColor =
                (pressedZone == .main ? pressTint : (hoverZone == .main ? hoverTint : .clear)).cgColor
            modeArea.layer?.backgroundColor =
                (pressedZone == .mode ? pressTint : (hoverZone == .mode ? hoverTint : .clear)).cgColor
            glyphView.contentTintColor = hoverZone == .main ? .labelColor : .secondaryLabelColor
            titleLabel.textColor = hoverZone == .main ? .labelColor : .secondaryLabelColor
            modeIconView.contentTintColor = hoverZone == .mode ? .labelColor : .secondaryLabelColor
        }
    }
}

@MainActor
private final class QuickToolPillButton: NSView {
    var onClick: (() -> Void)?
    var isActive: Bool = false { didSet { refresh() } }

    private let symbolName: String
    private let activeSymbolName: String
    private let activeTint: NSColor
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var isHovered = false
    private var isPressed = false
    private var tracking: NSTrackingArea?

    init(title: String, symbolName: String, activeSymbolName: String, activeTint: NSColor) {
        self.symbolName = symbolName
        self.activeSymbolName = activeSymbolName
        self.activeTint = activeTint
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),
        ])

        label.stringValue = title
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail

        let row = NSStackView(views: [iconView, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            row.centerXAnchor.constraint(equalTo: centerXAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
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
        let sym = isActive ? activeSymbolName : symbolName
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: sym, accessibilityDescription: label.stringValue)?
            .withSymbolConfiguration(cfg)

        if isActive {
            layer?.backgroundColor = activeTint.withAlphaComponent(isPressed ? 0.30 : (isHovered ? 0.24 : 0.18)).cgColor
            layer?.borderColor = activeTint.withAlphaComponent(0.55).cgColor
            iconView.contentTintColor = activeTint
            label.textColor = .labelColor
        } else {
            layer?.backgroundColor =
                (isDark
                    ? NSColor.white.withAlphaComponent(isPressed ? 0.14 : (isHovered ? 0.10 : 0.055))
                    : NSColor.black.withAlphaComponent(isPressed ? 0.10 : (isHovered ? 0.07 : 0.035)))
                .cgColor
            layer?.borderColor =
                (isDark
                    ? NSColor.white.withAlphaComponent(isHovered ? 0.18 : 0.10)
                    : NSColor.black.withAlphaComponent(isHovered ? 0.15 : 0.08))
                .cgColor
            iconView.contentTintColor = isHovered ? .labelColor : .secondaryLabelColor
            label.textColor = isHovered ? .labelColor : .secondaryLabelColor
        }
    }
}
