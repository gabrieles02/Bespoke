import AppKit
import CoreGraphics

/// Pure CoreGraphics monochrome template glyphs and mini-window gesture action diagrams.
/// Shared across the menu bar, Settings controls, and live floating gesture cursor tooltips.
enum BespokeGlyphs {
    // MARK: - Bespoke App Icon Monochrome Glyph
    // Derived directly from `Bespoke-Icon.png`: three layered control panels
    // (left sliders, center toggle switch, right three dots).

    @MainActor private static var appIconCache: [Int: NSImage] = [:]

    @MainActor
    static func appIconTemplate(size: CGFloat) -> NSImage {
        let key = Int((size * 2).rounded())
        if let cached = appIconCache[key] { return cached }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = min(rect.width, rect.height)
            let ox = (rect.width - s) * 0.5
            let oy = (rect.height - s) * 0.5

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * s, y: oy + y * s)
            }

            ctx.beginTransparencyLayer(auxiliaryInfo: nil)

            // Left panel (back-left, subtle opacity)
            let leftCard = CGRect(x: ox + s * 0.06, y: oy + s * 0.16, width: s * 0.30, height: s * 0.68)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.addPath(CGPath(roundedRect: leftCard, cornerWidth: s * 0.07, cornerHeight: s * 0.07, transform: nil))
            ctx.fillPath()

            // Right panel (back-right, subtle opacity)
            let rightCard = CGRect(x: ox + s * 0.64, y: oy + s * 0.16, width: s * 0.30, height: s * 0.68)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.addPath(CGPath(roundedRect: rightCard, cornerWidth: s * 0.07, cornerHeight: s * 0.07, transform: nil))
            ctx.fillPath()

            // Left panel 3 slider bars knocked out
            ctx.setBlendMode(.destinationOut)
            for frac: CGFloat in [0.33, 0.50, 0.67] {
                let bar = CGRect(x: ox + s * 0.10, y: oy + s * (frac - 0.03), width: s * 0.20, height: s * 0.06)
                ctx.addPath(CGPath(roundedRect: bar, cornerWidth: s * 0.03, cornerHeight: s * 0.03, transform: nil))
                ctx.fillPath()
            }
            // Right panel 3 stacked dots knocked out
            for frac: CGFloat in [0.32, 0.50, 0.68] {
                let dotR = s * 0.055
                let dot = CGRect(x: ox + s * 0.79 - dotR, y: oy + s * frac - dotR, width: dotR * 2, height: dotR * 2)
                ctx.fillEllipse(in: dot)
            }

            // Center hero panel (solid black in template, punches clean separation gap first)
            let centerOuter = CGRect(x: ox + s * 0.27, y: oy + s * 0.07, width: s * 0.46, height: s * 0.86)
            ctx.setBlendMode(.destinationOut)
            ctx.addPath(CGPath(roundedRect: centerOuter.insetBy(dx: -s * 0.03, dy: -s * 0.03), cornerWidth: s * 0.12, cornerHeight: s * 0.12, transform: nil))
            ctx.fillPath()

            ctx.setBlendMode(.normal)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(CGPath(roundedRect: centerOuter, cornerWidth: s * 0.10, cornerHeight: s * 0.10, transform: nil))
            ctx.fillPath()

            // Center toggle pill track knocked out, then knob filled back inside on the right
            let trackW = s * 0.32
            let trackH = s * 0.18
            let track = CGRect(
                x: ox + (s - trackW) * 0.5,
                y: oy + (s - trackH) * 0.5,
                width: trackW,
                height: trackH
            )
            ctx.setBlendMode(.destinationOut)
            ctx.addPath(CGPath(roundedRect: track, cornerWidth: trackH * 0.5, cornerHeight: trackH * 0.5, transform: nil))
            ctx.fillPath()

            ctx.setBlendMode(.normal)
            ctx.setFillColor(NSColor.black.cgColor)
            let knobD = trackH * 0.72
            let knob = CGRect(
                x: track.maxX - knobD - trackH * 0.14,
                y: track.midY - knobD * 0.5,
                width: knobD,
                height: knobD
            )
            ctx.fillEllipse(in: knob)

            _ = pt(0, 0)
            ctx.endTransparencyLayer()
            return true
        }
        img.isTemplate = true
        appIconCache[key] = img
        return img
    }

    // MARK: - Menu Bar Picker Monochrome Glyphs

    static func batteryTemplate(size: CGFloat) -> NSImage {
        let w = size * 1.25
        let h = size
        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let bodyH = h * 0.58
            let bodyW = w * 0.78
            let bodyX = (w - bodyW - w * 0.08) * 0.5
            let bodyY = (h - bodyH) * 0.5
            let body = CGRect(x: bodyX, y: bodyY, width: bodyW, height: bodyH)

            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(max(1.4, size * 0.075))
            ctx.addPath(CGPath(roundedRect: body, cornerWidth: bodyH * 0.28, cornerHeight: bodyH * 0.28, transform: nil))
            ctx.strokePath()

            // Fill level (~75%)
            let inset = max(2.2, size * 0.12)
            let fillW = (body.width - inset * 2) * 0.74
            let fillRect = CGRect(
                x: body.minX + inset,
                y: body.minY + inset,
                width: fillW,
                height: body.height - inset * 2
            )
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: fillRect.height * 0.22, cornerHeight: fillRect.height * 0.22, transform: nil))
            ctx.fillPath()

            // Positive terminal cap
            let capW = max(1.8, size * 0.09)
            let capH = bodyH * 0.38
            let cap = CGRect(
                x: body.maxX + max(1.2, size * 0.06),
                y: body.midY - capH * 0.5,
                width: capW,
                height: capH
            )
            ctx.addPath(CGPath(roundedRect: cap, cornerWidth: capW * 0.45, cornerHeight: capW * 0.45, transform: nil))
            ctx.fillPath()
            return true
        }
        img.isTemplate = true
        return img
    }

    static func hiddenTemplate(size: CGFloat) -> NSImage {
        let cfg = NSImage.SymbolConfiguration(pointSize: size * 0.78, weight: .medium)
        if let sym = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "Hidden")?
            .withSymbolConfiguration(cfg)
        {
            sym.isTemplate = true
            return sym
        }
        return NSImage(size: NSSize(width: size, height: size))
    }

    // MARK: - Shortcuts.app Monochrome Glyph (Stacked Rounded Diamonds)

    static func shortcutsTemplate(size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = min(rect.width, rect.height)
            let cx = rect.midX
            let cy = rect.midY

            func diamondPath(centerY: CGFloat, halfW: CGFloat, halfH: CGFloat, corner: CGFloat) -> CGPath {
                let path = CGMutablePath()
                let top = CGPoint(x: cx, y: centerY + halfH)
                let right = CGPoint(x: cx + halfW, y: centerY)
                let bottom = CGPoint(x: cx, y: centerY - halfH)
                let left = CGPoint(x: cx - halfW, y: centerY)
                path.move(to: CGPoint(x: (top.x + right.x) * 0.5, y: (top.y + right.y) * 0.5))
                path.addArc(tangent1End: right, tangent2End: bottom, radius: corner)
                path.addArc(tangent1End: bottom, tangent2End: left, radius: corner)
                path.addArc(tangent1End: left, tangent2End: top, radius: corner)
                path.addArc(tangent1End: top, tangent2End: right, radius: corner)
                path.closeSubpath()
                return path
            }

            let halfW = s * 0.44
            let halfH = s * 0.28
            let corner = s * 0.11
            let offset = s * 0.15

            ctx.beginTransparencyLayer(auxiliaryInfo: nil)

            // Lower stacked tile (soft translucent silhouette)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.addPath(diamondPath(centerY: cy - offset, halfW: halfW, halfH: halfH, corner: corner))
            ctx.fillPath()

            // Punch crisp gap under upper tile
            ctx.setBlendMode(.destinationOut)
            ctx.setLineWidth(max(1.2, s * 0.10))
            ctx.addPath(diamondPath(centerY: cy + offset, halfW: halfW, halfH: halfH, corner: corner))
            ctx.strokePath()

            // Upper solid rounded diamond
            ctx.setBlendMode(.normal)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(diamondPath(centerY: cy + offset, halfW: halfW, halfH: halfH, corner: corner))
            ctx.fillPath()

            ctx.endTransparencyLayer()
            return true
        }
        img.isTemplate = true
        return img
    }

    // MARK: - Hairline Glass Window Gesture Glyphs (Shared between Floating Tooltip & Settings)

    enum GestureGlyphContext {
        case tooltip
        case settingsRow
        case menuIcon
    }

    static let snapBlue = NSColor(calibratedRed: 0.420, green: 0.612, blue: 0.910, alpha: 1.0)
    static let mutedCoral = NSColor(calibratedRed: 0.831, green: 0.463, blue: 0.447, alpha: 1.0)
    static let mutedAmber = NSColor(calibratedRed: 0.812, green: 0.686, blue: 0.408, alpha: 1.0)
    static let mutedSage = NSColor(calibratedRed: 0.431, green: 0.710, blue: 0.514, alpha: 1.0)
    static let mutedNeutral = NSColor(white: 0.64, alpha: 1.0)
    static let crispGlyphWhite = NSColor(white: 0.94, alpha: 0.90)

    static func isCircularAction(_ action: WindowGestureAction) -> Bool {
        switch action {
        case .closeWindow, .quitApp, .minimize, .restoreOrMinimize,
            .toggleFullscreen, .hideApp, .restoreOrHide, .center, .restoreOrCenter:
            true
        default:
            false
        }
    }

    static func ringAccentColor(for action: WindowGestureAction) -> NSColor {
        switch action {
        case .closeWindow, .quitApp: mutedCoral
        case .minimize, .restoreOrMinimize: mutedAmber
        case .toggleFullscreen: mutedSage
        case .hideApp, .restoreOrHide: mutedNeutral
        default: snapBlue
        }
    }

    /// Renders a crisp Hairline Glass mini-screen action diagram.
    static func windowGestureIcon(
        for action: WindowGestureAction,
        size: CGSize = CGSize(width: 28, height: 20),
        context: GestureGlyphContext = .settingsRow,
        isDisabled: Bool = false
    ) -> NSImage {
        let img = NSImage(size: size, flipped: false) { rect in
            drawWindowGestureAction(
                action, in: rect, context: context, drawStaticRing: true,
                isDisabled: isDisabled
            )
            return true
        }
        img.isTemplate = false
        return img
    }

    static func drawWindowGestureAction(
        _ action: WindowGestureAction,
        in rect: CGRect,
        context: GestureGlyphContext,
        drawStaticRing: Bool = true,
        customNormalizedRegion: CGRect? = nil,
        gridSpan: WindowGridSpan? = nil,
        isDisabled: Bool = false
    ) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let isSmall = context != .tooltip
        let shellFill =
            context == .tooltip
            ? NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.88)
            : NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: isDisabled ? 0.36 : 0.78)

        // Muted Single-Ring circular badges with crisp neutral white glyph inside
        if isCircularAction(action) {
            let d = min(rect.width, rect.height) * 0.86
            let circleRect = CGRect(
                x: rect.midX - d * 0.5,
                y: rect.midY - d * 0.5,
                width: d,
                height: d
            )
            let ringColor = isDisabled ? NSColor(white: 0.55, alpha: 0.55) : ringAccentColor(for: action)
            let glyphColor = isDisabled ? NSColor(white: 0.75, alpha: 0.42) : crispGlyphWhite

            ctx.setFillColor(shellFill.cgColor)
            ctx.fillEllipse(in: circleRect)

            if !isDisabled {
                ctx.setFillColor(ringColor.withAlphaComponent(0.10).cgColor)
                ctx.fillEllipse(in: circleRect)
            }

            if drawStaticRing {
                ctx.setStrokeColor(ringColor.withAlphaComponent(isDisabled ? 0.35 : 0.84).cgColor)
                ctx.setLineWidth(isSmall ? 1.25 : 1.5)
                ctx.strokeEllipse(in: circleRect)
            } else {
                // Subtle track behind the GPU-animated CAShapeLayer cancel ring
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
                ctx.setLineWidth(1.0)
                ctx.strokeEllipse(in: circleRect)
            }

            ctx.setStrokeColor(glyphColor.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(isSmall ? 1.25 : 1.45)

            let r = d * 0.185
            let cx = circleRect.midX
            let cy = circleRect.midY

            switch action {
            case .closeWindow:
                ctx.move(to: CGPoint(x: cx - r, y: cy - r))
                ctx.addLine(to: CGPoint(x: cx + r, y: cy + r))
                ctx.move(to: CGPoint(x: cx + r, y: cy - r))
                ctx.addLine(to: CGPoint(x: cx - r, y: cy + r))
                ctx.strokePath()

            case .quitApp:
                let pr = d * 0.21
                ctx.addArc(
                    center: CGPoint(x: cx, y: cy),
                    radius: pr,
                    startAngle: .pi * 0.74,
                    endAngle: .pi * 0.26,
                    clockwise: false
                )
                ctx.strokePath()
                ctx.move(to: CGPoint(x: cx, y: cy + pr * 0.12))
                ctx.addLine(to: CGPoint(x: cx, y: cy + pr * 1.12))
                ctx.strokePath()

            case .minimize, .restoreOrMinimize:
                ctx.move(to: CGPoint(x: cx - r * 1.15, y: cy))
                ctx.addLine(to: CGPoint(x: cx + r * 1.15, y: cy))
                ctx.strokePath()

            case .hideApp, .restoreOrHide:
                // Crisp crossed-eye glyph so Hide is visually distinct from Minimize (`—`).
                let ew = r * 1.45
                let eh = r * 0.85
                ctx.move(to: CGPoint(x: cx - ew, y: cy))
                ctx.addQuadCurve(
                    to: CGPoint(x: cx + ew, y: cy),
                    control: CGPoint(x: cx, y: cy + eh * 1.45))
                ctx.move(to: CGPoint(x: cx - ew, y: cy))
                ctx.addQuadCurve(
                    to: CGPoint(x: cx + ew, y: cy),
                    control: CGPoint(x: cx, y: cy - eh * 1.45))
                ctx.strokePath()
                // Diagonal slash through eye
                let slash = r * 1.15
                ctx.move(to: CGPoint(x: cx - slash, y: cy - slash * 0.85))
                ctx.addLine(to: CGPoint(x: cx + slash, y: cy + slash * 0.85))
                ctx.strokePath()

            case .toggleFullscreen:
                let s = d * 0.19
                let h = s * 0.65
                ctx.move(to: CGPoint(x: cx - s + 0.5, y: cy - s + 0.5))
                ctx.addLine(to: CGPoint(x: cx + s - 0.5, y: cy + s - 0.5))
                ctx.move(to: CGPoint(x: cx + s - h, y: cy + s))
                ctx.addLine(to: CGPoint(x: cx + s, y: cy + s))
                ctx.addLine(to: CGPoint(x: cx + s, y: cy + s - h))
                ctx.move(to: CGPoint(x: cx - s + h, y: cy - s))
                ctx.addLine(to: CGPoint(x: cx - s, y: cy - s))
                ctx.addLine(to: CGPoint(x: cx - s, y: cy - s + h))
                ctx.strokePath()

            case .restoreOrCenter:
                let u = d / 24.4
                ctx.move(to: CGPoint(x: cx - 3.6 * u, y: cy + 1.6 * u))
                ctx.addLine(to: CGPoint(x: cx + 1.4 * u, y: cy + 1.6 * u))
                ctx.addArc(
                    center: CGPoint(x: cx + 1.4 * u, y: cy - 1.2 * u),
                    radius: 2.8 * u,
                    startAngle: .pi * 0.5,
                    endAngle: -.pi * 0.5,
                    clockwise: true
                )
                ctx.addLine(to: CGPoint(x: cx - 2.2 * u, y: cy - 4.0 * u))
                ctx.strokePath()

                ctx.move(to: CGPoint(x: cx - 1.4 * u, y: cy + 4.0 * u))
                ctx.addLine(to: CGPoint(x: cx - 4.0 * u, y: cy + 1.6 * u))
                ctx.addLine(to: CGPoint(x: cx - 1.4 * u, y: cy - 0.8 * u))
                ctx.strokePath()

            case .center:
                let dotR = 2.8 * (d / 24.4)
                let dot = CGRect(x: cx - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2)
                ctx.setFillColor(glyphColor.cgColor)
                ctx.fillEllipse(in: dot)

            default:
                break
            }
            return
        }

        // Hairline Glass squircle shell
        let inset: CGFloat = 1.0
        let frameRect = rect.insetBy(dx: inset, dy: inset)
        let radius: CGFloat = isSmall ? min(frameRect.width, frameRect.height) * 0.26 : 8.0
        let outerPath = CGPath(
            roundedRect: frameRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.setFillColor(shellFill.cgColor)
        ctx.addPath(outerPath)
        ctx.fillPath()

        let innerPad: CGFloat = isSmall ? 3.0 : 3.8
        let inner = frameRect.insetBy(dx: innerPad, dy: innerPad)
        let strokeW: CGFloat = isSmall ? 1.2 : 1.35
        let accent = isDisabled ? NSColor(white: 0.62, alpha: 0.42) : snapBlue

        let effectiveRegion = gridSpan?.normalizedRect ?? customNormalizedRegion ?? normalizedRegion(for: action)
        if let region = effectiveRegion {
            if let span = gridSpan {
                drawGhostGrid(in: inner, cols: span.cols, rows: span.rows, ctx: ctx)
            } else if customNormalizedRegion == nil, let grid = ghostGridDimensions(for: action) {
                drawGhostGrid(in: inner, cols: grid.cols, rows: grid.rows, ctx: ctx)
            }

            let rx = inner.minX + region.minX * inner.width
            let ry = inner.maxY - region.maxY * inner.height
            let rw = max(3.0, region.width * inner.width)
            let rh = max(3.0, region.height * inner.height)
            let targetRect = CGRect(x: rx, y: ry, width: rw, height: rh)
            let targetR = isSmall ? 2.2 : 3.4
            let targetPath = CGPath(
                roundedRect: targetRect, cornerWidth: targetR, cornerHeight: targetR, transform: nil)

            ctx.setFillColor(accent.withAlphaComponent(isDisabled ? 0.08 : 0.16).cgColor)
            ctx.addPath(targetPath)
            ctx.fillPath()

            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(strokeW)
            ctx.addPath(targetPath)
            ctx.strokePath()
        } else if action.isScreenMove {
            let boxR: CGFloat = isSmall ? 2.4 : 3.6
            let boxPath = CGPath(
                roundedRect: inner, cornerWidth: boxR, cornerHeight: boxR, transform: nil)
            ctx.setFillColor(accent.withAlphaComponent(isDisabled ? 0.07 : 0.13).cgColor)
            ctx.addPath(boxPath)
            ctx.fillPath()
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(strokeW)
            ctx.addPath(boxPath)
            ctx.strokePath()

            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(strokeW)
            let cx = inner.midX
            let cy = inner.midY
            let len = min(inner.width, inner.height) * 0.27
            let head = len * 0.62
            switch action {
            case .moveScreenLeft:
                ctx.move(to: CGPoint(x: cx + len, y: cy))
                ctx.addLine(to: CGPoint(x: cx - len, y: cy))
                ctx.move(to: CGPoint(x: cx - len + head, y: cy + head))
                ctx.addLine(to: CGPoint(x: cx - len, y: cy))
                ctx.addLine(to: CGPoint(x: cx - len + head, y: cy - head))
            case .moveScreenRight:
                ctx.move(to: CGPoint(x: cx - len, y: cy))
                ctx.addLine(to: CGPoint(x: cx + len, y: cy))
                ctx.move(to: CGPoint(x: cx + len - head, y: cy + head))
                ctx.addLine(to: CGPoint(x: cx + len, y: cy))
                ctx.addLine(to: CGPoint(x: cx + len - head, y: cy - head))
            case .moveScreenUp:
                ctx.move(to: CGPoint(x: cx, y: cy - len))
                ctx.addLine(to: CGPoint(x: cx, y: cy + len))
                ctx.move(to: CGPoint(x: cx - head, y: cy + len - head))
                ctx.addLine(to: CGPoint(x: cx, y: cy + len))
                ctx.addLine(to: CGPoint(x: cx + head, y: cy + len - head))
            case .moveScreenDown:
                ctx.move(to: CGPoint(x: cx, y: cy + len))
                ctx.addLine(to: CGPoint(x: cx, y: cy - len))
                ctx.move(to: CGPoint(x: cx - head, y: cy - len + head))
                ctx.addLine(to: CGPoint(x: cx, y: cy - len))
                ctx.addLine(to: CGPoint(x: cx + head, y: cy - len + head))
            default:
                break
            }
            ctx.strokePath()
        } else if action.isSpaceMove {
            // Two adjacent Mission Control Space tiles with a crisp directional bridge arrow
            let gap: CGFloat = isSmall ? 2.2 : 3.2
            let tileW = (inner.width - gap) * 0.5
            let leftTile = CGRect(x: inner.minX, y: inner.minY, width: tileW, height: inner.height)
            let rightTile = CGRect(x: inner.minX + tileW + gap, y: inner.minY, width: tileW, height: inner.height)
            let tileR: CGFloat = isSmall ? 1.8 : 2.6

            let isRight = (action == .moveSpaceRight)
            let destTile = isRight ? rightTile : leftTile
            let srcTile = isRight ? leftTile : rightTile

            // Source space: subtle ghost tile
            let srcPath = CGPath(roundedRect: srcTile, cornerWidth: tileR, cornerHeight: tileR, transform: nil)
            ctx.setFillColor(NSColor.white.withAlphaComponent(isDisabled ? 0.04 : 0.07).cgColor)
            ctx.addPath(srcPath)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(isDisabled ? 0.14 : 0.24).cgColor)
            ctx.setLineWidth(isSmall ? 0.85 : 1.0)
            ctx.addPath(srcPath)
            ctx.strokePath()

            // Destination space: Hairline Glass accented tile
            let destPath = CGPath(roundedRect: destTile, cornerWidth: tileR, cornerHeight: tileR, transform: nil)
            ctx.setFillColor(accent.withAlphaComponent(isDisabled ? 0.07 : 0.16).cgColor)
            ctx.addPath(destPath)
            ctx.fillPath()
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(strokeW)
            ctx.addPath(destPath)
            ctx.strokePath()

            // Crisp bridge arrow across the two Spaces
            ctx.setStrokeColor((isDisabled ? NSColor(white: 0.72, alpha: 0.45) : crispGlyphWhite).cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(isSmall ? 1.2 : 1.45)
            let cx = inner.midX
            let cy = inner.midY
            let len = inner.width * 0.21
            let head = min(inner.height * 0.24, len * 0.65)
            if isRight {
                ctx.move(to: CGPoint(x: cx - len, y: cy))
                ctx.addLine(to: CGPoint(x: cx + len, y: cy))
                ctx.move(to: CGPoint(x: cx + len - head, y: cy + head))
                ctx.addLine(to: CGPoint(x: cx + len, y: cy))
                ctx.addLine(to: CGPoint(x: cx + len - head, y: cy - head))
            } else {
                ctx.move(to: CGPoint(x: cx + len, y: cy))
                ctx.addLine(to: CGPoint(x: cx - len, y: cy))
                ctx.move(to: CGPoint(x: cx - len + head, y: cy + head))
                ctx.addLine(to: CGPoint(x: cx - len, y: cy))
                ctx.addLine(to: CGPoint(x: cx - len + head, y: cy - head))
            }
            ctx.strokePath()
        } else if action == .none {
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.30).cgColor)
            ctx.setLineWidth(1.15)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: inner.minX + 2, y: inner.minY + 2))
            ctx.addLine(to: CGPoint(x: inner.maxX - 2, y: inner.maxY - 2))
            ctx.strokePath()
        }

        ctx.setStrokeColor(
            NSColor.white.withAlphaComponent(isDisabled ? 0.12 : (drawStaticRing ? 0.22 : 0.13)).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(outerPath)
        ctx.strokePath()
    }

    private static func ghostGridDimensions(for action: WindowGestureAction) -> (cols: Int, rows: Int)? {
        switch action {
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            return (2, 2)
        case .leftThird, .centerThird, .rightThird:
            return (3, 1)
        case .topLeftSixth, .topCenterSixth, .topRightSixth,
            .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
            .leftTwoSixths, .rightTwoSixths:
            return (3, 2)
        default:
            return nil
        }
    }

    private static func drawGhostGrid(
        in rect: CGRect, cols: Int, rows: Int, ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.setLineWidth(0.85)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil))
        for c in 1..<cols {
            let x = rect.minX + (rect.width / CGFloat(cols)) * CGFloat(c)
            ctx.move(to: CGPoint(x: x, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        for r in 1..<rows {
            let y = rect.minY + (rect.height / CGFloat(rows)) * CGFloat(r)
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Returns normalized top-left rect `[0...1]` inside the mini screen for geometric actions.
    private static func normalizedRegion(for action: WindowGestureAction) -> CGRect? {
        switch action {
        case .maximize: return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .almostMaximize: return CGRect(x: 0.11, y: 0.11, width: 0.78, height: 0.78)
        case .leftHalf: return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topHalf: return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf: return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft: return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight: return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight: return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .leftThird: return CGRect(x: 0, y: 0, width: 0.34, height: 1)
        case .centerThird: return CGRect(x: 0.33, y: 0, width: 0.34, height: 1)
        case .rightThird: return CGRect(x: 0.66, y: 0, width: 0.34, height: 1)
        case .topLeftSixth: return CGRect(x: 0, y: 0, width: 0.34, height: 0.5)
        case .topCenterSixth: return CGRect(x: 0.33, y: 0, width: 0.34, height: 0.5)
        case .topRightSixth: return CGRect(x: 0.66, y: 0, width: 0.34, height: 0.5)
        case .bottomLeftSixth: return CGRect(x: 0, y: 0.5, width: 0.34, height: 0.5)
        case .bottomCenterSixth: return CGRect(x: 0.33, y: 0.5, width: 0.34, height: 0.5)
        case .bottomRightSixth: return CGRect(x: 0.66, y: 0.5, width: 0.34, height: 0.5)
        case .leftTwoSixths: return CGRect(x: 0, y: 0, width: 0.34, height: 1)
        case .rightTwoSixths: return CGRect(x: 0.66, y: 0, width: 0.34, height: 1)
        case .center, .restoreOrCenter:
            return CGRect(x: 0.22, y: 0.19, width: 0.56, height: 0.62)
        default:
            return nil
        }
    }

    /// Outlined Hairline Glass multi-cell overview icons for grouped Settings rows (Quarters 2×2, Thirds 3×1, Sixths 3×2).
    static func windowGridIcon(
        columns: Int, rows: Int, size: CGSize = CGSize(width: 28, height: 20), isDisabled: Bool = false
    ) -> NSImage {
        let img = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let frameRect = rect.insetBy(dx: 1, dy: 1)
            let radius = min(frameRect.width, frameRect.height) * 0.26
            let outerPath = CGPath(
                roundedRect: frameRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            let accent = isDisabled ? NSColor(white: 0.62, alpha: 0.42) : snapBlue

            ctx.setFillColor(
                NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: isDisabled ? 0.36 : 0.78).cgColor)
            ctx.addPath(outerPath)
            ctx.fillPath()

            let inner = frameRect.insetBy(dx: 3.0, dy: 3.0)
            drawGhostGrid(in: inner, cols: columns, rows: rows, ctx: ctx)

            let cellW = inner.width / CGFloat(columns)
            let cellH = inner.height / CGFloat(rows)
            let cell = CGRect(x: inner.minX, y: inner.maxY - cellH, width: cellW, height: cellH)
            let cellPath = CGPath(roundedRect: cell, cornerWidth: 2.0, cornerHeight: 2.0, transform: nil)
            ctx.setFillColor(accent.withAlphaComponent(isDisabled ? 0.08 : 0.18).cgColor)
            ctx.addPath(cellPath)
            ctx.fillPath()
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1.15)
            ctx.addPath(cellPath)
            ctx.strokePath()

            ctx.setStrokeColor(NSColor.white.withAlphaComponent(isDisabled ? 0.12 : 0.22).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(outerPath)
            ctx.strokePath()
            return true
        }
        img.isTemplate = false
        return img
    }
}
