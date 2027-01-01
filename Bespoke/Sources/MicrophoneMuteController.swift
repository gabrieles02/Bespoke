import AppKit
import CoreAudio

/// System-wide microphone mute using CoreAudio hardware mute (with gain-0 fallback
/// for USB/Bluetooth input devices lacking a hardware mute flag).
///
/// Resource & privacy guarantees:
/// - **Zero Microphone permission required** (control properties only, never opens an audio stream).
/// - **Never lights macOS's orange mic indicator.**
/// - **Zero polling / zero timers** — reacts purely to CoreAudio property listener callbacks.
/// - **Lazy menu bar icon** — only exists while the microphone is muted.
@MainActor
final class MicrophoneMuteController: NSObject {
    static let shared = MicrophoneMuteController()

    private weak var store: SettingsStore?
    private var statusItem: NSStatusItem?
    private var overlayController: MutedMicOverlayController?
    private var onOpenSettings: (() -> Void)?
    private var observers: [UUID: () -> Void] = [:]

    private(set) var isMuted: Bool = false
    private(set) var hasInputDevice: Bool = false

    private var observedDeviceIDs: Set<AudioObjectID> = []
    private var devicesListListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceMuteListenerBlock: AudioObjectPropertyListenerBlock?
    private var savedVolumeBeforeMute: [AudioObjectID: Float32] = [:]
    private var userEnforcedMute: Bool = false
    private var isStarted = false

    private override init() {
        super.init()
    }

    func start(store: SettingsStore, onOpenSettings: @escaping () -> Void) {
        guard !isStarted else { return }
        isStarted = true
        self.store = store
        self.onOpenSettings = onOpenSettings
        installSystemDeviceListeners()
        rebindInputDevices(applyEnforcedMute: false)
    }

    func applyConfig(_ config: ToolsConfig) {
        syncIndicators()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        removeDeviceListeners()
        removeSystemDeviceListeners()
        removeStatusItem()
        removeOverlay()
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
        setMuted(!isMuted, showToast: showToast)
    }

    func setMuted(_ muted: Bool, showToast: Bool = false) {
        let devices = Self.controllableInputDeviceIDs()
        guard !devices.isEmpty else {
            hasInputDevice = false
            isMuted = false
            userEnforcedMute = false
            syncIndicators()
            notifyObservers()
            if showToast {
                SystemToastHUD.shared.show(
                    text: "No Microphone Found",
                    symbolName: "mic.slash",
                    tint: .secondaryLabelColor
                )
            }
            return
        }

        if Set(devices) != observedDeviceIDs {
            rebindInputDevices(applyEnforcedMute: false)
        }

        userEnforcedMute = muted
        for deviceID in devices {
            applyMute(muted, to: deviceID)
        }
        refreshStateFromHardware()

        if showToast {
            SystemToastHUD.shared.show(
                text: isMuted ? "Microphone Muted" : "Microphone Unmuted",
                symbolName: isMuted ? "mic.slash.fill" : "mic.fill",
                tint: isMuted ? .systemRed : .systemGreen
            )
        }
    }

    // MARK: - CoreAudio Property Listeners (Event-Driven, 0 Polling)

