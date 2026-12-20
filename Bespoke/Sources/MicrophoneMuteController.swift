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
    private var onOpenSettings: (() -> Void)?
    private var observers: [UUID: () -> Void] = [:]

    private(set) var isMuted: Bool = false
    private(set) var hasInputDevice: Bool = false

    private var observedDeviceID: AudioObjectID = kAudioObjectUnknown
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
        installDefaultDeviceListener()
        rebindCurrentInputDevice(applyEnforcedMute: false)
    }

    func applyConfig(_ config: ToolsConfig) {
        syncStatusItem()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        removeDeviceListener()
        removeDefaultDeviceListener()
        removeStatusItem()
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
        let deviceID = Self.defaultInputDeviceID()
        guard deviceID != kAudioObjectUnknown else {
            hasInputDevice = false
            isMuted = false
            userEnforcedMute = false
            syncStatusItem()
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

        if deviceID != observedDeviceID {
            rebindCurrentInputDevice(applyEnforcedMute: false)
        }

        userEnforcedMute = muted
        applyMute(muted, to: deviceID)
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

    private func installDefaultDeviceListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.rebindCurrentInputDevice(applyEnforcedMute: true)
            }
        }
        defaultDeviceListenerBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
    }

    private func removeDefaultDeviceListener() {
        guard let block = defaultDeviceListenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        defaultDeviceListenerBlock = nil
    }

    private func rebindCurrentInputDevice(applyEnforcedMute: Bool) {
        removeDeviceListener()
        let deviceID = Self.defaultInputDeviceID()
        observedDeviceID = deviceID
        hasInputDevice = (deviceID != kAudioObjectUnknown)

        guard deviceID != kAudioObjectUnknown else {
            isMuted = false
            syncStatusItem()
            notifyObservers()
            return
        }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshStateFromHardware()
            }
        }
        deviceMuteListenerBlock = block

        for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
            for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
                var addr = AudioObjectPropertyAddress(
                    mSelector: selector,
                    mScope: kAudioDevicePropertyScopeInput,
                    mElement: element
                )
                if AudioObjectHasProperty(deviceID, &addr) {
                    AudioObjectAddPropertyListenerBlock(deviceID, &addr, DispatchQueue.main, block)
                }
            }
        }

        if applyEnforcedMute && userEnforcedMute {
            applyMute(true, to: deviceID)
        }
        refreshStateFromHardware()
    }

    private func removeDeviceListener() {
        guard observedDeviceID != kAudioObjectUnknown, let block = deviceMuteListenerBlock else {
            observedDeviceID = kAudioObjectUnknown
            deviceMuteListenerBlock = nil
            return
        }
        for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
            for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
                var addr = AudioObjectPropertyAddress(
                    mSelector: selector,
                    mScope: kAudioDevicePropertyScopeInput,
                    mElement: element
                )
                if AudioObjectHasProperty(observedDeviceID, &addr) {
                    AudioObjectRemovePropertyListenerBlock(
                        observedDeviceID, &addr, DispatchQueue.main, block)
                }
            }
        }
        observedDeviceID = kAudioObjectUnknown
        deviceMuteListenerBlock = nil
    }

    private func refreshStateFromHardware() {
        let deviceID = observedDeviceID != kAudioObjectUnknown
            ? observedDeviceID : Self.defaultInputDeviceID()
        hasInputDevice = (deviceID != kAudioObjectUnknown)
        let hardwareMuted = deviceID != kAudioObjectUnknown ? readMuteState(of: deviceID) : false
        if !hardwareMuted {
            userEnforcedMute = false
        }
        let changed = (hardwareMuted != isMuted)
        isMuted = hardwareMuted
        syncStatusItem()
        if changed {
            notifyObservers()
        }
    }

    // MARK: - CoreAudio Read / Write

    private static func defaultInputDeviceID() -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : AudioObjectID(kAudioObjectUnknown)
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
        var appliedViaMuteFlag = false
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
            if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &val) == noErr {
                appliedViaMuteFlag = true
                if element == kAudioObjectPropertyElementMain { break }
            }
        }

        if appliedViaMuteFlag {
            // If unmuting and device gain was sitting at 0 from an earlier fallback, restore it.
            if !muted, let vol = readVolumeScalar(of: deviceID), vol <= 0.001 {
                let restore = max(0.5, savedVolumeBeforeMute.removeValue(forKey: deviceID) ?? 0.75)
                writeVolumeScalar(restore, to: deviceID)
            }
            return
        }

        // Fallback for input devices without a settable hardware mute property: gain = 0 / restore.
        if muted {
            if let current = readVolumeScalar(of: deviceID), current > 0.01 {
                savedVolumeBeforeMute[deviceID] = current
            }
            writeVolumeScalar(0.0, to: deviceID)
        } else {
            let restore = max(0.5, savedVolumeBeforeMute.removeValue(forKey: deviceID) ?? 0.75)
            writeVolumeScalar(restore, to: deviceID)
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

    // MARK: - Lazy Menu Bar Icon (Only Present While Muted)

    private func syncStatusItem() {
        let shouldShow = isMuted && (store?.toolsConfig.showMuteMicMenuBarIcon ?? true)
        if !shouldShow {
            removeStatusItem()
            return
        }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let button = item.button {
                let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
                let img = NSImage(
                    systemSymbolName: "mic.slash.fill",
                    accessibilityDescription: "Microphone Muted"
                )?.withSymbolConfiguration(cfg)
                img?.isTemplate = true
                button.image = img
                button.toolTip = "Microphone Muted — Click to unmute"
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
