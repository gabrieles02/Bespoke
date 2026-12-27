import CoreGraphics
import Foundation

/// Two-finger titlebar & Dock gestures supported by Bespoke's window gesture engine.
enum WindowGesture: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case left
    case right
    case up
    case down
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case pinchIn
    case pinchInTwice
    case pinchOut
    case doubleTap

    var id: String { rawValue }
}

/// Single-key (or empty) customizable modifier bitmask for a titlebar gesture binding.
struct GestureModifierMask: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt8

    static let control = GestureModifierMask(rawValue: 1 << 0)
    static let option = GestureModifierMask(rawValue: 1 << 1)
    static let shift = GestureModifierMask(rawValue: 1 << 2)
    static let command = GestureModifierMask(rawValue: 1 << 3)
    static let function = GestureModifierMask(rawValue: 1 << 4)

    var shortTitle: String {
        if isEmpty { return "" }
        var parts: [String] = []
        if contains(.control) { parts.append("⌃") }
        if contains(.option) { parts.append("⌥") }
        if contains(.shift) { parts.append("⇧") }
        if contains(.command) { parts.append("⌘") }
        if contains(.function) { parts.append("Fn") }
        return parts.joined()
    }

    var singleKey: GestureModifierMask {
        if contains(.control) { return .control }
        if contains(.option) { return .option }
        if contains(.shift) { return .shift }
        if contains(.command) { return .command }
        if contains(.function) { return .function }
        return []
    }

    static func from(cgFlags: CGEventFlags) -> GestureModifierMask {
        var mask: GestureModifierMask = []
        if cgFlags.contains(.maskControl) { mask.insert(.control) }
        if cgFlags.contains(.maskAlternate) { mask.insert(.option) }
        if cgFlags.contains(.maskShift) { mask.insert(.shift) }
        if cgFlags.contains(.maskCommand) { mask.insert(.command) }
        if cgFlags.contains(.maskSecondaryFn) { mask.insert(.function) }
        return mask
    }
}

/// Touch sensitivity presets controlling gesture trigger distance.
enum GestureSensitivity: Int, CaseIterable, Codable, Sendable {
    case relaxed = 0
    case normal = 1
    case snappy = 2
    case verySnappy = 3

    var title: String {
        switch self {
        case .relaxed: "Relaxed"
        case .normal: "Normal"
        case .snappy: "Snappy"
        case .verySnappy: "Very Snappy"
        }
    }

    var swipeThreshold: Float {
        switch self {
        case .relaxed: 0.060
        case .normal: 0.044
        case .snappy: 0.032
        case .verySnappy: 0.024
        }
    }

    var pinchInThreshold: Float {
        switch self {
        case .relaxed: 0.78
        case .normal: 0.83
        case .snappy: 0.87
        case .verySnappy: 0.90
        }
    }

    var pinchOutThreshold: Float {
        switch self {
        case .relaxed: 1.25
        case .normal: 1.17
        case .snappy: 1.13
        case .verySnappy: 1.10
        }
    }

    /// Minimum absolute finger-distance delta required for pinch triggers (prevents false pinches
    /// when two fingers are resting close together at high sensitivity).
    var minPinchDelta: Float {
        switch self {
        case .relaxed: 0.042
        case .normal: 0.032
        case .snappy: 0.025
        case .verySnappy: 0.020
        }
    }

    /// Horizontal step on normalized trackpad width for connected Thirds/Sixths & Quarters hopping.
    var gridStepX: Float {
        switch self {
        case .relaxed: 0.050
        case .normal: 0.040
        case .snappy: 0.031
        case .verySnappy: 0.024
        }
    }

    /// Vertical step on normalized trackpad height for connected Sixths & Quarters hopping.
    var gridStepY: Float {
        switch self {
        case .relaxed: 0.068
        case .normal: 0.055
        case .snappy: 0.043
        case .verySnappy: 0.034
        }
    }
}

/// Window actions executable by a Bespoke titlebar or Dock gesture.
enum WindowGestureAction: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case none
    case maximize
    case almostMaximize
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case leftThird
    case centerThird
    case rightThird
    case topLeftSixth
    case topCenterSixth
    case topRightSixth
    case bottomLeftSixth
    case bottomCenterSixth
    case bottomRightSixth
    case leftTwoSixths
    case rightTwoSixths
    case center
    case restoreOrCenter
    case restoreOrMinimize
    case restoreOrHide
    case minimize
    case closeWindow
    case quitApp
    case hideApp
    case toggleFullscreen
    case moveScreenLeft
    case moveScreenRight
    case moveScreenUp
    case moveScreenDown
    case moveSpaceLeft
    case moveSpaceRight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "Off"
        case .maximize: "Maximize"
        case .almostMaximize: "Almost Max"
        case .leftHalf: "Left Half"
        case .rightHalf: "Right Half"
        case .topHalf: "Top Half"
        case .bottomHalf: "Bottom Half"
        case .topLeft: "Top-Left Quarter"
        case .topRight: "Top-Right Quarter"
        case .bottomLeft: "Bottom-Left Quarter"
        case .bottomRight: "Bottom-Right Quarter"
        case .leftThird: "Left Third"
        case .centerThird: "Center Third"
        case .rightThird: "Right Third"
        case .topLeftSixth: "Top-Left Sixth"
        case .topCenterSixth: "Top-Center Sixth"
        case .topRightSixth: "Top-Right Sixth"
        case .bottomLeftSixth: "Bottom-Left Sixth"
        case .bottomCenterSixth: "Bottom-Center Sixth"
        case .bottomRightSixth: "Bottom-Right Sixth"
        case .leftTwoSixths: "Left Sixths"
        case .rightTwoSixths: "Right Sixths"
        case .center: "Center"
        case .restoreOrCenter: "Restore / Center"
        case .restoreOrMinimize: "Restore / Minimize"
        case .restoreOrHide: "Restore / Hide"
        case .minimize: "Minimize"
        case .closeWindow: "Close"
        case .quitApp: "Quit"
        case .hideApp: "Hide"
        case .toggleFullscreen: "Full Screen"
        case .moveScreenLeft: "Left Display"
        case .moveScreenRight: "Right Display"
        case .moveScreenUp: "Upper Display"
        case .moveScreenDown: "Lower Display"
        case .moveSpaceLeft: "Previous Space"
        case .moveSpaceRight: "Next Space"
        }
    }

    func displayTitle(almostMaxPercent: Int = 90) -> String {
        if self == .almostMaximize { return "\(almostMaxPercent)% Max" }
        return title
    }

    /// Returns `true` for actions that alter the window's dimensions (blocked on fixed-size /
    /// non-resizable windows like Bespoke Settings, About panels, and compact dialogs).
    var changesWindowSize: Bool {
        switch self {
        case .maximize, .almostMaximize,
            .leftHalf, .rightHalf, .topHalf, .bottomHalf,
            .topLeft, .topRight, .bottomLeft, .bottomRight,
            .leftThird, .centerThird, .rightThird,
            .topLeftSixth, .topCenterSixth, .topRightSixth,
            .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
            .leftTwoSixths, .rightTwoSixths,
            .toggleFullscreen:
            true
        default:
            false
        }
    }

    var isLiveGeometric: Bool {
        switch self {
        case .maximize, .almostMaximize,
            .leftHalf, .rightHalf, .topHalf, .bottomHalf,
            .topLeft, .topRight, .bottomLeft, .bottomRight,
            .leftThird, .centerThird, .rightThird,
            .topLeftSixth, .topCenterSixth, .topRightSixth,
            .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
            .leftTwoSixths, .rightTwoSixths,
            .center, .restoreOrCenter,
            .moveScreenLeft, .moveScreenRight, .moveScreenUp, .moveScreenDown:
            true
        default:
            false
        }
    }

    var isScreenMove: Bool {
        switch self {
        case .moveScreenLeft, .moveScreenRight, .moveScreenUp, .moveScreenDown: true
        default: false
        }
    }

    var isSpaceMove: Bool {
        self == .moveSpaceLeft || self == .moveSpaceRight
    }

    var isQuarter: Bool {
        switch self {
        case .topLeft, .topRight, .bottomLeft, .bottomRight: true
        default: false
        }
    }

    var isThird: Bool {
        switch self {
        case .leftThird, .centerThird, .rightThird: true
        default: false
        }
    }

    var isSixth: Bool {
        switch self {
        case .topLeftSixth, .topCenterSixth, .topRightSixth,
            .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
            .leftTwoSixths, .rightTwoSixths:
            true
        default:
            false
        }
    }

    /// Maps a titlebar gesture action to its equivalent action when performed on a Dock app icon,
    /// or `nil` for window-geometry / display / space actions that target a single window frame.
    var dockAction: WindowGestureAction? {
        switch self {
        case .closeWindow: .closeWindow
        case .quitApp: .quitApp
        case .minimize, .restoreOrMinimize: .minimize
        case .hideApp, .restoreOrHide: .hideApp
        case .toggleFullscreen: .toggleFullscreen
        default: nil
        }
    }

    /// Picker options (enable/disable is handled by clicking the row's tooltip icon).
    static let snapPickerOptions: [WindowGestureAction] = [
        .maximize,
        .almostMaximize,
        .leftHalf,
        .rightHalf,
        .topHalf,
        .bottomHalf,
        .leftThird,
        .centerThird,
        .rightThird,
        .restoreOrCenter,
        .center,
        .minimize,
        .restoreOrMinimize,
        .hideApp,
        .restoreOrHide,
        .closeWindow,
        .toggleFullscreen,
    ]

    static let windowActionPickerOptions: [WindowGestureAction] = [
        .closeWindow,
        .quitApp,
        .minimize,
        .restoreOrMinimize,
        .hideApp,
        .restoreOrHide,
        .toggleFullscreen,
        .maximize,
        .almostMaximize,
        .restoreOrCenter,
    ]
}

