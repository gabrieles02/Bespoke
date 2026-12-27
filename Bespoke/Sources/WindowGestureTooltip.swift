import AppKit
import CoreGraphics
import QuartzCore

@_silgen_name("CGSMainConnectionID")
private func gestureCGSMainConnectionID() -> UInt32

@_silgen_name("CGSSetConnectionProperty")
@discardableResult
private func gestureCGSSetConnectionProperty(
    _ cid: UInt32, _ targetCID: UInt32, _ key: CFString, _ value: CFTypeRef
) -> CGError

/// Hairline Glass floating visual tooltip that replaces the cursor directly during
/// active titlebar and Dock gestures, with a GPU-driven `CAShapeLayer` cancel-timeout ring.
@MainActor
final class WindowGestureTooltip {
    static let shared = WindowGestureTooltip()

    private let panel: NSPanel
    private let canvas: TooltipCanvasView
    private var isVisible = false
    private var isFlashing = false
    private var cursorHidden = false
    private var bgCursorConfigured = false
    private var flashHideWork: DispatchWorkItem?
    private var flashOriginPoint: NSPoint = .zero
    private var flashMoveMonitor: Any?
    private var cachedScreenFrames: [NSRect] = []
    private var screenObserver: NSObjectProtocol?

    private static let tooltipSize = NSSize(width: 44, height: 32)

    private init() {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.tooltipSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.isRestorable = false
        panel.animationBehavior = .none
        // Place just below the hardware cursor and omit `.transient` (which hides panels during
        // Mission Control / Exposé) so the gesture tooltip renders crisply above Mission Control.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 2)
        panel.collectionBehavior = [
            .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary,
        ]

        let canvas = TooltipCanvasView(frame: NSRect(origin: .zero, size: Self.tooltipSize))
        canvas.autoresizingMask = [.width, .height]
        panel.contentView = canvas

        self.panel = panel
        self.canvas = canvas
        self.cachedScreenFrames = NSScreen.screens.map(\.frame)
        self.screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cachedScreenFrames = NSScreen.screens.map(\.frame)
            }
        }
    }

    /// Displays or updates the Hairline Glass tooltip centered directly on the live cursor,
    /// replacing the pointer while fingers are actively gesturing.
    func show(
        action: WindowGestureAction,
        hideCursor: Bool,
        cancelDuration: Double = 0,
        normalizedRegion: CGRect? = nil,
        gridSpan: WindowGridSpan? = nil
    ) {
        clearFlashState()

        canvas.configure(
            action: action,
            cancelDuration: cancelDuration,
            normalizedRegion: normalizedRegion,
            gridSpan: gridSpan
        )

        let origin = centeredCursorOrigin()
        panel.setFrame(NSRect(origin: origin, size: Self.tooltipSize), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        isVisible = true

        setCursorHidden(hideCursor)
    }

    /// Tracks the live cursor smoothly while an active gesture is running (skips no-op moves).
    func updatePositionToLiveCursor() {
        guard isVisible, !isFlashing else { return }
        let next = centeredCursorOrigin()
        if next != panel.frame.origin {
            panel.setFrameOrigin(next)
        }
    }

    /// Crisp confirmation flash for instant gestures (e.g. 2-finger double-tap Restore / Center).
    /// Keeps the real cursor visible and dismisses immediately if the user moves the pointer,
    /// eliminating any invisible-cursor delay or teleportation on fast movements.
    func flash(action: WindowGestureAction, normalizedRegion: CGRect? = nil) {
        clearFlashState()
        setCursorHidden(false)
        isFlashing = true

        canvas.configure(
            action: action,
            cancelDuration: 0,
            normalizedRegion: normalizedRegion,
            gridSpan: nil
        )

        let mouse = NSEvent.mouseLocation
        flashOriginPoint = mouse
        let origin = centeredCursorOrigin()
        panel.setFrame(NSRect(origin: origin, size: Self.tooltipSize), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        isVisible = true

        flashMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isFlashing else { return }
                let now = NSEvent.mouseLocation
                if hypot(now.x - self.flashOriginPoint.x, now.y - self.flashOriginPoint.y) > 8 {
                    self.hide(preserveFlash: false)
                }
            }
        }

        let work = DispatchWorkItem { [weak self] in
            self?.hide(preserveFlash: false)
        }
        flashHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(240), execute: work)
    }

    /// Hides the tooltip and restores the cursor immediately.
    func hide(preserveFlash: Bool = false) {
        if preserveFlash && isFlashing {
            return
        }
        clearFlashState()
        canvas.stopRingAnimation()
        setCursorHidden(false)
        guard isVisible else { return }
        isVisible = false
        panel.orderOut(nil)
        panel.alphaValue = 0
    }

    private func clearFlashState() {
        flashHideWork?.cancel()
        flashHideWork = nil
        if let mon = flashMoveMonitor {
            NSEvent.removeMonitor(mon)
            flashMoveMonitor = nil
        }
        isFlashing = false
    }

    private func setCursorHidden(_ hide: Bool) {
        guard hide != cursorHidden else { return }
        if hide {
            if !bgCursorConfigured {
                let cid = gestureCGSMainConnectionID()
                _ = gestureCGSSetConnectionProperty(
                    cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
                bgCursorConfigured = true
            }
            CGDisplayHideCursor(kCGNullDirectDisplay)
            cursorHidden = true
        } else {
            CGDisplayShowCursor(kCGNullDirectDisplay)
            cursorHidden = false
        }
    }

    private func centeredCursorOrigin() -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let w = Self.tooltipSize.width
        let h = Self.tooltipSize.height
        var x = mouse.x - w * 0.5
        var y = mouse.y - h * 0.5

        if let screenFrame = cachedScreenFrames.first(where: { $0.contains(mouse) })
            ?? cachedScreenFrames.first
        {
            let bounds = screenFrame.insetBy(dx: 4, dy: 4)
            x = max(bounds.minX, min(x, bounds.maxX - w))
            y = max(bounds.minY, min(y, bounds.maxY - h))
        }
        return NSPoint(x: x.rounded(), y: y.rounded())
    }
}

