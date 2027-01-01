import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// A shortcut in Carbon's encoding, which is also the on-disk shape.
struct KeyShortcut: Hashable, Sendable {
    let carbonKeyCode: Int
    let carbonModifiers: Int

    init(carbonKeyCode: Int, carbonModifiers: Int) {
        self.carbonKeyCode = carbonKeyCode
        // Mask to the four real modifiers, so device bits can't throw equality off.
        self.carbonModifiers = carbonModifiers & Self.allModifiers
    }

    /// Captures from a key-down, or nil: one of ⌘⌥⌃ is required, bar function keys.
    init?(keyCode: Int, modifierFlags: NSEvent.ModifierFlags) {
        let flags = modifierFlags.intersection([.command, .option, .control, .shift])
        let hasCommandingModifier = !flags.isDisjoint(with: [.command, .option, .control])
        guard hasCommandingModifier || Self.isFunctionKey(keyCode) else { return nil }
        self.init(carbonKeyCode: keyCode, carbonModifiers: Self.carbonModifiers(from: flags))
    }

    /// Apple MacBook special function-row keys (F3–F6), recognized whether captured as raw
    /// macOS special virtual keycodes (when `hidutil` is suspended) or as Bespoke's F16–F20 aliases.
    enum FunctionRowKeycap: Sendable {
        case missionControl
        case spotlight
        case dictation
        case doNotDisturb

        var accessibleName: String {
            switch self {
            case .missionControl: "Mission Control"
            case .spotlight: "Spotlight"
            case .dictation: "Dictation"
            case .doNotDisturb: "Do Not Disturb"
            }
        }
    }

    static let missionControlRawKeyCode = 160
    static let dictationRawKeyCode = 176
    static let spotlightRawKeyCode = 177
    static let doNotDisturbRawKeyCode = 178

    /// Maps standard F3–F6 keycodes, raw macOS special keycodes, and Bespoke's HID alias
    /// keycodes to the physical MacBook function-row keycap they represent.
    static func functionRowKeycap(for keyCode: Int) -> FunctionRowKeycap? {
        switch keyCode {
        case Int(kVK_F3), missionControlRawKeyCode, Int(kVK_F16): .missionControl
        case Int(kVK_F4), spotlightRawKeyCode, Int(kVK_F19): .spotlight
        case Int(kVK_F5), dictationRawKeyCode, Int(kVK_F20): .dictation
        case Int(kVK_F6), doNotDisturbRawKeyCode, Int(kVK_F17): .doNotDisturb
        default: nil
        }
    }

    /// True when two keycodes represent the same physical key (e.g. raw Mission Control `160`
    /// captured while `hidutil` is suspended vs `kVK_F16` delivered while F3 is remapped).
    static func areEquivalentKeyCodes(_ lhs: Int, _ rhs: Int) -> Bool {
        if lhs == rhs { return true }
        if let a = functionRowKeycap(for: lhs), let b = functionRowKeycap(for: rhs) {
            return a == b
        }
        return false
    }

    /// Display string in canonical order (⌃⌥⇧⌘), with the key glyph last.
    @MainActor var displayString: String {
        (Self.modifierSymbols(from: modifierFlags) + [keyGlyph]).joined()
    }

    /// Rich display string using a tactile MacBook keycap attachment for F3–F6 special keys.
    @MainActor func displayAttributedString(
        font: NSFont,
        color: NSColor,
        appearance: NSAppearance? = nil
    ) -> NSAttributedString {
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        guard let keycap = Self.functionRowKeycap(for: carbonKeyCode) else {
            return NSAttributedString(string: displayString, attributes: baseAttrs)
        }
        let resolvedColor: NSColor
        if let appearance {
            var concrete = color
            appearance.performAsCurrentDrawingAppearance {
                concrete = color.usingColorSpace(.sRGB) ?? color
            }
            resolvedColor = concrete
        } else {
            resolvedColor = color.usingColorSpace(.sRGB) ?? color
        }
        let result = NSMutableAttributedString()
        let mods = Self.modifierSymbols(from: modifierFlags).joined()
        if !mods.isEmpty {
            result.append(NSAttributedString(string: mods + "\u{2009}", attributes: baseAttrs))
        }
        let attachment = NSTextAttachment()
        let image = Self.keycapImage(for: keycap, tintColor: resolvedColor)
        attachment.image = image
        attachment.bounds = NSRect(
            x: 0,
            y: -3.0,
            width: image.size.width,
            height: image.size.height
        )
        result.append(NSAttributedString(attachment: attachment))
        return result
    }