/// Connected grid cell range for Thirds (`3×1`) and Sixths (`3×2`) drag-chaining.
struct WindowGridSpan: Equatable, Sendable {
    var cols: Int
    var rows: Int
    var minCol: Int
    var maxCol: Int
    var minRow: Int
    var maxRow: Int

    var normalizedRect: CGRect {
        let cw = 1.0 / CGFloat(cols)
        let ch = 1.0 / CGFloat(rows)
        return CGRect(
            x: CGFloat(minCol) * cw,
            y: CGFloat(minRow) * ch,
            width: CGFloat(maxCol - minCol + 1) * cw,
            height: CGFloat(maxRow - minRow + 1) * ch
        )
    }

    func frame(in visible: CGRect) -> CGRect {
        let cw = visible.width / CGFloat(cols)
        let ch = visible.height / CGFloat(rows)
        let x = (visible.minX + CGFloat(minCol) * cw).rounded()
        let y = (visible.minY + CGFloat(minRow) * ch).rounded()
        let maxX = maxCol == cols - 1
            ? visible.maxX
            : (visible.minX + CGFloat(maxCol + 1) * cw).rounded()
        let maxY = maxRow == rows - 1
            ? visible.maxY
            : (visible.minY + CGFloat(maxRow + 1) * ch).rounded()
        return CGRect(x: x, y: y, width: max(1, maxX - x), height: max(1, maxY - y))
    }

    /// Initial single-cell span for a Thirds or Sixths action (`nil` for Quarters/Halves/etc.).
    static func initial(for action: WindowGestureAction) -> WindowGridSpan? {
        switch action {
        case .leftThird: return WindowGridSpan(cols: 3, rows: 1, minCol: 0, maxCol: 0, minRow: 0, maxRow: 0)
        case .centerThird: return WindowGridSpan(cols: 3, rows: 1, minCol: 1, maxCol: 1, minRow: 0, maxRow: 0)
        case .rightThird: return WindowGridSpan(cols: 3, rows: 1, minCol: 2, maxCol: 2, minRow: 0, maxRow: 0)
        case .topLeftSixth: return WindowGridSpan(cols: 3, rows: 2, minCol: 0, maxCol: 0, minRow: 0, maxRow: 0)
        case .topCenterSixth: return WindowGridSpan(cols: 3, rows: 2, minCol: 1, maxCol: 1, minRow: 0, maxRow: 0)
        case .topRightSixth: return WindowGridSpan(cols: 3, rows: 2, minCol: 2, maxCol: 2, minRow: 0, maxRow: 0)
        case .bottomLeftSixth: return WindowGridSpan(cols: 3, rows: 2, minCol: 0, maxCol: 0, minRow: 1, maxRow: 1)
        case .bottomCenterSixth: return WindowGridSpan(cols: 3, rows: 2, minCol: 1, maxCol: 1, minRow: 1, maxRow: 1)
        case .bottomRightSixth: return WindowGridSpan(cols: 3, rows: 2, minCol: 2, maxCol: 2, minRow: 1, maxRow: 1)
        case .leftTwoSixths: return WindowGridSpan(cols: 3, rows: 2, minCol: 0, maxCol: 0, minRow: 0, maxRow: 1)
        case .rightTwoSixths: return WindowGridSpan(cols: 3, rows: 2, minCol: 2, maxCol: 2, minRow: 0, maxRow: 1)
        default: return nil
        }
    }

}

/// Relative-step monotonic grid stepper for Thirds (`3×1`) and Sixths (`3×2`) drag-chaining.
///
/// Horizontal axis has 5 evenly spaced stops (every step shifts the window's center of mass by `1/6`):
/// - `0`: Left 1/3 (`0..0`)
/// - `1`: Left 2/3 (`0..1`)
/// - `2`: Center 1/3 (`1..1`)
/// - `3`: Right 2/3 (`1..2`)
/// - `4`: Right 1/3 (`2..2`)
///
/// For Sixths (`rows == 2`), vertical axis has 3 stops:
/// - `0`: Top row (`0..0`)
/// - `1`: Both rows (`0..1`, i.e. 2/6 vertical or 4/6 2×2 block)
/// - `2`: Bottom row (`1..1`)
///
/// Each transition re-anchors `originX`/`originY` to the finger position, and boundary stops clamp
/// excess follow-through so reversing direction responds immediately and never gets stuck.
struct WindowGridStepper: Equatable, Sendable {
    let action: WindowGestureAction
    let rows: Int
    private(set) var xIndex: Int
    private(set) var yIndex: Int
    private var originX: Float
    private var originY: Float

    var currentSpan: WindowGridSpan {
        let (minC, maxC): (Int, Int) = switch xIndex {
        case 0: (0, 0)
        case 1: (0, 1)
        case 2: (1, 1)
        case 3: (1, 2)
        default: (2, 2)
        }
        let (minR, maxR): (Int, Int) = if rows == 1 {
            (0, 0)
        } else {
            switch yIndex {
            case 0: (0, 0)
            case 1: (0, 1)
            default: (1, 1)
            }
        }
        return WindowGridSpan(cols: 3, rows: rows, minCol: minC, maxCol: maxC, minRow: minR, maxRow: maxR)
    }

    init?(initialAction: WindowGestureAction, cx: Float, cy: Float) {
        guard let initial = WindowGridSpan.initial(for: initialAction) else { return nil }
        self.action = initialAction
        self.rows = initial.rows
        self.xIndex = initial.minCol * 2 // 0 -> 0 (Left 1/3), 1 -> 2 (Center 1/3), 2 -> 4 (Right 1/3)
        if initial.rows == 1 {
            self.yIndex = 0
        } else if initial.minRow == 0 && initial.maxRow == 1 {
            self.yIndex = 1 // Both rows (vertical 2/6 column)
        } else {
            self.yIndex = (initial.minRow == 0) ? 0 : 2
        }
        self.originX = cx
        self.originY = cy
    }

