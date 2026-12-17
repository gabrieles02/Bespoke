import Foundation

/// Single Accessibility trust monitor shared by all subsystems.
///
/// Observes `com.apple.accessibility.api` distributed notifications for instant
/// grant/revocation detection, and only falls back to a coalesced, backing-off poll
/// while untrusted (zero timers once trusted).
@MainActor
final class AccessibilityMonitor {
    static let shared = AccessibilityMonitor()

    private(set) var isTrusted: Bool
    private var observers: [UUID: @MainActor (Bool) -> Void] = [:]
    private var pollTimer: Timer?
    private var pollTicks = 0
    private var apiObserver: NSObjectProtocol?

    private init() {
        isTrusted = Permissions.isAccessibilityTrusted()
        apiObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) {
                MainActor.assumeIsolated { _ = self?.checkNow() }
            }
        }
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

    private func updatePolling() {
        if !isTrusted && !observers.isEmpty {
            guard pollTimer == nil else { return }
            pollTicks = 0
            schedulePoll(interval: 1.0, tolerance: 0.25)
        } else {
            pollTimer?.invalidate()
            pollTimer = nil
            pollTicks = 0
        }
    }

    private func schedulePoll(interval: TimeInterval, tolerance: TimeInterval) {
        pollTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pollTicks += 1
                if self.checkNow() { return }
                // Back off from 1 s → 5 s after 30 s untrusted to save idle battery.
                if self.pollTicks == 30 && interval < 5.0 {
                    self.schedulePoll(interval: 5.0, tolerance: 1.0)
                }
            }
        }
        timer.tolerance = tolerance
        pollTimer = timer
    }
}