    var modifierFlags: NSEvent.ModifierFlags { Self.modifierFlags(from: carbonModifiers) }

    var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if modifierFlags.contains(.control) { flags.insert(.maskControl) }
        if modifierFlags.contains(.option) { flags.insert(.maskAlternate) }
        if modifierFlags.contains(.shift) { flags.insert(.maskShift) }
        if modifierFlags.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    /// Types this chord as HID events using a private event source so physically
    /// held modifiers cannot pollute the synthesized shortcut.
    func postSynthesized(tag: Int64) {
        let source = CGEventSource(stateID: .privateState)
        let code = CGKeyCode(carbonKeyCode)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { return }
        let flags = cgEventFlags
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: tag)
        up.setIntegerValueField(.eventSourceUserData, value: tag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    static func modifierFlags(from carbonModifiers: Int) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & controlKey != 0 { flags.insert(.control) }
        if carbonModifiers & optionKey != 0 { flags.insert(.option) }
        if carbonModifiers & shiftKey != 0 { flags.insert(.shift) }
        if carbonModifiers & cmdKey != 0 { flags.insert(.command) }
        return flags
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> Int {
        var carbon = 0
        if flags.contains(.control) { carbon |= controlKey }
        if flags.contains(.option) { carbon |= optionKey }
        if flags.contains(.shift) { carbon |= shiftKey }
        if flags.contains(.command) { carbon |= cmdKey }
        return carbon
    }

    /// Modifier symbols in the fixed ⌃⌥⇧⌘ order every macOS surface uses.
    static func modifierSymbols(from flags: NSEvent.ModifierFlags) -> [String] {
        var symbols: [String] = []
        if flags.contains(.control) { symbols.append("⌃") }
        if flags.contains(.option) { symbols.append("⌥") }
        if flags.contains(.shift) { symbols.append("⇧") }
        if flags.contains(.command) { symbols.append("⌘") }
        return symbols
    }

    static func isFunctionKey(_ keyCode: Int) -> Bool {
        functionKeyNames[keyCode] != nil || functionRowKeycap(for: keyCode) != nil
    }

    private static let allModifiers = cmdKey | optionKey | controlKey | shiftKey

    // MARK: - Key glyph

    /// A fixed table for keys with no character, else translated through the current layout.
    @MainActor private var keyGlyph: String {
        if let keycap = Self.functionRowKeycap(for: carbonKeyCode) {
            return keycap.accessibleName
        }
        if let special = Self.specialKeyGlyphs[carbonKeyCode] { return special }
        if let name = Self.functionKeyNames[carbonKeyCode] { return name }
        return Self.layoutCharacter(for: carbonKeyCode)?.uppercased() ?? "?"
    }

    private static let specialKeyGlyphs: [Int: String] = [
        kVK_Return: "↵", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "Space",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Help: "?⃝"
    ]

    private static let functionKeyNames: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]

