import AppKit
import CoreGraphics
import CoreText

// MARK: - Native macOS Liquid Glass Panel Shell (True Translucency + Whisper-Soft Outer Shadow)

/// Wraps a borderless transparent panel's content in Apple's native `NSGlassEffectView`
/// (`cornerRadius = 16`) with a subtle outer-only rounded shadow (masked out from behind the glass
/// so behind-window translucency stays crystal clear and never ghosts sharp corners on white).
@MainActor
final class StatsGlassPanelShell: NSView {
    static let shadowMargin: CGFloat = 10
    static let cornerRadius: CGFloat = 16

    let glassView = NSGlassEffectView()
    private let shadowLayer = CALayer()
    private let shadowCutoutMask = CAShapeLayer()

    init(contentView: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        shadowCutoutMask.fillRule = .evenOdd
        shadowLayer.mask = shadowCutoutMask
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowRadius = 7
        shadowLayer.shadowOffset = CGSize(width: 0, height: -2)
        layer?.addSublayer(shadowLayer)

        glassView.style = .regular
        glassView.cornerRadius = Self.cornerRadius
        glassView.tintColor = nil
        glassView.contentView = contentView
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)

        let m = Self.shadowMargin
        NSLayoutConstraint.activate([
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: m),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -m),
            glassView.topAnchor.constraint(equalTo: topAnchor, constant: m),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -m),
        ])
        refreshShadowAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.frame = bounds
        let glassRect = glassView.frame
        let rounded = CGPath(
            roundedRect: glassRect,
            cornerWidth: Self.cornerRadius,
            cornerHeight: Self.cornerRadius,
            transform: nil)
        shadowLayer.shadowPath = rounded

        // Even-odd mask excludes the glass interior so ZERO shadow tint clouds the glass.
        let cutout = CGMutablePath()
        cutout.addRect(bounds.insetBy(dx: -24, dy: -24))
        cutout.addPath(rounded)
        shadowCutoutMask.frame = bounds
        shadowCutoutMask.path = cutout
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshShadowAppearance()
    }

    private func refreshShadowAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shadowLayer.shadowOpacity = isDark ? 0.24 : 0.13
    }
}

// MARK: - Universal High-Contrast Adaptive Ink & Glass Tokens

enum StatsInk {
    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        }
    }

    /// Primary numbers, titles, process names — razor-sharp over white, gray, or black glass.
    static let primary = dynamic(
        dark: NSColor.white.withAlphaComponent(0.96),
        light: NSColor.black.withAlphaComponent(0.92))

    /// Ring subtitles (`CPU`, `SSD`, `Battery`, `GPU`, `Pressure`, `Used`), keys & legends.
    static let secondary = dynamic(
        dark: NSColor.white.withAlphaComponent(0.84),
        light: NSColor.black.withAlphaComponent(0.74))

    /// Subtle chart axis ticks (`-5m`, `now`, `100%`) and secondary hints — never washes out.
    static let muted = dynamic(
        dark: NSColor.white.withAlphaComponent(0.68),
        light: NSColor.black.withAlphaComponent(0.58))

    /// Balanced semi-opaque nested cards so text, charts, and rings stay crisp over bright
    /// wallpapers/pages without feeling heavy, while the outer `NSGlassEffectView` stays translucent.
    static let cardFill = dynamic(
        dark: NSColor(srgbRed: 0.15, green: 0.15, blue: 0.16, alpha: 0.55),
        light: NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.65))

    static let cardHoverFill = dynamic(
        dark: NSColor(srgbRed: 0.20, green: 0.20, blue: 0.22, alpha: 0.65),
        light: NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.76))

    static let cardBorder = dynamic(
        dark: NSColor.white.withAlphaComponent(0.14),
        light: NSColor.black.withAlphaComponent(0.11))

    static let cardHoverBorder = dynamic(
        dark: NSColor.white.withAlphaComponent(0.26),
        light: NSColor.black.withAlphaComponent(0.22))

    /// Recessed chart & pill wells layered over the semi-opaque card surface.
    static let wellFill = dynamic(
        dark: NSColor.black.withAlphaComponent(0.20),
        light: NSColor.black.withAlphaComponent(0.06))

    static let wellBorder = dynamic(
        dark: NSColor.white.withAlphaComponent(0.12),
        light: NSColor.black.withAlphaComponent(0.09))

    /// Circular ring lens backing + track.
    static let ringInterior = dynamic(
        dark: NSColor.black.withAlphaComponent(0.18),
        light: NSColor.white.withAlphaComponent(0.38))

    static let ringTrack = dynamic(
        dark: NSColor.white.withAlphaComponent(0.18),
        light: NSColor.black.withAlphaComponent(0.13))
}

// MARK: - Vibrant iStat-Inspired Semantic Palette (High-Chroma sRGB for Dark & Light Glass)

