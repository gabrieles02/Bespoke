import CoreGraphics
import Darwin
import Foundation
import IOKit

/// Apple Silicon DDC/CI over `IOAVService`. Call only from the brightness serial queue.
enum DDCClient {
    struct Transport {
        let service: AnyObject
        let chipAddress: UInt32
    }

    private static let defaultChip: UInt32 = UInt32(DDCPackets.chipAddress)
    private static let mcdpChip: UInt32 = 0xB7

    static func transport(for displayID: CGDirectDisplayID) -> Transport? {
        if CGDisplayIsBuiltin(displayID) != 0 { return nil }
        if let matched = matchByFramebuffer(displayID) { return matched }
        let externals = allExternalTransports()
        if externals.count == 1 { return externals[0] }
        return nil
    }

    static func readLuminance(_ transport: Transport) -> (current: Int, max: Int)? {
        var request = DDCPackets.readRequest(command: DDCPackets.luminance)
        for _ in 0..<3 {
            usleep(10_000)
            let requestCount = UInt32(request.count)
            let wrote = request.withUnsafeMutableBytes { buf in
                IOAVServiceWriteI2C(
                    transport.service,
                    transport.chipAddress,
                    UInt32(DDCPackets.dataAddress),
                    buf.baseAddress,
                    requestCount)
            }
            guard wrote == KERN_SUCCESS else {
                usleep(20_000)
                continue
            }
            usleep(50_000)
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
        var ok = false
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
                ok = true
                break
            }
            usleep(20_000)
        }
        return ok
    }

    // MARK: - Matching

    private static func matchByFramebuffer(_ displayID: CGDirectDisplayID) -> Transport? {
        guard let location = ioDisplayLocation(displayID) else { return nil }
        let adapter = location.withCString {
            IORegistryEntryFromPath(kIOMainPortDefault, $0)
        }
        guard adapter != 0 else { return nil }
        defer { IOObjectRelease(adapter) }
        var adapterID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(adapter, &adapterID) == KERN_SUCCESS else {
            return nil
        }

        var iterator = io_iterator_t()
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard
            IORegistryEntryCreateIterator(
                root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        var framebufferMatches = false
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            if isFramebuffer(service) {
                var framebufferID: UInt64 = 0
                framebufferMatches =
                    IORegistryEntryGetRegistryEntryID(service, &framebufferID) == KERN_SUCCESS
                    && framebufferID == adapterID
                continue
            }
            guard framebufferMatches, isDCPAVServiceProxy(service), isExternal(service) else {
                continue
            }
            if let transport = transport(from: service) {
                return transport
            }
        }
        return nil
    }

    private static func allExternalTransports() -> [Transport] {
        var iterator = io_iterator_t()
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard
            IORegistryEntryCreateIterator(
                root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator)
                == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var found: [Transport] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard isDCPAVServiceProxy(service), isExternal(service) else { continue }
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

    private static func isFramebuffer(_ service: io_service_t) -> Bool {
        IOObjectConformsTo(service, "IOMobileFramebuffer") != 0
            || IOObjectConformsTo(service, "AppleCLCD2") != 0
            || IOObjectConformsTo(service, "IOMobileFramebufferShim") != 0
    }

    private static func isDCPAVServiceProxy(_ service: io_service_t) -> Bool {
        var name = [CChar](repeating: 0, count: MemoryLayout<io_name_t>.size)
        guard IORegistryEntryGetName(service, &name) == KERN_SUCCESS else { return false }
        return String(cString: name) == "DCPAVServiceProxy"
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
