import Foundation

/// Persists function-row assignments, hover, brightness, Fn-as-Control apps, and space-switch speed.
@MainActor
final class SettingsStore {
    private let defaults = UserDefaults.standard
    private static let spotlightKey = "spotlightKeyAction"
    private static let dictationKey = "dictationKeyAction"
    private static let doNotDisturbKey = "doNotDisturbKeyAction"
    private static let hoverEnabledKey = "hoverActivationEnabled"
    private static let hoverDelayKey = "hoverActivationDelayMs"
    private static let brightnessEnabledKey = "externalBrightnessEnabled"
    private static let fnControlAppsKey = "fnControlApps"
    private static let fnControlEnabledKey = "fnControlEnabled"
    private static let minecraftFnSneakKey = "minecraftFnSneakEnabled"
    private static let glideSpeedKey = "glideSpeed"
    private static let seedAppPaths = [
        "/Applications/Minecraft.app",
        "/Applications/Prism Launcher.app",
    ]
    private static let spaceGlideSuite = "com.spaceglide.app"
    private static let inheritedSpaceGlideKey = "didInheritFromSpaceGlide"

    /// Fired after any assignment changes so the engine can re-apply that key.
    var onChange: ((FunctionRowKey) -> Void)?
    /// Fired when hover-to-activate enablement or delay changes.
    var onHoverChange: (() -> Void)?
    /// Fired when external-brightness enablement changes.
    var onExternalBrightnessChange: (() -> Void)?
    /// Fired when the Fn-as-Control app list changes.
    var onFnControlAppsChange: (() -> Void)?
    /// Fired when space-switch glide speed changes.
    var onGlideChange: (() -> Void)?

    private(set) var spotlight: FunctionRowAssignment = .none {
        didSet { persist(spotlight, key: Self.spotlightKey); onChange?(.spotlight) }
    }

    private(set) var dictation: FunctionRowAssignment = .none {
        didSet { persist(dictation, key: Self.dictationKey); onChange?(.dictation) }
    }

    private(set) var doNotDisturb: FunctionRowAssignment = .none {
        didSet { persist(doNotDisturb, key: Self.doNotDisturbKey); onChange?(.doNotDisturb) }
    }

    private(set) var hoverActivationEnabled = false
    private(set) var hoverActivationDelay = HoverDelay.ms100
    private(set) var externalBrightnessEnabled = true
    private(set) var fnControlEnabled = false
    private(set) var fnControlApps: [FnControlApp] = []
    private(set) var glideSpeed = GlideSpeed.default

    init() {
        spotlight = Self.load(Self.spotlightKey, from: defaults)
        dictation = Self.load(Self.dictationKey, from: defaults)
        doNotDisturb = Self.load(Self.doNotDisturbKey, from: defaults)
        hoverActivationEnabled = defaults.bool(forKey: Self.hoverEnabledKey)
        if defaults.object(forKey: Self.brightnessEnabledKey) == nil {
            externalBrightnessEnabled = true
        } else {
            externalBrightnessEnabled = defaults.bool(forKey: Self.brightnessEnabledKey)
        }
        if defaults.object(forKey: Self.fnControlAppsKey) == nil {
            let oldOn =
                defaults.object(forKey: Self.minecraftFnSneakKey) == nil
                || defaults.bool(forKey: Self.minecraftFnSneakKey)
            fnControlApps = oldOn ? Self.seedApps() : []
            persistFnControlApps()
        } else {
            fnControlApps = Self.loadApps(from: defaults)
        }
        if defaults.object(forKey: Self.fnControlEnabledKey) == nil {
            fnControlEnabled = !fnControlApps.isEmpty
        } else {
            fnControlEnabled = defaults.bool(forKey: Self.fnControlEnabledKey)
        }
        // `integer(forKey:)` is 0 when the key is missing, which is a valid
        // delay (instant). Missing must stay the 100 ms default.
        if defaults.object(forKey: Self.hoverDelayKey) == nil {
            hoverActivationDelay = .ms100
        } else {
            hoverActivationDelay = HoverDelay.nearest(defaults.integer(forKey: Self.hoverDelayKey))
        }
        if !defaults.bool(forKey: Self.inheritedSpaceGlideKey) {
            inheritFromSpaceGlide()
            defaults.set(true, forKey: Self.inheritedSpaceGlideKey)
        }
        if defaults.object(forKey: Self.glideSpeedKey) == nil {
            glideSpeed = .default
        } else {
            glideSpeed = GlideSpeed.from(rawValue: defaults.integer(forKey: Self.glideSpeedKey))
        }
    }

