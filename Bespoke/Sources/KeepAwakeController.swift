import AppKit
import IOKit.pwr_mgt

/// Native in-process Keep Awake using IOKit `IOPMAssertionCreateWithName` (zero child processes,
/// zero timers, automatic kernel cleanup if the process exits).
/// Shows a menu bar status icon *only* while active.
@MainActor
final class KeepAwakeController: NSObject {
    static let shared = KeepAwakeController()

    private weak var store: SettingsStore?
    private var assertionID: IOPMAssertionID = 0
    private var statusItem: NSStatusItem?
    private var observers: [UUID: () -> Void] = [:]

    private(set) var isActive: Bool = false
    private(set) var activeMode: KeepAwakeMode = .displayAndSystem

    private override init() {
        super.init()
    }

    func start(store: SettingsStore) {
        self.store = store
        self.activeMode = store.toolsConfig.keepAwakeMode
    }

    func applyConfig(_ config: ToolsConfig) {
        if isActive && activeMode != config.keepAwakeMode {
            setActive(true, mode: config.keepAwakeMode, showToast: false)
        } else if activeMode != config.keepAwakeMode {
            activeMode = config.keepAwakeMode
            notifyObservers()
        }
    }

    func setAllowDisplaySleep(_ allow: Bool) {
        let mode: KeepAwakeMode = allow ? .systemOnly : .displayAndSystem
        if let store {
            var next = store.toolsConfig
            next.allowDisplaySleep = allow
            store.setToolsConfig(next)
        } else {
            activeMode = mode
            if isActive {
                setActive(true, mode: mode, showToast: false)
            } else {
                notifyObservers()
            }
        }
    }

    func stop() {
        releaseAssertion()
        removeStatusItem()
        if isActive {
            isActive = false
            notifyObservers()
        }
    }

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    func toggle(showToast: Bool = false) {
        let desiredMode = store?.toolsConfig.keepAwakeMode ?? activeMode
        setActive(!isActive, mode: desiredMode, showToast: showToast)
    }

    func setActive(_ active: Bool, mode: KeepAwakeMode? = nil, showToast: Bool = false) {
        let targetMode = mode ?? store?.toolsConfig.keepAwakeMode ?? activeMode

        if !active {
            releaseAssertion()
            removeStatusItem()
            let changed = isActive
            isActive = false
            activeMode = targetMode
            if changed {
                notifyObservers()
                if showToast {
                    SystemToastHUD.shared.show(
                        text: "Keep Awake Off",
                        symbolName: "cup.and.saucer",
                        tint: .secondaryLabelColor
                    )
                }
            }
            return
        }

        if isActive && activeMode == targetMode && assertionID != 0 {
            return
        }

        releaseAssertion()
        let assertionType: CFString =
            targetMode == .displayAndSystem
            ? (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString)
            : (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString)

        var newID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Bespoke Keep Awake (\(targetMode.title))" as CFString,
            &newID
        )
        guard result == kIOReturnSuccess else {
            NSLog("Bespoke: IOPMAssertionCreateWithName failed (%d)", result)
            isActive = false
            removeStatusItem()
            notifyObservers()
            return
        }

        assertionID = newID
        isActive = true
        activeMode = targetMode
        ensureStatusItem()
        updateStatusItemAppearance()
        notifyObservers()

        if showToast {
            SystemToastHUD.shared.show(
                text: "Keep Awake · \(targetMode.shortTitle)",
                symbolName: targetMode == .displayAndSystem ? "sun.max.fill" : "moon.zzz.fill",
                tint: .systemOrange
            )
        }
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    // MARK: - Lazy Menu Bar Icon (Only Present While Active)

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let allowSleep = (activeMode == .systemOnly)
        button.image = KeepAwakeGlyph.menuBarIcon(allowDisplaySleep: allowSleep)
        button.toolTip = "Keep Awake: \(activeMode.title)"
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let menu = NSMenu()

        let header = NSMenuItem(title: "Keep Awake", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        for mode in KeepAwakeMode.allCases {
            let item = NSMenuItem(
                title: mode.title,
                action: #selector(selectModeFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (activeMode == mode) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let turnOff = NSMenuItem(
            title: "Turn Off",
            action: #selector(turnOffFromMenu),
            keyEquivalent: ""
        )
        turnOff.target = self
        menu.addItem(turnOff)

        statusItem?.menu = menu
        sender.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func selectModeFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let mode = KeepAwakeMode(rawValue: raw)
        else { return }
        if let store {
            var next = store.toolsConfig
            next.keepAwakeMode = mode
            store.setToolsConfig(next)
        }
        setActive(true, mode: mode, showToast: false)
    }

    @objc private func turnOffFromMenu() {
        setActive(false, showToast: false)
    }

    private func notifyObservers() {
        for cb in observers.values { cb() }
    }
}

/// Pure CoreGraphics template icon combining a Mac display and a coffee mug:
/// - **Keep Display Awake** (`allowDisplaySleep == false`): solid lit display + coffee mug.
/// - **Allow Display to Sleep** (`allowDisplaySleep == true`): hollow dark display with crescent
///   moon inside + coffee mug.
enum KeepAwakeGlyph {
    static func menuBarIcon(allowDisplaySleep: Bool, size: NSSize = NSSize(width: 25, height: 16)) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let sx = rect.width / 25.0
            let sy = rect.height / 16.0
            ctx.saveGState()
            ctx.scaleBy(x: sx, y: sy)