enum StatsPalette {
    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        }
    }

    static let blue = dynamic(
        dark: NSColor(srgbRed: 0.12, green: 0.56, blue: 1.00, alpha: 1.0),    // #1E8FFF Electric Blue
        light: NSColor(srgbRed: 0.00, green: 0.40, blue: 0.90, alpha: 1.0))   // #0066E6 Vivid Azure

    static let coral = dynamic(
        dark: NSColor(srgbRed: 1.00, green: 0.18, blue: 0.47, alpha: 1.0),    // #FF2E78 Hot Magenta-Pink (iStat)
        light: NSColor(srgbRed: 0.90, green: 0.08, blue: 0.38, alpha: 1.0))   // #E61461 Vivid Crimson-Pink

    static let amber = dynamic(
        dark: NSColor(srgbRed: 1.00, green: 0.75, blue: 0.00, alpha: 1.0),    // #FFBF00 Vibrant Gold (iStat)
        light: NSColor(srgbRed: 0.88, green: 0.55, blue: 0.00, alpha: 1.0))   // #E08C00 Rich Marigold

    static let sage = dynamic(
        dark: NSColor(srgbRed: 0.13, green: 0.86, blue: 0.37, alpha: 1.0),    // #21DB5E Electric Emerald (iStat)
        light: NSColor(srgbRed: 0.00, green: 0.66, blue: 0.26, alpha: 1.0))   // #00A842 Vivid Emerald

    static let teal = dynamic(
        dark: NSColor(srgbRed: 0.00, green: 0.78, blue: 0.92, alpha: 1.0),    // #00C7EB Electric Cyan
        light: NSColor(srgbRed: 0.00, green: 0.56, blue: 0.72, alpha: 1.0))   // #008FB8 Vivid Cyan

    /// Unmistakably distinct 3-state Battery Charge History colors (iStat Menus vibrancy).
    static let batteryCharging = dynamic(
        dark: NSColor(srgbRed: 0.13, green: 0.90, blue: 0.39, alpha: 1.0),    // #21E663 Electric Emerald
        light: NSColor(srgbRed: 0.00, green: 0.68, blue: 0.27, alpha: 1.0))   // #00AD45 Vivid Emerald

    static let batteryAC = dynamic(
        dark: NSColor(srgbRed: 0.16, green: 0.60, blue: 1.00, alpha: 1.0),    // #2999FF Crisp Cobalt-Sky
        light: NSColor(srgbRed: 0.04, green: 0.43, blue: 0.88, alpha: 1.0))   // #0A6EE0 Rich Cobalt

    static let batteryDischarging = dynamic(
        dark: NSColor(srgbRed: 1.00, green: 0.18, blue: 0.47, alpha: 1.0),    // #FF2E78 Hot Magenta-Pink
        light: NSColor(srgbRed: 0.90, green: 0.08, blue: 0.38, alpha: 1.0))   // #E61461 Vivid Magenta-Pink

    static let neutral = dynamic(
        dark: NSColor.white.withAlphaComponent(0.55),
        light: NSColor.black.withAlphaComponent(0.45))

    enum ThermalSensorKind {
        case cpu
        case ssd
        case battery
    }

    private struct RGBStop {
        var t: Double
        var r: CGFloat
        var g: CGFloat
        var b: CGFloat
    }

    private static func interpolate(_ value: Double, stops: [RGBStop]) -> NSColor {
        guard let first = stops.first, let last = stops.last else { return blue }
        let clamped = max(first.t, min(last.t, value))
        for i in 0..<(stops.count - 1) {
            let a = stops[i]
            let b = stops[i + 1]
            if clamped <= b.t {
                let span = max(0.0001, b.t - a.t)
                let f = CGFloat((clamped - a.t) / span)
                let r = a.r + (b.r - a.r) * f
                let g = a.g + (b.g - a.g) * f
                let bl = a.b + (b.b - a.b) * f
                return NSColor(srgbRed: r, green: g, blue: bl, alpha: 1.0)
            }
        }
        return NSColor(srgbRed: last.r, green: last.g, blue: last.b, alpha: 1.0)
    }

    /// Component-aware Apple Silicon thermal gradient:
    /// cool ice blue -> cyan -> green -> amber -> orange -> hot red.
    static func tempColor(_ celsius: Double?, kind: ThermalSensorKind = .cpu) -> NSColor {
        guard let c = celsius else { return StatsInk.secondary }
        // Normalized 0 (cool idle) ... 1 (hot / throttling threshold) per hardware envelope:
        // - Apple Silicon CPU die: ~28 °C cool idle -> ~95 °C thermal throttle
        // - NVMe SSD NAND:         ~26 °C cool idle -> ~70 °C NAND max spec
        // - Li-ion Battery:        ~22 °C cool idle -> ~45 °C macOS charge-pause threshold
        let norm: Double = switch kind {
        case .cpu:     (c - 28.0) / (95.0 - 28.0)
        case .ssd:     (c - 26.0) / (70.0 - 26.0)
        case .battery: (c - 22.0) / (45.0 - 22.0)
        }
        return interpolate(norm, stops: [
            RGBStop(t: 0.00, r: 0.12, g: 0.56, b: 1.00), // Cool Blue
            RGBStop(t: 0.22, r: 0.00, g: 0.78, b: 0.92), // Cyan-Teal
            RGBStop(t: 0.45, r: 0.26, g: 0.84, b: 0.48), // Balanced Green
            RGBStop(t: 0.65, r: 1.00, g: 0.76, b: 0.08), // Warm Amber
            RGBStop(t: 0.82, r: 1.00, g: 0.44, b: 0.12), // Hot Orange
            RGBStop(t: 1.00, r: 1.00, g: 0.20, b: 0.26), // Critical Red
        ])
    }

    /// Progressive gradient color along the Memory Pressure ring (`0.0` blue -> `1.0` hot red).
    static func pressureGradientColor(at fraction: Double) -> NSColor {
        interpolate(fraction, stops: [
            RGBStop(t: 0.00, r: 0.12, g: 0.56, b: 1.00), // Cool Blue
            RGBStop(t: 0.32, r: 0.08, g: 0.74, b: 0.90), // Teal-Blue
            RGBStop(t: 0.55, r: 1.00, g: 0.75, b: 0.08), // Amber
            RGBStop(t: 0.76, r: 1.00, g: 0.42, b: 0.12), // Orange
            RGBStop(t: 0.95, r: 1.00, g: 0.19, b: 0.26), // Red
        ])
    }

    static func pressureColor(_ percent: Double) -> NSColor {
        pressureGradientColor(at: percent / 100.0)
    }

    /// Continuous 0..10 Wi-Fi signal scale: 0 = red, 2 = nearly red, 5 = orange, 7 = green-leaning, 10 = green.
    static func wifiScoreColor(_ scoreOutOf10: Int) -> NSColor {
        let t = Double(max(0, min(10, scoreOutOf10))) / 10.0
        return interpolate(t, stops: [
            RGBStop(t: 0.0, r: 1.00, g: 0.20, b: 0.22), // 0/10 Red
            RGBStop(t: 0.2, r: 1.00, g: 0.30, b: 0.18), // 2/10 Almost red
            RGBStop(t: 0.5, r: 1.00, g: 0.58, b: 0.04), // 5/10 Orange
            RGBStop(t: 0.7, r: 0.46, g: 0.82, b: 0.24), // 7/10 Closer to green
            RGBStop(t: 1.0, r: 0.13, g: 0.86, b: 0.37), // 10/10 Full green
        ])
    }

    /// Continuous 0..100% battery charge scale: 0% red -> 50% orange -> 100% green.
    static func batteryLevelColor(_ percent: Int) -> NSColor {
        let t = Double(max(0, min(100, percent))) / 100.0
        return interpolate(t, stops: [
            RGBStop(t: 0.00, r: 1.00, g: 0.21, b: 0.24), // 0% Red
            RGBStop(t: 0.20, r: 1.00, g: 0.34, b: 0.18), // 20% Red-orange
            RGBStop(t: 0.48, r: 1.00, g: 0.62, b: 0.06), // 50% Orange
            RGBStop(t: 0.75, r: 0.42, g: 0.84, b: 0.28), // 75% Yellow-green
            RGBStop(t: 1.00, r: 0.13, g: 0.86, b: 0.37), // 100% Green
        ])
    }

    /// Continuous SSD storage usage scale: blue when plenty of free space -> amber/orange -> red as full.
    static func storageUsedColor(_ usedPercent: Double) -> NSColor {
        let t = max(0.0, min(100.0, usedPercent)) / 100.0
        return interpolate(t, stops: [
            RGBStop(t: 0.00, r: 0.12, g: 0.56, b: 1.00), // Plenty free -> Blue
            RGBStop(t: 0.52, r: 0.14, g: 0.60, b: 0.98), // Comfortable -> Blue
            RGBStop(t: 0.72, r: 1.00, g: 0.72, b: 0.08), // Getting full -> Amber
            RGBStop(t: 0.84, r: 1.00, g: 0.42, b: 0.12), // Tight -> Orange
            RGBStop(t: 0.94, r: 1.00, g: 0.20, b: 0.26), // Nearly full -> Red
        ])
    }

    static func wifiColor(_ grade: WiFiQuality.Grade) -> NSColor {
        switch grade {
        case .excellent: wifiScoreColor(10)
        case .good: wifiScoreColor(7)
        case .fair: wifiScoreColor(5)
        case .weak: wifiScoreColor(2)
        }
    }
}

// MARK: - Refined Circular Ring Gauge (Single or Multi-Segment + Exact Optical CTLine Centering)

@MainActor
final class CircularRingGauge: NSView {
    enum Size {
        case large   // 82×82 (Memory Pressure / Multi-Segment Used)
        case compact // 62×62 (Thermal & GPU 4-across row)

        var dimension: CGFloat {
            switch self {
            case .large: 82
            case .compact: 62
            }
        }

        var lineWidth: CGFloat {
            switch self {
            case .large: 4.2
            case .compact: 3.0
            }
        }

        var valueFontSize: CGFloat {
            switch self {
            case .large: 17.5
            case .compact: 13.5
            }
        }

