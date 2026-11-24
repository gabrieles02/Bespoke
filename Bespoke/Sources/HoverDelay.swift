import Foundation

/// How long the cursor must stay on a window before that window becomes active.
/// 0 ms is immediate; 50 ms ticks from 0–1000 ms match the settings slider.
enum HoverDelay: Int, CaseIterable, Sendable {
    case ms0 = 0
    case ms50 = 50
    case ms100 = 100
    case ms150 = 150
    case ms200 = 200
    case ms250 = 250
    case ms300 = 300
    case ms350 = 350
    case ms400 = 400
    case ms450 = 450
    case ms500 = 500
    case ms550 = 550
    case ms600 = 600
    case ms650 = 650
    case ms700 = 700
    case ms750 = 750
    case ms800 = 800
    case ms850 = 850
    case ms900 = 900
    case ms950 = 950
    case ms1000 = 1000

    var milliseconds: Int { rawValue }

    var title: String { "\(rawValue) ms" }

    /// Round half-up onto a 50 ms tick and clamp to the slider range.
    static func nearest(_ milliseconds: Int) -> HoverDelay {
        let clamped = min(ms1000.rawValue, max(ms0.rawValue, milliseconds))
        let snapped = ((clamped + 25) / 50) * 50
        return HoverDelay(rawValue: snapped) ?? .ms100
    }
}
