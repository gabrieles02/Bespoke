import AppKit
import IOKit.ps
import QuartzCore

/// Event-driven persistent Low Battery Reminder controller.
///
/// Uses a single kernel `IOPSNotificationCreateRunLoopSource` callback ONLY while enabled
/// (zero timers, zero polling, zero background threads), and allocates its floating Liquid Glass
/// alert panel lazily ONLY when a threshold fires (zero idle window/GPU RAM).
@MainActor
final class LowBatteryReminderController {
    static let shared = LowBatteryReminderController()

    private weak var store: SettingsStore?
    private var powerSourceRunLoop: CFRunLoopSource?
    private var evaluator = LowBatteryReminderEvaluator()
    private var alertPanel: LowBatteryAlertPanelController?

    private struct PowerSnapshot {
        var batteryPresent: Bool
        var batteryPercent: Int
        var externalConnected: Bool
        var isCharging: Bool
        var minutesRemaining: Int?
    }

    private init() {}

    func start(store: SettingsStore) {
        self.store = store
        applyConfig(store.toolsConfig)
    }

    func applyConfig(_ config: ToolsConfig) {
        guard config.lowBatteryReminderEnabled else {
            removeObserver()
            evaluator.reset()
            dismissAlert()
            return
        }
        installObserverIfNeeded()
        evaluateCurrentBattery(thresholds: config.lowBatteryThresholds)
    }

    func stop() {
        removeObserver()
        evaluator.reset()
        dismissAlert()
    }

    // MARK: - Kernel Power Source Observer (Zero Polling)