    /// Draws a crisp MacBook-style rounded keycap containing the physical F3–F6 symbol.
    @MainActor private static func keycapImage(
        for keycap: FunctionRowKeycap,
        tintColor: NSColor
    ) -> NSImage {
        let size = NSSize(width: 23, height: 16)
        let borderWidth: CGFloat = 0.75
        let img = NSImage(size: size, flipped: false) { rect in
            let inset = borderWidth * 0.5 + 0.25
            let capRect = rect.insetBy(dx: inset, dy: inset)
            let capPath = NSBezierPath(roundedRect: capRect, xRadius: 3.5, yRadius: 3.5)

            tintColor.withAlphaComponent(0.08).setFill()
            capPath.fill()

            tintColor.withAlphaComponent(0.42).setStroke()
            capPath.lineWidth = borderWidth
            capPath.stroke()

            switch keycap {
            case .missionControl:
                // Iconic Apple F3 three-window Mission Control cluster, centered symmetrically.
                tintColor.setStroke()
                let strokeW: CGFloat = 0.85
                let w = rect.width
                let h = rect.height
                let topLeft = NSBezierPath(
                    roundedRect: NSRect(x: w * 0.20, y: h * 0.49, width: w * 0.28, height: h * 0.29),
                    xRadius: 0.9, yRadius: 0.9)
                topLeft.lineWidth = strokeW
                topLeft.stroke()

                let topRight = NSBezierPath(
                    roundedRect: NSRect(x: w * 0.54, y: h * 0.54, width: w * 0.24, height: h * 0.24),
                    xRadius: 0.9, yRadius: 0.9)
                topRight.lineWidth = strokeW
                topRight.stroke()

                let bottom = NSBezierPath(
                    roundedRect: NSRect(x: w * 0.36, y: h * 0.22, width: w * 0.28, height: h * 0.19),
                    xRadius: 0.85, yRadius: 0.85)
                bottom.lineWidth = strokeW
                bottom.stroke()

            case .spotlight, .dictation, .doNotDisturb:
                let symbolName: String
                switch keycap {
                case .spotlight: symbolName = "magnifyingglass"
                case .dictation: symbolName = "mic"
                case .doNotDisturb: symbolName = "moon"
                case .missionControl: symbolName = "rectangle.3.group"
                }
                let cfg = NSImage.SymbolConfiguration(pointSize: 9.0, weight: .regular)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [tintColor]))
                if let sym = NSImage(
                    systemSymbolName: symbolName, accessibilityDescription: keycap.accessibleName
                )?.withSymbolConfiguration(cfg) {
                    // Compensate for SF Symbol font-metrics ascender bias by centering the
                    // visible inked bounds inside the keycap.
                    let s = sym.size
                    let opticalOffset = Self.opticalCenterOffset(of: sym)
                    let drawRect = NSRect(
                        x: (rect.width - s.width) * 0.5 + opticalOffset.x,
                        y: (rect.height - s.height) * 0.5 + opticalOffset.y,
                        width: s.width,
                        height: s.height
                    )
                    sym.draw(in: drawRect)
                }
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    /// Computes the `(dx, dy)` shift needed to center an SF Symbol's actual inked pixels
    /// inside its image rect (eliminating font ascender/descender bias).
    @MainActor private static func opticalCenterOffset(of image: NSImage) -> NSPoint {
        let scale = 4
        let pxW = max(1, Int(ceil(image.size.width)) * scale)
        let pxH = max(1, Int(ceil(image.size.height)) * scale)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pxW,
                pixelsHigh: pxH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ),
            let ctx = NSGraphicsContext(bitmapImageRep: rep)
        else { return .zero }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()

        var minX = pxW, maxX = -1, minY = pxH, maxY = -1
        for y in 0..<pxH {
            for x in 0..<pxW {
                var pixel: [Int] = [0, 0, 0, 0]
                rep.getPixel(&pixel, atX: x, y: y)
                if pixel[3] > 20 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return .zero }
        // `NSBitmapImageRep` pixel y=0 is top; AppKit non-flipped rect y=0 is bottom.
        let inkCenterX = CGFloat(minX + maxX + 1) * 0.5 / CGFloat(scale)
        let inkCenterYFromTop = CGFloat(minY + maxY + 1) * 0.5 / CGFloat(scale)
        let inkCenterY = image.size.height - inkCenterYFromTop
        return NSPoint(
            x: image.size.width * 0.5 - inkCenterX,
            y: image.size.height * 0.5 - inkCenterY
        )
    }

    // `TISGetInputSourceProperty` is only safe on the main thread.
    @MainActor private static func layoutCharacter(for keyCode: Int) -> String? {
        guard
            let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?
                .takeRetainedValue(),
            let layoutDataPointer = TISGetInputSourceProperty(
                source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }

        let layoutData = unsafeBitCast(layoutDataPointer, to: CFData.self)
        let keyLayout = unsafeBitCast(
            CFDataGetBytePtr(layoutData), to: UnsafePointer<UCKeyboardLayout>.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)

        let error = UCKeyTranslate(
            keyLayout,
            UInt16(keyCode),
            UInt16(kUCKeyActionDisplay),
            0,  // no modifiers: the glyph is the key's base character
            UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState,
            characters.count,
            &length,
            &characters
        )
        guard error == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }
}

// Decoding routes through the masking initializer.
extension KeyShortcut: Codable {
    private enum CodingKeys: String, CodingKey {
        case carbonKeyCode, carbonModifiers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            carbonKeyCode: try container.decode(Int.self, forKey: .carbonKeyCode),
            carbonModifiers: try container.decode(Int.self, forKey: .carbonModifiers)
        )
    }
}
