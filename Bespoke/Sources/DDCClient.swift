import CoreGraphics
import Darwin
import Foundation
import IOKit

/// Apple Silicon DDC/CI over `IOAVService`. Call only from the brightness serial queue.
enum DDCClient {
    final class Transport {
        let service: AnyObject
        let chipAddress: UInt32
        /// Remembers whether this monitor expects the legacy read checksum.
        var useLegacyReadChecksum = false

        init(service: AnyObject, chipAddress: UInt32) {
            self.service = service
            self.chipAddress = chipAddress
        }
    }

    private static let defaultChip: UInt32 = UInt32(DDCPackets.chipAddress)
    private static let mcdpChip: UInt32 = 0xB7
    /// Apple displays (Studio Display, Pro Display XDR, LG UltraFine) use native USB HID, not DDC/CI.
    private static let appleVendorID: UInt32 = 0x0610

    static func transport(for displayID: CGDirectDisplayID) -> Transport? {
        if CGDisplayIsBuiltin(displayID) != 0 { return nil }
        if CGDisplayVendorNumber(displayID) == appleVendorID { return nil }
        if let matched = matchByFramebuffer(displayID) { return matched }
        // Only fall back to single-external-proxy match when there is exactly one
        // online non-Apple external display (prevents binding a DDC monitor's proxy
        // to a non-DDC TV/capture card on multi-monitor setups).
        if onlineExternalNonAppleCount() == 1 {
            let externals = allExternalTransports()
            if externals.count == 1 { return externals[0] }
        }
        return nil
    }

