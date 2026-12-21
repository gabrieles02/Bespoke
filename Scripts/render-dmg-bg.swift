#!/usr/bin/env swift
// Renders Bespoke's Retina DMG background ("Spectral Cone") at 1x (660x400) and 2x (1320x800).
// Usage: swift Scripts/render-dmg-bg.swift <out-1x.png> <out-2x.png>

import AppKit
import CoreGraphics
import CoreImage
import Foundation

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: render-dmg-bg.swift <out-1x.png> <out-2x.png>\n", stderr)
    exit(1)
}

let out1x = URL(fileURLWithPath: CommandLine.arguments[1])
let out2x = URL(fileURLWithPath: CommandLine.arguments[2])

let W: CGFloat = 660
let H: CGFloat = 400
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ciContext = CIContext(options: [.workingColorSpace: cs, .outputColorSpace: cs])

func rgba(_ hex: UInt32, _ alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: cs, components: [r, g, b, alpha])!
}

func nsColor(_ hex: UInt32, _ alpha: CGFloat = 1.0) -> NSColor {
    NSColor(cgColor: rgba(hex, alpha)) ?? .labelColor
}

/// Builds the soft spectral cone path in top-left (flipped) coordinates.
func makeFanPath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 92, y: 157))
    p.addLine(to: CGPoint(x: 566, y: 102))
    p.addQuadCurve(to: CGPoint(x: 566, y: 256), control: CGPoint(x: 582, y: 179))
    p.addLine(to: CGPoint(x: 92, y: 201))
    p.addQuadCurve(to: CGPoint(x: 92, y: 157), control: CGPoint(x: 82, y: 179))
    p.closeSubpath()
    return p
}

/// Renders an offscreen Gaussian-blurred CGImage of the spectral fan (or solid chromatic tint).
func renderBlurredFan(scale: CGFloat, solidColor: CGColor? = nil, blurRadiusPt: CGFloat = 16.0) -> CGImage {
    let pxW = Int(W * scale)
    let pxH = Int(H * scale)
    let ctx = CGContext(
        data: nil,
        width: pxW,
        height: pxH,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    // Flip to top-left origin so coordinates match SVG/Finder directly.
    ctx.translateBy(x: 0, y: CGFloat(pxH))
    ctx.scaleBy(x: scale, y: -scale)

    let fanPath = makeFanPath()
    ctx.saveGState()
    ctx.addPath(fanPath)
    ctx.clip()

    if let solidColor {
        ctx.setFillColor(solidColor)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    } else {
        let stops: [(CGFloat, CGColor)] = [
            (0.00, rgba(0x1B7F86, 0.00)),
            (0.12, rgba(0x1B7F86, 0.50)),
            (0.28, rgba(0x3CA8AD, 0.46)),
            (0.48, rgba(0x7ECFC8, 0.34)),
            (0.65, rgba(0xF6D7C7, 0.36)),
            (0.84, rgba(0xFF7A59, 0.46)),
            (1.00, rgba(0xFF7A59, 0.00)),
        ]
        let grad = CGGradient(
            colorsSpace: cs,
            colors: stops.map(\.1) as CFArray,
            locations: stops.map(\.0)
        )!
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: 88, y: 179),
            end: CGPoint(x: 572, y: 179),
            options: []
        )
    }
    ctx.restoreGState()

    let rawImg = ctx.makeImage()!
    let ci = CIImage(cgImage: rawImg)
    let filter = CIFilter(name: "CIGaussianBlur")!
    filter.setValue(ci, forKey: kCIInputImageKey)
    filter.setValue(blurRadiusPt * scale, forKey: kCIInputRadiusKey)
    let blurred = filter.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: pxW, height: pxH))
    return ciContext.createCGImage(blurred, from: CGRect(x: 0, y: 0, width: pxW, height: pxH))!
}

/// Draws a CGImage (generated in top-left coords) upright inside our flipped CGContext.
func drawFlippedImage(_ image: CGImage, in ctx: CGContext, rect: CGRect) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
    ctx.restoreGState()
}