private final class TooltipCanvasView: NSView {
    private var action: WindowGestureAction = .none
    private var usesAnimatedRing = false
    private var customNormalizedRegion: CGRect?
    private var gridSpan: WindowGridSpan?
    private let ringLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        ringLayer.fillColor = NSColor.clear.cgColor
        ringLayer.lineCap = .round
        ringLayer.lineWidth = 1.4
        layer?.addSublayer(ringLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    func configure(
        action: WindowGestureAction,
        cancelDuration: Double,
        normalizedRegion: CGRect?,
        gridSpan: WindowGridSpan?
    ) {
        self.action = action
        self.customNormalizedRegion = normalizedRegion
        self.gridSpan = gridSpan
        let animated = cancelDuration >= 0.15
        self.usesAnimatedRing = animated
        needsDisplay = true

        let drawRect = bounds.insetBy(dx: 2, dy: 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.removeAllAnimations()
        ringLayer.frame = bounds
        ringLayer.path = Self.perimeterPath(for: action, in: drawRect)
        ringLayer.strokeColor = BespokeGlyphs.ringAccentColor(for: action)
            .withAlphaComponent(0.86)
            .cgColor
        ringLayer.isHidden = !animated
        ringLayer.strokeEnd = 1.0
        CATransaction.commit()

        if animated {
            let anim = CABasicAnimation(keyPath: "strokeEnd")
            anim.fromValue = 1.0
            anim.toValue = 0.0
            anim.duration = max(0.05, cancelDuration - 0.016)
            anim.timingFunction = CAMediaTimingFunction(name: .linear)
            anim.fillMode = .forwards
            anim.isRemovedOnCompletion = false
            ringLayer.add(anim, forKey: "cancelDrain")
        }
    }

    func stopRingAnimation() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.removeAllAnimations()
        ringLayer.isHidden = true
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        BespokeGlyphs.drawWindowGestureAction(
            action,
            in: bounds.insetBy(dx: 2, dy: 2),
            context: .tooltip,
            drawStaticRing: !usesAnimatedRing,
            customNormalizedRegion: customNormalizedRegion,
            gridSpan: gridSpan
        )
    }

    /// Clockwise perimeter starting at 12 o'clock (in AppKit unflipped coordinates: top = maxY).
    private static func perimeterPath(for action: WindowGestureAction, in rect: CGRect) -> CGPath {
        if BespokeGlyphs.isCircularAction(action) {
            let d = min(rect.width, rect.height) * 0.86
            let r = d * 0.5
            let path = CGMutablePath()
            path.addArc(
                center: CGPoint(x: rect.midX, y: rect.midY),
                radius: r,
                startAngle: .pi * 0.5,
                endAngle: -.pi * 1.5,
                clockwise: true
            )
            return path
        }

        let box = rect.insetBy(dx: 1.0, dy: 1.0)
        let r: CGFloat = 8.0
        let path = CGMutablePath()
        path.move(to: CGPoint(x: box.midX, y: box.maxY))
        path.addLine(to: CGPoint(x: box.maxX - r, y: box.maxY))
        path.addArc(
            center: CGPoint(x: box.maxX - r, y: box.maxY - r),
            radius: r, startAngle: .pi * 0.5, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: box.maxX, y: box.minY + r))
        path.addArc(
            center: CGPoint(x: box.maxX - r, y: box.minY + r),
            radius: r, startAngle: 0, endAngle: -.pi * 0.5, clockwise: true)
        path.addLine(to: CGPoint(x: box.minX + r, y: box.minY))
        path.addArc(
            center: CGPoint(x: box.minX + r, y: box.minY + r),
            radius: r, startAngle: -.pi * 0.5, endAngle: -.pi, clockwise: true)
        path.addLine(to: CGPoint(x: box.minX, y: box.maxY - r))
        path.addArc(
            center: CGPoint(x: box.minX + r, y: box.maxY - r),
            radius: r, startAngle: .pi, endAngle: .pi * 0.5, clockwise: true)
        path.closeSubpath()
        return path
    }
}