        var labelFontSize: CGFloat {
            switch self {
            case .large: 10.5
            case .compact: 9.5
            }
        }

        var textGap: CGFloat {
            switch self {
            case .large: 4.5
            case .compact: 3.5
            }
        }
    }

    private let gaugeSize: Size
    private var progress: Double = 0
    private var segments: [(fraction: Double, color: NSColor)] = []
    private var gradientColorProvider: ((Double) -> NSColor)?
    private var accentColor: NSColor
    private var valueText: String = "—"
    private var subtitleText: String

    init(size: Size, subtitle: String, color: NSColor) {
        self.gaugeSize = size
        self.subtitleText = subtitle
        self.accentColor = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.dimension),
            heightAnchor.constraint(equalToConstant: size.dimension),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    func update(
        progress: Double,
        valueText: String,
        subtitle: String? = nil,
        color: NSColor? = nil,
        gradient: ((Double) -> NSColor)? = nil
    ) {
        let clamped = max(0, min(1, progress))
        var changed = !segments.isEmpty
        segments = []
        let hadGradient = gradientColorProvider != nil
        let wantsGradient = gradient != nil
        gradientColorProvider = gradient
        if hadGradient != wantsGradient { changed = true }
        if abs(self.progress - clamped) > 0.002 { self.progress = clamped; changed = true }
        if self.valueText != valueText { self.valueText = valueText; changed = true }
        if let subtitle, self.subtitleText != subtitle { self.subtitleText = subtitle; changed = true }
        if let color, self.accentColor != color { self.accentColor = color; changed = true }
        if changed { needsDisplay = true }
    }

    /// Renders a multi-segment ring (e.g. Memory Used: App + Wired + Compressed) clockwise from 12 o'clock.
    func update(
        segments: [(fraction: Double, color: NSColor)],
        valueText: String,
        subtitle: String? = nil
    ) {
        let cleaned = segments.map { (max(0.0, min(1.0, $0.fraction)), $0.color) }
        let sameCount = cleaned.count == self.segments.count
        let sameSegs = sameCount && zip(cleaned, self.segments).allSatisfy {
            abs($0.0 - $1.fraction) <= 0.002 && $0.1 == $1.color
        }
        let sameVal = self.valueText == valueText
        let sameSub = subtitle == nil || self.subtitleText == subtitle
        guard !(sameSegs && sameVal && sameSub) else { return }

        self.segments = cleaned
        self.progress = min(1.0, cleaned.reduce(0) { $0 + $1.0 })
        self.valueText = valueText
        if let subtitle { self.subtitleText = subtitle }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let lw = gaugeSize.lineWidth
        let inset = lw * 0.5 + 1.5
        let radius = min(bounds.width, bounds.height) * 0.5 - inset
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        // Subtle circular frosted lens so inner text stays ultra-crisp over white/gray/black backgrounds
        ctx.setFillColor(StatsInk.ringInterior.cgColor)
        ctx.fillEllipse(
            in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))

        // Crisp track ring
        ctx.setStrokeColor(StatsInk.ringTrack.cgColor)
        ctx.setLineWidth(lw)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        if !segments.isEmpty {
            let visible = segments.filter { $0.fraction > 0.005 }
            let sum = visible.reduce(0.0) { $0 + $1.fraction }
            let scale = sum > 1.0 ? (1.0 / sum) : 1.0
            let gapRad: CGFloat = visible.count > 1 ? 0.045 : 0
            var cursorAngle = CGFloat.pi * 0.5

            ctx.setLineWidth(lw)
            ctx.setLineCap(.butt)
            for (idx, seg) in visible.enumerated() {
                let sweep = CGFloat(seg.fraction * scale) * CGFloat.pi * 2
                let halfGap = (idx == 0 ? 0 : gapRad * 0.5)
                let endGap = (idx == visible.count - 1 && sum < 0.99 ? 0 : gapRad * 0.5)
                let drawStart = cursorAngle - halfGap
                let drawEnd = cursorAngle - sweep + endGap
                if drawStart > drawEnd + 0.01 {
                    ctx.setStrokeColor(seg.color.cgColor)
                    ctx.addArc(
                        center: center, radius: radius,
                        startAngle: drawStart, endAngle: drawEnd, clockwise: true)
                    ctx.strokePath()
                }
                cursorAngle -= sweep
            }
        } else if progress > 0.005 {
            let startAngle = CGFloat.pi * 0.5
            let totalSweep = CGFloat(progress) * CGFloat.pi * 2
            ctx.setLineWidth(lw)
            if let gradientColorProvider {
                // Draw smooth progressive angular gradient from 12 o'clock clockwise around the filled arc
                let slices = max(12, Int(ceil(progress * 72.0)))
                let step = totalSweep / CGFloat(slices)
                for i in 0..<slices {
                    let frac = (Double(i) + 0.5) / Double(slices) * progress
                    let a0 = startAngle - CGFloat(i) * step
                    let a1 = startAngle - CGFloat(i + 1) * step - (i + 1 < slices ? 0.015 : 0)
                    ctx.setStrokeColor(gradientColorProvider(frac).cgColor)
                    ctx.setLineCap((i == 0 || i == slices - 1) ? .round : .butt)
                    ctx.addArc(center: center, radius: radius, startAngle: a0, endAngle: a1, clockwise: true)
                    ctx.strokePath()
                }
            } else {
                let endAngle = startAngle - totalSweep
                ctx.setStrokeColor(accentColor.cgColor)
                ctx.setLineCap(.round)
                ctx.addArc(
                    center: center, radius: radius,
                    startAngle: startAngle, endAngle: endAngle, clockwise: true)
                ctx.strokePath()
            }
        }

        // Exact optical centering using CoreText glyph path bounds (eliminates descender shift!)
        let valAttr = NSAttributedString(
            string: valueText,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: gaugeSize.valueFontSize, weight: .semibold),
                .foregroundColor: StatsInk.primary,
            ]
        )
        let subAttr = NSAttributedString(
            string: subtitleText,
            attributes: [
                .font: NSFont.systemFont(ofSize: gaugeSize.labelFontSize, weight: .medium),
                .foregroundColor: StatsInk.secondary,
            ]
        )

        let valLine = CTLineCreateWithAttributedString(valAttr)
        let subLine = CTLineCreateWithAttributedString(subAttr)
        let valBounds = CTLineGetBoundsWithOptions(valLine, .useGlyphPathBounds)
        let subBounds = CTLineGetBoundsWithOptions(subLine, .useGlyphPathBounds)

        let gap = gaugeSize.textGap
        let totalVisualH = valBounds.height + gap + subBounds.height
        let blockBottom = center.y - totalVisualH * 0.5

        ctx.saveGState()
        ctx.textMatrix = .identity
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isDark {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -0.5),
                blur: 2.0,
                color: NSColor.black.withAlphaComponent(0.42).cgColor)
        }

        // Subtitle on bottom of optical block
        let subOriginX = center.x - (subBounds.minX + subBounds.width * 0.5)
        let subOriginY = blockBottom - subBounds.minY
        ctx.textPosition = CGPoint(x: subOriginX, y: subOriginY)
        CTLineDraw(subLine, ctx)

        // Value directly above subtitle
        let valOriginX = center.x - (valBounds.minX + valBounds.width * 0.5)
        let valOriginY = blockBottom + subBounds.height + gap - valBounds.minY
        ctx.textPosition = CGPoint(x: valOriginX, y: valOriginY)
        CTLineDraw(valLine, ctx)

        ctx.restoreGState()
    }
}