    /// Processes a new normalized 2-finger midpoint `(cx, cy)` and returns `true` if `currentSpan` changed.
    @discardableResult
    mutating func update(cx: Float, cy: Float, sensitivity: GestureSensitivity) -> Bool {
        let oldX = xIndex
        let oldY = yIndex
        let stepX = sensitivity.gridStepX
        let stepY = sensitivity.gridStepY

        // Horizontal: +dx moves right (index 0 → 4), -dx moves left (index 4 → 0)
        while cx - originX >= stepX && xIndex < 4 {
            xIndex += 1
            originX += stepX
        }
        while originX - cx >= stepX && xIndex > 0 {
            xIndex -= 1
            originX -= stepX
        }
        // Clamp excess movement at outer edges so reversing direction has zero deadzone lag
        if xIndex == 0 && cx < originX { originX = cx }
        if xIndex == 4 && cx > originX { originX = cx }

        // Vertical (Sixths only): trackpad +Y is UP (toward yIndex 0), -Y is DOWN (toward yIndex 2)
        if rows == 2 {
            while originY - cy >= stepY && yIndex < 2 {
                yIndex += 1
                originY -= stepY
            }
            while cy - originY >= stepY && yIndex > 0 {
                yIndex -= 1
                originY += stepY
            }
            if yIndex == 0 && cy > originY { originY = cy }
            if yIndex == 2 && cy < originY { originY = cy }
        }

        return xIndex != oldX || yIndex != oldY
    }
}

/// Relative-step 2×2 corner hopper strictly for Quarters (Top-Left, Top-Right, Bottom-Left, Bottom-Right).
/// Enables tiny corner-to-corner flicks without ever converting a Quarter into a Half or dragging
/// back across the original gesture start point.
struct WindowQuarterStepper: Equatable, Sendable {
    private(set) var col: Int // 0 = left, 1 = right
    private(set) var row: Int // 0 = top, 1 = bottom
    private var originX: Float
    private var originY: Float

    var currentAction: WindowGestureAction {
        switch (col, row) {
        case (0, 0): .topLeft
        case (1, 0): .topRight
        case (0, 1): .bottomLeft
        default: .bottomRight
        }
    }

    init?(initialAction: WindowGestureAction, cx: Float, cy: Float) {
        switch initialAction {
        case .topLeft: col = 0; row = 0
        case .topRight: col = 1; row = 0
        case .bottomLeft: col = 0; row = 1
        case .bottomRight: col = 1; row = 1
        default: return nil
        }
        self.originX = cx
        self.originY = cy
    }

    @discardableResult
    mutating func update(cx: Float, cy: Float, sensitivity: GestureSensitivity) -> Bool {
        let oldCol = col
        let oldRow = row
        let stepX = sensitivity.gridStepX
        let stepY = sensitivity.gridStepY

        if col == 0 {
            if cx - originX >= stepX {
                col = 1
                originX = cx
            } else if cx < originX {
                originX = cx
            }
        } else {
            if originX - cx >= stepX {
                col = 0
                originX = cx
            } else if cx > originX {
                originX = cx
            }
        }

        // Trackpad +Y is UP (row 0), -Y is DOWN (row 1)
        if row == 0 {
            if originY - cy >= stepY {
                row = 1
                originY = cy
            } else if cy > originY {
                originY = cy
            }
        } else {
            if cy - originY >= stepY {
                row = 0
                originY = cy
            } else if cy < originY {
                originY = cy
            }
        }

        return col != oldCol || row != oldRow
    }
}

/// Detects two-stage Pinch In ("pinch in → pause / open slightly → pinch in more")
/// for dual actions such as Close → Quit without lifting fingers.
struct GesturePinchTracker: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case idle
        case firstPinch
        case armedForSecond
        case secondPinch
    }

    private(set) var stage: Stage = .idle
    private var minDist: Float = 1.0
    private var lastDist: Float = 1.0
    private var stableSince: Double = 0
    private var secondAnchorDist: Float = 1.0

    mutating func reset() {
        stage = .idle
        minDist = 1.0
        lastDist = 1.0
        stableSince = 0
        secondAnchorDist = 1.0
    }

    /// Processes each 2-finger frame distance (`dist`, `startDist`) and returns the current pinch stage.
    mutating func process(
        dist: Float,
        startDist: Float,
        timestamp: Double,
        sensitivity: GestureSensitivity
    ) -> Stage {
        let ratio = dist / max(0.01, startDist)

        switch stage {
        case .idle:
            if ratio <= sensitivity.pinchInThreshold && (startDist - dist) >= sensitivity.minPinchDelta {
                stage = .firstPinch
                minDist = dist
                lastDist = dist
                stableSince = timestamp
            }

        case .firstPinch:
            if dist < minDist - 0.008 {
                minDist = dist
                lastDist = dist
                stableSince = timestamp
            } else {
                // Rebound (opened fingers slightly) OR paused without shrinking for >= 75 ms
                let rebounded = dist >= minDist * 1.07 && (dist - minDist) >= 0.014
                let paused = abs(dist - lastDist) <= 0.012 && (timestamp - stableSince) >= 0.075
                if rebounded || paused {
                    stage = .armedForSecond
                    secondAnchorDist = dist
                } else if abs(dist - lastDist) > 0.012 {
                    lastDist = dist
                    stableSince = timestamp
                }
            }

        case .armedForSecond:
            if dist > secondAnchorDist {
                secondAnchorDist = dist
            }
            // Second inward pinch from the paused/rebounded finger spacing
            let secondRatio = dist / max(0.01, secondAnchorDist)
            if secondRatio <= 0.84 && (secondAnchorDist - dist) >= 0.022 {
                stage = .secondPinch
            }

        case .secondPinch:
            break
        }

        return stage
    }
}

/// Per-row gesture binding: enabled flag, optional single modifier key, target action, and per-row Almost Max %.
struct WindowGestureBinding: Equatable, Codable, Sendable {
    var enabled: Bool = true
    var modifier: GestureModifierMask = []
    var action: WindowGestureAction = .none
    var almostMaxPercent: Int = 90

    init(
        enabled: Bool = true,
        modifier: GestureModifierMask = [],
        action: WindowGestureAction = .none,
        almostMaxPercent: Int = 90
    ) {
        self.enabled = enabled && action != .none
        self.modifier = modifier.singleKey
        self.action = action
        self.almostMaxPercent = max(60, min(95, almostMaxPercent))
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedAction = try c.decodeIfPresent(WindowGestureAction.self, forKey: .action) ?? .none
        let decodedEnabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? (decodedAction != .none)
        enabled = decodedEnabled && decodedAction != .none
        modifier = (try c.decodeIfPresent(GestureModifierMask.self, forKey: .modifier) ?? []).singleKey
        action = decodedAction
        almostMaxPercent = max(60, min(95, try c.decodeIfPresent(Int.self, forKey: .almostMaxPercent) ?? 90))
    }
}

/// Per-group multi-direction binding (Quarters, Thirds, Sixths, Move between displays).
struct WindowGestureGroupBinding: Equatable, Codable, Sendable {
    var enabled: Bool = true
    var modifier: GestureModifierMask = []

    init(enabled: Bool = true, modifier: GestureModifierMask = []) {
        self.enabled = enabled
        self.modifier = modifier.singleKey
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        modifier = (try c.decodeIfPresent(GestureModifierMask.self, forKey: .modifier) ?? []).singleKey
    }
}