/// Draws a stroked rounded rect path with a linear gradient along its stroke.
func strokeRoundedRect(
    in ctx: CGContext,
    rect: CGRect,
    radius: CGFloat,
    lineWidth: CGFloat,
    stops: [(CGFloat, CGColor)],
    start: CGPoint,
    end: CGPoint
) {
    ctx.saveGState()
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.setLineWidth(lineWidth)
    ctx.addPath(path)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let grad = CGGradient(
        colorsSpace: cs,
        colors: stops.map(\.1) as CFArray,
        locations: stops.map(\.0)
    )!
    ctx.drawLinearGradient(grad, start: start, end: end, options: [])
    ctx.restoreGState()
}

/// Draws the Liquid Glass card with soft contact shadow, magnified/shifted + chromatically split
/// refracted fan interior, glass frosting, top specular highlight, bottom depth shade, and caustic rims.
func drawLiquidGlassCard(
    in ctx: CGContext,
    rect: CGRect,
    isLeft: Bool,
    fanImage: CGImage,
    tealChromatic: CGImage,
    coralChromatic: CGImage
) {
    let radius: CGFloat = 30
    let cardPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    let center = CGPoint(x: rect.midX, y: rect.midY)

    // 1. Soft contact shadow underneath the glass card
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -8),  // negative Y in flipped context = downward visually
        blur: 22,
        color: rgba(0x1B2426, 0.11)
    )
    ctx.setFillColor(rgba(0xF7FBFC, 0.44))
    ctx.addPath(cardPath)
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clipped refractive glass interior
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    // Base mineral tone behind the refracted layer so edges stay crisp
    ctx.setFillColor(rgba(0xE4EBED, 1.0))
    ctx.fill(rect)

    // Magnified (1.10x) & shifted (+3, +1) spectral fan refraction inside the glass
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.scaleBy(x: 1.10, y: 1.10)
    ctx.translateBy(x: -(center.x - 3), y: -(center.y - 1))

    drawFlippedImage(fanImage, in: ctx, rect: CGRect(x: 0, y: 0, width: W, height: H))

    // Subtle chromatic dispersion ONLY inside the clipped glass card
    ctx.saveGState()
    ctx.setAlpha(isLeft ? 0.12 : 0.08)
    drawFlippedImage(tealChromatic, in: ctx, rect: CGRect(x: -3, y: 0, width: W, height: H))
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setAlpha(isLeft ? 0.08 : 0.12)
    drawFlippedImage(coralChromatic, in: ctx, rect: CGRect(x: 3, y: 0, width: W, height: H))
    ctx.restoreGState()
    ctx.restoreGState()

    // Frosted glass veil
    ctx.setFillColor(rgba(0xF7FBFC, 0.46))
    ctx.fill(rect)

    // Inner top specular highlight (top 22%)
    let topGrad = CGGradient(
        colorsSpace: cs,
        colors: [rgba(0xFFFFFF, 0.72), rgba(0xFFFFFF, 0.0)] as CFArray,
        locations: [0.0, 0.24]
    )!
    ctx.drawLinearGradient(
        topGrad,
        start: CGPoint(x: rect.midX, y: rect.minY),
        end: CGPoint(x: rect.midX, y: rect.maxY),
        options: []
    )

    // Inner bottom subtle depth shade (bottom 18%)
    let botGrad = CGGradient(
        colorsSpace: cs,
        colors: [rgba(0x1B2426, 0.09), rgba(0x1B2426, 0.0)] as CFArray,
        locations: [0.0, 0.18]
    )!
    ctx.drawLinearGradient(
        botGrad,
        start: CGPoint(x: rect.midX, y: rect.maxY),
        end: CGPoint(x: rect.midX, y: rect.minY),
        options: []
    )
    ctx.restoreGState()

    // 3. Outer caustic specular rim (teal on left card, coral on right card)
    let rimRect = rect.insetBy(dx: 0.5, dy: 0.5)
    let rimStops: [(CGFloat, CGColor)] = isLeft
        ? [
            (0.00, rgba(0x3CA8AD, 0.72)),
            (0.55, rgba(0xFFFFFF, 0.80)),
            (1.00, rgba(0x7ECFC8, 0.55)),
        ]
        : [
            (0.00, rgba(0xF6D7C7, 0.60)),
            (0.45, rgba(0xFFFFFF, 0.82)),
            (1.00, rgba(0xFF7A59, 0.72)),
        ]
    strokeRoundedRect(
        in: ctx,
        rect: rimRect,
        radius: radius - 0.5,
        lineWidth: 1.5,
        stops: rimStops,
        start: CGPoint(x: rimRect.minX, y: rimRect.midY),
        end: CGPoint(x: rimRect.maxX, y: rimRect.midY)
    )

    // 4. Crisp inner white specular rim
    let innerRect = rect.insetBy(dx: 2.0, dy: 2.0)
    ctx.saveGState()
    ctx.setStrokeColor(rgba(0xFFFFFF, 0.55))
    ctx.setLineWidth(1.0)
    ctx.addPath(CGPath(roundedRect: innerRect, cornerWidth: radius - 2.0, cornerHeight: radius - 2.0, transform: nil))
    ctx.strokePath()
    ctx.restoreGState()
}