// MARK: - Per-Core Mini Circular Rings (Apple Silicon E-cores & P-cores)

@MainActor
final class CoreRingsStripView: NSView {
    private var loads: [Double] = []
    private var efficiencyCount: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    func update(loads: [Double], efficiencyCount: Int) {
        self.loads = loads
        self.efficiencyCount = efficiencyCount
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !loads.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let count = loads.count
        let maxRing: CGFloat = 17
        let minGap: CGFloat = 4
        let ringD = min(maxRing, (bounds.width - CGFloat(max(0, count - 1)) * minGap) / CGFloat(count))
        let totalW = CGFloat(count) * ringD + CGFloat(max(0, count - 1)) * minGap
        let startX = (bounds.width - totalW) * 0.5
        let cy = bounds.midY
        let lw: CGFloat = 2.0
        let radius = max(3, ringD * 0.5 - lw * 0.5)

        let trackColor = StatsInk.ringTrack.cgColor

        for (i, pct) in loads.enumerated() {
            let cx = startX + CGFloat(i) * (ringD + minGap) + ringD * 0.5
            let center = CGPoint(x: cx, y: cy)

            ctx.setStrokeColor(trackColor)
            ctx.setLineWidth(lw)
            ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            let frac = max(0.0, min(1.0, pct / 100.0))
            if frac > 0.015 {
                let isEff = efficiencyCount > 0 && i < efficiencyCount
                let color = isEff ? StatsPalette.blue : StatsPalette.coral
                let startAngle = CGFloat.pi * 0.5
                let endAngle = startAngle - CGFloat(frac) * CGFloat.pi * 2
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(lw)
                ctx.setLineCap(.round)
                ctx.addArc(
                    center: center, radius: radius,
                    startAngle: startAngle, endAngle: endAngle, clockwise: true)
                ctx.strokePath()
            }
        }
    }
}

// MARK: - Gradient Area Chart with Axis Scale, Time Span & Interactive Hover Scrub

@MainActor
final class DualAreaSparklineView: NSView {
    private var primary: [Double] = []
    private var secondary: [Double] = []
    private var maxCeiling: Double = 100
    private var ceilingLabel: String?
    private var leftAxisLabel: String?
    private var rightAxisLabel: String?
    private var stacked: Bool = false
    private let primaryColor: NSColor
    private let secondaryColor: NSColor?
    private let formatter: (Int, Double, Double?) -> String

    private var hoverIndex: Int?
    private var tracking: NSTrackingArea?

    init(
        primaryColor: NSColor,
        secondaryColor: NSColor? = nil,
        stacked: Bool = false,
        formatter: @escaping (Int, Double, Double?) -> String = { _, a, _ in String(format: "%.0f%%", a) }
    ) {
        self.primaryColor = primaryColor
        self.secondaryColor = secondaryColor
        self.stacked = stacked
        self.formatter = formatter
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    func update(
        primary: [Double],
        secondary: [Double] = [],
        maxCeiling: Double,
        ceilingLabel: String? = nil,
        leftAxisLabel: String? = nil,
        rightAxisLabel: String? = "now"
    ) {
        self.primary = primary
        self.secondary = secondary
        self.maxCeiling = max(1, maxCeiling)
        self.ceilingLabel = ceilingLabel
        self.leftAxisLabel = leftAxisLabel
        self.rightAxisLabel = rightAxisLabel
        needsDisplay = true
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

    override func mouseMoved(with event: NSEvent) {
        guard primary.count >= 2 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let frac = max(0, min(1, pt.x / max(1, bounds.width)))
        let idx = Int((frac * CGFloat(primary.count - 1)).rounded())
        if hoverIndex != idx {
            hoverIndex = idx
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverIndex != nil {
            hoverIndex = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let hasAxis = (leftAxisLabel != nil || rightAxisLabel != nil)
        let axisH: CGFloat = hasAxis ? 13 : 0
        let plotRect = CGRect(x: 0, y: axisH, width: bounds.width, height: max(8, bounds.height - axisH))
        let w = plotRect.width
        let h = plotRect.height
        guard w > 6, h > 6 else { return }

        // Recessed high-contrast glass chart well
        let wellPath = CGPath(roundedRect: plotRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        ctx.addPath(wellPath)
        ctx.clip()

        ctx.setFillColor(StatsInk.wellFill.cgColor)
        ctx.fill(plotRect)

        // Subtle mid-level dashed guide line
        ctx.saveGState()
        ctx.setStrokeColor(
            (isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.09))
                .cgColor)
        ctx.setLineWidth(0.75)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        let midY = (plotRect.minY + h * 0.5).rounded() + 0.5
        ctx.move(to: CGPoint(x: plotRect.minX, y: midY))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: midY))
        ctx.strokePath()
        ctx.restoreGState()

        if stacked && secondary.count == primary.count && !primary.isEmpty {
            let combined = zip(primary, secondary).map { min(maxCeiling, $0 + $1) }
            if let secColor = secondaryColor {
                drawGradientSeries(combined, color: secColor, topAlpha: 0.48, ctx: ctx, rect: plotRect)
            }
            drawGradientSeries(primary, color: primaryColor, topAlpha: 0.54, ctx: ctx, rect: plotRect)
        } else {
            if let secColor = secondaryColor, !secondary.isEmpty {
                drawGradientSeries(secondary, color: secColor, topAlpha: 0.36, ctx: ctx, rect: plotRect)
            }
            drawGradientSeries(primary, color: primaryColor, topAlpha: 0.46, ctx: ctx, rect: plotRect)
        }

        // Crisp top-right scale readout (e.g. "40%" or "100%")
        if let ceilTxt = ceilingLabel, hoverIndex == nil {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold),
                .foregroundColor: StatsInk.secondary,
            ]
            let ns = ceilTxt as NSString
            let sz = ns.size(withAttributes: attrs)
            ns.draw(
                at: NSPoint(x: plotRect.maxX - sz.width - 6, y: plotRect.maxY - sz.height - 3),
                withAttributes: attrs)
        }

        // Interactive hover scrub hairline + glass readout badge
        if let idx = hoverIndex, idx >= 0, idx < primary.count, primary.count >= 2 {
            let x = plotRect.minX + CGFloat(idx) / CGFloat(primary.count - 1) * w
            ctx.setStrokeColor(
                (isDark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.45))
                    .cgColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: x, y: plotRect.minY))
            ctx.addLine(to: CGPoint(x: x, y: plotRect.maxY))
            ctx.strokePath()