struct ResolvedWindowGesture: Equatable, Sendable {
    var action: WindowGestureAction
    var almostMaxPercent: Int

    static let none = ResolvedWindowGesture(action: .none, almostMaxPercent: 90)
}

/// Window-management gesture configuration with independent single-key modifiers per action/group,
/// clickable enable/disable per binding, two-stage double pinch-in, and per-action Almost Max %.
struct WindowGestureConfig: Equatable, Codable, Sendable {
    var enabled: Bool = true
    var dockGesturesEnabled: Bool = true
    var missionControlGesturesEnabled: Bool = true
    var sensitivity: GestureSensitivity = .verySnappy
    var cancelTimeoutSeconds: Double = 1.0
    var showTooltips: Bool = true
    var hideCursor: Bool = true
    var animateResize: Bool = true
    var hapticsEnabled: Bool = true
    var moveCursorWithScreen: Bool = true

    // Snapping bindings
    var doubleTap = WindowGestureBinding(modifier: [], action: .restoreOrCenter)
    var swipeUp = WindowGestureBinding(modifier: [], action: .maximize)
    var swipeUpAlt = WindowGestureBinding(modifier: .shift, action: .almostMaximize, almostMaxPercent: 90)
    var swipeLeft = WindowGestureBinding(modifier: [], action: .leftHalf)
    var swipeRight = WindowGestureBinding(modifier: [], action: .rightHalf)
    var swipeDown = WindowGestureBinding(modifier: [], action: .minimize)
    var quarters = WindowGestureGroupBinding(enabled: true, modifier: [])
    var thirds = WindowGestureGroupBinding(enabled: true, modifier: .shift)
    var sixths = WindowGestureGroupBinding(enabled: true, modifier: .shift)

    // Window & display action bindings
    var pinchIn = WindowGestureBinding(modifier: [], action: .closeWindow)
    var pinchInTwice = WindowGestureBinding(modifier: [], action: .quitApp)
    var pinchOut = WindowGestureBinding(modifier: [], action: .toggleFullscreen)
    var swipeDownAlt = WindowGestureBinding(modifier: .control, action: .closeWindow)
    var screenMove = WindowGestureGroupBinding(enabled: true, modifier: .command)
    var spaceMove = WindowGestureGroupBinding(enabled: true, modifier: .control)

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        dockGesturesEnabled = try c.decodeIfPresent(Bool.self, forKey: .dockGesturesEnabled) ?? true
        missionControlGesturesEnabled =
            try c.decodeIfPresent(Bool.self, forKey: .missionControlGesturesEnabled) ?? true
        sensitivity = try c.decodeIfPresent(GestureSensitivity.self, forKey: .sensitivity) ?? .verySnappy
        cancelTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .cancelTimeoutSeconds) ?? 1.0
        showTooltips = try c.decodeIfPresent(Bool.self, forKey: .showTooltips) ?? true
        hideCursor = try c.decodeIfPresent(Bool.self, forKey: .hideCursor) ?? true
        animateResize = try c.decodeIfPresent(Bool.self, forKey: .animateResize) ?? true
        hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? true
        moveCursorWithScreen = try c.decodeIfPresent(Bool.self, forKey: .moveCursorWithScreen) ?? true

        doubleTap = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .doubleTap)
            ?? WindowGestureBinding(modifier: [], action: .restoreOrCenter)
        swipeUp = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .swipeUp)
            ?? WindowGestureBinding(modifier: [], action: .maximize)
        swipeUpAlt = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .swipeUpAlt)
            ?? WindowGestureBinding(modifier: .shift, action: .almostMaximize, almostMaxPercent: 90)
        swipeLeft = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .swipeLeft)
            ?? WindowGestureBinding(modifier: [], action: .leftHalf)
        swipeRight = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .swipeRight)
            ?? WindowGestureBinding(modifier: [], action: .rightHalf)
        swipeDown = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .swipeDown)
            ?? WindowGestureBinding(modifier: [], action: .minimize)
        quarters = try c.decodeIfPresent(WindowGestureGroupBinding.self, forKey: .quarters)
            ?? WindowGestureGroupBinding(enabled: true, modifier: [])
        thirds = try c.decodeIfPresent(WindowGestureGroupBinding.self, forKey: .thirds)
            ?? WindowGestureGroupBinding(enabled: true, modifier: .shift)
        sixths = try c.decodeIfPresent(WindowGestureGroupBinding.self, forKey: .sixths)
            ?? WindowGestureGroupBinding(enabled: true, modifier: .shift)

        pinchIn = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .pinchIn)
            ?? WindowGestureBinding(modifier: [], action: .closeWindow)
        pinchInTwice = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .pinchInTwice)
            ?? WindowGestureBinding(modifier: [], action: .quitApp)
        pinchOut = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .pinchOut)
            ?? WindowGestureBinding(modifier: [], action: .toggleFullscreen)
        swipeDownAlt = try c.decodeIfPresent(WindowGestureBinding.self, forKey: .swipeDownAlt)
            ?? WindowGestureBinding(modifier: .control, action: .closeWindow)
        screenMove = try c.decodeIfPresent(WindowGestureGroupBinding.self, forKey: .screenMove)
            ?? WindowGestureGroupBinding(enabled: true, modifier: .command)
        spaceMove = try c.decodeIfPresent(WindowGestureGroupBinding.self, forKey: .spaceMove)
            ?? WindowGestureGroupBinding(enabled: true, modifier: .control)
    }

    private func bindingCandidates(for gesture: WindowGesture) -> [WindowGestureBinding] {
        var candidates: [WindowGestureBinding] = []
        switch gesture {
        case .doubleTap:
            candidates = [doubleTap]
        case .up:
            if screenMove.enabled {
                candidates.append(WindowGestureBinding(modifier: screenMove.modifier, action: .moveScreenUp))
            }
            candidates.append(swipeUpAlt)
            if sixths.enabled {
                candidates.append(WindowGestureBinding(modifier: sixths.modifier, action: .topCenterSixth))
            }
            candidates.append(swipeUp)
        case .down:
            if screenMove.enabled {
                candidates.append(WindowGestureBinding(modifier: screenMove.modifier, action: .moveScreenDown))
            }
            if thirds.enabled {
                candidates.append(WindowGestureBinding(modifier: thirds.modifier, action: .centerThird))
            }
            if sixths.enabled {
                candidates.append(WindowGestureBinding(modifier: sixths.modifier, action: .bottomCenterSixth))
            }
            candidates.append(swipeDownAlt)
            candidates.append(swipeDown)
        case .left:
            if screenMove.enabled {
                candidates.append(WindowGestureBinding(modifier: screenMove.modifier, action: .moveScreenLeft))
            }
            if spaceMove.enabled {
                candidates.append(WindowGestureBinding(modifier: spaceMove.modifier, action: .moveSpaceLeft))
            }
            if thirds.enabled {
                candidates.append(WindowGestureBinding(modifier: thirds.modifier, action: .leftThird))
            }
            if sixths.enabled {
                candidates.append(WindowGestureBinding(modifier: sixths.modifier, action: .leftTwoSixths))
            }
            candidates.append(swipeLeft)
        case .right:
            if screenMove.enabled {
                candidates.append(WindowGestureBinding(modifier: screenMove.modifier, action: .moveScreenRight))
            }
            if spaceMove.enabled {
                candidates.append(WindowGestureBinding(modifier: spaceMove.modifier, action: .moveSpaceRight))
            }
            if thirds.enabled {
                candidates.append(WindowGestureBinding(modifier: thirds.modifier, action: .rightThird))
            }
            if sixths.enabled {
                candidates.append(WindowGestureBinding(modifier: sixths.modifier, action: .rightTwoSixths))
            }
            candidates.append(swipeRight)
        case .topLeft:
            if sixths.enabled {
                candidates.append(WindowGestureBinding(modifier: sixths.modifier, action: .topLeftSixth))
            }
            if quarters.enabled {
                candidates.append(WindowGestureBinding(modifier: quarters.modifier, action: .topLeft))
            }
        case .topRight:
            if sixths.enabled {
                candidates.append(WindowGestureBinding(modifier: sixths.modifier, action: .topRightSixth))
            }
            if quarters.enabled {
                candidates.append(WindowGestureBinding(modifier: quarters.modifier, action: .topRight))
            }
        case .bottomLeft:
            if sixths.enabled {
                candidates.append(WindowGestureBinding(modifier: sixths.modifier, action: .bottomLeftSixth))
            }
            if quarters.enabled {
                candidates.append(WindowGestureBinding(modifier: quarters.modifier, action: .bottomLeft))
            }
        case .bottomRight:
            if sixths.enabled {
                candidates.append(WindowGestureBinding(modifier: sixths.modifier, action: .bottomRightSixth))
            }
            if quarters.enabled {
                candidates.append(WindowGestureBinding(modifier: quarters.modifier, action: .bottomRight))
            }
        case .pinchIn:
            candidates = [pinchIn]
        case .pinchInTwice:
            candidates = [pinchInTwice]
        case .pinchOut:
            candidates = [pinchOut]
        }
        return candidates
    }

    func resolveBinding(
        for gesture: WindowGesture,
        heldModifiers: GestureModifierMask
    ) -> ResolvedWindowGesture {
        let candidates = bindingCandidates(for: gesture)

        // Pass 1: exact single-modifier match.
        for b in candidates where b.enabled && b.action != .none && !b.modifier.isEmpty {
            if heldModifiers.contains(b.modifier) {
                return ResolvedWindowGesture(action: b.action, almostMaxPercent: b.almostMaxPercent)
            }
        }
        // Pass 2: unmodified binding.
        for b in candidates where b.enabled && b.action != .none && b.modifier.isEmpty {
            return ResolvedWindowGesture(action: b.action, almostMaxPercent: b.almostMaxPercent)
        }
        return .none
    }

    /// Resolves a gesture performed over a running app's Dock icon using the user's configured
    /// bindings and modifiers, restricted to Dock-compatible actions (Quit, Hide, Minimize, Close, Full Screen).
    func resolveDockBinding(
        for gesture: WindowGesture,
        heldModifiers: GestureModifierMask
    ) -> ResolvedWindowGesture {
        let candidates = bindingCandidates(for: gesture).compactMap { binding -> WindowGestureBinding? in
            guard binding.enabled, let mapped = binding.action.dockAction else { return nil }
            var adjusted = binding
            adjusted.action = mapped
            return adjusted
        }

        // Pass 1: exact single-modifier match.
        for b in candidates where !b.modifier.isEmpty {
            if heldModifiers.contains(b.modifier) {
                return ResolvedWindowGesture(action: b.action, almostMaxPercent: b.almostMaxPercent)
            }
        }
        // Pass 2: unmodified binding.
        for b in candidates where b.modifier.isEmpty {
            return ResolvedWindowGesture(action: b.action, almostMaxPercent: b.almostMaxPercent)
        }
        return .none
    }

    func resolveAction(for gesture: WindowGesture, heldModifiers: GestureModifierMask) -> WindowGestureAction {
        resolveBinding(for: gesture, heldModifiers: heldModifiers).action
    }

    func resolveDockAction(for gesture: WindowGesture, heldModifiers: GestureModifierMask) -> WindowGestureAction {
        resolveDockBinding(for: gesture, heldModifiers: heldModifiers).action
    }
}

