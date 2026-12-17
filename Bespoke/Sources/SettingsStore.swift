import Foundation

/// Persists function-row assignments, hover, brightness, Swish, edge sliders, stats, and space-switch speed.
@MainActor
final class SettingsStore {
    private let defaults = UserDefaults.standard
    private static let spotlightKey = "spotlightKeyAction"
    private static let dictationKey = "dictationKeyAction"
    private static let doNotDisturbKey = "doNotDisturbKeyAction"
    private static let hoverEnabledKey = "hoverActivationEnabled"
    private static let hoverDelayKey = "hoverActivationDelayMs"
    private static let brightnessEnabledKey = "externalBrightnessEnabled"
    private static let glideSpeedKey = "glideSpeed"
    private static let swishConfigKey = "swishConfig"
    private static let edgeSliderConfigKey = "edgeSliderConfig"
    private static let statsConfigKey = "statsConfig"
    private static let autoCheckUpdatesKey = "autoCheckUpdates"
    private static let showChangelogAfterUpdateKey = "showChangelogAfterUpdate"
    private static let lastSeenAppVersionKey = "lastSeenAppVersion"
    private static let unseenFeatureSectionsKey = "unseenFeatureSections"
    private static let unseenFeatureRowsKey = "unseenFeatureRows"

    /// Maps each release version to `(sectionRawValue, rowFeatureID)` entries added in that release.
    /// Raw values mirror `SettingsSection` (`0: general, 1: keyboard, 2: trackpad, 3: windows, 4: display, 5: menuBar, 6: stats`).
    static let newFeatureItemsByVersion: [String: [(section: Int, rowID: String)]] = [
        "1.1": [(6, "stats.onlineNetworkTools")],
    ]

