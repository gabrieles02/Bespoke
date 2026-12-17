import AppKit
import Foundation

/// Single Accessibility trust monitor shared by all subsystems.
///
/// Observes `com.apple.accessibility.api` distributed notifications for instant
/// grant/revocation detection, and falls back to a short, sleep-aware coalesced poll
/// only while untrusted (zero timers once trusted, during sleep, or after 90 s idle).
@MainActor
final class AccessibilityMonitor {
    static let shared = AccessibilityMonitor()

    private(set) var isTrusted: Bool
    private var observers: [UUID: @MainActor (Bool) -> Void] = [:]
    private var pollTimer: Timer?
    private var pollTicks = 0
    private var isAsleep = false
    private var pendingCheckWork: DispatchWorkItem?
    private var apiObserver: NSObjectProtocol?
    private var sleepObservers: [NSObjectProtocol] = []

    private init() {
        isTrusted = Permissions.isAccessibilityTrusted()
        apiObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleCoalescedCheck()
            }
        }
        let ws = NSWorkspace.shared.notificationCenter
        let onSleep: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAsleep = true
                self.stopPolling()
            }
        }
        let onWake: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAsleep = false
                _ = self.checkNow()
            }
        }
        sleepObservers = [
            ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: onSleep),
            ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: onSleep),
            ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: onSleep),
            ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: onWake),
            ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main, using: onWake),
        ]
        updatePolling()
    }

    @discardableResult
    func addObserver(_ handler: @escaping @MainActor (Bool) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        updatePolling()
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
        updatePolling()
    }

    /// Re-checks `AXIsProcessTrusted()` immediately and notifies observers if it changed.
    @discardableResult
    func checkNow() -> Bool {
        let next = Permissions.isAccessibilityTrusted()
        let changed = next != isTrusted
        isTrusted = next
        updatePolling()
        if changed {
            for handler in observers.values {
                handler(next)
            }
        }
        return next
    }

    private func scheduleCoalescedCheck() {
        pendingCheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingCheckWork = nil
                _ = self?.checkNow()
            }
        }
        pendingCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        pollTicks = 0
    }

    private func updatePolling() {
        if !isTrusted && !observers.isEmpty && !isAsleep {
            guard pollTimer == nil else { return }
            pollTicks = 0
            schedulePoll(interval: 1.0, tolerance: 0.25)
        } else {
            stopPolling()
        }
    }

    private func schedulePoll(interval: TimeInterval, tolerance: TimeInterval) {
        pollTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pollTicks += 1
                if self.checkNow() { return }
                // Back off from 1 s → 5 s after 30 s, then stop polling after 90 s untrusted
                // (distributed notifications, Settings window focus, and wake still detect grants).
                if self.pollTicks == 30 && interval < 5.0 {
                    self.schedulePoll(interval: 5.0, tolerance: 1.5)
                } else if self.pollTicks >= 42 {
                    self.stopPolling()
                }
            }
        }
        timer.tolerance = tolerance
        pollTimer = timer
    }
}