/// Snapshot of a running application used for pure, testable Dock-icon matching.
struct DockAppCandidate: Equatable, Sendable {
    var pid: pid_t
    var bundleURLPath: String?
    var resolvedBundleURLPath: String?
    var bundleIdentifier: String?
    var localizedName: String?
    var isRegularApp: Bool
}

/// Pure matcher mapping an `AXApplicationDockItem`'s URL / bundle ID / title to a running app PID.
enum DockAppMatcher {
    private static func normalizedPath(_ raw: String?) -> String? {
        guard var s = raw, !s.isEmpty else { return nil }
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private static func preferredMatch(
        in candidates: [DockAppCandidate],
        where predicate: (DockAppCandidate) -> Bool
    ) -> pid_t? {
        var fallback: pid_t?
        for c in candidates where predicate(c) {
            if c.isRegularApp { return c.pid }
            if fallback == nil { fallback = c.pid }
        }
        return fallback
    }

    static func matchPID(
        itemURLPath: String?,
        resolvedItemURLPath: String?,
        itemBundleIdentifier: String?,
        itemTitle: String?,
        candidates: [DockAppCandidate]
    ) -> pid_t? {
        if let targetPath = normalizedPath(itemURLPath),
            let pid = preferredMatch(in: candidates, where: { normalizedPath($0.bundleURLPath) == targetPath })
        {
            return pid
        }
        if let resolvedPath = normalizedPath(resolvedItemURLPath),
            let pid = preferredMatch(in: candidates, where: {
                normalizedPath($0.resolvedBundleURLPath) == resolvedPath
                    || normalizedPath($0.bundleURLPath) == resolvedPath
            })
        {
            return pid
        }
        if let bid = itemBundleIdentifier, !bid.isEmpty,
            let pid = preferredMatch(in: candidates, where: { $0.bundleIdentifier == bid })
        {
            return pid
        }
        if let title = itemTitle, !title.isEmpty,
            let pid = preferredMatch(in: candidates, where: { $0.localizedName == title })
        {
            return pid
        }
        return nil
    }
}

/// Pure geometry math for window snap placements (in CG top-left screen coordinates).
enum WindowSnapGeometry {
    static func targetFrame(
        for action: WindowGestureAction,
        currentFrame: CGRect,
        visibleFrame: CGRect,
        almostMaxPercent: Int = 90
    ) -> CGRect? {
        if let span = WindowGridSpan.initial(for: action) {
            return span.frame(in: visibleFrame)
        }

        let x = visibleFrame.minX
        let y = visibleFrame.minY
        let w = visibleFrame.width
        let h = visibleFrame.height
        let halfW = (w * 0.5).rounded()
        let halfH = (h * 0.5).rounded()

        switch action {
        case .maximize:
            return visibleFrame
        case .almostMaximize:
            let ratio = CGFloat(max(50, min(98, almostMaxPercent))) / 100.0
            let rw = (w * ratio).rounded()
            let rh = (h * ratio).rounded()
            return CGRect(
                x: (x + (w - rw) * 0.5).rounded(),
                y: (y + (h - rh) * 0.5).rounded(),
                width: rw,
                height: rh
            )
        case .leftHalf:
            return CGRect(x: x, y: y, width: halfW, height: h)
        case .rightHalf:
            return CGRect(x: x + w - halfW, y: y, width: halfW, height: h)
        case .topHalf:
            return CGRect(x: x, y: y, width: w, height: halfH)
        case .bottomHalf:
            return CGRect(x: x, y: y + h - halfH, width: w, height: halfH)
        case .topLeft:
            return CGRect(x: x, y: y, width: halfW, height: halfH)
        case .topRight:
            return CGRect(x: x + w - halfW, y: y, width: halfW, height: halfH)
        case .bottomLeft:
            return CGRect(x: x, y: y + h - halfH, width: halfW, height: halfH)
        case .bottomRight:
            return CGRect(x: x + w - halfW, y: y + h - halfH, width: halfW, height: halfH)
        case .center:
            let cw = min(currentFrame.width, w)
            let ch = min(currentFrame.height, h)
            return CGRect(
                x: (x + (w - cw) * 0.5).rounded(),
                y: (y + (h - ch) * 0.5).rounded(),
                width: cw,
                height: ch
            )
        default:
            return nil
        }
    }

