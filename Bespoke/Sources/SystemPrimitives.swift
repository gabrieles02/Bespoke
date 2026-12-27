import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Darwin
import os

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindowShared(
    _ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>
) -> AXError

@_silgen_name("CGSMainConnectionID")
private func cgsMainConnectionIDShared() -> UInt32

@_silgen_name("CGSSetConnectionProperty")
@discardableResult
private func cgsSetConnectionPropertyShared(
    _ cid: UInt32, _ targetCID: UInt32, _ key: CFString, _ value: CFTypeRef
) -> CGError

// MARK: - Background Cursor Access

/// Allows an `.accessory` (background) app to hide or disassociate the hardware cursor
/// via CoreGraphics without stealing foreground focus from the active application.
enum CursorControl {
    private static let lock = UnfairLock()
    private nonisolated(unsafe) static var configured = false

    nonisolated static func enableBackgroundCursorAccess() {
        let shouldSet: Bool = lock.withLock {
            guard !configured else { return false }
            configured = true
            return true
        }
        guard shouldSet else { return }
        let cid = cgsMainConnectionIDShared()
        _ = cgsSetConnectionPropertyShared(
            cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}

// MARK: - Fast Non-Allocating Lock (`OSAllocatedUnfairLock`)

/// Low-overhead, exclusivity-safe lock for real-time input, event-tap, and 120 Hz multitouch hot paths.
final class UnfairLock: Sendable {
    private let raw = OSAllocatedUnfairLock()

    @inline(__always)
    func lock() {
        raw.lock()
    }

    @inline(__always)
    func unlock() {
        raw.unlock()
    }

    @inline(__always)
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        try raw.withLockUnchecked(body)
    }
}

// MARK: - Kernel High-Precision Timing

/// Single cached `mach_timebase_info` + zero-spin `mach_wait_until` helper.
enum MachTiming {
    private static let info: (numer: UInt64, denom: UInt64) = {
        var i = mach_timebase_info_data_t()
        mach_timebase_info(&i)
        return (UInt64(i.numer), UInt64(i.denom))
    }()

    @inline(__always)
    static func ticks(forMicroseconds us: Double) -> UInt64 {
        UInt64(us * 1000.0) * info.denom / info.numer
    }

    @inline(__always)
    static func ticks(forNanoseconds ns: UInt64) -> UInt64 {
        ns * info.denom / info.numer
    }

    @inline(__always)
    static func waitUntil(_ deadline: UInt64) {
        if deadline > mach_absolute_time() {
            _ = mach_wait_until(deadline)
        }
    }
}

// MARK: - Safe Accessibility Helpers

/// Single canonical set of type-safe `AXUIElement` helpers (no unchecked `as!` force-casts).
enum AXHelpers {
    nonisolated static func windowID(of element: AXUIElement) -> CGWindowID {
        var wid: CGWindowID = 0
        return _AXUIElementGetWindowShared(element, &wid) == .success ? wid : 0
    }

    nonisolated static func string(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    nonisolated static func element(_ element: AXUIElement, _ attribute: CFString) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
            let cf = value,
            CFGetTypeID(cf) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeDowncast(cf, to: AXUIElement.self)
    }

    nonisolated static func uint32(_ element: AXUIElement, _ attribute: CFString) -> UInt32? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
            let num = value as? NSNumber
        else { return nil }
        let v = num.int64Value
        return v > 0 && v <= Int64(UInt32.max) ? UInt32(v) : nil
    }

    nonisolated static func frame(of element: AXUIElement) -> CGRect? {
        var posObj: AnyObject?
        var sizeObj: AnyObject?
        if AXUIElementCopyAttributeValue(
            element, kAXPositionAttribute as CFString, &posObj) == .success,
            AXUIElementCopyAttributeValue(
                element, kAXSizeAttribute as CFString, &sizeObj) == .success,
            let posCF = posObj, let sizeCF = sizeObj,
            CFGetTypeID(posCF) == AXValueGetTypeID(),
            CFGetTypeID(sizeCF) == AXValueGetTypeID()
        {
            let posVal = unsafeDowncast(posCF, to: AXValue.self)
            let sizeVal = unsafeDowncast(sizeCF, to: AXValue.self)
            var origin = CGPoint.zero
            var size = CGSize.zero
            if AXValueGetValue(posVal, .cgPoint, &origin),
                AXValueGetValue(sizeVal, .cgSize, &size)
            {
                return CGRect(origin: origin, size: size)
            }
        }
        var frameObj: AnyObject?
        if AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &frameObj) == .success,
            let frameCF = frameObj,
            CFGetTypeID(frameCF) == AXValueGetTypeID()
        {
            let frameVal = unsafeDowncast(frameCF, to: AXValue.self)
            var rect = CGRect.zero
            if AXValueGetValue(frameVal, .cgRect, &rect) {
                return rect
            }
        }
        return nil
    }

    nonisolated static func setPosition(_ element: AXUIElement, _ point: CGPoint) {
        var p = point
        if let val = AXValueCreate(.cgPoint, &p) {
            _ = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, val)
        }
    }

    nonisolated static func setSize(_ element: AXUIElement, _ size: CGSize) {
        var s = size
        if let val = AXValueCreate(.cgSize, &s) {
            _ = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, val)
        }
    }

    nonisolated static func setFrame(_ element: AXUIElement, _ rect: CGRect) {
        setPosition(element, rect.origin)
        setSize(element, rect.size)
    }
}

// MARK: - Display & Coordinate Helpers

enum DisplayHelpers {
    nonisolated static func display(at point: CGPoint) -> CGDirectDisplayID? {
        var displayID = CGDirectDisplayID()
        var matched: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &displayID, &matched) == .success, matched > 0
        else { return nil }
        return displayID
    }

    nonisolated static func displayUnderCursor() -> CGDirectDisplayID? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        return display(at: location)
    }

    nonisolated static func displayUUID(for displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    nonisolated static func cursorDisplayUUID() -> String? {
        guard let id = displayUnderCursor() else { return nil }
        return displayUUID(for: id)
    }

    @MainActor
    static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value == displayID
        }
    }

    @MainActor
    static func cgToAppKitRect(_ cgRect: CGRect) -> CGRect {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(
            x: cgRect.origin.x,
            y: primaryMaxY - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }
}
