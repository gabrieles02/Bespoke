import Foundation

/// Space-switch animation. Native is passthrough (macOS's own slide);
/// Instant is a zero-progress flick. The in-between stops are ramp durations.
///
/// Velocity as a speed knob was measured and rejected: v=40 → 841 ms and 5/6
/// switches, v=80 → 77 ms — a cliff, not a dial. A 0→1.0 progress ramp over
/// N ms is shaped like a human swipe, so WindowServer runs its standard slide.
enum GlideSpeed: Int, CaseIterable, Sendable {
    case native = 0
    case gentle = 1
    case smooth = 2
    case balanced = 3
    case brisk = 4
    case snappy = 5
    case instant = 6

    var title: String {
        switch self {
        case .native: "Native (macOS animation)"
        case .gentle: "Gentle (~170 ms)"
        case .smooth: "Smooth (~140 ms)"
        case .balanced: "Balanced (~110 ms)"
        case .brisk: "Brisk (~80 ms)"
        case .snappy: "Snappy (~60 ms)"
        case .instant: "Instant (~40 ms)"
        }
    }

    /// Ramp duration in ms. nil for native (passthrough) and instant (flick).
    var rampMilliseconds: Double? {
        switch self {
        case .native: nil
        case .gentle: 120
        case .smooth: 90
        case .balanced: 60
        case .brisk: 30
        case .snappy: 15
        case .instant: nil
        }
    }

    var isNative: Bool { self == .native }

    static let `default`: GlideSpeed = .instant

    static func from(rawValue: Int) -> GlideSpeed {
        GlideSpeed(rawValue: rawValue) ?? .default
    }

    /// Slider is Instant on the left, Native on the right — opposite of `rawValue`.
    var sliderPosition: Int { GlideSpeed.instant.rawValue - rawValue }

    static func from(sliderPosition: Int) -> GlideSpeed {
        from(rawValue: GlideSpeed.instant.rawValue - sliderPosition)
    }

    /// One step roughly every 4 ms so a 120 ms glide advances ~3% per step.
    static func rampStepCount(forDurationMs ms: Double) -> Int {
        max(4, Int((ms / 4.0).rounded()))
    }

    static let rampPeakProgress = 1.0
    static let rampEndVelocity = 130.0
}