    static func frameOnOtherDisplay(
        currentFrame: CGRect,
        sourceVisible: CGRect,
        destVisible: CGRect,
        preserveSize: Bool = false
    ) -> CGRect {
        let newW: CGFloat
        let newH: CGFloat
        if preserveSize {
            newW = min(destVisible.width, currentFrame.width)
            newH = min(destVisible.height, currentFrame.height)
        } else {
            let scaleX = destVisible.width / max(1, sourceVisible.width)
            let scaleY = destVisible.height / max(1, sourceVisible.height)
            newW = min(destVisible.width, (currentFrame.width * scaleX).rounded())
            newH = min(destVisible.height, (currentFrame.height * scaleY).rounded())
        }
        let relX = (currentFrame.minX - sourceVisible.minX) / max(1, sourceVisible.width)
        let relY = (currentFrame.minY - sourceVisible.minY) / max(1, sourceVisible.height)
        var newX = (destVisible.minX + relX * destVisible.width).rounded()
        var newY = (destVisible.minY + relY * destVisible.height).rounded()
        newX = max(destVisible.minX, min(newX, destVisible.maxX - newW))
        newY = max(destVisible.minY, min(newY, destVisible.maxY - newH))
        return CGRect(x: newX, y: newY, width: newW, height: newH)
    }

    static func adjacentDisplay(
        from source: CGRect,
        in screens: [CGRect],
        direction: WindowGestureAction
    ) -> CGRect? {
        let others = screens.filter { $0 != source }
        guard !others.isEmpty else { return nil }

        let directional: [CGRect]
        switch direction {
        case .moveScreenLeft:
            directional = others.filter { $0.midX < source.midX - 10 }
        case .moveScreenRight:
            directional = others.filter { $0.midX > source.midX + 10 }
        case .moveScreenUp:
            directional = others.filter { $0.midY < source.midY - 10 }
        case .moveScreenDown:
            directional = others.filter { $0.midY > source.midY + 10 }
        default:
            directional = []
        }

        if let nearest = directional.min(by: {
            hypot($0.midX - source.midX, $0.midY - source.midY)
                < hypot($1.midX - source.midX, $1.midY - source.midY)
        }) {
            return nearest
        }
        if screens.count == 2 {
            return others[0]
        }
        return nil
    }
}

/// Pure classifier mapping normalized 2-finger deltas (`dx`, `dy`, `pinchRatio`) to a `WindowGesture`.
enum WindowGestureClassifier {
    /// Checks that both fingers moved coherently in the swipe direction (rejects 1-finger rolls,
    /// uneven double-tap landings, and opposing pinch drift at high sensitivity).
    static func isCoherentTwoFingerSwipe(
        dx: Float,
        dy: Float,
        f0dx: Float,
        f0dy: Float,
        f1dx: Float,
        f1dy: Float,
        sensitivity: GestureSensitivity
    ) -> Bool {
        let dist = hypot(dx, dy)
        guard dist >= sensitivity.swipeThreshold else { return false }
        // Large deliberate travel always passes even if one finger lagged slightly
        if dist >= sensitivity.swipeThreshold * 1.8 { return true }
        let ux = dx / dist
        let uy = dy / dist
        let proj0 = f0dx * ux + f0dy * uy
        let proj1 = f1dx * ux + f1dy * uy
        return min(proj0, proj1) >= dist * 0.35
    }

    /// MacBook trackpads are ~1.55× wider than tall; scaling normalized `dy` by `0.65` produces
    /// physically isotropic millimeters so downward Minimize isn't 1.54× over-sensitive and
    /// diagonal Quarters land cleanly at true 45° physical angles.
    static let verticalAspectScale: Float = 0.65

    static func classify(
        dx: Float,
        dy: Float,
        pinchRatio: Float,
        pinchDelta: Float? = nil,
        sensitivity: GestureSensitivity = .normal
    ) -> WindowGesture? {
        let deltaOK = pinchDelta.map { abs($0) >= sensitivity.minPinchDelta } ?? true
        if deltaOK && pinchRatio > 0 && pinchRatio <= sensitivity.pinchInThreshold {
            return .pinchIn
        }
        if deltaOK && pinchRatio >= sensitivity.pinchOutThreshold {
            return .pinchOut
        }
        let py = dy * verticalAspectScale
        let dist = hypot(dx, py)
        guard dist >= sensitivity.swipeThreshold else { return nil }
        let deg = atan2(py, dx) * 180 / .pi
        switch deg {
        case -18..<18: return .right
        case 18..<73: return .topRight
        case 73..<107: return .up
        case 107..<162: return .topLeft
        case -73 ..< -18: return .bottomRight
        case -107 ..< -73: return .down
        case -162 ..< -107: return .bottomLeft
        default: return .left
        }
    }
}

/// Unified directional steering for active 2-finger titlebar swipes.
///
/// Solves two classic multi-stage gesture issues cleanly with pure geometry:
/// 1. **Cardinal → Adjacent Diagonal glide:** If an initial diagonal swipe slightly overshoots
///    into a cardinal (e.g. `down` instead of `bottomRight`), nudging toward the corner uses
///    the cumulative vector from touchdown to upgrade smoothly into `bottomRight` instead of
///    ping-ponging `down ↔ right`.
/// 2. **Unrestricted Quarter escape:** Quarters are never trapped in a closed 2×2 box —
///    coasting along the active corner advances the pivot with zero deadzone, so steering
///    straight right (`right`), straight up (`up`), straight down (`down`), straight left (`left`),
///    or toward any other corner transitions immediately in a single short flick.
enum WindowGestureSteering {
    static func adjacentDiagonals(for cardinal: WindowGesture) -> (WindowGesture, WindowGesture)? {
        switch cardinal {
        case .up: return (.topLeft, .topRight)
        case .down: return (.bottomLeft, .bottomRight)
        case .left: return (.topLeft, .bottomLeft)
        case .right: return (.topRight, .bottomRight)
        default: return nil
        }
    }

    /// Advances `(pivotCX, pivotCY)` while fingers naturally coast further in the *active*
    /// gesture's direction so follow-through never misfires and reversing has zero deadzone lag.
    static func advancePivotForCoasting(
        activeGesture: WindowGesture,
        cx: Float,
        cy: Float,
        pivotCX: inout Float,
        pivotCY: inout Float
    ) {
        let dx = cx - pivotCX
        let dy = cy - pivotCY
        switch activeGesture {
        case .left:
            if dx < 0 { pivotCX = cx }
        case .right:
            if dx > 0 { pivotCX = cx }
        case .up:
            if dy > 0 { pivotCY = cy }
        case .down:
            if dy < 0 { pivotCY = cy }
        case .topRight:
            if dx > 0 && dy > 0 {
                let deg = atan2(dy * WindowGestureClassifier.verticalAspectScale, dx) * 180 / .pi
                if deg >= 18 && deg < 73 { pivotCX = cx; pivotCY = cy }
            }
        case .topLeft:
            if dx < 0 && dy > 0 {
                let deg = atan2(dy * WindowGestureClassifier.verticalAspectScale, dx) * 180 / .pi
                if deg >= 107 && deg < 162 { pivotCX = cx; pivotCY = cy }
            }
        case .bottomRight:
            if dx > 0 && dy < 0 {
                let deg = atan2(dy * WindowGestureClassifier.verticalAspectScale, dx) * 180 / .pi
                if deg >= -73 && deg < -18 { pivotCX = cx; pivotCY = cy }
            }
        case .bottomLeft:
            if dx < 0 && dy < 0 {
                let deg = atan2(dy * WindowGestureClassifier.verticalAspectScale, dx) * 180 / .pi
                if deg >= -162 && deg < -107 { pivotCX = cx; pivotCY = cy }
            }
        default:
            break
        }
    }