            let v1 = primary[idx]
            let v2 = idx < secondary.count ? secondary[idx] : nil
            let dotVal = (stacked && v2 != nil) ? min(maxCeiling, v1 + (v2 ?? 0)) : v1
            let y1 = plotRect.minY + max(3, min(h - 3, CGFloat(min(1, dotVal / maxCeiling)) * (h - 6) + 3))
            ctx.setFillColor(primaryColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: x - 3, y: y1 - 3, width: 6, height: 6))

            let text = formatter(idx, v1, v2) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let tSize = text.size(withAttributes: attrs)
            let pillW = tSize.width + 10
            let pillH = tSize.height + 4
            var pillX = x + 6
            if pillX + pillW > plotRect.maxX - 4 { pillX = x - pillW - 6 }
            pillX = max(plotRect.minX + 4, min(plotRect.maxX - pillW - 4, pillX))
            let pillY = plotRect.maxY - pillH - 4
            let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.84).cgColor)
            ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.fillPath()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
            ctx.setLineWidth(0.75)
            ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.strokePath()
            text.draw(at: NSPoint(x: pillX + 5, y: pillY + 2), withAttributes: attrs)
        }

        ctx.restoreGState()

        // Crisp hairline well border
        ctx.setStrokeColor(StatsInk.wellBorder.cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(wellPath)
        ctx.strokePath()

        // Time-axis labels cleanly tucked below plot well
        if hasAxis {
            let axisAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium),
                .foregroundColor: StatsInk.muted,
            ]
            if let left = leftAxisLabel {
                (left as NSString).draw(at: NSPoint(x: 2, y: 0), withAttributes: axisAttrs)
            }
            if let right = rightAxisLabel {
                let rNS = right as NSString
                let rSz = rNS.size(withAttributes: axisAttrs)
                rNS.draw(at: NSPoint(x: bounds.width - rSz.width - 2, y: 0), withAttributes: axisAttrs)
            }
        }
    }

    private func drawGradientSeries(
        _ values: [Double], color: NSColor, topAlpha: CGFloat, ctx: CGContext, rect: CGRect
    ) {
        guard values.count >= 2 else { return }
        let stepX = rect.width / CGFloat(values.count - 1)
        let path = CGMutablePath()
        for (i, val) in values.enumerated() {
            let x = rect.minX + CGFloat(i) * stepX
            let norm = max(0, min(1, val / maxCeiling))
            let y = rect.minY + max(1.5, min(rect.height - 2, CGFloat(norm) * (rect.height - 4) + 1.5))
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
            else { path.addLine(to: CGPoint(x: x, y: y)) }
        }

        let fillPath = path.mutableCopy()!
        fillPath.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        fillPath.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        fillPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(fillPath)
        ctx.clip()
        let colors = [
            color.withAlphaComponent(topAlpha).cgColor,
            color.withAlphaComponent(0.07).cgColor,
        ] as CFArray
        if let grad = CGGradient(
            colorsSpace: Self.deviceRGBSpace, colors: colors, locations: [0.0, 1.0])
        {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: [])
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.65)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static let deviceRGBSpace = CGColorSpaceCreateDeviceRGB()
}

// MARK: - Dedicated iStat-Style Vertical Bar Battery Charge History Chart
// High-contrast 3-state bars (Green = Charging, Steel Blue = On AC, Hot Pink = On Battery)
// + dedicated bottom rounded power-state capsule bar with crisp ⚡ / plug icons.

@MainActor
final class BatteryChargeChartView: NSView {
    private enum PowerState: Equatable {
        case charging
        case pluggedIn
        case onBattery

        var color: NSColor {
            switch self {
            case .charging: StatsPalette.batteryCharging
            case .pluggedIn: StatsPalette.batteryAC
            case .onBattery: StatsPalette.batteryDischarging
            }
        }

        var label: String {
            switch self {
            case .charging: "Charging"
            case .pluggedIn: "On AC"
            case .onBattery: "Battery"
            }
        }
    }

    private struct ColumnBucket {
        var timestamp: TimeInterval
        var percent: Double
        var state: PowerState
    }

    private var points: [BatteryHistoryPoint] = []
    private var range: BatteryChartRange = .twentyFourHours
    private var windowEnd: TimeInterval = Date().timeIntervalSince1970
    private var buckets: [ColumnBucket?] = []

