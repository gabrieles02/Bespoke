import Foundation

enum EdgeSliderSide: String, Codable, Sendable {
    case left
    case right
}

enum EdgeSliderFunction: String, CaseIterable, Codable, Sendable, Identifiable {
    case brightness
    case volume
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .brightness: "Brightness"
        case .volume: "Volume"
        case .none: "Disabled"
        }
    }
}

enum EdgeWidthPreset: Int, CaseIterable, Codable, Sendable {
    case narrow = 0
    case standard = 1
    case wide = 2

    var title: String {
        switch self {
        case .narrow: "Narrow (7%)"
        case .standard: "Standard (9%)"
        case .wide: "Wide (12%)"
        }
    }

    var normalizedWidth: Float {
        switch self {
        case .narrow: 0.070
        case .standard: 0.090
        case .wide: 0.120
        }
    }
}

enum EdgeSensitivityPreset: Int, CaseIterable, Codable, Sendable {
    case gentle = 0
    case balanced = 1
    case fast = 2

    var title: String {
        switch self {
        case .gentle: "Gentle"
        case .balanced: "Balanced"
        case .fast: "Fast"
        }
    }

    /// Normalized vertical distance required per brightness/volume step.
    var stepDistance: Float {
        switch self {
        case .gentle: 0.058
        case .balanced: 0.040
        case .fast: 0.026
        }
    }
}

struct EdgeSliderConfig: Equatable, Codable, Sendable {
    var enabled: Bool = true
    var leftFunction: EdgeSliderFunction = .brightness
    var rightFunction: EdgeSliderFunction = .volume
    var edgeWidth: EdgeWidthPreset = .standard
    var sensitivity: EdgeSensitivityPreset = .balanced
    var hapticsEnabled: Bool = true
    var typingCooldownMs: Int = 350

    func function(for side: EdgeSliderSide) -> EdgeSliderFunction {
        switch side {
        case .left: leftFunction
        case .right: rightFunction
        }
    }
}

struct EdgeSliderStep: Equatable, Sendable {
    var function: EdgeSliderFunction
    var isUp: Bool
}

struct EdgeSliderOutput: Equatable, Sendable {
    var steps: [EdgeSliderStep] = []
    var isEngaged: Bool = false
    var engagedSide: EdgeSliderSide? = nil
    var isCandidate: Bool = false
}

/// Deterministic accidental-touch & palm-rejection state machine for trackpad edge sliders.
///
/// Layers of protection against false triggers:
/// 1. Strict edge-origin gate (touch must *begin* inside the edge strip, not drift into it).
/// 2. Bottom/top corner dead-zone (`0.08 <= y <= 0.92`) to reject resting thumbs.
/// 3. Single-finger exclusivity (any 2nd finger immediately aborts and rejects).
/// 4. Contact ellipse palm/thumb filter (`size` & `majorAxis` thresholds).
/// 5. Typing-activity cooldown (rejects edge touches right after keystrokes).
/// 6. Deliberate vertical-intent confirmation (`|dy| >= 0.045`, `|dy|/|dx| >= 2.2`,
///    strict horizontal drift cap, and time window) before locking and freezing cursor.
final class EdgeSliderStateMachine: @unchecked Sendable {
    private enum State {
        case idle
        case candidate(Candidate)
        case active(Active)
        case rejected(fingerID: Int32)
        case rejectedUntilAllLifted
    }

    private struct Candidate {
        var side: EdgeSliderSide
        var function: EdgeSliderFunction
        var fingerID: Int32
        var startX: Float
        var startY: Float
        var startTime: Double
        var maxHorizontalDrift: Float
    }

    private struct Active {
        var side: EdgeSliderSide
        var function: EdgeSliderFunction
        var fingerID: Int32
        var anchorY: Float
    }

    private var state: State = .idle

    // Tuned rejection constants (normalized trackpad coordinates in [0, 1]).
    static let minOriginY: Float = 0.08
    static let maxOriginY: Float = 0.92
    static let maxContactSize: Float = 2.45
    static let maxMajorAxis: Float = 16.5
    static let engageVerticalThreshold: Float = 0.045
    static let minVerticalToHorizontalRatio: Float = 2.2
    static let maxPreLockHorizontalDrift: Float = 0.036
    static let maxCandidateDuration: Double = 0.48
    static let corridorMargin: Float = 0.055

    func reset() {
        state = .idle
    }