/// Draws a playful, high-contrast teal-to-coral loop-de-loop arrow across the bridge
/// between the Bespoke and Applications Liquid Glass cards.
func drawQuirkyLoopArrow(in ctx: CGContext) {
    // 1. Main sweeping loop-de-loop shaft (C1-smooth cubic Beziers, top-left coords)
    //    Starts low-left near Bespoke, arcs up into a cheeky loop, dips, and zips into Applications.
    let shaft = CGMutablePath()
    shaft.move(to: CGPoint(x: 286, y: 196))
    // Launch up-right into right flank of loop
    shaft.addCurve(
        to: CGPoint(x: 340, y: 161),
        control1: CGPoint(x: 306, y: 196),
        control2: CGPoint(x: 340, y: 180)
    )
    // Arch over top of loop to left flank
    shaft.addCurve(
        to: CGPoint(x: 315, y: 164),
        control1: CGPoint(x: 340, y: 144),
        control2: CGPoint(x: 316, y: 144)
    )
    // Cross back down-right and glide up into Applications
    shaft.addCurve(
        to: CGPoint(x: 384, y: 178),
        control1: CGPoint(x: 314, y: 194),
        control2: CGPoint(x: 358, y: 188)
    )

    // 2. Slightly curved, expressive hand-drawn arrowhead at (384, 178)
    //    Tangent at tip is roughly (+26, -10), angle ~ -21 deg.
    let head = CGMutablePath()
    head.move(to: CGPoint(x: 371.5, y: 171.2))
    head.addQuadCurve(
        to: CGPoint(x: 385.0, y: 177.5),
        control: CGPoint(x: 378.5, y: 175.8)
    )
    head.addQuadCurve(
        to: CGPoint(x: 375.2, y: 189.2),
        control: CGPoint(x: 379.2, y: 182.6)
    )

    // 3. Playful trailing launch dots behind the tail (generous breathing room from left card)
    let dot1 = CGRect(x: 278.0 - 2.0, y: 195.4 - 2.0, width: 4.0, height: 4.0)
    let dot2 = CGRect(x: 271.5 - 1.35, y: 193.8 - 1.35, width: 2.7, height: 2.7)

    // 4. Tiny cheeky motion flicks above the loop crest (adds joyful energy)
    let flicks = CGMutablePath()
    flicks.move(to: CGPoint(x: 345, y: 147))
    flicks.addLine(to: CGPoint(x: 350.5, y: 142.5))
    flicks.move(to: CGPoint(x: 349, y: 153))
    flicks.addLine(to: CGPoint(x: 355, y: 151.5))

    let arrowStops: [(CGFloat, CGColor)] = [
        (0.00, rgba(0x166F75, 0.92)),
        (0.38, rgba(0x219299, 0.95)),
        (0.68, rgba(0xE0745A, 0.95)),
        (1.00, rgba(0xF26241, 0.96)),
    ]
    let arrowGrad = CGGradient(
        colorsSpace: cs,
        colors: arrowStops.map(\.1) as CFArray,
        locations: arrowStops.map(\.0)
    )!
    let gradStart = CGPoint(x: 263, y: 179)
    let gradEnd = CGPoint(x: 386, y: 179)

    // Soft bright lift halo underneath so the arrow pops cleanly off the spectral cone
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -2.5),
        blur: 6.0,
        color: rgba(0x1B2426, 0.14)
    )
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)

    // Stroke shaft + head clipped to gradient
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(3.2)
    ctx.addPath(shaft)
    ctx.addPath(head)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(arrowGrad, start: gradStart, end: gradEnd, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // Stroke playful motion flicks slightly thinner & softer
    ctx.saveGState()
    ctx.setAlpha(0.72)
    ctx.setLineCap(.round)
    ctx.setLineWidth(2.0)
    ctx.addPath(flicks)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(arrowGrad, start: gradStart, end: gradEnd, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // Fill launch dots in deep teal matching the tail
    ctx.setFillColor(rgba(0x166F75, 0.78))
    ctx.fillEllipse(in: dot1)
    ctx.setFillColor(rgba(0x166F75, 0.45))
    ctx.fillEllipse(in: dot2)

    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

/// Draws centered SF Pro text inside a flipped CGContext via NSGraphicsContext.
func drawCenteredText(
    _ text: String,
    centerX: CGFloat,
    baselineY: CGFloat,
    font: NSFont,
    color: NSColor,
    in ctx: CGContext
) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
    ]
    let str = NSAttributedString(string: text, attributes: attrs)
    let size = str.size()
    let drawY = baselineY - font.ascender

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.current = nsCtx
    str.draw(at: NSPoint(x: centerX - size.width * 0.5, y: drawY))
    NSGraphicsContext.restoreGraphicsState()
}