    private var hoverColumn: Int?
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    func update(
        points: [BatteryHistoryPoint],
        range: BatteryChartRange,
        livePercent: Double,
        liveCharging: Bool,
        liveExternal: Bool
    ) {
        let now = Date().timeIntervalSince1970
        self.windowEnd = now
        self.range = range

        var series = TelemetryMath.filterBatteryHistory(points, range: range, now: now)
        if series.isEmpty {
            series = [
                BatteryHistoryPoint(
                    timestamp: now - min(300, range.seconds),
                    percent: livePercent,
                    isCharging: liveCharging,
                    externalConnected: liveExternal),
                BatteryHistoryPoint(
                    timestamp: now,
                    percent: livePercent,
                    isCharging: liveCharging,
                    externalConnected: liveExternal),
            ]
        } else if let last = series.last, (now - last.timestamp) > 15 {
            series.append(
                BatteryHistoryPoint(
                    timestamp: now,
                    percent: livePercent,
                    isCharging: liveCharging,
                    externalConnected: liveExternal))
        }
        self.points = series
        self.buckets = []
        needsDisplay = true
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

    override func mouseMoved(with event: NSEvent) {
        guard !buckets.isEmpty else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let padX: CGFloat = 7
        let innerW = max(1, bounds.width - padX * 2)
        let frac = max(0, min(1, (pt.x - padX) / innerW))
        let col = min(buckets.count - 1, max(0, Int((frac * CGFloat(buckets.count)).rounded(.down))))
        if hoverColumn != col {
            hoverColumn = col
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverColumn != nil {
            hoverColumn = nil
            needsDisplay = true
        }
    }

    private func powerState(for point: BatteryHistoryPoint) -> PowerState {
        if point.isCharging { return .charging }
        if point.externalConnected == true { return .pluggedIn }
        return .onBattery
    }

    private func computeBuckets(count: Int) -> [ColumnBucket?] {
        guard count > 0, !points.isEmpty else { return [] }
        let windowStart = windowEnd - range.seconds
        let firstTs = points.first!.timestamp
        var result = [ColumnBucket?](repeating: nil, count: count)

        var pIdx = 0
        for col in 0..<count {
            let frac = (Double(col) + 0.5) / Double(count)
            let ts = windowStart + frac * range.seconds
            if ts + (range.seconds / Double(count)) < firstTs {
                continue
            }
            while pIdx + 1 < points.count && points[pIdx + 1].timestamp <= ts {
                pIdx += 1
            }
            let p0 = points[pIdx]
            let pct: Double
            if pIdx + 1 < points.count {
                let p1 = points[pIdx + 1]
                let span = max(1.0, p1.timestamp - p0.timestamp)
                let t = max(0.0, min(1.0, (ts - p0.timestamp) / span))
                pct = p0.percent + (p1.percent - p0.percent) * t
            } else {
                pct = p0.percent
            }
            result[col] = ColumnBucket(timestamp: ts, percent: pct, state: powerState(for: p0))
        }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        let axisH: CGFloat = 15
        let wellRect = CGRect(x: 0, y: axisH, width: bounds.width, height: max(36, bounds.height - axisH))
        guard wellRect.width > 24, wellRect.height > 30 else { return }

        let padX: CGFloat = 7
        let padTop: CGFloat = 7
        let padBottom: CGFloat = 5
        let statusTrackH: CGFloat = 9.0
        let trackGap: CGFloat = 4.0

        let statusY = wellRect.minY + padBottom
        let barsBottom = statusY + statusTrackH + trackGap
        let barsTop = wellRect.maxY - padTop
        let barsH = max(12, barsTop - barsBottom)
        let innerX = wellRect.minX + padX
        let innerW = max(10, wellRect.width - padX * 2)

        // Discrete crisp iStat-style vertical bar columns (~2.4pt bar + 1.4pt gap)
        let pitch: CGFloat = 3.8
        let colCount = max(12, Int(floor((innerW + 1.4) / pitch)))
        let actualPitch = innerW / CGFloat(colCount)
        let barW = max(1.5, actualPitch - 1.35)

        if buckets.count != colCount {
            buckets = computeBuckets(count: colCount)
        }

        let wellPath = CGPath(roundedRect: wellRect, cornerWidth: 9, cornerHeight: 9, transform: nil)
        ctx.saveGState()
        ctx.addPath(wellPath)
        ctx.clip()

        ctx.setFillColor(StatsInk.wellFill.cgColor)
        ctx.fill(wellRect)

        // Subtle 50% dashed reference line inside bar area
        ctx.saveGState()
        ctx.setStrokeColor(
            (isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.09))
                .cgColor)
        ctx.setLineWidth(0.75)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        let y50 = (barsBottom + barsH * 0.5).rounded() + 0.5
        ctx.move(to: CGPoint(x: innerX, y: y50))
        ctx.addLine(to: CGPoint(x: innerX + innerW, y: y50))
        ctx.strokePath()
        ctx.restoreGState()

        // Subtle empty trough for the bottom power-state indicator bar
        let troughRect = CGRect(x: innerX, y: statusY, width: innerW, height: statusTrackH)
        ctx.setFillColor(
            (isDark ? NSColor.black.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.06))
                .cgColor)
        ctx.addPath(CGPath(roundedRect: troughRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil))
        ctx.fillPath()

        // 1. Draw vertical battery percentage bars in high-contrast 3-state colors
        for col in 0..<colCount {
            guard let b = buckets[col] else { continue }
            let x = innerX + CGFloat(col) * actualPitch
            let norm = max(0.03, min(1.0, b.percent / 100.0))
            let h = max(2.0, CGFloat(norm) * barsH)
            let rect = CGRect(x: x, y: barsBottom, width: barW, height: h)

            let isHovered = (hoverColumn == col)
            let alpha: CGFloat = hoverColumn == nil ? 0.98 : (isHovered ? 1.0 : 0.55)
            ctx.setFillColor(b.state.color.withAlphaComponent(alpha).cgColor)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 0.75, cornerHeight: 0.75, transform: nil))
            ctx.fillPath()
        }

        // 2. Draw dedicated contiguous rounded power-state indicator pills BELOW the chart (iStat style!)
        var runStart: Int?
        var runState: PowerState?

        func flushPowerSpan(endCol: Int) {
            guard let start = runStart, let st = runState, st != .onBattery else {
                runStart = nil
                runState = nil
                return
            }
            let x0 = innerX + CGFloat(start) * actualPitch
            let x1 = innerX + CGFloat(endCol) * actualPitch + barW
            let spanW = max(barW, x1 - x0)
            let pillRect = CGRect(x: x0, y: statusY, width: spanW, height: statusTrackH)
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)

            ctx.setFillColor(st.color.withAlphaComponent(isDark ? 0.94 : 0.96).cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()

            // Crisp centered white icon inside the compact bottom power-state bar (⚡ for Charging, plug for On AC)
            if spanW >= 12 {
                let symName = (st == .charging) ? "bolt.fill" : "powerplug.fill"
                drawCenteredSymbol(symName, in: pillRect, pointSize: 6.5, tint: .white)
            }

            runStart = nil
            runState = nil
        }

        for col in 0..<colCount {
            let st = buckets[col]?.state
            if st == .charging || st == .pluggedIn {
                if runState == st {
                    continue
                } else {
                    if runStart != nil { flushPowerSpan(endCol: col - 1) }
                    runStart = col
                    runState = st
                }
            } else if runStart != nil {
                flushPowerSpan(endCol: col - 1)
            }
        }
        if runStart != nil {
            flushPowerSpan(endCol: colCount - 1)
        }

        // Right-edge Y-scale labels ("100%", "50%") when not hovering
        if hoverColumn == nil {
            let scaleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold),
                .foregroundColor: StatsInk.secondary,
            ]
            let topLbl = "100%" as NSString
            let topSz = topLbl.size(withAttributes: scaleAttrs)
            topLbl.draw(
                at: NSPoint(x: wellRect.maxX - topSz.width - 6, y: barsTop - topSz.height + 1),
                withAttributes: scaleAttrs)

            let midLbl = "50%" as NSString
            let midSz = midLbl.size(withAttributes: scaleAttrs)
            midLbl.draw(
                at: NSPoint(x: wellRect.maxX - midSz.width - 6, y: y50 + 1),
                withAttributes: scaleAttrs)
        }

        // Interactive hover scrub hairline + readout pill
        if let col = hoverColumn, col >= 0, col < buckets.count, let b = buckets[col] {
            let x = innerX + CGFloat(col) * actualPitch + barW * 0.5
            ctx.setStrokeColor(
                (isDark ? NSColor.white.withAlphaComponent(0.65) : NSColor.black.withAlphaComponent(0.55))
                    .cgColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: x, y: barsBottom))
            ctx.addLine(to: CGPoint(x: x, y: barsTop))
            ctx.strokePath()

            let longSpan = (range == .twentyFourHours || range == .sevenDays)
            let tsStr = TelemetryFormat.shortTimestamp(b.timestamp, longSpan: longSpan)
            let text = "\(tsStr) · \(Int(b.percent.rounded()))% · \(b.state.label)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let tSize = text.size(withAttributes: attrs)
            let pillW = tSize.width + 10
            let pillH = tSize.height + 4
            var pillX = x + 6
            if pillX + pillW > wellRect.maxX - 4 { pillX = x - pillW - 6 }
            pillX = max(wellRect.minX + 4, min(wellRect.maxX - pillW - 4, pillX))
            let pillY = wellRect.maxY - pillH - 4
            let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.88).cgColor)
            ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.fillPath()
            ctx.setStrokeColor(b.state.color.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.strokePath()
            text.draw(at: NSPoint(x: pillX + 5, y: pillY + 2), withAttributes: attrs)
        }

        ctx.restoreGState()

        // Crisp hairline well border
        ctx.setStrokeColor(StatsInk.wellBorder.cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(wellPath)
        ctx.strokePath()

        // Time axis labels (start · midpoint · now)
        let axisAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium),
            .foregroundColor: StatsInk.muted,
        ]
        (range.startAxisLabel as NSString).draw(at: NSPoint(x: 2, y: 1), withAttributes: axisAttrs)

        let midLabel: String = switch range {
        case .oneHour: "-30m"
        case .sixHours: "-3h"
        case .twentyFourHours: "-12h"
        case .sevenDays: "-3.5d"
        }
        let mNS = midLabel as NSString
        let mSz = mNS.size(withAttributes: axisAttrs)
        mNS.draw(at: NSPoint(x: bounds.midX - mSz.width * 0.5, y: 1), withAttributes: axisAttrs)

        let rNS = "now" as NSString
        let rSz = rNS.size(withAttributes: axisAttrs)
        rNS.draw(at: NSPoint(x: bounds.width - rSz.width - 2, y: 1), withAttributes: axisAttrs)
    }

    private static let cachedBoltIcon: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 6.5, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }()

    private static let cachedPlugIcon: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 6.5, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(systemSymbolName: "powerplug.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }()

    private func drawCenteredSymbol(_ name: String, in rect: CGRect, pointSize: CGFloat, tint: NSColor) {
        let img = (name == "bolt.fill") ? Self.cachedBoltIcon : Self.cachedPlugIcon
        guard let img else { return }
        let sz = img.size
        let drawRect = NSRect(
            x: rect.midX - sz.width * 0.5,
            y: rect.midY - sz.height * 0.5,
            width: sz.width,
            height: sz.height
        )
        img.draw(in: drawRect)
    }
}