    private func installSystemDeviceListeners() {
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.rebindInputDevices(applyEnforcedMute: true)
            }
        }
        devicesListListenerBlock = devicesBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddr,
            DispatchQueue.main,
            devicesBlock
        )

        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defaultBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.rebindInputDevices(applyEnforcedMute: true)
            }
        }
        defaultDeviceListenerBlock = defaultBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            DispatchQueue.main,
            defaultBlock
        )
    }

    private func removeSystemDeviceListeners() {
        if let block = devicesListListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                DispatchQueue.main,
                block
            )
            devicesListListenerBlock = nil
        }
        if let block = defaultDeviceListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                DispatchQueue.main,
                block
            )
            defaultDeviceListenerBlock = nil
        }
    }

    private func rebindInputDevices(applyEnforcedMute: Bool) {
        removeDeviceListeners()
        let devices = Self.controllableInputDeviceIDs()
        observedDeviceIDs = Set(devices)
        hasInputDevice = !devices.isEmpty

        guard !devices.isEmpty else {
            isMuted = false
            syncIndicators()
            notifyObservers()
            return
        }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshStateFromHardware()
            }
        }
        deviceMuteListenerBlock = block

        for deviceID in devices {
            for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
                for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
                    var addr = AudioObjectPropertyAddress(
                        mSelector: selector,
                        mScope: kAudioDevicePropertyScopeInput,
                        mElement: element
                    )
                    if AudioObjectHasProperty(deviceID, &addr) {
                        AudioObjectAddPropertyListenerBlock(
                            deviceID, &addr, DispatchQueue.main, block)
                    }
                }
            }
        }

        if applyEnforcedMute && userEnforcedMute {
            for deviceID in devices {
                applyMute(true, to: deviceID)
            }
        }
        refreshStateFromHardware()
    }

    private func removeDeviceListeners() {
        guard !observedDeviceIDs.isEmpty, let block = deviceMuteListenerBlock else {
            observedDeviceIDs.removeAll()
            deviceMuteListenerBlock = nil
            return
        }
        for deviceID in observedDeviceIDs {
            for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
                for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
                    var addr = AudioObjectPropertyAddress(
                        mSelector: selector,
                        mScope: kAudioDevicePropertyScopeInput,
                        mElement: element
                    )
                    if AudioObjectHasProperty(deviceID, &addr) {
                        AudioObjectRemovePropertyListenerBlock(
                            deviceID, &addr, DispatchQueue.main, block)
                    }
                }
            }
        }
        observedDeviceIDs.removeAll()
        deviceMuteListenerBlock = nil
    }

    private func refreshStateFromHardware() {
        let devices = Self.controllableInputDeviceIDs()
        hasInputDevice = !devices.isEmpty
        let hardwareMuted = !devices.isEmpty && devices.allSatisfy { readMuteState(of: $0) }
        if !hardwareMuted {
            userEnforcedMute = false
        }
        let changed = (hardwareMuted != isMuted)
        isMuted = hardwareMuted
        syncIndicators()
        if changed {
            notifyObservers()
        }
    }

    // MARK: - CoreAudio Read / Write

    private static func controllableInputDeviceIDs() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var allDevices = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &allDevices
        ) == noErr else {
            return []
        }

        return allDevices.filter { id in
            id != kAudioObjectUnknown && hasInputChannels(id) && isInputDeviceControllable(id)
        }
    }

    private static func hasInputChannels(_ deviceID: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0
        else { return false }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, raw) == noErr
        else { return false }
        let buffers = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    private static func isInputDeviceControllable(_ deviceID: AudioObjectID) -> Bool {
        for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
            for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
                var addr = AudioObjectPropertyAddress(
                    mSelector: selector,
                    mScope: kAudioDevicePropertyScopeInput,
                    mElement: element
                )
                guard AudioObjectHasProperty(deviceID, &addr) else { continue }
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
                    settable.boolValue
                {
                    return true
                }
            }
        }
        return false
    }

    private func readMuteState(of deviceID: AudioObjectID) -> Bool {
        // 1. Prefer hardware mute flag (master element 0, then channel 1)
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var mutedVal: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &mutedVal) == noErr {
                    if mutedVal != 0 { return true }
                }
            }
        }
        // 2. Check volume scalar fallback
        if let vol = readVolumeScalar(of: deviceID) {
            return vol <= 0.001
        }
        return false
    }

    private func applyMute(_ muted: Bool, to deviceID: AudioObjectID) {
        if muted {
            if savedVolumeBeforeMute[deviceID] == nil,
                let current = readVolumeScalar(of: deviceID), current > 0.01
            {
                savedVolumeBeforeMute[deviceID] = current
            }
        }

        // Apply hardware mute flag on every settable input element.
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
                settable.boolValue
            else { continue }
            var val: UInt32 = muted ? 1 : 0
            let size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &val) == noErr,
                element == kAudioObjectPropertyElementMain
            {
                break
            }
        }

        // Also zero / restore input gain so apps or Bluetooth stacks that bypass the mute flag stay silent.
        if muted {
            writeVolumeScalar(0.0, to: deviceID)
        } else {
            let saved = savedVolumeBeforeMute.removeValue(forKey: deviceID)
            if let saved {
                writeVolumeScalar(max(0.05, saved), to: deviceID)
            } else if let vol = readVolumeScalar(of: deviceID), vol <= 0.001 {
                writeVolumeScalar(0.75, to: deviceID)
            }
        }
    }

    private func readVolumeScalar(of deviceID: AudioObjectID) -> Float32? {
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var vol: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &vol) == noErr {
                return vol
            }
        }
        return nil
    }

    private func writeVolumeScalar(_ volume: Float32, to deviceID: AudioObjectID) {
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
                settable.boolValue
            else { continue }
            var v = volume
            let size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &v) == noErr,
                element == kAudioObjectPropertyElementMain
            {
                break
            }
        }
    }

    // MARK: - Lazy Menu Bar Icon & Persistent Corner Overlay (Only Present While Muted)

    private func syncIndicators() {
        syncStatusItem()
        syncOverlay()
    }

    private func syncOverlay() {
        let shouldShow = isMuted && (store?.toolsConfig.showMuteMicOverlay ?? true)
        if !shouldShow {
            removeOverlay()
            return
        }
        if overlayController == nil {
            let controller = MutedMicOverlayController { [weak self] in
                self?.setMuted(false, showToast: true)
            }
            overlayController = controller
            controller.show()
        }
    }

    private func removeOverlay() {
        overlayController?.close()
        overlayController = nil
    }

    private func syncStatusItem() {
        let shouldShow = isMuted && (store?.toolsConfig.showMuteMicMenuBarIcon ?? true)
        if !shouldShow {
            removeStatusItem()
            return
        }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let button = item.button {
                let sizeCfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
                let colorCfg = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
                let img = NSImage(
                    systemSymbolName: "mic.slash.fill",
                    accessibilityDescription: "Microphone Muted"
                )?.withSymbolConfiguration(sizeCfg.applying(colorCfg))
                img?.isTemplate = false
                button.image = img
                button.toolTip = "Microphone muted. Click to unmute."
                button.target = self
                button.action = #selector(statusItemClicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            statusItem = item
        }
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick =
            event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) == true)
        if !isRightClick {
            setMuted(false, showToast: true)
            return
        }

        let menu = NSMenu()
        let unmute = NSMenuItem(
            title: "Unmute Microphone", action: #selector(unmuteFromMenu), keyEquivalent: "")
        unmute.target = self
        menu.addItem(unmute)
        menu.addItem(.separator())
        let settings = NSMenuItem(
            title: "Open Bespoke Settings", action: #selector(openSettingsFromMenu), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)

        statusItem?.menu = menu
        sender.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func unmuteFromMenu() {
        setMuted(false, showToast: true)
    }

    @objc private func openSettingsFromMenu() {
        onOpenSettings?()
    }

    private func notifyObservers() {
        for cb in observers.values { cb() }
    }
}

// MARK: - Persistent Bottom-Right Liquid Glass Muted-Mic Overlay

private final class MutedMicOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class MutedMicOverlayController {
    private let onUnmute: () -> Void
    private var panel: MutedMicOverlayPanel?
    private var screenObserver: NSObjectProtocol?
    private var glassSize: NSSize = .zero

    init(onUnmute: @escaping () -> Void) {
        self.onUnmute = onUnmute
    }

    func show() {
        let m = StatsGlassPanelShell.shadowMargin
        let pill = MutedMicOverlayPillView { [weak self] in
            self?.onUnmute()
        }
        let shell = StatsGlassPanelShell(contentView: pill)
        shell.layoutSubtreeIfNeeded()
        let contentFit = pill.fittingSize
        let size = NSSize(width: max(116, ceil(contentFit.width)), height: 34)
        self.glassSize = size
        let panelSize = NSSize(width: size.width + m * 2, height: size.height + m * 2)

        let p = MutedMicOverlayPanel(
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
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary, .stationary]
        p.contentView = shell

        let targetOrigin = bottomRightOrigin(panelSize: panelSize)
        let startOrigin = NSPoint(x: targetOrigin.x, y: targetOrigin.y - 8)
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

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reposition()
            }
        }
    }

    func close() {
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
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
    }

    private func reposition() {
        guard let p = panel else { return }
        let origin = bottomRightOrigin(panelSize: p.frame.size)
        p.setFrameOrigin(origin)
    }

    private func bottomRightOrigin(panelSize: NSSize) -> NSPoint {
        let m = StatsGlassPanelShell.shadowMargin
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let inset: CGFloat = 16
        return NSPoint(
            x: (visible.maxX - glassSize.width - inset - m).rounded(),
            y: (visible.minY + inset - m).rounded()
        )
    }
}

@MainActor
private final class MutedMicOverlayPillView: NSView {
    private let onClick: () -> Void
    private var isHovered = false
    private let hoverTintLayer = CALayer()

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(hoverTintLayer)

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.image = NSImage(
            systemSymbolName: "mic.slash.fill",
            accessibilityDescription: "Microphone muted"
        )?.withSymbolConfiguration(cfg)
        icon.contentTintColor = .systemRed
        icon.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "Mic muted")
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [icon, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        toolTip = "Click to unmute microphone"
        refreshHover()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverTintLayer.frame = bounds
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshHover()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshHover()
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshHover()
    }

    private func refreshHover() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base: NSColor = isDark ? .white : .black
        hoverTintLayer.backgroundColor = base.withAlphaComponent(isHovered ? 0.08 : 0.0).cgColor
    }
}