    /// Evaluates an active swipe frame to determine whether the user is smoothly upgrading a
    /// cardinal into an adjacent diagonal or redirecting to any other gesture.
    /// Returns the preferred candidate gesture (or `nil` to stay on `activeGesture`).
    static func steer(
        activeGesture: WindowGesture,
        rawDX: Float,
        rawDY: Float,
        pivotDX: Float,
        pivotDY: Float,
        pinchRatio: Float,
        pinchDelta: Float,
        sensitivity: GestureSensitivity,
        canResolve: (WindowGesture) -> Bool
    ) -> WindowGesture? {
        // 1. Cardinal → Adjacent Diagonal upgrade using cumulative vector from touchdown
        //    so slightly off-angle corner swipes glide cleanly into the corner without ping-ponging.
        if let (adjA, adjB) = adjacentDiagonals(for: activeGesture) {
            let perpMove: Float = switch activeGesture {
            case .up, .down: abs(pivotDX)
            case .left, .right: abs(pivotDY * WindowGestureClassifier.verticalAspectScale)
            default: 0
            }
            if perpMove >= sensitivity.swipeThreshold * 0.45,
                let cumulative = WindowGestureClassifier.classify(
                    dx: rawDX, dy: rawDY, pinchRatio: 1.0, pinchDelta: 0, sensitivity: sensitivity),
                (cumulative == adjA || cumulative == adjB),
                canResolve(cumulative)
            {
                return cumulative
            }
        }

        // 2. General pivot-based redirect (works seamlessly from BOTH cardinals and quarters!)
        guard let candidate = WindowGestureClassifier.classify(
            dx: pivotDX,
            dy: pivotDY,
            pinchRatio: pinchRatio,
            pinchDelta: pinchDelta,
            sensitivity: sensitivity
        ) else {
            return nil
        }

        if candidate == activeGesture {
            return activeGesture
        }
        return candidate
    }
}

/// Snapshot stored whenever Bespoke snaps a window on its current display.
/// Tracking both `preSnapFrame` and `snappedFrame` lets Restore automatically reset if the user
/// manually moves/resizes the window (e.g. via 3-finger drag) or moves it to another display.
struct SavedWindowFrameRecord: Equatable, Sendable {
    var preSnapFrame: CGRect
    var snappedFrame: CGRect
}

/// Resolves two-stage Restore → Center behavior on 2-finger double-tap.
enum WindowRestoreTarget {
    static func resolve(
        savedRecord: SavedWindowFrameRecord?,
        currentFrame: CGRect,
        visibleFrame: CGRect
    ) -> (target: CGRect, consumedSaved: Bool, didRestore: Bool) {
        if let record = savedRecord {
            let saved = record.preSnapFrame
            let snapped = record.snappedFrame
            let sameDisplay = visibleFrame.intersects(saved)
            let stillAtSnapped =
                abs(snapped.origin.x - currentFrame.origin.x) <= 14
                && abs(snapped.origin.y - currentFrame.origin.y) <= 14
                && abs(snapped.width - currentFrame.width) <= 18
                && abs(snapped.height - currentFrame.height) <= 18
            let alreadyAtSaved =
                abs(saved.origin.x - currentFrame.origin.x) <= 6
                && abs(saved.origin.y - currentFrame.origin.y) <= 6
                && abs(saved.width - currentFrame.width) <= 8
                && abs(saved.height - currentFrame.height) <= 8

            if sameDisplay && stillAtSnapped && !alreadyAtSaved {
                return (saved, true, true)
            }
        }
        let centered = WindowSnapGeometry.targetFrame(
            for: .center, currentFrame: currentFrame, visibleFrame: visibleFrame
        ) ?? currentFrame
        return (centered, savedRecord != nil, false)
    }

    /// Backwards-compatible overload when no `snappedFrame` check is needed.
    static func resolve(
        savedFrame: CGRect?,
        currentFrame: CGRect,
        visibleFrame: CGRect
    ) -> (target: CGRect, consumedSaved: Bool) {
        let rec = savedFrame.map { SavedWindowFrameRecord(preSnapFrame: $0, snappedFrame: currentFrame) }
        let out = resolve(savedRecord: rec, currentFrame: currentFrame, visibleFrame: visibleFrame)
        return (out.target, out.consumedSaved)
    }
}

/// Detects clean two-finger double-taps on a window titlebar without misfiring on swipes or pinches.
final class GestureDoubleTapDetector: @unchecked Sendable {
    static let maxTapDuration: Double = 0.28
    static let maxTapMove: Float = 0.042
    static let minTapPinch: Float = 0.85
    static let maxTapPinch: Float = 1.15
    static let maxInterTapGap: Double = 0.42

    private var lastTapWindowID: CGWindowID = 0
    private var lastTapLiftTime: Double = 0

    func reset() {
        lastTapWindowID = 0
        lastTapLiftTime = 0
    }

    func noteTapCompleted(
        windowID: CGWindowID,
        duration: Double,
        maxMove: Float,
        minPinch: Float,
        maxPinch: Float,
        liftTimestamp: Double
    ) -> Bool {
        let isCleanTap =
            duration >= 0
            && duration <= Self.maxTapDuration
            && maxMove <= Self.maxTapMove
            && minPinch >= Self.minTapPinch
            && maxPinch <= Self.maxTapPinch
        guard isCleanTap else {
            reset()
            return false
        }

        let gap = liftTimestamp - lastTapLiftTime
        if windowID != 0, windowID == lastTapWindowID, gap > 0, gap <= Self.maxInterTapGap {
            reset()
            return true
        }
        lastTapWindowID = windowID
        lastTapLiftTime = liftTimestamp
        return false
    }
}

/// Pure helpers for macOS Mission Control Spaces navigation (symbolic hotkeys `79`/`81` + desktop space checks).
enum WindowSpaceHelper {
    struct SpaceShortcut: Equatable, Sendable {
        var keyCode: CGKeyCode
        var flags: CGEventFlags
    }

    struct ManagedSpaceEntry: Equatable, Sendable {
        var id: Int
        var type: Int // 0 = regular desktop Space, 4 = fullscreen Space
    }

    /// Parses a single entry from `com.apple.symbolichotkeys` (`AppleSymbolicHotKeys["79"]` or `["81"]`).
    /// Returns `nil` if the entry is explicitly disabled or malformed.
    static func parseSymbolicHotKey(entry: [String: Any]) -> SpaceShortcut? {
        if let enabled = entry["enabled"] as? Bool, !enabled { return nil }
        if let enabledNum = entry["enabled"] as? Int, enabledNum == 0 { return nil }
        guard
            let value = entry["value"] as? [String: Any],
            let params = value["parameters"] as? [Any],
            params.count >= 3,
            let keyCodeInt = (params[1] as? NSNumber)?.intValue,
            let rawMods = (params[2] as? NSNumber)?.uint64Value,
            keyCodeInt >= 0, keyCodeInt < 65535
        else { return nil }

        var flags: CGEventFlags = []
        if (rawMods & 0x0002_0000) != 0 { flags.insert(.maskShift) }
        if (rawMods & 0x0004_0000) != 0 { flags.insert(.maskControl) }
        if (rawMods & 0x0008_0000) != 0 { flags.insert(.maskAlternate) }
        if (rawMods & 0x0010_0000) != 0 { flags.insert(.maskCommand) }
        if (rawMods & 0x0080_0000) != 0 { flags.insert(.maskSecondaryFn) }
        if (123...126).contains(keyCodeInt) { flags.insert(.maskNumericPad) }
        return SpaceShortcut(keyCode: CGKeyCode(keyCodeInt), flags: flags)
    }