// MARK: - Native Sliding Capsule Time-Range Control (`1m · 5m · 15m` / `1h · 6h · 24h · 7d`)

@MainActor
final class TimeRangePillControl: NSView {
    var onSelectIndex: ((Int) -> Void)?
    private let titles: [String]
    private var selectedIndex: Int
    private var segments: [SegmentLabel] = []
    private let thumbView = NSView()
    private let stack = NSStackView()
    private var thumbConstraints: [NSLayoutConstraint] = []

    init(titles: [String], selectedIndex: Int = 0) {
        self.titles = titles
        self.selectedIndex = max(0, min(titles.count - 1, selectedIndex))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 9
        thumbView.layer?.borderWidth = 1
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumbView)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fillEqually
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        for (i, title) in titles.enumerated() {
            let seg = SegmentLabel(title: title)
            seg.onClick = { [weak self] in
                self?.select(index: i, notify: true)
            }
            segments.append(seg)
            stack.addArrangedSubview(seg)
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 22),
        ])
        pinThumb(to: self.selectedIndex, animated: false)
        refreshColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func select(index: Int, notify: Bool = false) {
        guard index >= 0 && index < segments.count else { return }
        if selectedIndex != index {
            selectedIndex = index
            refreshColors()
            pinThumb(
                to: index,
                animated: window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            )
            if notify { onSelectIndex?(index) }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func pinThumb(to index: Int, animated: Bool) {
        guard index >= 0 && index < segments.count else { return }
        let seg = segments[index]
        let nextConstraints = [
            thumbView.leadingAnchor.constraint(equalTo: seg.leadingAnchor),
            thumbView.trailingAnchor.constraint(equalTo: seg.trailingAnchor),
            thumbView.topAnchor.constraint(equalTo: seg.topAnchor),
            thumbView.bottomAnchor.constraint(equalTo: seg.bottomAnchor),
        ]

        if animated {
            layoutSubtreeIfNeeded()
            NSLayoutConstraint.deactivate(thumbConstraints)
            thumbConstraints = nextConstraints
            NSLayoutConstraint.activate(thumbConstraints)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                ctx.allowsImplicitAnimation = true
                layoutSubtreeIfNeeded()
            }
        } else {
            NSLayoutConstraint.deactivate(thumbConstraints)
            thumbConstraints = nextConstraints
            NSLayoutConstraint.activate(thumbConstraints)
        }
    }

    private func refreshColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor =
                (isDark ? NSColor.black.withAlphaComponent(0.30) : NSColor.black.withAlphaComponent(0.07))
                .cgColor
            layer?.borderColor =
                (isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.09))
                .cgColor
            thumbView.layer?.backgroundColor =
                (isDark ? NSColor.white.withAlphaComponent(0.24) : NSColor.white.withAlphaComponent(0.96))
                .cgColor
            thumbView.layer?.borderColor =
                (isDark ? NSColor.white.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.10))
                .cgColor
        }
        for (i, seg) in segments.enumerated() {
            seg.setSelected(i == selectedIndex)
        }
    }

    private final class SegmentLabel: NSView {
        var onClick: (() -> Void)?
        private let label: NSTextField
        private var isSelected = false
        private var isHovered = false
        private var tracking: NSTrackingArea?

        init(title: String) {
            self.label = NSTextField(labelWithString: title)
            super.init(frame: .zero)
            wantsLayer = true
            translatesAutoresizingMaskIntoConstraints = false

            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
                heightAnchor.constraint(equalToConstant: 18),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        func setSelected(_ sel: Bool) {
            isSelected = sel
            paint()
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
            super.resetCursorRects()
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
            onClick?()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            paint()
        }

        private func paint() {
            if isSelected {
                label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
                label.textColor = StatsInk.primary
            } else if isHovered {
                label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                label.textColor = StatsInk.primary.withAlphaComponent(0.9)
            } else {
                label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                label.textColor = StatsInk.secondary
            }
        }
    }
}

// MARK: - Practical 4-Bar Wi-Fi Signal Strength Meter

@MainActor
final class WiFiSignalBarsView: NSView {
    private var filledBars: Int = 0
    private var activeColor: NSColor = StatsPalette.sage

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 18),
            heightAnchor.constraint(equalToConstant: 12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    func update(bars: Int, color: NSColor) {
        self.filledBars = max(0, min(4, bars))
        self.activeColor = color
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let barW: CGFloat = 3.0
        let gap: CGFloat = 2.0
        let heights: [CGFloat] = [3.5, 6.0, 8.8, 11.5]
        let emptyColor = (isDark ? NSColor.white.withAlphaComponent(0.15) : NSColor.black.withAlphaComponent(0.14)).cgColor

        for i in 0..<4 {
            let x = CGFloat(i) * (barW + gap)
            let h = heights[i]
            let r = CGRect(x: x, y: 0, width: barW, height: h)
            ctx.setFillColor(i < filledBars ? activeColor.cgColor : emptyColor)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 1.2, cornerHeight: 1.2, transform: nil))
            ctx.fillPath()
        }
    }
}

// MARK: - Subtle Status Badge Pill (`Nominal`, `Good`, `Excellent`, `Fast`)

@MainActor
final class StatusBadgePill: NSView {
    private let label = NSTextField(labelWithString: "")
    private var badgeColor: NSColor = StatsPalette.sage

    init(text: String = "", color: NSColor = StatsPalette.sage) {
        self.badgeColor = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5.5
        layer?.borderWidth = 0.75
        translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        update(text: text, color: color)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(text: String, color: NSColor) {
        guard label.stringValue != text || badgeColor != color else { return }
        label.stringValue = text
        badgeColor = color
        paint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            label.textColor = badgeColor
            layer?.backgroundColor = badgeColor.withAlphaComponent(isDark ? 0.24 : 0.16).cgColor
            layer?.borderColor = badgeColor.withAlphaComponent(isDark ? 0.50 : 0.42).cgColor
        }
    }
}

// MARK: - Horizontal Capsule Meter Bar (Bluetooth Devices, Storage, Memory Segments)

@MainActor
final class HorizontalMeterBar: NSView {
    private var segments: [(Double, NSColor)] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    func setFraction(_ fraction: Double, color: NSColor) {
        setSegments([(fraction, color)])
    }

    func setSegments(_ segments: [(Double, NSColor)]) {
        if segments.count == self.segments.count
            && zip(segments, self.segments).allSatisfy({ abs($0.0 - $1.0) <= 0.002 && $0.1 == $1.1 })
        {
            return
        }
        self.segments = segments
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.height * 0.5
        let clip = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.saveGState()
        ctx.addPath(clip)
        ctx.clip()

        ctx.setFillColor(StatsInk.ringTrack.cgColor)
        ctx.fill(bounds)

        var x: CGFloat = 0
        for (frac, color) in segments where frac > 0.001 {
            let w = min(bounds.width - x, bounds.width * CGFloat(max(0, min(1, frac))))
            guard w > 0.5 else { continue }
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: x, y: 0, width: w, height: bounds.height))
            x += w
        }
        ctx.restoreGState()
    }
}

// MARK: - Bespoke Settings-Matched Hover Section Card

@MainActor
final class HoverSectionView: NSView {
    let sectionID: StatsFlyoutSection
    var onHoverEntered: ((StatsFlyoutSection, HoverSectionView) -> Void)?
    var onHoverExited: ((StatsFlyoutSection) -> Void)?

    let contentStack = NSStackView()
    private var tracking: NSTrackingArea?
    var isActiveHover = false {
        didSet { if oldValue != isActiveHover { paint() } }
    }