    private static func onlineExternalNonAppleCount() -> Int {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return 0 }
        var n = 0
        for id in ids.prefix(Int(count)) {
            if CGDisplayIsBuiltin(id) == 0 && CGDisplayVendorNumber(id) != appleVendorID {
                n += 1
            }
        }
        return n
    }

    static func readLuminance(_ transport: Transport) -> (current: Int, max: Int)? {
        let primary =
            transport.useLegacyReadChecksum
            ? DDCPackets.legacyReadRequest(command: DDCPackets.luminance)
            : DDCPackets.readRequest(command: DDCPackets.luminance)
        if let parsed = attemptRead(transport, request: primary, retries: 2) {
            return parsed
        }
        // Fallback once to the alternate checksum style for quirk monitors.
        let alternate =
            transport.useLegacyReadChecksum
            ? DDCPackets.readRequest(command: DDCPackets.luminance)
            : DDCPackets.legacyReadRequest(command: DDCPackets.luminance)
        if let parsed = attemptRead(transport, request: alternate, retries: 1) {
            transport.useLegacyReadChecksum.toggle()
            return parsed
        }
        return nil
    }

    private static func attemptRead(
        _ transport: Transport, request: [UInt8], retries: Int
    ) -> (current: Int, max: Int)? {
        var packet = request
        for _ in 0..<retries {
            usleep(10_000)
            let packetCount = UInt32(packet.count)
            let wrote = packet.withUnsafeMutableBytes { buf in
                IOAVServiceWriteI2C(
                    transport.service,
                    transport.chipAddress,
                    UInt32(DDCPackets.dataAddress),
                    buf.baseAddress,
                    packetCount)
            }
            guard wrote == KERN_SUCCESS else {
                usleep(20_000)
                continue
            }
            usleep(45_000)
            var reply = [UInt8](repeating: 0, count: 11)
            let replyCount = UInt32(reply.count)
            let read = reply.withUnsafeMutableBytes { buf in
                IOAVServiceReadI2C(
                    transport.service,
                    transport.chipAddress,
                    0,
                    buf.baseAddress,
                    replyCount)
            }
            if read == KERN_SUCCESS, let parsed = DDCPackets.parseReadReply(reply) {
                return parsed
            }
            usleep(20_000)
        }
        return nil
    }

    static func writeLuminance(_ transport: Transport, value: Int) -> Bool {
        let clamped = UInt16(clamping: Swift.max(0, value))
        var packet = DDCPackets.write(command: DDCPackets.luminance, value: clamped)
        for _ in 0..<3 {
            usleep(10_000)
            let packetCount = UInt32(packet.count)
            let err = packet.withUnsafeMutableBytes { buf in
                IOAVServiceWriteI2C(
                    transport.service,
                    transport.chipAddress,
                    UInt32(DDCPackets.dataAddress),
                    buf.baseAddress,
                    packetCount)
            }
            if err == KERN_SUCCESS {
                return true
            }
            usleep(20_000)
        }
        return false
    }

    // MARK: - Matching

    /// Matches the `DCPAVServiceProxy` for `displayID` by exact Apple Silicon `dispextN:` token
    /// first (avoids cross-matching sibling external displays under `AppleH16GFamilyIO`), then
    /// framebuffer subtree.
    private static func matchByFramebuffer(_ displayID: CGDirectDisplayID) -> Transport? {
        guard let location = ioDisplayLocation(displayID) else { return nil }
        if let dispToken = extractDisplayToken(from: location),
            let matched = findExternalTransport(matchingPathToken: "\(dispToken):")
        {
            return matched
        }
        let adapter = location.withCString {
            IORegistryEntryFromPath(kIOMainPortDefault, $0)
        }
        if adapter != 0 {
            defer { IOObjectRelease(adapter) }
            if let direct = findExternalTransport(under: adapter) {
                return direct
            }
            var parent: io_registry_entry_t = 0
            if IORegistryEntryGetParentEntry(adapter, kIOServicePlane, &parent) == KERN_SUCCESS {
                defer { IOObjectRelease(parent) }
                if let sibling = findExternalTransport(under: parent) {
                    return sibling
                }
            }
        }
        return nil
    }

    /// Extracts e.g. `dispext0` from `IOService:/…/dispext0@84000000/IOMobileFramebufferShim`.
    private static func extractDisplayToken(from ioLocation: String) -> String? {
        for component in ioLocation.split(separator: "/") {
            if component.hasPrefix("dispext") {
                if let at = component.firstIndex(of: "@") {
                    return String(component[..<at])
                }
                return String(component)
            }
        }
        return nil
    }

    private static func findExternalTransport(matchingPathToken token: String) -> Transport? {
        var iterator = io_iterator_t()
        guard
            IOServiceGetMatchingServices(
                kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        var pathBuf = [CChar](repeating: 0, count: 1024)
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard isExternal(service) else { continue }
            pathBuf[0] = 0
            guard IORegistryEntryGetPath(service, kIOServicePlane, &pathBuf) == KERN_SUCCESS else {
                continue
            }
            let bytes = pathBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let path = String(decoding: bytes, as: UTF8.self)
            if path.contains(token), let transport = transport(from: service) {
                return transport
            }
        }
        return nil
    }

    private static func findExternalTransport(under root: io_registry_entry_t) -> Transport? {
        var iterator = io_iterator_t()
        guard
            IORegistryEntryCreateIterator(
                root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard isDCPAVServiceProxy(service), isExternal(service) else { continue }
            if let transport = transport(from: service) {
                return transport
            }
        }
        return nil
    }

    private static func allExternalTransports() -> [Transport] {
        var iterator = io_iterator_t()
        guard
            IOServiceGetMatchingServices(
                kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator)
                == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var found: [Transport] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard isExternal(service) else { continue }
            if let transport = transport(from: service) {
                found.append(transport)
            }
        }
        return found
    }

    private static func transport(from service: io_service_t) -> Transport? {
        guard let unmanaged = IOAVServiceCreateWithService(kCFAllocatorDefault, service) else {
            return nil
        }
        let av = unmanaged.takeRetainedValue()
        let chip = isMCDP29XX(service) ? mcdpChip : defaultChip
        return Transport(service: av, chipAddress: chip)
    }

    private static func ioDisplayLocation(_ displayID: CGDirectDisplayID) -> String? {
        guard let unmanaged = CoreDisplay_DisplayCreateInfoDictionary(displayID) else { return nil }
        let dict = unmanaged.takeRetainedValue() as NSDictionary
        return dict["IODisplayLocation"] as? String
    }

    private static func isDCPAVServiceProxy(_ service: io_service_t) -> Bool {
        var name = [CChar](repeating: 0, count: MemoryLayout<io_name_t>.size)
        guard IORegistryEntryGetName(service, &name) == KERN_SUCCESS else { return false }
        let bytes = name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self) == "DCPAVServiceProxy"
    }

    private static func isExternal(_ service: io_service_t) -> Bool {
        guard
            let value = IORegistryEntryCreateCFProperty(
                service, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                as? String
        else { return false }
        return value == "External"
    }

    private static func isMCDP29XX(_ service: io_service_t) -> Bool {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS
        else { return false }
        defer { IOObjectRelease(parent) }
        guard
            let value = IORegistryEntryCreateCFProperty(
                parent, "EPICProviderClass" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
        else { return false }
        return value == "AppleDCPMCDP29XX"
    }
}

private typealias IOAVServiceRef = CFTypeRef

@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(
    _ allocator: CFAllocator?, _ service: io_service_t
) -> Unmanaged<AnyObject>?

@_silgen_name("IOAVServiceReadI2C")
private func IOAVServiceReadI2C(
    _ service: IOAVServiceRef?,
    _ chipAddress: UInt32,
    _ offset: UInt32,
    _ outputBuffer: UnsafeMutableRawPointer?,
    _ outputBufferSize: UInt32
) -> IOReturn

@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(
    _ service: IOAVServiceRef?,
    _ chipAddress: UInt32,
    _ dataAddress: UInt32,
    _ inputBuffer: UnsafeMutableRawPointer?,
    _ inputBufferSize: UInt32
) -> IOReturn

@_silgen_name("CoreDisplay_DisplayCreateInfoDictionary")
private func CoreDisplay_DisplayCreateInfoDictionary(
    _ displayID: CGDirectDisplayID
) -> Unmanaged<CFDictionary>?
