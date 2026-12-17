import Foundation

/// How Bespoke appears in the macOS menu bar.
enum MenuBarIconMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case battery
    case appIcon
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .battery: "Battery"
        case .appIcon: "Icon"
        case .hidden: "Hidden"
        }
    }

    var subtitle: String {
        switch self {
        case .battery: "Charge pill + pause/time"
        case .appIcon: "Minimal Bespoke glyph"
        case .hidden: "No menu bar icon"
        }
    }
}

/// Configuration for the menu bar icon and unified System Stats dashboard.
struct StatsConfig: Equatable, Codable, Sendable {
    var menuBarMode: MenuBarIconMode = .battery
    var showBattery: Bool = true
    var showCPU: Bool = true
    var showSensors: Bool = true
    var showGPU: Bool = true
    var showMemory: Bool = true
    var showDisk: Bool = true
    var showNetwork: Bool = true
    /// Gates all internet requests inside Stats (live ping to 1.1.1.1, public IP lookup, and Cloudflare speed test).
    /// Disabled by default so Bespoke makes zero internet calls unless enabled (or auto-update checks are on).
    var enableOnlineNetworkTools: Bool = false
    var showChargingTimeInBar: Bool = true
    var showPausedIndicatorInBar: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        menuBarMode = try c.decodeIfPresent(MenuBarIconMode.self, forKey: .menuBarMode) ?? .battery
        showBattery = try c.decodeIfPresent(Bool.self, forKey: .showBattery) ?? true
        showCPU = try c.decodeIfPresent(Bool.self, forKey: .showCPU) ?? true
        showSensors = try c.decodeIfPresent(Bool.self, forKey: .showSensors) ?? true
        showGPU = try c.decodeIfPresent(Bool.self, forKey: .showGPU) ?? true
        showMemory = try c.decodeIfPresent(Bool.self, forKey: .showMemory) ?? true
        showDisk = try c.decodeIfPresent(Bool.self, forKey: .showDisk) ?? true
        showNetwork = try c.decodeIfPresent(Bool.self, forKey: .showNetwork) ?? true
        enableOnlineNetworkTools = try c.decodeIfPresent(Bool.self, forKey: .enableOnlineNetworkTools) ?? false
        showChargingTimeInBar = try c.decodeIfPresent(Bool.self, forKey: .showChargingTimeInBar) ?? true
        showPausedIndicatorInBar = try c.decodeIfPresent(Bool.self, forKey: .showPausedIndicatorInBar) ?? true
    }
}