    func setGlideSpeed(_ speed: GlideSpeed) {
        guard glideSpeed != speed else { return }
        glideSpeed = speed
        defaults.set(speed.rawValue, forKey: Self.glideSpeedKey)
        onGlideChange?()
    }

    func setHoverActivationEnabled(_ enabled: Bool) {
        guard hoverActivationEnabled != enabled else { return }
        hoverActivationEnabled = enabled
        defaults.set(enabled, forKey: Self.hoverEnabledKey)
        onHoverChange?()
    }

    func setHoverActivationDelay(_ delay: HoverDelay) {
        guard hoverActivationDelay != delay else { return }
        hoverActivationDelay = delay
        defaults.set(delay.milliseconds, forKey: Self.hoverDelayKey)
        onHoverChange?()
    }

    func setExternalBrightnessEnabled(_ enabled: Bool) {
        guard externalBrightnessEnabled != enabled else { return }
        externalBrightnessEnabled = enabled
        defaults.set(enabled, forKey: Self.brightnessEnabledKey)
        onExternalBrightnessChange?()
    }

    func setFnControlEnabled(_ enabled: Bool) {
        guard fnControlEnabled != enabled else { return }
        fnControlEnabled = enabled
        defaults.set(enabled, forKey: Self.fnControlEnabledKey)
        onFnControlAppsChange?()
    }

    func addFnControlApp(_ app: FnControlApp) {
        guard !fnControlApps.contains(where: { $0.id == app.id }) else { return }
        fnControlApps.append(app)
        persistFnControlApps()
        onFnControlAppsChange?()
    }

    func removeFnControlApp(id: String) {
        let next = fnControlApps.filter { $0.id != id }
        guard next.count != fnControlApps.count else { return }
        fnControlApps = next
        persistFnControlApps()
        onFnControlAppsChange?()
    }

    func assignment(for key: FunctionRowKey) -> FunctionRowAssignment {
        switch key {
        case .spotlight: spotlight
        case .dictation: dictation
        case .doNotDisturb: doNotDisturb
        }
    }

    func setAssignment(_ assignment: FunctionRowAssignment, for key: FunctionRowKey) {
        switch key {
        case .spotlight: spotlight = assignment
        case .dictation: dictation = assignment
        case .doNotDisturb: doNotDisturb = assignment
        }
    }

    private func persist(_ assignment: FunctionRowAssignment, key: String) {
        if assignment == .none {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(assignment),
            let json = String(data: data, encoding: .utf8)
        else { return }
        defaults.set(json, forKey: key)
    }

    private func persistFnControlApps() {
        guard let data = try? JSONEncoder().encode(fnControlApps),
            let json = String(data: data, encoding: .utf8)
        else { return }
        defaults.set(json, forKey: Self.fnControlAppsKey)
    }

    private static func loadApps(from defaults: UserDefaults) -> [FnControlApp] {
        guard let json = defaults.string(forKey: fnControlAppsKey),
            let data = json.data(using: .utf8),
            let parsed = try? JSONDecoder().decode([FnControlApp].self, from: data)
        else { return [] }
        return parsed
    }

    private static func seedApps() -> [FnControlApp] {
        seedAppPaths.compactMap { FnControlApp.make(fromAppPath: $0) }
    }

    private static func load(_ key: String, from defaults: UserDefaults) -> FunctionRowAssignment {
        guard let json = defaults.string(forKey: key),
            let data = json.data(using: .utf8),
            let parsed = try? JSONDecoder().decode(FunctionRowAssignment.self, from: data)
        else { return .none }
        return parsed
    }

    /// One-time: copy SpaceGlide's slider stop so the merged switcher feels the same.
    private func inheritFromSpaceGlide() {
        guard defaults.object(forKey: Self.glideSpeedKey) == nil,
            let suite = UserDefaults(suiteName: Self.spaceGlideSuite),
            suite.object(forKey: Self.glideSpeedKey) != nil
        else { return }
        let speed = GlideSpeed.from(rawValue: suite.integer(forKey: Self.glideSpeedKey))
        defaults.set(speed.rawValue, forKey: Self.glideSpeedKey)
        NSLog("Bespoke: inherited space-switch speed from SpaceGlide")
    }
}