    /// Fired after any assignment changes so the engine can re-apply that key.
    var onChange: ((FunctionRowKey) -> Void)?
    /// Fired when hover-to-activate enablement or delay changes.
    var onHoverChange: (() -> Void)?
    /// Fired when external-brightness enablement changes.
    var onExternalBrightnessChange: (() -> Void)?
    /// Fired when space-switch glide speed changes.
    var onGlideChange: (() -> Void)?
    /// Fired when Swish window-management config changes.
    var onSwishChange: (() -> Void)?
    /// Fired when trackpad edge-slider config changes.
    var onEdgeSliderChange: (() -> Void)?
    /// Fired when menu-bar / system-stats config changes.
    var onStatsChange: (() -> Void)?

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
    private(set) var hoverActivationDelayMs: Int = HoverDelay.ms100.milliseconds
    var hoverActivationDelay: HoverDelay { HoverDelay.nearest(hoverActivationDelayMs) }
    private(set) var externalBrightnessEnabled = true
    private(set) var glideSpeed = GlideSpeed.default
    private(set) var swishConfig = SwishConfig()
    private(set) var edgeSliderConfig = EdgeSliderConfig()
    private(set) var statsConfig = StatsConfig()
    private(set) var autoCheckUpdates = true
    private(set) var showChangelogAfterUpdate = true
    private(set) var unseenFeatureSectionRawValues: Set<Int> = []
    private(set) var unseenFeatureRowIDsBySection: [Int: Set<String>] = [:]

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
        // `integer(forKey:)` is 0 when the key is missing, which is a valid
        // delay (instant). Missing must stay the 100 ms default.
        if defaults.object(forKey: Self.hoverDelayKey) == nil {
            hoverActivationDelayMs = HoverDelay.ms100.milliseconds
        } else {
            hoverActivationDelayMs = min(5000, max(0, defaults.integer(forKey: Self.hoverDelayKey)))
        }
        if defaults.object(forKey: Self.glideSpeedKey) == nil {
            glideSpeed = .default
        } else {
            glideSpeed = GlideSpeed.from(rawValue: defaults.integer(forKey: Self.glideSpeedKey))
        }
        swishConfig = Self.loadCodable(Self.swishConfigKey, default: SwishConfig(), from: defaults)
        edgeSliderConfig = Self.loadCodable(
            Self.edgeSliderConfigKey, default: EdgeSliderConfig(), from: defaults)
        statsConfig = Self.loadCodable(Self.statsConfigKey, default: StatsConfig(), from: defaults)
        if defaults.object(forKey: Self.autoCheckUpdatesKey) == nil {
            autoCheckUpdates = true
        } else {
            autoCheckUpdates = defaults.bool(forKey: Self.autoCheckUpdatesKey)
        }
        if defaults.object(forKey: Self.showChangelogAfterUpdateKey) == nil {
            showChangelogAfterUpdate = true
        } else {
            showChangelogAfterUpdate = defaults.bool(forKey: Self.showChangelogAfterUpdateKey)
        }
        if let saved = defaults.array(forKey: Self.unseenFeatureSectionsKey) as? [Int] {
            unseenFeatureSectionRawValues = Set(saved)
        }
        if let rawRows = defaults.dictionary(forKey: Self.unseenFeatureRowsKey) as? [String: [String]] {
            var parsed: [Int: Set<String>] = [:]
            for (k, v) in rawRows {
                if let sec = Int(k), !v.isEmpty {
                    parsed[sec] = Set(v)
                }
            }
            unseenFeatureRowIDsBySection = parsed
        }
    }

    func setAutoCheckUpdates(_ enabled: Bool) {
        guard autoCheckUpdates != enabled else { return }
        autoCheckUpdates = enabled
        defaults.set(enabled, forKey: Self.autoCheckUpdatesKey)
    }

    func setShowChangelogAfterUpdate(_ enabled: Bool) {
        guard showChangelogAfterUpdate != enabled else { return }
        showChangelogAfterUpdate = enabled
        defaults.set(enabled, forKey: Self.showChangelogAfterUpdateKey)
    }

    /// Detects an upgrade to a newer app version, marks new-feature sidebar + row dots, and returns
    /// whether the Changelog sheet should pop up automatically.
    @discardableResult
    func handleAppVersionTransition(currentVersion: String) -> Bool {
        let lastSeen = defaults.string(forKey: Self.lastSeenAppVersionKey)
        if lastSeen == currentVersion {
            return false
        }
        defaults.set(currentVersion, forKey: Self.lastSeenAppVersionKey)
        if let items = Self.newFeatureItemsByVersion[currentVersion], !items.isEmpty {
            for item in items {
                unseenFeatureSectionRawValues.insert(item.section)
                unseenFeatureRowIDsBySection[item.section, default: []].insert(item.rowID)
            }
            persistUnseenFeatureState()
        }
        guard let lastSeen else { return false }
        return showChangelogAfterUpdate && lastSeen != currentVersion
    }

    /// Clears only the sidebar blue dot when the user clicks into that section; row dots remain visible until they leave.
    func markFeatureSectionSeen(rawValue: Int) {
        guard unseenFeatureSectionRawValues.remove(rawValue) != nil else { return }
        persistUnseenFeatureState()
    }

    /// Clears in-page new-feature row dots when the user navigates away from that section (or closes Settings).
    func markFeatureRowsSeen(inSectionRawValue rawValue: Int) {
        guard unseenFeatureRowIDsBySection.removeValue(forKey: rawValue) != nil else { return }
        persistUnseenFeatureState()
    }

    func isFeatureRowNew(_ rowID: String, inSectionRawValue rawValue: Int) -> Bool {
        unseenFeatureRowIDsBySection[rawValue]?.contains(rowID) == true
    }

    private func persistUnseenFeatureState() {
        defaults.set(Array(unseenFeatureSectionRawValues), forKey: Self.unseenFeatureSectionsKey)
        var encoded: [String: [String]] = [:]
        for (sec, ids) in unseenFeatureRowIDsBySection where !ids.isEmpty {
            encoded[String(sec)] = Array(ids)
        }
        defaults.set(encoded, forKey: Self.unseenFeatureRowsKey)
    }

    func setSwishConfig(_ config: SwishConfig) {
        guard swishConfig != config else { return }
        swishConfig = config
        persistCodable(config, key: Self.swishConfigKey)
        onSwishChange?()
    }

    func setEdgeSliderConfig(_ config: EdgeSliderConfig) {
        guard edgeSliderConfig != config else { return }
        edgeSliderConfig = config
        persistCodable(config, key: Self.edgeSliderConfigKey)
        onEdgeSliderChange?()
    }

    func setStatsConfig(_ config: StatsConfig) {
        guard statsConfig != config else { return }
        statsConfig = config
        persistCodable(config, key: Self.statsConfigKey)
        onStatsChange?()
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
        setHoverActivationDelayMs(delay.milliseconds)
    }

    func setHoverActivationDelayMs(_ milliseconds: Int) {
        let clamped = min(5000, max(0, milliseconds))
        guard hoverActivationDelayMs != clamped else { return }
        hoverActivationDelayMs = clamped
        defaults.set(clamped, forKey: Self.hoverDelayKey)
        onHoverChange?()
    }

    func setExternalBrightnessEnabled(_ enabled: Bool) {
        guard externalBrightnessEnabled != enabled else { return }
        externalBrightnessEnabled = enabled
        defaults.set(enabled, forKey: Self.brightnessEnabledKey)
        onExternalBrightnessChange?()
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

    private static func load(_ key: String, from defaults: UserDefaults) -> FunctionRowAssignment {
        guard let json = defaults.string(forKey: key),
            let data = json.data(using: .utf8),
            let parsed = try? JSONDecoder().decode(FunctionRowAssignment.self, from: data)
        else { return .none }
        return parsed
    }

    private func persistCodable<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value),
            let json = String(data: data, encoding: .utf8)
        else { return }
        defaults.set(json, forKey: key)
    }

    private static func loadCodable<T: Decodable>(
        _ key: String, default fallback: T, from defaults: UserDefaults
    ) -> T {
        guard let json = defaults.string(forKey: key),
            let data = json.data(using: .utf8),
            let parsed = try? JSONDecoder().decode(T.self, from: data)
        else { return fallback }
        return parsed
    }
}
