import AppKit

/// Unified translucent Alcove × Hairline Glass System Stats dashboard matching Bespoke Settings'
/// exact frosted material, card borders, muted palette, and generous spacing.
/// Hovering any section smoothly opens its matching left-side inspection flyout.
@MainActor
final class StatsPopoverViewController: NSViewController {
    var onOpenSettings: (() -> Void)?
    var onSectionHoverEntered: ((StatsFlyoutSection, NSView) -> Void)?
    var onSectionHoverExited: ((StatsFlyoutSection) -> Void)?
    var onSizeChanged: (() -> Void)?

    private var config = StatsConfig()
    private var lastSnapshot = TelemetrySnapshot()
    private var lastRenderedAccessories: [BluetoothBattery]?
    private var cpuRange: StatsChartRange = .fiveMin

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
        titles: StatsChartRange.allCases.map(\.label), selectedIndex: 1)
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

    // 3. Thermal & GPU Overview (prominent Nominal pill + 4 airy rings)
    private let sensorsSection = HoverSectionView(section: .sensors)
    private let thermalBadge = StatusBadgePill(text: "Nominal", color: StatsPalette.sage)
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

    // 6. Network Row (practical Wi-Fi quality + ping + live rates)
    private let netSection = HoverSectionView(
        section: .network, insets: NSEdgeInsets(top: 9, left: 13, bottom: 9, right: 13))
    private let netStatusDot = AdaptiveDotView(color: StatsPalette.sage, diameter: 7)
    private let netTitleLabel = NSTextField(labelWithString: "Wi-Fi")
    private let netQualityBadge = StatusBadgePill(text: "Good", color: StatsPalette.sage)
    private let netRateLabel = NSTextField(labelWithString: "")
    private let netPingLabel = NSTextField(labelWithString: "—")

    // 7. Footer (Uptime + Settings glass pill)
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

                let pct = NSTextField(labelWithString: "\(acc.percent)%")
                pct.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
                pct.textColor = acc.percent <= 20 ? StatsPalette.coral : StatsInk.secondary

                head.addArrangedSubview(icon)
                head.addArrangedSubview(name)
                head.addArrangedSubview(sp)
                head.addArrangedSubview(pct)

                let bar = HorizontalMeterBar()
                bar.heightAnchor.constraint(equalToConstant: 4.5).isActive = true
                bar.setFraction(
                    Double(acc.percent) / 100.0,
                    color: acc.percent <= 20 ? StatsPalette.coral : StatsPalette.blue)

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
        let thermalColor: NSColor = switch sensors.thermalSeverity {
        case 3: StatsPalette.coral
        case 2: StatsPalette.amber
        case 1: StatsPalette.blue
        default: StatsPalette.sage
        }
        thermalBadge.update(text: sensors.thermalStateTitle, color: thermalColor)

        let cpuT = sensors.cpuTempC
        cpuTempRing.update(
            progress: (cpuT ?? 0) / 105.0,
            valueText: TelemetryFormat.temp(cpuT),
            color: StatsPalette.tempColor(cpuT)
        )
        let ssdT = sensors.ssdTempC
        ssdTempRing.update(
            progress: (ssdT ?? 0) / 85.0,
            valueText: TelemetryFormat.temp(ssdT),
            color: StatsPalette.tempColor(ssdT)
        )
        let batT = sensors.batteryTempC ?? battery.temperatureC
        batTempRing.update(
            progress: (batT ?? 0) / 60.0,
            valueText: TelemetryFormat.temp(batT),
            color: StatsPalette.tempColor(batT)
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
            color: StatsPalette.pressureColor(mem.pressurePercent)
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
        let activeIO = disk.readBytesPerSec + disk.writeBytesPerSec
        if activeIO >= 10_000 {
            diskRateLabel.stringValue =
                "R \(TelemetryFormat.compactRate(disk.readBytesPerSec)) · W \(TelemetryFormat.compactRate(disk.writeBytesPerSec))"
        } else {
            diskRateLabel.stringValue = String(format: "%.0f%% used", disk.usedPercent)
        }
        let barColor = disk.usedPercent >= 88 ? StatsPalette.coral : StatsPalette.blue
        diskBar.setFraction(disk.usedPercent / 100.0, color: barColor)
    }

    private func updateNetwork(_ net: NetworkSnapshot) {
        let isOnline = net.ipAddress != "Offline"
        netStatusDot.setColor(isOnline ? StatsPalette.sage : StatsPalette.coral)

        if let rssi = net.wifiRSSI {
            let quality = TelemetryMath.wifiQuality(rssi: rssi, noise: net.wifiNoise)
            netTitleLabel.stringValue = net.wifiSSID ?? "Wi-Fi"
            netQualityBadge.isHidden = false
            netQualityBadge.update(text: quality.grade.rawValue, color: StatsPalette.wifiColor(quality.grade))
        } else {
            netTitleLabel.stringValue = isOnline ? net.interfaceName : "Offline"
            netQualityBadge.isHidden = true
        }

        let totalNet = net.bytesInPerSec + net.bytesOutPerSec
        if totalNet >= 1_000 {
            netRateLabel.stringValue =
                "↑ \(TelemetryFormat.compactRate(net.bytesOutPerSec))  ↓ \(TelemetryFormat.compactRate(net.bytesInPerSec))"
        } else {
            netRateLabel.stringValue = ""
        }

        if let ms = net.pingMs {
            netPingLabel.stringValue = "\(ms) ms"
            netPingLabel.textColor = ms < 60 ? StatsInk.primary : StatsPalette.amber
        } else {
            netPingLabel.stringValue = isOnline ? "…" : "—"
            netPingLabel.textColor = StatsInk.muted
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
            self.cpuRange = ranges[idx]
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
        head.addArrangedSubview(thermalBadge)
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
        row.addArrangedSubview(netQualityBadge)
        row.addArrangedSubview(netRateLabel)
        row.addArrangedSubview(sp)
        row.addArrangedSubview(netPingLabel)
        addToSection(row, in: netSection)
        addFullWidth(netSection)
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