    /// Returns whether another regular desktop Space (`type == 0`) exists on the requested side of `currentID`.
    static func hasAdjacentDesktopSpace(
        spaces: [ManagedSpaceEntry],
        currentID: Int,
        movingRight: Bool
    ) -> Bool {
        guard let idx = spaces.firstIndex(where: { $0.id == currentID }) else { return true }
        if movingRight {
            guard idx + 1 < spaces.count else { return false }
            return spaces[(idx + 1)...].contains { $0.type == 0 }
        } else {
            guard idx > 0 else { return false }
            return spaces[..<idx].contains { $0.type == 0 }
        }
    }

    /// Picks a safe titlebar grab point (avoiding macOS traffic lights on the left and window right edge).
    static func titlebarGrabPoint(windowFrame: CGRect, cursor: CGPoint) -> CGPoint {
        let minSafeX = windowFrame.minX + min(82, windowFrame.width * 0.35)
        let maxSafeX = windowFrame.maxX - min(28, windowFrame.width * 0.15)
        let safeYMin = windowFrame.minY + 6
        let safeYMax = windowFrame.minY + 26

        if cursor.x >= minSafeX, cursor.x <= maxSafeX, cursor.y >= safeYMin, cursor.y <= safeYMax {
            return cursor
        }
        let fallbackX = max(minSafeX, min(maxSafeX, windowFrame.midX))
        let fallbackY = windowFrame.minY + 13
        return CGPoint(x: fallbackX.rounded(), y: fallbackY.rounded())
    }
}

/// Pure hit-testing guard so titlebar window gestures never steal two-finger swipes from
/// macOS Notification banners, Control Center, Spotlight, menus, popovers, or floating panels
/// while still passing cleanly through click-through notch/HUD overlays.
enum WindowTitlebarHitPolicy {
    static let systemChromeOwners: Set<String> = [
        "Dock", "Window Server", "WindowManager",
        "Control Center", "Control Centre", "ControlCenter",
        "Notification Center", "Notification Centre", "NotificationCenter",
        "UserNotificationCenter", "SystemUIServer",
        "Spotlight", "Text Input Menu", "Control Strip",
    ]

    static let notificationOwners: Set<String> = [
        "Notification Center", "Notification Centre", "NotificationCenter",
        "UserNotificationCenter",
    ]

    static func isSystemChromeOwner(_ owner: String?) -> Bool {
        guard let owner else { return false }
        return systemChromeOwners.contains(owner)
    }

    /// Catches compact floating Notification Center banners in `CGWindowList` even during
    /// slide-in/out animations, while ignoring tall/full-screen transparent host containers
    /// (which are instead resolved pixel-accurately by `AXUIElementCopyElementAtPosition`).
    static func isBlockingNotificationOverlay(
        layer: Int,
        alpha: Double,
        owner: String?,
        bounds: CGRect,
        cursor: CGPoint
    ) -> Bool {
        guard layer > 0, alpha >= 0.05, let owner, notificationOwners.contains(owner) else {
            return false
        }
        guard bounds.width >= 40, bounds.height >= 24,
            bounds.width <= 560, bounds.height <= 460
        else {
            return false
        }
        return bounds.contains(cursor)
    }

    /// Returns true when the topmost interactive Accessibility element at the cursor belongs
    /// to another process (e.g. Notification Center, Control Center, Spotlight, PiP, popovers),
    /// an open menu/popover, or a different window of the same app covering the candidate titlebar.
    static func isObscuredByInteractiveHit(
        candidatePID: pid_t,
        candidateWindowID: CGWindowID,
        hitPID: pid_t?,
        hitWindowID: CGWindowID?,
        hitIsMenuOrPopover: Bool
    ) -> Bool {
        if let hitPID, hitPID != candidatePID {
            return true
        }
        if hitIsMenuOrPopover {
            return true
        }
        if candidateWindowID != 0, let hitWindowID, hitWindowID != 0,
            hitWindowID != candidateWindowID
        {
            return true
        }
        return false
    }
}

/// Pure helpers for detecting Mission Control / App Exposé and resolving hovered window
/// thumbnails across both macOS 27+ (`WindowManager`) and macOS 26 (`Dock`).
enum MissionControlHitPolicy {
    static let ignoredBundleIDs: Set<String> = [
        "com.apple.WindowManager",
        "com.apple.dock",
        "com.apple.loginwindow",
    ]

    /// Detects active Mission Control / App Exposé overlay windows in `CGWindowList`.
    static func isMissionControlOverlayWindow(
        owner: String?,
        name: String?,
        layer: Int,
        alpha: Double,
        bounds: CGRect
    ) -> Bool {
        guard layer > 0, alpha >= 0.05, let owner else { return false }
        if owner == "WindowManager" {
            if let name,
                name.hasPrefix("MissionControl")
                    || name.contains("Mission Control")
                    || name.contains("Expose")
            {
                return true
            }
            if bounds.width >= 500 && bounds.height >= 350 {
                return true
            }
        }
        if owner == "Dock" {
            // Normal Dock strip is thin; Mission Control overview canvas covers most of the display.
            if bounds.width >= 600 && bounds.height >= 400 {
                return true
            }
        }
        return false
    }

    /// Returns true for Mission Control Spaces bar / Add Space controls that should be skipped
    /// when hit-testing window thumbnails.
    static func isSpacesBarElement(identifier: String?, roleDescription: String?) -> Bool {
        if let id = identifier?.lowercased() {
            if id.hasPrefix("mc.spaces")
                || id.contains("spacesbar")
                || id.contains("spaceslist")
                || id.contains("addspace")
                || id.hasPrefix("mc.space.")
            {
                return true
            }
        }
        if let desc = roleDescription?.lowercased() {
            if desc.contains("spaces bar") || desc == "space" {
                return true
            }
        }
        return false
    }

    /// Extracts an application bundle identifier from macOS 27+ Mission Control thumbnail
    /// `AXIdentifier` values such as `"com.apple.Safari.space.3"` or `"com.t3tools.t3code.space.1"`.
    static func parseBundleID(fromIdentifier identifier: String?) -> String? {
        guard let raw = identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        let lower = raw.lowercased()
        if lower.hasPrefix("mc.") { return nil }
        if let range = raw.range(of: ".space.", options: .backwards) {
            let prefix = String(raw[..<range.lowerBound])
            guard prefix.contains("."), !ignoredBundleIDs.contains(prefix) else { return nil }
            return prefix
        }
        // Fallback: plain reverse-DNS bundle identifier (at least two dot-separated components)
        if raw.contains("."), !raw.contains(" "), !ignoredBundleIDs.contains(raw) {
            return raw
        }
        return nil
    }

    /// Matches a running application PID from Mission Control thumbnail metadata.
    static func matchRunningAppPID(
        bundleID: String?,
        title: String?,
        description: String?,
        candidates: [DockAppCandidate]
    ) -> pid_t? {
        let filtered = candidates.filter { cand in
            guard let bid = cand.bundleIdentifier else { return true }
            return !ignoredBundleIDs.contains(bid)
        }
        if let bid = bundleID, !bid.isEmpty {
            if let match = filtered.first(where: { $0.bundleIdentifier == bid && $0.isRegularApp })
                ?? filtered.first(where: { $0.bundleIdentifier == bid })
            {
                return match.pid
            }
        }
        for label in [description, title] {
            guard let text = label?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
            else { continue }
            if let match = filtered.first(where: { $0.localizedName == text && $0.isRegularApp })
                ?? filtered.first(where: { $0.localizedName == text })
            {
                return match.pid
            }
        }
        return nil
    }
}