    private func installObserverIfNeeded() {
        guard powerSourceRunLoop == nil else { return }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                let me = Unmanaged<LowBatteryReminderController>.fromOpaque(context)
                    .takeUnretainedValue()
                MainActor.assumeIsolated { me.handlePowerSourceChanged() }
            },
            ctx
        )?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            powerSourceRunLoop = src
        }
    }

    private func removeObserver() {
        guard let src = powerSourceRunLoop else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        CFRunLoopSourceInvalidate(src)
        powerSourceRunLoop = nil
    }

    private func handlePowerSourceChanged() {
        guard let cfg = store?.toolsConfig, cfg.lowBatteryReminderEnabled else { return }
        evaluateCurrentBattery(thresholds: cfg.lowBatteryThresholds)
    }

    private func evaluateCurrentBattery(thresholds: [Int]) {
        let snap = readPowerSnapshot()
        let action = evaluator.evaluate(
            batteryPresent: snap.batteryPresent,
            batteryPercent: snap.batteryPercent,
            externalConnected: snap.externalConnected,
            isCharging: snap.isCharging,
            thresholds: thresholds
        )

        switch action {
        case .none:
            break
        case .show(_, let percent):
            presentAlert(percent: percent, minutesRemaining: snap.minutesRemaining)
        case .updateIfVisible(let percent):
            alertPanel?.update(percent: percent, minutesRemaining: snap.minutesRemaining)
        case .dismissForPowerConnected:
            dismissAlert()
        }
    }

    private func presentAlert(percent: Int, minutesRemaining: Int?) {
        if let existing = alertPanel {
            existing.update(percent: percent, minutesRemaining: minutesRemaining)
            return
        }
        let panel = LowBatteryAlertPanelController(
            percent: percent,
            minutesRemaining: minutesRemaining
        ) { [weak self] in
            self?.alertPanel = nil
        }
        alertPanel = panel
        panel.show()
    }

    private func dismissAlert() {
        alertPanel?.closePanel()
        alertPanel = nil
    }

    // MARK: - Lightweight Synchronous IOPS Snapshot (~0.05 ms)

    private func readPowerSnapshot() -> PowerSnapshot {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return PowerSnapshot(
                batteryPresent: false, batteryPercent: 100,
                externalConnected: true, isCharging: false, minutesRemaining: nil)
        }

        for src in list {
            guard
                let desc = IOPSGetPowerSourceDescription(blob, src)?.takeUnretainedValue()
                    as? [String: Any]
            else { continue }
            let type = desc[kIOPSTypeKey as String] as? String
            guard type == (kIOPSInternalBatteryType as String) else { continue }

            let current = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.intValue ?? 100
            let maxCap = max(1, (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.intValue ?? 100)
            let pct = max(0, min(100, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
            let state = desc[kIOPSPowerSourceStateKey as String] as? String
            let onAC = (state == (kIOPSACPowerValue as String))
            let charging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            let rawTime = (desc[kIOPSTimeToEmptyKey as String] as? NSNumber)?.intValue ?? -1
            let mins: Int? = (rawTime > 0 && rawTime < 24 * 60) ? rawTime : nil

            return PowerSnapshot(
                batteryPresent: true,
                batteryPercent: pct,
                externalConnected: onAC,
                isCharging: charging,
                minutesRemaining: mins
            )
        }

        return PowerSnapshot(
            batteryPresent: false, batteryPercent: 100,
            externalConnected: true, isCharging: false, minutesRemaining: nil)
    }
}

// MARK: - Persistent Top-Right Liquid Glass Battery Alert Panel

@MainActor
private final class LowBatteryAlertPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class LowBatteryAlertPanelController {
    private var percent: Int
    private var minutesRemaining: Int?
    private let onDismiss: () -> Void

    private var panel: LowBatteryAlertPanel?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let dismissButton = BatteryAlertDismissButton(title: "Dismiss")

    private static let cardWidth: CGFloat = 312

    init(
        percent: Int,
        minutesRemaining: Int?,
        onDismiss: @escaping () -> Void
    ) {
        self.percent = percent
        self.minutesRemaining = minutesRemaining
        self.onDismiss = onDismiss
    }

    func show() {
        let m = StatsGlassPanelShell.shadowMargin
        let content = buildContent(width: Self.cardWidth)
        let shell = StatsGlassPanelShell(contentView: content)
        shell.layoutSubtreeIfNeeded()
        let contentFit = content.fittingSize
        let glassSize = NSSize(width: Self.cardWidth, height: max(58, ceil(contentFit.height)))
        let panelSize = NSSize(width: glassSize.width + m * 2, height: glassSize.height + m * 2)

        let p = LowBatteryAlertPanel(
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
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
        p.contentView = shell

        // Top-center below the menu bar so native macOS notifications on the top-right stay unobstructed.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let topInset: CGFloat = 14
        let targetOrigin = NSPoint(
            x: (visible.midX - panelSize.width * 0.5).rounded(),
            y: (visible.maxY - glassSize.height - topInset - m).rounded()
        )
        let startOrigin = NSPoint(x: targetOrigin.x, y: targetOrigin.y + 10)

        p.setFrame(NSRect(origin: startOrigin, size: panelSize), display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        self.panel = p

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
            p.animator().setFrame(NSRect(origin: targetOrigin, size: panelSize), display: true)
        }
    }

    func update(percent: Int, minutesRemaining: Int?) {
        self.percent = percent
        self.minutesRemaining = minutesRemaining
        applyContent()
        panel?.orderFrontRegardless()
    }

    func closePanel() {
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup(
            { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                p.animator().alphaValue = 0
            },
            completionHandler: {
                MainActor.assumeIsolated {
                    p.orderOut(nil)
                    p.contentView = nil
                }
            }
        )
        onDismiss()
    }

    private func buildContent(width: CGFloat) -> NSView {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: width).isActive = true

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        dismissButton.onClick = { [weak self] in self?.closePanel() }
        dismissButton.translatesAutoresizingMaskIntoConstraints = false
        dismissButton.setContentHuggingPriority(.required, for: .horizontal)
        dismissButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        root.addSubview(iconView)
        root.addSubview(textStack)
        root.addSubview(dismissButton)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 15),
            iconView.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 11),
            textStack.trailingAnchor.constraint(
                lessThanOrEqualTo: dismissButton.leadingAnchor, constant: -12),
            textStack.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: 12),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -12),

            dismissButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            dismissButton.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])

        applyContent()
        return root
    }

    private func applyContent() {
        let isCritical = percent <= 10
        let symbolName = isCritical ? "battery.0percent" : "battery.25percent"
        let tint: NSColor = isCritical ? .systemRed : .systemOrange
        let cfg = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
        iconView.image =
            NSImage(systemSymbolName: symbolName, accessibilityDescription: "Low battery")?
            .withSymbolConfiguration(cfg)

        let prefix = isCritical ? "Critical Battery" : "Low Battery"
        titleLabel.stringValue = "\(prefix) · \(percent)%"

        if let mins = minutesRemaining, mins > 0 {
            let timeStr: String
            if mins >= 60 {
                let h = mins / 60
                let m = mins % 60
                timeStr = m > 0 ? "\(h)h \(m)m left" : "\(h)h left"
            } else {
                timeStr = "\(mins)m left"
            }
            subtitleLabel.stringValue = "Plug in soon · ~\(timeStr)"
        } else {
            subtitleLabel.stringValue = "Plug in soon"
        }
    }
}

@MainActor
private final class BatteryAlertDismissButton: NSView {
    var onClick: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private var isHovered = false
    private var isPressed = false

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75

        label.stringValue = title
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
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
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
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
        isPressed = false
        refreshAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        refreshAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        refreshAppearance()
        if inside { onClick?() }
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
        let bgAlpha: CGFloat = isPressed ? 0.24 : (isHovered ? 0.16 : 0.09)
        let borderAlpha: CGFloat = isHovered ? 0.24 : 0.14
        let base: NSColor = isDark ? .white : .black
        layer?.backgroundColor = base.withAlphaComponent(bgAlpha).cgColor
        layer?.borderColor = base.withAlphaComponent(borderAlpha).cgColor
    }
}