    func process(
        frame: TouchFrame,
        secondsSinceKeystroke: Double,
        config: EdgeSliderConfig
    ) -> EdgeSliderOutput {
        guard config.enabled else {
            state = .idle
            return EdgeSliderOutput()
        }

        // Zero-allocation scan for active contacts on the 120 Hz HID thread.
        var activeCount = 0
        var singleTouch: TouchContact?
        for c in frame.contacts where c.state.isActive {
            activeCount += 1
            if activeCount == 1 {
                singleTouch = c
            } else {
                // Single-finger exclusivity: 2+ fingers immediately cancel/reject until all fingers lift.
                state = .rejectedUntilAllLifted
                return EdgeSliderOutput()
            }
        }

        // No fingers on trackpad → return to idle.
        guard let touch = singleTouch else {
            state = .idle
            return EdgeSliderOutput()
        }

        switch state {
        case .rejectedUntilAllLifted:
            return EdgeSliderOutput()

        case .rejected(let rejectedID):
            if touch.id != rejectedID {
                // New distinct finger landed after previous lifted.
                state = .idle
                return evaluateNewTouch(
                    touch, timestamp: frame.timestamp,
                    secondsSinceKeystroke: secondsSinceKeystroke, config: config)
            }
            return EdgeSliderOutput()

        case .idle:
            return evaluateNewTouch(
                touch, timestamp: frame.timestamp,
                secondsSinceKeystroke: secondsSinceKeystroke, config: config)

        case .candidate(var cand):
            guard touch.id == cand.fingerID else {
                state = .rejected(fingerID: touch.id)
                return EdgeSliderOutput()
            }
            if isPalmOrThumb(touch) {
                state = .rejected(fingerID: touch.id)
                return EdgeSliderOutput()
            }
            let elapsed = frame.timestamp - cand.startTime
            if elapsed > Self.maxCandidateDuration {
                state = .rejected(fingerID: touch.id)
                return EdgeSliderOutput()
            }
            let dx = abs(touch.x - cand.startX)
            let dy = touch.y - cand.startY
            let absDy = abs(dy)
            cand.maxHorizontalDrift = max(cand.maxHorizontalDrift, dx)

            // Horizontal drift inward means normal pointer movement — yield immediately!
            if cand.maxHorizontalDrift > Self.maxPreLockHorizontalDrift
                || !isInsideCorridor(x: touch.x, side: cand.side, edgeWidth: config.edgeWidth.normalizedWidth)
            {
                state = .rejected(fingerID: touch.id)
                return EdgeSliderOutput()
            }

            if absDy >= Self.engageVerticalThreshold {
                let ratio = absDy / max(cand.maxHorizontalDrift, 0.001)
                if ratio >= Self.minVerticalToHorizontalRatio {
                    // Confirmed deliberate vertical edge slide! Lock and emit first step.
                    let stepDist = config.sensitivity.stepDistance
                    var steps: [EdgeSliderStep] = []
                    let isUp = dy > 0
                    steps.append(EdgeSliderStep(function: cand.function, isUp: isUp))
                    let remainderY = touch.y
                    // Avoid double-firing immediately on the same delta: anchor at current Y.
                    _ = stepDist
                    state = .active(
                        Active(
                            side: cand.side,
                            function: cand.function,
                            fingerID: cand.fingerID,
                            anchorY: remainderY
                        ))
                    return EdgeSliderOutput(steps: steps, isEngaged: true, engagedSide: cand.side)
                } else {
                    state = .rejected(fingerID: touch.id)
                    return EdgeSliderOutput()
                }
            }

            state = .candidate(cand)
            return EdgeSliderOutput(isCandidate: true)

        case .active(var act):
            guard touch.id == act.fingerID else {
                state = .idle
                return EdgeSliderOutput()
            }
            // If the finger drifts far into the middle of the trackpad, disengage smoothly.
            if !isInsideCorridor(
                x: touch.x, side: act.side,
                edgeWidth: config.edgeWidth.normalizedWidth + 0.06)
            {
                state = .rejected(fingerID: touch.id)
                return EdgeSliderOutput()
            }

            let stepDist = config.sensitivity.stepDistance
            var delta = touch.y - act.anchorY
            var steps: [EdgeSliderStep] = []
            while delta >= stepDist {
                steps.append(EdgeSliderStep(function: act.function, isUp: true))
                act.anchorY += stepDist
                delta -= stepDist
            }
            while delta <= -stepDist {
                steps.append(EdgeSliderStep(function: act.function, isUp: false))
                act.anchorY -= stepDist
                delta += stepDist
            }
            state = .active(act)
            return EdgeSliderOutput(steps: steps, isEngaged: true, engagedSide: act.side)
        }
    }

    private func evaluateNewTouch(
        _ touch: TouchContact,
        timestamp: Double,
        secondsSinceKeystroke: Double,
        config: EdgeSliderConfig
    ) -> EdgeSliderOutput {
        // Reject touches right after typing (resting palms / wrists brushing edges).
        let cooldownSec = Double(max(0, config.typingCooldownMs)) / 1000.0
        if secondsSinceKeystroke < cooldownSec {
            state = .rejected(fingerID: touch.id)
            return EdgeSliderOutput()
        }

        // Reject palms / wide resting thumbs immediately.
        if isPalmOrThumb(touch) {
            state = .rejected(fingerID: touch.id)
            return EdgeSliderOutput()
        }

        // Reject touches starting in top/bottom dead corners.
        guard touch.y >= Self.minOriginY, touch.y <= Self.maxOriginY else {
            state = .rejected(fingerID: touch.id)
            return EdgeSliderOutput()
        }

        // Strict edge-origin check: touch must begin inside the active left or right strip.
        let edgeW = config.edgeWidth.normalizedWidth
        let side: EdgeSliderSide
        if touch.x <= edgeW {
            side = .left
        } else if touch.x >= (1.0 - edgeW) {
            side = .right
        } else {
            state = .rejected(fingerID: touch.id)
            return EdgeSliderOutput()
        }

        let fn = config.function(for: side)
        guard fn != .none else {
            state = .rejected(fingerID: touch.id)
            return EdgeSliderOutput()
        }

        state = .candidate(
            Candidate(
                side: side,
                function: fn,
                fingerID: touch.id,
                startX: touch.x,
                startY: touch.y,
                startTime: timestamp,
                maxHorizontalDrift: 0
            ))
        return EdgeSliderOutput(isCandidate: true)
    }

    private func isPalmOrThumb(_ touch: TouchContact) -> Bool {
        if touch.size > Self.maxContactSize { return true }
        if touch.majorAxis > Self.maxMajorAxis { return true }
        return false
    }

    private func isInsideCorridor(x: Float, side: EdgeSliderSide, edgeWidth: Float) -> Bool {
        let limit = edgeWidth + Self.corridorMargin
        switch side {
        case .left: return x <= limit
        case .right: return x >= (1.0 - limit)
        }
    }
}