            let ink = NSColor.black.cgColor
            ctx.setFillColor(ink)
            ctx.setStrokeColor(ink)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            // 1. Display bezel + stand (left side)
            let screenRect = CGRect(x: 1.0, y: 4.8, width: 13.2, height: 9.4)
            let screenPath = CGPath(
                roundedRect: screenRect, cornerWidth: 1.9, cornerHeight: 1.9, transform: nil)

            if allowDisplaySleep {
                // Hollow screen outline (display allowed to sleep)
                ctx.setLineWidth(1.35)
                ctx.addPath(screenPath)
                ctx.strokePath()

                // Tiny crescent moon centered inside the dark display
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.setFillColor(ink)
                let moonCenter = CGPoint(x: screenRect.midX - 0.3, y: screenRect.midY)
                ctx.addArc(
                    center: moonCenter, radius: 2.35, startAngle: 0, endAngle: .pi * 2,
                    clockwise: false)
                ctx.fillPath()
                ctx.setBlendMode(.destinationOut)
                ctx.addArc(
                    center: CGPoint(x: moonCenter.x + 1.15, y: moonCenter.y + 0.65),
                    radius: 2.0, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                ctx.fillPath()
                ctx.endTransparencyLayer()
            } else {
                // Solid lit screen (display kept awake)
                ctx.addPath(screenPath)
                ctx.fillPath()
            }

            // Stand neck & base
            let neck = CGRect(x: 6.65, y: 2.5, width: 1.9, height: 2.35)
            ctx.fill(neck)
            let base = CGRect(x: 4.1, y: 1.45, width: 7.0, height: 1.25)
            ctx.addPath(CGPath(roundedRect: base, cornerWidth: 0.62, cornerHeight: 0.62, transform: nil))
            ctx.fillPath()

            // 2. Coffee mug + handle + steam (right side)
            let mugRect = CGRect(x: 16.0, y: 1.7, width: 5.5, height: 6.5)
            let mugPath = CGMutablePath()
            let br: CGFloat = 1.6
            let tr: CGFloat = 0.6
            mugPath.move(to: CGPoint(x: mugRect.minX + tr, y: mugRect.maxY))
            mugPath.addLine(to: CGPoint(x: mugRect.maxX - tr, y: mugRect.maxY))
            mugPath.addArc(
                tangent1End: CGPoint(x: mugRect.maxX, y: mugRect.maxY),
                tangent2End: CGPoint(x: mugRect.maxX, y: mugRect.maxY - tr),
                radius: tr
            )
            mugPath.addLine(to: CGPoint(x: mugRect.maxX, y: mugRect.minY + br))
            mugPath.addArc(
                tangent1End: CGPoint(x: mugRect.maxX, y: mugRect.minY),
                tangent2End: CGPoint(x: mugRect.maxX - br, y: mugRect.minY),
                radius: br
            )
            mugPath.addLine(to: CGPoint(x: mugRect.minX + br, y: mugRect.minY))
            mugPath.addArc(
                tangent1End: CGPoint(x: mugRect.minX, y: mugRect.minY),
                tangent2End: CGPoint(x: mugRect.minX, y: mugRect.minY + br),
                radius: br
            )
            mugPath.addLine(to: CGPoint(x: mugRect.minX, y: mugRect.maxY - tr))
            mugPath.addArc(
                tangent1End: CGPoint(x: mugRect.minX, y: mugRect.maxY),
                tangent2End: CGPoint(x: mugRect.minX + tr, y: mugRect.maxY),
                radius: tr
            )
            mugPath.closeSubpath()
            ctx.addPath(mugPath)
            ctx.fillPath()

            // Mug handle
            ctx.setLineWidth(1.15)
            ctx.addArc(
                center: CGPoint(x: mugRect.maxX - 0.1, y: mugRect.midY + 0.3),
                radius: 1.65,
                startAngle: -.pi * 0.45,
                endAngle: .pi * 0.45,
                clockwise: false
            )
            ctx.strokePath()

            // Two subtle steam wisps above the mug
            ctx.setLineWidth(0.95)
            for xOff in [17.7, 19.8] as [CGFloat] {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: xOff, y: 9.7))
                ctx.addCurve(
                    to: CGPoint(x: xOff + 0.15, y: 13.4),
                    control1: CGPoint(x: xOff - 0.85, y: 10.9),
                    control2: CGPoint(x: xOff + 0.95, y: 12.1)
                )
                ctx.strokePath()
            }

            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }
}
