import AppKit
import QuartzCore

/// Lightweight, lazily allocated floating translucent pill for subtle system feedback
/// (Finder Cut count, Mute Mic / Keep Awake hotkey confirmation).
/// Fully releases its `NSPanel` and backing surface when hidden so idle RAM/GPU cost is zero.
@MainActor
final class SystemToastHUD {
    static let shared = SystemToastHUD()

    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?
    private var generation: Int = 0

    private init() {}

    func show(
        text: String,
        symbolName: String,
        tint: NSColor = .labelColor,
        duration: TimeInterval = 1.35
    ) {
        dismissWork?.cancel()
        dismissWork = nil
        generation += 1
        let currentGen = generation

        let contentView = buildPillView(text: text, symbolName: symbolName, tint: tint)
        contentView.layoutSubtreeIfNeeded()
        let size = contentView.fittingSize
        let pillSize = NSSize(width: max(120, ceil(size.width)), height: max(36, ceil(size.height)))

        let targetPanel: NSPanel
        if let existing = panel {
            targetPanel = existing
            targetPanel.contentView = contentView
        } else {
            let p = NSPanel(
                contentRect: NSRect(origin: .zero, size: pillSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.hasShadow = true
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.isRestorable = false
            p.animationBehavior = .none
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
            p.contentView = contentView
            panel = p
            targetPanel = p
        }

        let origin = bottomCenterOrigin(for: pillSize)
        targetPanel.setFrame(NSRect(origin: origin, size: pillSize), display: true)
        targetPanel.alphaValue = 0
        targetPanel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            targetPanel.animator().alphaValue = 1
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == currentGen, let p = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                p.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == currentGen else { return }
                    self.tearDown()
                }
            })
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func hide() {
        dismissWork?.cancel()
        dismissWork = nil
        generation += 1
        tearDown()
    }

    private func tearDown() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func bottomCenterOrigin(for size: NSSize) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = visible.midX - size.width * 0.5
        let y = visible.minY + 46
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private func buildPillView(text: String, symbolName: String, tint: NSColor) -> NSView {
        let glass = TranslucentBackdropView(
            material: .hudWindow,
            darkTintAlpha: 0.22,
            lightTintAlpha: 0.34,
            state: .active
        )
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 18
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1
        let isDark = glass.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        glass.layer?.borderColor =
            (isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12))
            .cgColor

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        icon.contentTintColor = tint
        icon.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail

        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(row)

        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            row.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 15),
            row.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: glass.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: -9),
        ])
        return glass
    }
}