    init(section: StatsFlyoutSection, insets: NSEdgeInsets = NSEdgeInsets(top: 10, left: 13, bottom: 10, right: 13)) {
        self.sectionID = section
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 7
        contentStack.edgeInsets = insets
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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

    override func mouseEntered(with event: NSEvent) {
        onHoverEntered?(sectionID, self)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverExited?(sectionID)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isActiveHover {
                layer?.backgroundColor = StatsInk.cardHoverFill.cgColor
                layer?.borderColor = StatsInk.cardHoverBorder.cgColor
            } else {
                layer?.backgroundColor = StatsInk.cardFill.cgColor
                layer?.borderColor = StatsInk.cardBorder.cgColor
            }
        }
    }
}

enum StatsFlyoutSection: Equatable, Sendable {
    case battery
    case cpu
    case sensors
    case memory
    case disk
    case network
}

// MARK: - Process Icon Cache + Clean Row Builders

@MainActor
enum ProcessIconCache {
    private static var cache: [pid_t: NSImage] = [:]
    private static var order: [pid_t] = []
    private static let fallbackIcon: NSImage = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let img = NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) ?? NSImage(size: NSSize(width: 14, height: 14))
        img.isTemplate = true
        return img
    }()

    /// Returns a compact rasterized 14×14 pt icon (avoids retaining multi-MB `.icns` bitmaps)
    /// and caches negative lookups for background daemons so we don't repeat LaunchServices IPC.
    static func icon(for pid: pid_t) -> (image: NSImage, isFallback: Bool) {
        if let cached = cache[pid] {
            return (cached, cached === fallbackIcon)
        }
        let resolved: NSImage
        if let appIcon = NSRunningApplication(processIdentifier: pid)?.icon {
            resolved = rasterizeSmall(appIcon, size: 14)
        } else {
            resolved = fallbackIcon
        }
        cache[pid] = resolved
        order.append(pid)
        if order.count > 64 {
            let oldest = order.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        return (resolved, resolved === fallbackIcon)
    }

    private static func rasterizeSmall(_ source: NSImage, size: CGFloat) -> NSImage {
        let target = NSSize(width: size, height: size)
        return NSImage(size: target, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(in: rect)
            return true
        }
    }

    static func clear() {
        cache.removeAll()
        order.removeAll()
    }
}

@MainActor
enum StatsRowFactory {
    static func accessorySymbolName(for name: String, part: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("case") || part.lowercased().contains("case") { return "airpodspro.chargingcase.wireless" }
        if lower.contains("mouse") { return "magicmouse" }
        if lower.contains("trackpad") { return "trackpad" }
        if lower.contains("keyboard") { return "keyboard" }
        if lower.contains("beats") || lower.contains("headphone") { return "headphones" }
        return "battery.75percent"
    }

    static func makeCardTitle(_ title: String, trailing: NSView? = nil) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        let lbl = NSTextField(labelWithString: title)
        lbl.font = .systemFont(ofSize: 12, weight: .semibold)
        lbl.textColor = StatsInk.primary
        row.addArrangedSubview(lbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        if let trailing {
            row.addArrangedSubview(trailing)
        }
        return row
    }

    static func makeSubheading(_ title: String, trailing: NSView? = nil) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        let lbl = NSTextField(labelWithString: title)
        lbl.font = .systemFont(ofSize: 11, weight: .semibold)
        lbl.textColor = StatsInk.secondary
        row.addArrangedSubview(lbl)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        if let trailing {
            row.addArrangedSubview(trailing)
        }
        return row
    }

    static func makeKeyValueRow(
        key: String,
        value: String,
        dotColor: NSColor? = nil,
        valueColor: NSColor = StatsInk.primary
    ) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7

        if let dotColor {
            row.addArrangedSubview(AdaptiveDotView(color: dotColor, diameter: 6))
        }

        let k = NSTextField(labelWithString: key)
        k.font = .systemFont(ofSize: 11.5, weight: .regular)
        k.textColor = StatsInk.secondary
        k.lineBreakMode = .byTruncatingTail
        k.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(k)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        let v = NSTextField(labelWithString: value)
        v.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        v.textColor = valueColor
        v.alignment = .right
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(v)
        return row
    }

    static func makeProcessRow(pid: pid_t, name: String, value: String, secondaryValue: String? = nil) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7

        let (img, isFallback) = ProcessIconCache.icon(for: pid)
        let iv = NSImageView(image: img)
        iv.imageScaling = .scaleProportionallyDown
        if isFallback { iv.contentTintColor = StatsInk.muted }
        iv.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iv.widthAnchor.constraint(equalToConstant: 15),
            iv.heightAnchor.constraint(equalToConstant: 15),
        ])
        row.addArrangedSubview(iv)

        let n = NSTextField(labelWithString: name)
        n.font = .systemFont(ofSize: 11.5, weight: .regular)
        n.textColor = StatsInk.primary
        n.lineBreakMode = .byTruncatingTail
        n.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(n)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        let v = NSTextField(labelWithString: value)
        v.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        v.textColor = StatsInk.secondary
        v.alignment = .right
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(v)

        if let secondaryValue {
            let v2 = NSTextField(labelWithString: secondaryValue)
            v2.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            v2.textColor = StatsInk.muted
            v2.alignment = .right
            v2.translatesAutoresizingMaskIntoConstraints = false
            v2.widthAnchor.constraint(equalToConstant: 44).isActive = true
            row.addArrangedSubview(v2)
        }
        return row
    }

    static func makeLegendDot(color: NSColor, text: NSTextField) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        text.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        text.textColor = StatsInk.secondary
        stack.addArrangedSubview(AdaptiveDotView(color: color, diameter: 6))
        stack.addArrangedSubview(text)
        return stack
    }
}

/// Appearance-reactive circular color dot so dynamic `StatsPalette` colors stay crisp across
/// dark and light modes even when built before attachment to a window.
@MainActor
final class AdaptiveDotView: NSView {
    private var dotColor: NSColor

    init(color: NSColor, diameter: CGFloat = 6) {
        self.dotColor = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = diameter * 0.5
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
        ])
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setColor(_ color: NSColor) {
        guard dotColor != color else { return }
        dotColor = color
        paint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = dotColor.cgColor
        }
    }
}

// MARK: - Click-to-Copy Glass Row (for Public IP / Local IP inside Network Flyout)

@MainActor
final class CopyableValueRow: NSView {
    private let valueToCopy: String
    private let valueLabel: NSTextField
    private let badgeLabel = NSTextField(labelWithString: "Copied")
    private var tracking: NSTrackingArea?

    init(title: String, value: String) {
        self.valueToCopy = value
        self.valueLabel = NSTextField(labelWithString: value)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
        row.translatesAutoresizingMaskIntoConstraints = false

        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 11, weight: .regular)
        t.textColor = StatsInk.secondary
        row.addArrangedSubview(t)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(sp)

        badgeLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textColor = StatsPalette.sage
        badgeLabel.isHidden = true
        row.addArrangedSubview(badgeLabel)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        valueLabel.textColor = StatsInk.primary
        valueLabel.lineBreakMode = .byTruncatingMiddle
        row.addArrangedSubview(valueLabel)

        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.075).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(valueToCopy, forType: .string)
        badgeLabel.isHidden = false
        valueLabel.isHidden = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            self?.badgeLabel.isHidden = true
            self?.valueLabel.isHidden = false
        }
    }
}