func renderCanvas(scale: CGFloat, to url: URL) throws {
    let pxW = Int(W * scale)
    let pxH = Int(H * scale)
    let ctx = CGContext(
        data: nil,
        width: pxW,
        height: pxH,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)

    // Top-left coordinate system matching Finder & SVG
    ctx.translateBy(x: 0, y: CGFloat(pxH))
    ctx.scaleBy(x: scale, y: -scale)

    // 1. Calm mineral desk base (#E4EBED) — clean even if Finder resizes the window
    ctx.setFillColor(rgba(0xE4EBED, 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

    // 2. Soft blurred spectral cone fan + chromatic dispersion layers
    let fanImage = renderBlurredFan(scale: scale, solidColor: nil, blurRadiusPt: 16.0)
    let tealChromatic = renderBlurredFan(scale: scale, solidColor: rgba(0x3CA8AD, 1.0), blurRadiusPt: 16.0)
    let coralChromatic = renderBlurredFan(scale: scale, solidColor: rgba(0xFF7A59, 1.0), blurRadiusPt: 16.0)

    drawFlippedImage(fanImage, in: ctx, rect: CGRect(x: 0, y: 0, width: W, height: H))

    // 3. Left & Right Liquid Glass cards refracting the fan underneath
    let leftCard = CGRect(x: 107, y: 104, width: 156, height: 150)
    let rightCard = CGRect(x: 397, y: 104, width: 156, height: 150)

    drawLiquidGlassCard(
        in: ctx, rect: leftCard, isLeft: true,
        fanImage: fanImage, tealChromatic: tealChromatic, coralChromatic: coralChromatic)
    drawLiquidGlassCard(
        in: ctx, rect: rightCard, isLeft: false,
        fanImage: fanImage, tealChromatic: tealChromatic, coralChromatic: coralChromatic)

    // 4. Playful teal-to-coral loop-de-loop arrow across the open bridge
    drawQuirkyLoopArrow(in: ctx)

    // 6. Clean SF Pro typography (#4 fonts + #1 copy)
    drawCenteredText(
        "Bespoke",
        centerX: 330,
        baselineY: 42,
        font: .systemFont(ofSize: 22, weight: .semibold),
        color: nsColor(0x1B2426),
        in: ctx
    )
    drawCenteredText(
        "Switch it on.",
        centerX: 330,
        baselineY: 64,
        font: .systemFont(ofSize: 13, weight: .medium),
        color: nsColor(0x5A686A),
        in: ctx
    )
    drawCenteredText(
        "Drag Bespoke into Applications",
        centerX: 330,
        baselineY: 352,
        font: .systemFont(ofSize: 11.5, weight: .medium),
        color: nsColor(0x5A686A),
        in: ctx
    )

    guard let cgImage = ctx.makeImage() else {
        throw NSError(domain: "render-dmg-bg", code: 1)
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: W, height: H)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "render-dmg-bg", code: 2)
    }
    try png.write(to: url)
}

try renderCanvas(scale: 1.0, to: out1x)
try renderCanvas(scale: 2.0, to: out2x)
