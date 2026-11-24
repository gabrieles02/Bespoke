import AppKit

enum BrightnessMediaKey: Equatable {
    case up
    case down
}

enum BrightnessKeyAction: Equatable {
    case passthrough
    case step(BrightnessMediaKey, fine: Bool)
}

/// Decode Mac brightness keys and compute DDC luminance steps. No I/O.
enum BrightnessKey {
    static let brightnessUpCode = 2
    static let brightnessDownCode = 3
    static let keyDownState = 0x0A
    /// `NX_SUBTYPE_AUX_CONTROL_BUTTONS` — brightness, volume, illumination.
    static let auxControlSubtype: Int16 = 8

    static func parseAuxControl(subtype: Int16, data1: Int) -> (
        key: BrightnessMediaKey, isDown: Bool
    )? {
        guard subtype == auxControlSubtype else { return nil }
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let keyState = (data1 & 0x0000_FF00) >> 8
        let key: BrightnessMediaKey
        switch keyCode {
        case brightnessUpCode: key = .up
        case brightnessDownCode: key = .down
        default: return nil
        }
        return (key, keyState == keyDownState)
    }

    /// Option alone opens Displays settings. Option+Shift is the fine step.
    static func action(
        key: BrightnessMediaKey?,
        keyIsDown: Bool,
        modifiers: NSEvent.ModifierFlags
    ) -> BrightnessKeyAction {
        guard let key, keyIsDown else { return .passthrough }
        let mods = modifiers.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.option) && !mods.contains(.shift) {
            return .passthrough
        }
        let fine = mods.contains(.option) && mods.contains(.shift)
        return .step(key, fine: fine)
    }
}

enum BrightnessStep {
    static func next(current: Int, maximum: Int, isUp: Bool, fine: Bool) -> Int {
        let ceiling = maximum > 0 ? maximum : 100
        let step = fine ? 1 : Swift.max(1, ceiling / 16)
        let raw = isUp ? current + step : current - step
        return Swift.min(ceiling, Swift.max(0, raw))
    }
}

enum ExternalBrightnessTarget {
    /// Built-in panel stays with macOS. External is ours only when the toggle
    /// is on and DDC is live.
    static func intercepts(isBuiltin: Bool, hasDDC: Bool, enabled: Bool) -> Bool {
        enabled && !isBuiltin && hasDDC
    }
}

/// DDC/CI VCP packets for Apple Silicon `IOAVService` I2C.
enum DDCPackets {
    static let luminance: UInt8 = 0x10
    static let chipAddress: UInt8 = 0x37
    static let dataAddress: UInt8 = 0x51
    static let writeHost: UInt8 = 0x6E

    static func checksum(initial: UInt8, bytes: ArraySlice<UInt8>) -> UInt8 {
        bytes.reduce(initial, ^)
    }

    static func write(command: UInt8, value: UInt16) -> [UInt8] {
        let hi = UInt8(value >> 8)
        let lo = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, command, hi, lo, 0]
        packet[5] = checksum(
            initial: writeHost ^ dataAddress, bytes: packet.dropLast())
        return packet
    }

    static func readRequest(command: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, command, 0]
        packet[3] = checksum(initial: writeHost, bytes: packet.dropLast())
        return packet
    }

    static func parseReadReply(_ reply: [UInt8]) -> (current: Int, max: Int)? {
        guard reply.count >= 11 else { return nil }
        let expected = checksum(initial: 0x50, bytes: reply.dropLast())
        guard expected == reply[reply.count - 1] else { return nil }
        let max = Int(reply[6]) << 8 | Int(reply[7])
        let current = Int(reply[8]) << 8 | Int(reply[9])
        return (current, max)
    }
}
