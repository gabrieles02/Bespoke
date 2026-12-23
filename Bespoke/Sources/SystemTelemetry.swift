import AppKit
import CoreWLAN
import Darwin
import Foundation
import IOKit
import IOKit.ps

// MARK: - Private Read-Only IOKit Bridges (Zero Sudo, ARC-Managed)

@_silgen_name("IOPSCopyPowerSourcesByType")
private func bespokeCopyPowerSourcesByType(_ type: Int32) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOHIDEventSystemClientCreate")
private func bespokeHIDClientCreate(_ allocator: CFAllocator?) -> Unmanaged<AnyObject>?

@_silgen_name("IOHIDEventSystemClientSetMatching")
private func bespokeHIDClientSetMatching(_ client: UnsafeRawPointer, _ match: CFDictionary)

@_silgen_name("IOHIDEventSystemClientCopyServices")
private func bespokeHIDClientCopyServices(_ client: UnsafeRawPointer) -> Unmanaged<CFArray>?

@_silgen_name("IOHIDServiceClientCopyProperty")
private func bespokeHIDServiceCopyProperty(
    _ service: UnsafeRawPointer, _ key: CFString
) -> Unmanaged<AnyObject>?

@_silgen_name("IOHIDServiceClientCopyEvent")
private func bespokeHIDServiceCopyEvent(
    _ service: UnsafeRawPointer, _ type: Int64, _ options: Int32, _ timestamp: Int64
) -> Unmanaged<AnyObject>?

@_silgen_name("IOHIDEventGetFloatValue")
private func bespokeHIDEventGetFloatValue(_ event: UnsafeRawPointer, _ field: Int32) -> Double

private typealias CopyActivePMPreferencesFn = @convention(c) () -> Unmanaged<CFDictionary>?

private let copyActivePMPreferencesSymbol: CopyActivePMPreferencesFn? = {
    guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
        let sym = dlsym(handle, "IOPMCopyActivePMPreferences")
    else { return nil }
    return unsafeBitCast(sym, to: CopyActivePMPreferencesFn.self)
}()

// MARK: - Chart Timeframe Presets

enum StatsChartRange: String, CaseIterable, Sendable {
    case oneMin = "1m"
    case fiveMin = "5m"
    case fifteenMin = "15m"

    var label: String { rawValue }
    var startAxisLabel: String { "-\(rawValue)" }
}

enum BatteryChartRange: String, CaseIterable, Sendable {
    case oneHour = "1h"
    case sixHours = "6h"
    case twentyFourHours = "24h"
    case sevenDays = "7d"

    var label: String { rawValue }
    var startAxisLabel: String { "-\(rawValue)" }

    var seconds: TimeInterval {
        switch self {
        case .oneHour: 3_600
        case .sixHours: 21_600
        case .twentyFourHours: 86_400
        case .sevenDays: 604_800
        }
    }
}

/// Persists selected Stats chart timeframes in `UserDefaults` so closing/reopening the popover
/// or relaunching Bespoke restores each chart's last chosen range.
enum StatsChartPreferences {
    static let cpuRangeKey = "statsCPUChartRange"
    static let batteryRangeKey = "statsBatteryChartRange"
    static let networkRangeKey = "statsNetworkChartRange"

    static func cpuRange(from defaults: UserDefaults = .standard) -> StatsChartRange {
        guard let raw = defaults.string(forKey: cpuRangeKey),
            let parsed = StatsChartRange(rawValue: raw)
        else { return .fiveMin }
        return parsed
    }

    static func setCPURange(_ range: StatsChartRange, to defaults: UserDefaults = .standard) {
        defaults.set(range.rawValue, forKey: cpuRangeKey)
    }

    static func batteryRange(from defaults: UserDefaults = .standard) -> BatteryChartRange {
        guard let raw = defaults.string(forKey: batteryRangeKey),
            let parsed = BatteryChartRange(rawValue: raw)
        else { return .twentyFourHours }
        return parsed
    }

    static func setBatteryRange(_ range: BatteryChartRange, to defaults: UserDefaults = .standard) {
        defaults.set(range.rawValue, forKey: batteryRangeKey)
    }

    static func networkRange(from defaults: UserDefaults = .standard) -> StatsChartRange {
        guard let raw = defaults.string(forKey: networkRangeKey),
            let parsed = StatsChartRange(rawValue: raw),
            parsed == .oneMin || parsed == .fiveMin
        else { return .oneMin }
        return parsed
    }

    static func setNetworkRange(_ range: StatsChartRange, to defaults: UserDefaults = .standard) {
        let clamped: StatsChartRange = (range == .fiveMin) ? .fiveMin : .oneMin
        defaults.set(clamped.rawValue, forKey: networkRangeKey)
    }
}

// MARK: - Wi-Fi Signal Quality & Speed Test Models

struct WiFiQuality: Equatable, Sendable {
    enum Grade: String, Equatable, Sendable {
        case excellent = "Excellent"
        case good = "Good"
        case fair = "Fair"
        case weak = "Weak"
    }

    var grade: Grade
    var bars: Int  // 1...4
    var scoreOutOf10: Int  // 0...10
    var snrDb: Int?
}

struct SpeedTestResult: Equatable, Sendable {
    var downloadMbps: Double
    var uploadMbps: Double
    var pingMs: Int?
    var timestamp: Date

    var verdict: String {
        if downloadMbps >= 150 && uploadMbps >= 30 { return "Very Fast" }
        if downloadMbps >= 50 && uploadMbps >= 10 { return "Fast" }
        if downloadMbps >= 15 { return "Good" }
        return "Slow"
    }
}

enum SpeedTestState: Equatable, Sendable {
    case idle
    case testingDownload(progress: Double, liveMbps: Double)
    case testingUpload(downloadMbps: Double, progress: Double)
    case completed(SpeedTestResult)
    case failed(String)
}

// MARK: - Snapshots

struct BluetoothBattery: Equatable, Sendable {
    var name: String
    var percent: Int
    var part: String
    var isCharging: Bool
}

struct BatteryHistoryPoint: Equatable, Codable, Sendable {
    var timestamp: TimeInterval
    var percent: Double
    var isCharging: Bool
    /// Optional for backwards compatibility with previously persisted JSON snapshots.
    var externalConnected: Bool? = nil
}

/// Active macOS Energy Mode (`Low Power`, `Automatic`, or `High Power`).
enum EnergyMode: String, Equatable, Sendable {
    case lowPower
    case automatic
    case highPower

    var title: String {
        switch self {
        case .lowPower: "Low Power"
        case .automatic: "Automatic"
        case .highPower: "High Power"
        }
    }
}

struct BatterySnapshot: Equatable, Sendable {
    var percent: Int = 100
    var externalConnected: Bool = false
    var isCharging: Bool = false
    var fullyCharged: Bool = false
    var notChargingReason: Int = 0
    var minutesToFull: Int? = nil
    var minutesToEmpty: Int? = nil
    var systemWatts: Double = 0
    var batteryWatts: Double = 0
    var adapterWatts: Int = 0
    var adapterName: String = ""
    var temperatureC: Double? = nil
    var cycleCount: Int = 0
    var healthPercent: Double = 100
    var condition: String = "Normal"
    var energyMode: EnergyMode = .automatic
    var isPresent: Bool = false
    var accessories: [BluetoothBattery] = []
    var history: [BatteryHistoryPoint] = []

    var isLowPowerMode: Bool { energyMode == .lowPower }

    /// True when plugged into external power, not charging, and below 100% (e.g. charge limit reached).
    var isChargingPaused: Bool {
        externalConnected && !isCharging && !fullyCharged && (percent < 100 || notChargingReason != 0)
    }

    var shortTimeToFull: String? {
        guard let mins = minutesToFull, mins > 0, mins < 6000 else { return nil }
        return String(format: "%d:%02d", mins / 60, mins % 60)
    }

    var formattedRemaining: String? {
        let mins = isCharging ? minutesToFull : minutesToEmpty
        guard let mins, mins > 0, mins < 6000 else { return nil }
        let h = mins / 60
        let m = mins % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

struct CPUSnapshot: Equatable, Sendable {
    var totalPercent: Double = 0
    var userPercent: Double = 0
    var systemPercent: Double = 0
    var loadAverage1m: Double = 0
    var loadAverage5m: Double = 0
    var loadAverage15m: Double = 0
    var efficiencyCoreCount: Int = 0
    var performanceCoreCount: Int = 0
    var efficiencyPercent: Double = 0
    var performancePercent: Double = 0
    var perCoreLoads: [Double] = []
    // Multi-timeframe histories
    var userHistory1m: [Double] = []
    var systemHistory1m: [Double] = []
    var userHistory5m: [Double] = []
    var systemHistory5m: [Double] = []
    var userHistory15m: [Double] = []
    var systemHistory15m: [Double] = []

    func history(for range: StatsChartRange) -> (user: [Double], system: [Double]) {
        switch range {
        case .oneMin:
            return userHistory1m.count >= 2
                ? (userHistory1m, systemHistory1m)
                : (userHistory5m, systemHistory5m)
        case .fiveMin:
            return (userHistory5m, systemHistory5m)
        case .fifteenMin:
            return userHistory15m.count >= 2
                ? (userHistory15m, systemHistory15m)
                : (userHistory5m, systemHistory5m)
        }
    }
}

struct GPUSnapshot: Equatable, Sendable {
    var modelName: String = "Apple GPU"
    var devicePercent: Double = 0
    var rendererPercent: Double = 0
    var tilerPercent: Double = 0
    var inUseMemoryBytes: UInt64 = 0
    var allocatedMemoryBytes: UInt64 = 0
    var history: [Double] = []
    var isAvailable: Bool = false
}

struct SensorReading: Equatable, Sendable {
    var name: String
    var celsius: Double
}

struct FanReading: Equatable, Sendable {
    var name: String
    var rpm: Int
    var minRPM: Int
    var maxRPM: Int
}

struct SensorsSnapshot: Equatable, Sendable {
    var cpuTempC: Double? = nil
    var cpuPeakTempC: Double? = nil
    var ssdTempC: Double? = nil
    var batteryTempC: Double? = nil
    var systemPowerWatts: Double? = nil
    var dcInPowerWatts: Double? = nil
    var thermalStateTitle: String = "Nominal"
    var thermalSeverity: Int = 0  // 0 nominal, 1 fair, 2 serious, 3 critical
    var temperatures: [SensorReading] = []
    var fans: [FanReading] = []
}

struct MemorySnapshot: Equatable, Sendable {
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var appBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var freeBytes: UInt64 = 0
    var swapUsedBytes: UInt64 = 0
    var swapTotalBytes: UInt64 = 0
    var pageInsBytes: UInt64 = 0
    var pageOutsBytes: UInt64 = 0
    var pressureLevel: Int = 1  // 1 = Normal, 2 = Warning, 4 = Critical
    var pressurePercent: Double = 0

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, Double(usedBytes) / Double(totalBytes) * 100.0)
    }

    var pressureTitle: String {
        switch pressureLevel {
        case 4: "Critical"
        case 2: "Warning"
        default: "Nominal"
        }
    }
}

struct NetworkSnapshot: Equatable, Sendable {
    var bytesInPerSec: Double = 0
    var bytesOutPerSec: Double = 0
    var peakInBytesPerSec: Double = 0
    var peakOutBytesPerSec: Double = 0
    var interfaceName: String = "—"
    var ipAddress: String = "Offline"
    var publicIP: String? = nil
    var wifiSSID: String? = nil
    var wifiRSSI: Int? = nil
    var wifiNoise: Int? = nil
    var wifiTxRateMbps: Double? = nil
    var wifiChannel: Int? = nil
    var wifiBandLabel: String? = nil
    var pingMs: Int? = nil
    var downHistory1m: [Double] = []
    var upHistory1m: [Double] = []
    var downHistory5m: [Double] = []
    var upHistory5m: [Double] = []

    func history(for range: StatsChartRange) -> (down: [Double], up: [Double]) {
        switch range {
        case .oneMin:
            return downHistory1m.count >= 2 ? (downHistory1m, upHistory1m) : (downHistory5m, upHistory5m)
        case .fiveMin, .fifteenMin:
            return (downHistory5m, upHistory5m)
        }
    }
}

struct DiskSnapshot: Equatable, Sendable {
    var volumeName: String = "Macintosh HD"
    var totalBytes: UInt64 = 0
    var freeBytes: UInt64 = 0
    var readBytesPerSec: Double = 0
    var writeBytesPerSec: Double = 0
    var peakReadBytesPerSec: Double = 0
    var peakWriteBytesPerSec: Double = 0
    var readHistory: [Double] = []
    var writeHistory: [Double] = []

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, Double(totalBytes - freeBytes) / Double(totalBytes) * 100.0)
    }
}

struct ProcessSample: Equatable, Sendable {
    var pid: pid_t
    var name: String
    var cpuPercent: Double
    var memoryBytes: UInt64
    var diskReadPerSec: Double = 0
    var diskWritePerSec: Double = 0
}

struct TelemetrySnapshot: Equatable, Sendable {
    var battery = BatterySnapshot()
    var cpu = CPUSnapshot()
    var gpu = GPUSnapshot()
    var sensors = SensorsSnapshot()
    var memory = MemorySnapshot()
    var network = NetworkSnapshot()
    var disk = DiskSnapshot()
    var topCPU: [ProcessSample] = []
    var topMemory: [ProcessSample] = []
    var topDisk: [ProcessSample] = []
    var uptimeSeconds: TimeInterval = 0
}

/// Fixed-capacity ring buffer — guaranteed O(1) memory with zero growth over arbitrary uptime.
struct RingBuffer {
    private var storage: [Double]
    private var writeIndex = 0
    private var count = 0

    init(capacity: Int) {
        self.storage = [Double](repeating: 0, count: max(1, capacity))
    }

    mutating func append(_ value: Double) {
        storage[writeIndex] = value
        writeIndex = (writeIndex + 1) % storage.count
        if count < storage.count { count += 1 }
    }

    func orderedValues() -> [Double] {
        guard count > 0 else { return [] }
        if count < storage.count {
            return Array(storage[0..<count])
        }
        return Array(storage[writeIndex...]) + Array(storage[..<writeIndex])
    }
}

/// Pure telemetry math & grading helpers (unit-tested in edge-cases-test.swift).
enum TelemetryMath {
    /// Resolves the active macOS Energy Mode from `ProcessInfo.isLowPowerModeEnabled` and the
    /// active power-source dictionary (`AC Power` / `Battery Power`) returned by IOKit.
    static func resolveEnergyMode(
        isLowPowerModeEnabled: Bool,
        activePowerPrefs: [String: Any]?
    ) -> EnergyMode {
        if isLowPowerModeEnabled { return .lowPower }
        if let prefs = activePowerPrefs {
            if (prefs["HighPowerMode"] as? NSNumber)?.intValue == 1
                || (prefs["PowerMode"] as? NSNumber)?.intValue == 2
            {
                return .highPower
            }
            if (prefs["LowPowerMode"] as? NSNumber)?.intValue == 1
                || (prefs["PowerMode"] as? NSNumber)?.intValue == 1
            {
                return .lowPower
            }
        }
        return .automatic
    }

    /// Computes an Activity-Monitor-aligned memory pressure percentage (`0...100`).
    static func memoryPressurePercent(
        totalBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        appBytes: UInt64,
        swapUsedBytes: UInt64,
        kernelPressureLevel: Int
    ) -> Double {
        guard totalBytes > 0 else { return 0 }
        let total = Double(totalBytes)
        let weighted = (Double(wiredBytes) * 1.15 + Double(compressedBytes) * 0.85
            + Double(appBytes) * 0.28 + Double(swapUsedBytes) * 0.65) / total * 100.0
        var pct = min(100, max(0, weighted))
        if kernelPressureLevel >= 4 {
            pct = max(pct, 82)
        } else if kernelPressureLevel >= 2 {
            pct = max(pct, 60)
        }
        return pct
    }

    /// Formats uptime cleanly (`9 hours, 19 minutes` or `2 days, 4 hours`).
    static func formatUptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        if days > 0 {
            let d = days == 1 ? "1 day" : "\(days) days"
            let h = hours == 1 ? "1 hour" : "\(hours) hours"
            return "\(d), \(h)"
        }
        if hours > 0 {
            let h = hours == 1 ? "1 hour" : "\(hours) hours"
            let m = mins == 1 ? "1 minute" : "\(mins) minutes"
            return "\(h), \(m)"
        }
        return mins == 1 ? "1 minute" : "\(mins) minutes"
    }

    /// Translates raw Wi-Fi RSSI / Noise dBm into a quality grade, 1–4 signal bars, 0–10 strength score, and SNR.
    static func wifiQuality(rssi: Int, noise: Int?) -> WiFiQuality {
        let snr: Int? = noise.flatMap { n in (n < 0 && rssi > n) ? (rssi - n) : nil }
        let effectiveScore: Int
        if let snr {
            // Blend SNR and RSSI so noisy rooms aren't misgraded as Excellent
            if rssi >= -55 && snr >= 32 { effectiveScore = 4 }
            else if rssi >= -68 && snr >= 22 { effectiveScore = 3 }
            else if rssi >= -78 && snr >= 14 { effectiveScore = 2 }
            else { effectiveScore = 1 }
        } else {
            if rssi >= -55 { effectiveScore = 4 }
            else if rssi >= -67 { effectiveScore = 3 }
            else if rssi >= -77 { effectiveScore = 2 }
            else { effectiveScore = 1 }
        }
        let grade: WiFiQuality.Grade = switch effectiveScore {
        case 4: .excellent
        case 3: .good
        case 2: .fair
        default: .weak
        }
        // Map RSSI (-90 dBm -> 0, -45 dBm -> 10) blended with SNR (5 dB -> 0, 40 dB -> 10) onto 0...10
        let rssiNorm = max(0.0, min(10.0, Double(rssi + 90) / 4.5))
        let blended: Double
        if let snr {
            let snrNorm = max(0.0, min(10.0, Double(snr - 5) / 3.5))
            blended = 0.6 * rssiNorm + 0.4 * snrNorm
        } else {
            blended = rssiNorm
        }
        let score10 = max(0, min(10, Int(blended.rounded())))
        return WiFiQuality(grade: grade, bars: effectiveScore, scoreOutOf10: score10, snrDb: snr)
    }

    /// Filters persisted battery history points to a chosen timeframe (`1h`, `6h`, `24h`, `7d`).
    static func filterBatteryHistory(
        _ points: [BatteryHistoryPoint],
        range: BatteryChartRange,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [BatteryHistoryPoint] {
        guard !points.isEmpty else { return [] }
        let cutoff = now - range.seconds
        var filtered = points.filter { $0.timestamp >= cutoff }
        // Include the last anchor sample just before the cutoff so the chart starts cleanly at the left edge
        if let before = points.last(where: { $0.timestamp < cutoff }) {
            filtered.insert(
                BatteryHistoryPoint(
                    timestamp: cutoff,
                    percent: before.percent,
                    isCharging: before.isCharging,
                    externalConnected: before.externalConnected),
                at: 0)
        }
        if filtered.count == 1, let only = filtered.first {
            filtered.append(
                BatteryHistoryPoint(
                    timestamp: now,
                    percent: only.percent,
                    isCharging: only.isCharging,
                    externalConnected: only.externalConnected))
        }
        return filtered
    }

    /// Computes a clean, readable auto-scaled chart ceiling for CPU / GPU / percent graphs
    /// so quiet workloads (e.g. 12–20%) aren't squashed flat at the bottom of a 100% scale.
    static func autoPercentCeiling(for values: [Double], floor: Double = 25) -> Double {
        let peak = values.max() ?? 0
        if peak <= 18 { return max(floor, 25) }
        if peak <= 32 { return 40 }
        if peak <= 48 { return 60 }
        if peak <= 68 { return 80 }
        return 100
    }
}

// MARK: - On-Demand Network Speed Test (Cloudflare Edge, Cancel-Safe, Popover-Only)

/// Chunked URLSession delegate that streams download bytes off `@MainActor`
/// without per-byte async iteration overhead.
private final class ChunkedDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let targetBytes: Int
    private let onProgress: @Sendable (Double, Double) -> Void
    private let startTime = CFAbsoluteTimeGetCurrent()
    private let lock = UnfairLock()
    private var receivedBytes = 0
    private var lastReportTime: CFAbsoluteTime = 0
    private var continuation: CheckedContinuation<Double, Error>?
    private var badStatusError: Error?

    init(targetBytes: Int, onProgress: @escaping @Sendable (Double, Double) -> Void) {
        self.targetBytes = max(1, targetBytes)
        self.onProgress = onProgress
        self.lastReportTime = startTime
    }

    func run(request: URLRequest) async throws -> Double {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: request)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.withLock { self.continuation = cont }
                task.resume()
            }
        } onCancel: {
            task.cancel()
            session.invalidateAndCancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            lock.withLock { badStatusError = URLError(.badServerResponse) }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let report: (Double, Double)? = lock.withLock {
            receivedBytes += data.count
            let now = CFAbsoluteTimeGetCurrent()
            guard (now - lastReportTime) >= 0.15 else { return nil }
            lastReportTime = now
            let elapsed = max(0.05, now - startTime)
            let mbps = (Double(receivedBytes) * 8.0) / elapsed / 1_000_000.0
            let prog = min(0.98, Double(receivedBytes) / Double(targetBytes))
            return (prog, mbps)
        }
        if let (prog, mbps) = report {
            onProgress(prog, mbps)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        let (cont, received, statusErr): (CheckedContinuation<Double, Error>?, Int, Error?) =
            lock.withLock {
                let c = continuation
                continuation = nil
                return (c, receivedBytes, badStatusError)
            }
        guard let cont else { return }
        if let statusErr {
            cont.resume(throwing: statusErr)
        } else if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                cont.resume(throwing: CancellationError())
            } else {
                cont.resume(throwing: error)
            }
        } else {
            let elapsed = max(0.05, CFAbsoluteTimeGetCurrent() - startTime)
            let mbps = (Double(received) * 8.0) / elapsed / 1_000_000.0
            cont.resume(returning: mbps)
        }
    }
}

@MainActor
final class NetworkSpeedTester {
    static let shared = NetworkSpeedTester()

    var onStateChange: ((SpeedTestState) -> Void)?
    private(set) var state: SpeedTestState = .idle {
        didSet { onStateChange?(state) }
    }

    private var activeTask: Task<Void, Never>?
    private var activeRunID = UUID()

    private init() {}

    var isRunning: Bool {
        switch state {
        case .testingDownload, .testingUpload: true
        default: false
        }
    }

    func startOrCancel() {
        if isRunning {
            cancel()
            return
        }
        start()
    }

    func cancel() {
        activeRunID = UUID()
        activeTask?.cancel()
        activeTask = nil
        if isRunning {
            state = .idle
        }
    }

    private func start() {
        activeTask?.cancel()
        let runID = UUID()
        activeRunID = runID
        state = .testingDownload(progress: 0.05, liveMbps: 0)

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let pingMs = await Task.detached(priority: .utility) {
                    TelemetryWorker.tcpConnectRTTMs(host: "1.1.1.1", port: 443, timeoutMs: 1200)
                }.value
                try Task.checkCancellation()

                // 1. Chunked download test off @MainActor (10 MB from Cloudflare edge)
                let downMbps = try await Self.runDownloadTest(bytes: 10_000_000) { [weak self] prog, mbps in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeRunID == runID else { return }
                        self.state = .testingDownload(progress: prog, liveMbps: mbps)
                    }
                }
                try Task.checkCancellation()

                guard self.activeRunID == runID else { return }
                self.state = .testingUpload(downloadMbps: downMbps, progress: 0.15)

                // 2. Upload test off @MainActor (2 MB payload)
                let upMbps = try await Self.runUploadTest(bytes: 2_000_000)
                try Task.checkCancellation()

                guard self.activeRunID == runID else { return }
                let result = SpeedTestResult(
                    downloadMbps: downMbps,
                    uploadMbps: upMbps,
                    pingMs: pingMs,
                    timestamp: Date()
                )
                self.state = .completed(result)
                self.activeTask = nil
            } catch is CancellationError {
                guard self.activeRunID == runID else { return }
                self.state = .idle
                self.activeTask = nil
            } catch {
                guard self.activeRunID == runID else { return }
                self.state = .failed("Connection error")
                self.activeTask = nil
            }
        }
    }

    private nonisolated static func runDownloadTest(
        bytes: Int,
        onProgress: @escaping @Sendable (Double, Double) -> Void
    ) async throws -> Double {
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=\(bytes)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let delegate = ChunkedDownloadDelegate(targetBytes: bytes, onProgress: onProgress)
        return try await delegate.run(request: req)
    }

    private nonisolated static func runUploadTest(bytes: Int) async throws -> Double {
        guard let url = URL(string: "https://speed.cloudflare.com/__up") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let payload = Data(count: bytes)

        let start = CFAbsoluteTimeGetCurrent()
        let (_, response) = try await URLSession.shared.upload(for: req, from: payload)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let elapsed = max(0.05, CFAbsoluteTimeGetCurrent() - start)
        return (Double(bytes) * 8.0) / elapsed / 1_000_000.0
    }
}

// MARK: - One-Click Wi-Fi Reset Cycle (CoreWLAN + `networksetup` Fallback, Zero Sudo)

enum WiFiResetState: Equatable, Sendable {
    case idle
    case turningOff
    case reconnecting
    case failed(String)

    var isBusy: Bool {
        self == .turningOff || self == .reconnecting
    }
}

@MainActor
final class WiFiResetController {
    static let shared = WiFiResetController()

    var onStateChange: ((WiFiResetState) -> Void)?
    private(set) var state: WiFiResetState = .idle {
        didSet {
            if oldValue != state { onStateChange?(state) }
        }
    }

    private var activeTask: Task<Void, Never>?
    private lazy var cachedHasWiFi: Bool = {
        CWWiFiClient.shared().interface() != nil
    }()

    private init() {}

    var hasWiFiInterface: Bool { cachedHasWiFi }

    func startResetCycle() {
        guard !state.isBusy else { return }
        activeTask?.cancel()
        state = .turningOff

        activeTask = Task { [weak self] in
            guard let self else { return }
            let ifaceName = CWWiFiClient.shared().interface()?.interfaceName ?? "en0"

            let turnedOff = await Task.detached(priority: .userInitiated) {
                Self.setWiFiPower(false, interfaceName: ifaceName)
            }.value
            guard turnedOff else {
                self.state = .failed("Could not toggle Wi-Fi")
                try? await Task.sleep(for: .seconds(2.5))
                if case .failed = self.state { self.state = .idle }
                self.activeTask = nil
                return
            }

            // Hold radio off briefly so association, DHCP, and mDNS state cleanly reset.
            await SystemTelemetry.shared.refreshWiFiNow()
            try? await Task.sleep(for: .milliseconds(1200))

            self.state = .reconnecting
            let turnedOn = await Task.detached(priority: .userInitiated) {
                Self.setWiFiPower(true, interfaceName: ifaceName)
            }.value
            guard turnedOn else {
                self.state = .failed("Could not re-enable Wi-Fi")
                try? await Task.sleep(for: .seconds(2.5))
                if case .failed = self.state { self.state = .idle }
                self.activeTask = nil
                return
            }

            // Wait up to ~10 s for Wi-Fi to reassociate and obtain link info so the card refreshes
            // immediately with live SSID/RSSI/IP even while the pointer stays inside the flyout.
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(400))
                let associated = await Task.detached(priority: .utility) {
                    guard let iface = CWWiFiClient.shared().interface() else { return false }
                    return iface.rssiValue() < 0 && iface.transmitRate() > 0
                }.value
                if associated {
                    // Brief pause so DHCP IPv4 finishes assigning on the interface.
                    try? await Task.sleep(for: .milliseconds(450))
                    break
                }
            }

            await SystemTelemetry.shared.refreshWiFiNow()
            self.state = .idle
            self.activeTask = nil
        }
    }

    private nonisolated static func setWiFiPower(_ on: Bool, interfaceName: String) -> Bool {
        if let iface = CWWiFiClient.shared().interface() {
            do {
                try iface.setPower(on)
                return true
            } catch {
                // Fall back to `networksetup` below if CoreWLAN power control is restricted.
            }
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        proc.arguments = ["-setairportpower", interfaceName, on ? "on" : "off"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }
}

// MARK: - Telemetry Engine

/// Ultra-low-power, zero-leak macOS system telemetry sampler.
///
/// - Battery updates are event-driven via `IOPSNotificationCreateRunLoopSource` (removed when hidden).
/// - Background history runs directly on the utility background queue every 5 s with 2 s timer leeway
///   and ZERO main-thread wakeups or ring-buffer array allocations while the popover is closed.
/// - Upgrades to a 1-second live tick with full Apple Silicon sensors, GPU, per-core CPU,
///   Bluetooth accessories, and live ping ONLY while the popover is open; top-process scans run
///   on open + while CPU/Memory/Disk flyouts are active.
@MainActor
final class SystemTelemetry {
    static let shared = SystemTelemetry()

    var onBatteryUpdate: ((BatterySnapshot) -> Void)?
    var onFullUpdate: ((TelemetrySnapshot) -> Void)?

    private(set) var latest = TelemetrySnapshot()

    private let worker = TelemetryWorker()
    private var liveTimer: DispatchSourceTimer?
    private var powerSourceRunLoop: CFRunLoopSource?
    private var powerStateObserver: NSObjectProtocol?
    private var sleepObservers: [NSObjectProtocol] = []
    private var isPopoverOpen = false
    private var activeFlyoutNeedsProcesses = false
    private var activeFlyoutNeedsDiskProcesses = false
    private var isScreenAsleep = false
    private var config = StatsConfig()
    private var started = false
    private var openTickCount = 0

    private init() {}

    func start(config: StatsConfig) {
        self.config = config
        guard !started else {
            reconcileActivity()
            return
        }
        started = true
        installSleepObservers()
        reconcileActivity()
        if config.menuBarMode != .hidden {
            sampleBatteryOnly()
        }
    }

    func updateConfig(_ config: StatsConfig) {
        guard !started || self.config != config else { return }
        let onlineEnabled = config.showNetwork && config.enableOnlineNetworkTools
        self.config = config
        if !onlineEnabled {
            NetworkSpeedTester.shared.cancel()
            worker.clearOnlineNetworkCaches()
        }
        guard started else { return }
        reconcileActivity()
        if isPopoverOpen {
            sampleNow(full: true, includeProcesses: true)
            if onlineEnabled {
                worker.refreshPublicIPIfStale()
                worker.measurePingAsync()
            }
        } else if config.menuBarMode != .hidden {
            sampleBatteryOnly()
        }
    }

    func setPopoverOpen(_ open: Bool) {
        guard isPopoverOpen != open else { return }
        isPopoverOpen = open
        openTickCount = 0
        if !open {
            activeFlyoutNeedsProcesses = false
            activeFlyoutNeedsDiskProcesses = false
        }
        reconcileActivity()
        if open {
            sampleNow(full: true, includeProcesses: true)
            if config.showNetwork && config.enableOnlineNetworkTools {
                worker.refreshPublicIPIfStale()
                worker.measurePingAsync()
            }
        } else {
            worker.clearTransientCaches()
        }
    }

    /// Tells the sampler whether a process-listing flyout (CPU, Memory, Disk) is currently hovered
    /// so we avoid scanning hundreds of PIDs every second when only the main overview is visible.
    func setActiveFlyout(needsProcesses: Bool, needsDiskProcesses: Bool) {
        let wasNeeded = activeFlyoutNeedsProcesses
        activeFlyoutNeedsProcesses = needsProcesses
        activeFlyoutNeedsDiskProcesses = needsDiskProcesses
        if isPopoverOpen && needsProcesses && !wasNeeded {
            sampleNow(full: true, includeProcesses: true)
        }
    }

    struct ClosedLidTelemetrySample: Sendable {
        var batteryPresent: Bool
        var batteryPercent: Int
        var externalConnected: Bool
        var batteryTempC: Double?
        var cpuTempC: Double?
    }

    func sampleClosedLidSafety(
        _ completion: @escaping @MainActor (ClosedLidTelemetrySample) -> Void
    ) {
        worker.sampleClosedLidSafety { sample in
            Task { @MainActor in
                completion(sample)
            }
        }
    }

    func flushBatteryHistory() {
        worker.flushBatteryHistoryIfDirty()
    }

    func invalidateWiFiCache() {
        worker.invalidateWiFiCache()
        if isPopoverOpen {
            sampleNow(full: true, includeProcesses: false)
        }
    }

    /// Clears the Wi-Fi cache and awaits a fresh telemetry sample so callers (like `WiFiResetController`)
    /// can update UI with the live connected snapshot before transitioning back to `.idle`.
    func refreshWiFiNow() async {
        worker.invalidateWiFiCache()
        guard isPopoverOpen else { return }
        let cfg = config
        let snapshot: TelemetrySnapshot = await withCheckedContinuation { cont in
            worker.sample(
                config: cfg,
                full: true,
                includeLive: true,
                includeProcesses: false,
                includeDiskProcesses: false,
                forceRun: true
            ) { snap in
                cont.resume(returning: snap)
            }
        }
        let merged = mergePreservingTopProcesses(snapshot, includedProcesses: false)
        latest = merged
        onBatteryUpdate?(merged.battery)
        if isPopoverOpen {
            onFullUpdate?(merged)
        }
    }

    func stop() {
        liveTimer?.cancel()
        liveTimer = nil
        worker.stopBackgroundTimer()
        removePowerSourceObserver()
        for obs in sleepObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        sleepObservers.removeAll()
        worker.flushBatteryHistoryIfDirty()
        worker.clearTransientCaches()
        started = false
    }

    private func reconcileActivity() {
        guard started else { return }
        let wantVisible = isPopoverOpen || config.menuBarMode != .hidden
        if wantVisible {
            installPowerSourceObserver()
        } else {
            removePowerSourceObserver()
        }
        rescheduleTimers()
    }

    private func rescheduleTimers() {
        liveTimer?.cancel()
        liveTimer = nil
        worker.stopBackgroundTimer()

        guard started, !isScreenAsleep else { return }
        guard isPopoverOpen || config.menuBarMode != .hidden else { return }

        if isPopoverOpen {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(120))
            t.setEventHandler { [weak self] in
                guard let self, self.isPopoverOpen else { return }
                self.openTickCount &+= 1
                // Warm processes on tick 1 for immediate accurate CPU deltas, then only while a process flyout is hovered.
                let needProcs = self.activeFlyoutNeedsProcesses || self.openTickCount == 1
                self.sampleNow(full: true, includeProcesses: needProcs)
                if self.config.showNetwork && self.config.enableOnlineNetworkTools
                    && (self.openTickCount % 2 == 0)
                    && self.latest.network.ipAddress != "Offline"
                {
                    self.worker.measurePingAsync()
                }
            }
            t.resume()
            liveTimer = t
        } else {
            // Background history timer runs strictly on `worker.queue` with generous 2 s leeway —
            // ZERO main-thread wakeups unless menu bar charging time actually needs an update.
            let cfg = config
            let wantsChargingRefresh = cfg.menuBarMode == .battery && cfg.showChargingTimeInBar
            guard cfg.showCPU || cfg.showNetwork || wantsChargingRefresh else { return }
            worker.startBackgroundTimer(
                config: cfg,
                wantsChargingRefresh: wantsChargingRefresh
            ) { [weak self] battery in
                DispatchQueue.main.async {
                    guard let self, !self.isPopoverOpen else { return }
                    self.latest.battery = battery
                    self.onBatteryUpdate?(battery)
                }
            }
        }
    }

    private func sampleNow(full: Bool, includeProcesses: Bool) {
        let cfg = config
        let includeLive = isPopoverOpen
        let includeDiskProcs = activeFlyoutNeedsDiskProcesses || (includeProcesses && cfg.showDisk && openTickCount <= 1)
        worker.sample(
            config: cfg,
            full: full,
            includeLive: includeLive,
            includeProcesses: includeProcesses,
            includeDiskProcesses: includeDiskProcs
        ) { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self else { return }
                let merged = self.mergePreservingTopProcesses(snapshot, includedProcesses: includeProcesses)
                self.latest = merged
                self.onBatteryUpdate?(merged.battery)
                if self.isPopoverOpen {
                    self.onFullUpdate?(merged)
                }
            }
        }
    }

    private func mergePreservingTopProcesses(
        _ incoming: TelemetrySnapshot, includedProcesses: Bool
    ) -> TelemetrySnapshot {
        guard !includedProcesses else { return incoming }
        var copy = incoming
        copy.topCPU = latest.topCPU
        copy.topMemory = latest.topMemory
        copy.topDisk = latest.topDisk
        return copy
    }

    private func sampleBatteryOnly() {
        let includeAccessories = isPopoverOpen
        worker.sampleBatteryOnly(includeAccessories: includeAccessories) { [weak self] battery in
            DispatchQueue.main.async {
                guard let self else { return }
                self.latest.battery = battery
                self.onBatteryUpdate?(battery)
                if self.isPopoverOpen {
                    self.onFullUpdate?(self.latest)
                }
            }
        }
    }

    private func installPowerSourceObserver() {
        if powerSourceRunLoop == nil {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            if let src = IOPSNotificationCreateRunLoopSource(
                { context in
                    guard let context else { return }
                    let me = Unmanaged<SystemTelemetry>.fromOpaque(context).takeUnretainedValue()
                    MainActor.assumeIsolated { me.sampleBatteryOnly() }
                },
                ctx
            )?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
                powerSourceRunLoop = src
            }
        }
        if powerStateObserver == nil {
            powerStateObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name.NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.sampleBatteryOnly()
                }
            }
        }
    }

    private func removePowerSourceObserver() {
        if let src = powerSourceRunLoop {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            CFRunLoopSourceInvalidate(src)
            powerSourceRunLoop = nil
        }
        if let obs = powerStateObserver {
            NotificationCenter.default.removeObserver(obs)
            powerStateObserver = nil
        }
    }

    private func installSleepObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let onSleep: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isScreenAsleep = true
                self.rescheduleTimers()
                self.worker.flushBatteryHistoryIfDirty()
            }
        }
        let s1 = center.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: onSleep)
        let s2 = center.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: onSleep)
        let wake = center.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isScreenAsleep = false
                self.rescheduleTimers()
                if self.isPopoverOpen {
                    self.sampleNow(full: true, includeProcesses: true)
                } else if self.config.menuBarMode != .hidden {
                    self.sampleBatteryOnly()
                }
            }
        }
        sleepObservers = [s1, s2, wake]
    }
}

// MARK: - Background Kernel Sampler (Zero Leaks)

private final class TelemetryWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.bespoke.app.telemetry", qos: .utility)
    private let pingQueue = DispatchQueue(label: "com.bespoke.app.ping", qos: .utility)

    // Multi-timeframe CPU & Network ring buffers
    private var cpuUser1m = RingBuffer(capacity: 60)      // ~1m @ 1s
    private var cpuSys1m = RingBuffer(capacity: 60)
    private var cpuUser5m = RingBuffer(capacity: 100)     // ~5m @ 3s
    private var cpuSys5m = RingBuffer(capacity: 100)
    private var cpuUser15m = RingBuffer(capacity: 90)     // ~15m @ 10s
    private var cpuSys15m = RingBuffer(capacity: 90)
    private var lastCPU5mTime: CFAbsoluteTime = 0
    private var lastCPU15mTime: CFAbsoluteTime = 0

    private var gpuHistory = RingBuffer(capacity: 60)
    private var netDown1m = RingBuffer(capacity: 60)
    private var netUp1m = RingBuffer(capacity: 60)
    private var netDown5m = RingBuffer(capacity: 100)
    private var netUp5m = RingBuffer(capacity: 100)
    private var lastNet5mTime: CFAbsoluteTime = 0

    private var diskReadHistory = RingBuffer(capacity: 60)
    private var diskWriteHistory = RingBuffer(capacity: 60)

    // Persistent 7-day battery history (debounced disk flush to prevent SSD churn)
    private var batteryHistory: [BatteryHistoryPoint] = []
    private var lastBatteryHistoryTime: TimeInterval = 0
    private var lastBatteryFlushTime: CFAbsoluteTime = 0
    private var batteryHistoryDirty = false
    private var batteryHistoryLoaded = false
    private var batteryDirCreated = false
    private let batteryHistoryURL: URL
    private var lastKnownBatteryIsCharging = false

    // Background history timer running directly on `queue` (0 main-thread wakeups when closed).
    private var bgTimer: DispatchSourceTimer?
    private var bgTickCount = 0

    // Backpressure guard so slow APFS/CoreWLAN calls never pile up queued sample blocks.
    private let samplingLock = UnfairLock()
    private var _isSamplingLive = false

    // Per-core previous ticks: [(user, sys, idle, nice)] as unsigned 32-bit Mach counters.
    private var prevCoreTicks: [(user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)] = []
    private var prevNetByIface: [String: (bytesIn: UInt32, bytesOut: UInt32)] = [:]
    private var prevNetTime: CFAbsoluteTime?
    private var prevDisk: (read: UInt64, write: UInt64, time: CFAbsoluteTime)?
    private var prevProc: (
        cpu: [pid_t: UInt64],
        diskRead: [pid_t: UInt64],
        diskWrite: [pid_t: UInt64],
        time: CFAbsoluteTime
    )?

    // Cached slow-changing metadata (avoids 1 Hz APFS XPC, CoreWLAN XPC, and Bluetooth IOPS spam).
    private var cachedVolume: (name: String, total: UInt64, free: UInt64, time: CFAbsoluteTime)?
    private var cachedWiFi: (
        ssid: String?, rssi: Int?, noise: Int?, txRate: Double?, channel: Int?, band: String?,
        time: CFAbsoluteTime
    )?
    private var cachedBluetooth: (items: [BluetoothBattery], time: CFAbsoluteTime)?

    private var peakNetIn: Double = 0
    private var peakNetOut: Double = 0
    private var peakDiskRead: Double = 0
    private var peakDiskWrite: Double = 0

    private let auxLock = UnfairLock()
    private var _cachedPublicIP: String?
    private var _lastPublicIPFetch: CFAbsoluteTime = 0
    private var _publicIPInFlight = false
    private var _cachedPingMs: Int?
    private var _pingInFlight = false

    private enum HIDThermalKind {
        case die
        case nand
        case battery
        case device
    }

    private var hidClientObj: AnyObject?
    private var hidThermalSensors: [(service: AnyObject, kind: HIDThermalKind, name: String)]?
    private var smcConn: io_connect_t = 0
    private var smcKeyInfoCache: [UInt32: (dataSize: UInt32, dataType: UInt32)] = [:]
    private var smcHasFans: Bool?
    private var gpuService: io_service_t = 0
    private var pidNameCache: [pid_t: String] = [:]

    /// Cached Mach host send right (deallocated in `deinit` to avoid leaking send-right refcounts).
    private let hostPort: mach_port_t = mach_host_self()
    /// Exact Apple Silicon / Intel Mach tick → nanosecond multiplier (`125/3` on arm64).
    private let machTickToNs: Double
    private let physicalMemoryBytes = ProcessInfo.processInfo.physicalMemory
    private let pageSizeBytes = UInt64(max(4096, sysconf(_SC_PAGESIZE)))
    private let perfCoreCount: Int
    private let effCoreCount: Int

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.machTickToNs = tb.denom > 0 ? (Double(tb.numer) / Double(tb.denom)) : 1.0

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.batteryHistoryURL = appSupport
            .appendingPathComponent("Bespoke", isDirectory: true)
            .appendingPathComponent("battery-history.json")

        func sysctlInt(_ name: String) -> Int {
            var val: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &val, &size, nil, 0) == 0 ? Int(val) : 0
        }
        let nLevels = sysctlInt("hw.nperflevels")
        if nLevels >= 2 {
            self.perfCoreCount = sysctlInt("hw.perflevel0.logicalcpu")
            self.effCoreCount = sysctlInt("hw.perflevel1.logicalcpu")
        } else {
            self.perfCoreCount = sysctlInt("hw.logicalcpu")
            self.effCoreCount = 0
        }
    }

    deinit {
        bgTimer?.cancel()
        if smcConn != 0 { IOServiceClose(smcConn) }
        if gpuService != 0 { IOObjectRelease(gpuService) }
        mach_port_deallocate(mach_task_self_, hostPort)
    }

    func clearTransientCaches() {
        queue.async { [self] in
            self.prevProc = nil
            self.pidNameCache.removeAll(keepingCapacity: false)
            self.hidThermalSensors = nil
            self.hidClientObj = nil
            if self.smcConn != 0 {
                IOServiceClose(self.smcConn)
                self.smcConn = 0
            }
            if self.gpuService != 0 {
                IOObjectRelease(self.gpuService)
                self.gpuService = 0
            }
            self.cachedWiFi = nil
            self.cachedBluetooth = nil
            self.flushBatteryHistoryLocked(force: false)
        }
    }

    func flushBatteryHistoryIfDirty() {
        queue.async { [self] in
            self.flushBatteryHistoryLocked(force: true)
        }
    }

    func invalidateWiFiCache() {
        queue.async { [self] in
            self.cachedWiFi = nil
        }
    }

    func startBackgroundTimer(
        config: StatsConfig,
        wantsChargingRefresh: Bool,
        onBatteryChanged: @escaping @Sendable (BatterySnapshot) -> Void
    ) {
        queue.async { [self] in
            self.bgTimer?.cancel()
            self.bgTickCount = 0
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            // 10 s cadence + 4 s leeway cuts closed-popover CPU wakeups in half (6/min) and lets
            // macOS coalesce them into existing system timer ticks while still populating 5m/15m charts.
            t.schedule(deadline: .now() + .seconds(10), repeating: .seconds(10), leeway: .seconds(4))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                self.bgTickCount &+= 1
                if config.showCPU {
                    _ = self.readCPU(isLiveTick: false, attachHistories: false)
                }
                if config.showNetwork {
                    _ = self.readNetwork(includeWiFi: false, isLiveTick: false, attachHistories: false)
                }
                let refreshCharging =
                    wantsChargingRefresh && self.lastKnownBatteryIsCharging && (self.bgTickCount % 3 == 0)
                let recordHistory = (self.bgTickCount % 30 == 0)  // ~5 min
                if refreshCharging || recordHistory {
                    let bat = self.readBattery(
                        includeAccessories: false,
                        includeHistory: false,
                        smcPower: nil,
                        batteryTempC: nil
                    )
                    if refreshCharging {
                        onBatteryChanged(bat)
                    }
                }
            }
            t.resume()
            self.bgTimer = t
        }
    }

    func stopBackgroundTimer() {
        queue.async { [self] in
            self.bgTimer?.cancel()
            self.bgTimer = nil
        }
    }

    func sampleBatteryOnly(
        includeAccessories: Bool,
        _ completion: @escaping @Sendable (BatterySnapshot) -> Void
    ) {
        queue.async { [self] in
            completion(
                readBattery(
                    includeAccessories: includeAccessories,
                    includeHistory: includeAccessories,
                    smcPower: nil,
                    batteryTempC: nil))
        }
    }

    func sampleClosedLidSafety(
        _ completion: @escaping @Sendable (SystemTelemetry.ClosedLidTelemetrySample) -> Void
    ) {
        queue.async { [self] in
            let sensors = readSensors()
            let bat = readBattery(
                includeAccessories: false,
                includeHistory: false,
                smcPower: sensors.systemPowerWatts,
                batteryTempC: sensors.batteryTempC
            )
            completion(
                SystemTelemetry.ClosedLidTelemetrySample(
                    batteryPresent: bat.isPresent,
                    batteryPercent: bat.percent,
                    externalConnected: bat.externalConnected,
                    batteryTempC: bat.temperatureC ?? sensors.batteryTempC,
                    cpuTempC: sensors.cpuTempC
                ))
        }
    }

    func sample(
        config: StatsConfig,
        full: Bool,
        includeLive: Bool,
        includeProcesses: Bool,
        includeDiskProcesses: Bool,
        forceRun: Bool = false,
        completion: @escaping @Sendable (TelemetrySnapshot) -> Void
    ) {
        let acquiredLiveLock: Bool
        if includeLive && !forceRun {
            let acquired: Bool = samplingLock.withLock {
                if _isSamplingLive { return false }
                _isSamplingLive = true
                return true
            }
            guard acquired else { return }
            acquiredLiveLock = true
        } else {
            acquiredLiveLock = false
        }
        queue.async { [self] in
            defer {
                if acquiredLiveLock {
                    self.samplingLock.withLock { self._isSamplingLive = false }
                }
            }
            var snap = TelemetrySnapshot()
            snap.uptimeSeconds = readUptimeSeconds()

            if includeLive && config.showSensors {
                snap.sensors = readSensors()
            }

            if config.showBattery || config.menuBarMode == .battery {
                snap.battery = readBattery(
                    includeAccessories: includeLive,
                    includeHistory: includeLive,
                    smcPower: snap.sensors.systemPowerWatts,
                    batteryTempC: snap.sensors.batteryTempC
                )
            }

            if config.showCPU {
                snap.cpu = readCPU(isLiveTick: includeLive, attachHistories: includeLive)
            }
            if includeLive && config.showGPU {
                snap.gpu = readGPU()
            }
            if full && config.showMemory {
                snap.memory = readMemory()
            }
            if config.showNetwork {
                snap.network = readNetwork(
                    includeWiFi: includeLive,
                    isLiveTick: includeLive,
                    attachHistories: includeLive,
                    includeOnlineData: config.enableOnlineNetworkTools)
            }
            if full && config.showDisk {
                snap.disk = readDisk()
            }
            if includeLive && includeProcesses && (config.showCPU || config.showMemory || config.showDisk) {
                let (topCPU, topMem, topDisk) = readTopProcesses(includeDisk: includeDiskProcesses)
                snap.topCPU = topCPU
                snap.topMemory = topMem
                snap.topDisk = topDisk
            } else if !includeLive {
                prevProc = nil
            }
            completion(snap)
        }
    }

    // MARK: - Async Public IP (Cached 5 min, Popover-Only) & Live TCP Ping

    func clearOnlineNetworkCaches() {
        auxLock.withLock {
            _cachedPublicIP = nil
            _lastPublicIPFetch = 0
            _cachedPingMs = nil
        }
    }

    func refreshPublicIPIfStale() {
        let shouldFetch: Bool = auxLock.withLock {
            let now = CFAbsoluteTimeGetCurrent()
            if _publicIPInFlight { return false }
            if _cachedPublicIP != nil && (now - _lastPublicIPFetch) < 300 { return false }
            _publicIPInFlight = true
            return true
        }
        guard shouldFetch, let url = URL(string: "https://api.ipify.org") else { return }
        var req = URLRequest(url: url, timeoutInterval: 4.0)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self else { return }
            let ip = data.flatMap { String(data: $0, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            self.auxLock.withLock {
                if let ip, !ip.isEmpty, ip.count <= 45 {
                    self._cachedPublicIP = ip
                    self._lastPublicIPFetch = CFAbsoluteTimeGetCurrent()
                }
                self._publicIPInFlight = false
            }
        }.resume()
    }

    func measurePingAsync() {
        let shouldRun: Bool = auxLock.withLock {
            if _pingInFlight { return false }
            _pingInFlight = true
            return true
        }
        guard shouldRun else { return }
        pingQueue.async { [weak self] in
            let ms = Self.tcpConnectRTTMs(host: "1.1.1.1", port: 443, timeoutMs: 1200)
            self?.auxLock.withLock {
                self?._cachedPingMs = ms
                self?._pingInFlight = false
            }
        }
    }

    static func tcpConnectRTTMs(host: String, port: UInt16, timeoutMs: Int32) -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return nil }

        let t0 = CFAbsoluteTimeGetCurrent()
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 {
            return max(1, Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000.0).rounded()))
        }
        guard errno == EINPROGRESS else { return nil }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pr = poll(&pfd, 1, timeoutMs)
        guard pr > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return nil }

        var sockErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &len) == 0, sockErr == 0 else {
            return nil
        }
        return max(1, Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000.0).rounded()))
    }

    // MARK: - Uptime

    private func readUptimeSeconds() -> TimeInterval {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return 0 }
        return max(0, Date().timeIntervalSince1970 - Double(tv.tv_sec))
    }

    // MARK: - Persistent 7-Day Battery History

    private func loadBatteryHistoryIfNeeded() {
        guard !batteryHistoryLoaded else { return }
        batteryHistoryLoaded = true
        guard let data = try? Data(contentsOf: batteryHistoryURL),
            let decoded = try? JSONDecoder().decode([BatteryHistoryPoint].self, from: data)
        else { return }
        let cutoff = Date().timeIntervalSince1970 - BatteryChartRange.sevenDays.seconds
        batteryHistory = decoded.filter { $0.timestamp >= cutoff }
        lastBatteryHistoryTime = batteryHistory.last?.timestamp ?? 0
    }

    private func flushBatteryHistoryLocked(force: Bool) {
        guard batteryHistoryDirty else { return }
        let nowMono = CFAbsoluteTimeGetCurrent()
        if !force && lastBatteryFlushTime > 0 && (nowMono - lastBatteryFlushTime) < 1200 {
            return
        }
        if !batteryDirCreated {
            let dir = batteryHistoryURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            batteryDirCreated = true
        }
        if let data = try? JSONEncoder().encode(batteryHistory) {
            try? data.write(to: batteryHistoryURL, options: .atomic)
            batteryHistoryDirty = false
            lastBatteryFlushTime = nowMono
        }
    }

    // MARK: - Battery + Bluetooth Accessories

    private func readBattery(
        includeAccessories: Bool,
        includeHistory: Bool,
        smcPower: Double?,
        batteryTempC: Double?
    ) -> BatterySnapshot {
        loadBatteryHistoryIfNeeded()

        var b = BatterySnapshot()
        if includeAccessories {
            b.accessories = readBluetoothAccessories()
        }

        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else {
            b.energyMode = Self.readEnergyMode(externalConnected: true)
            return b
        }
        defer { IOObjectRelease(service) }

        var propsUnmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsUnmanaged, kCFAllocatorDefault, 0)
            == KERN_SUCCESS,
            let dict = propsUnmanaged?.takeRetainedValue() as? [String: Any]
        else {
            b.energyMode = Self.readEnergyMode(externalConnected: false)
            return b
        }

        b.isPresent = true
        b.percent = (dict["CurrentCapacity"] as? Int) ?? 100
        b.externalConnected = (dict["ExternalConnected"] as? Bool) ?? false
        b.energyMode = Self.readEnergyMode(externalConnected: b.externalConnected)
        b.isCharging = (dict["IsCharging"] as? Bool) ?? false
        b.fullyCharged = (dict["FullyCharged"] as? Bool) ?? false
        b.cycleCount = (dict["CycleCount"] as? Int) ?? 0

        if let charger = dict["ChargerData"] as? [String: Any] {
            b.notChargingReason = (charger["NotChargingReason"] as? Int) ?? 0
        }
        if let ttf = dict["AvgTimeToFull"] as? Int, ttf > 0, ttf < 60_000 {
            b.minutesToFull = ttf
        }
        if let tte = dict["AvgTimeToEmpty"] as? Int, tte > 0, tte < 60_000 {
            b.minutesToEmpty = tte
        }

        let voltageMv = (dict["Voltage"] as? Int64) ?? 0
        let rawAmps = (dict["InstantAmperage"] as? Int64) ?? (dict["Amperage"] as? Int64) ?? 0
        b.batteryWatts = Double(voltageMv) * Double(rawAmps) / 1_000_000.0

        if let smcPower, smcPower > 0.1 {
            b.systemWatts = smcPower
        } else if let telemetry = dict["PowerTelemetryData"] as? [String: Any] {
            if let sysLoad = telemetry["SystemLoad"] as? Int64, sysLoad > 0 {
                b.systemWatts = Double(sysLoad) / 1000.0
            } else if let sysIn = telemetry["SystemPowerIn"] as? Int64, sysIn > 0 {
                b.systemWatts = Double(sysIn) / 1000.0
            }
        }
        if b.systemWatts == 0 {
            b.systemWatts = abs(b.batteryWatts)
        }
        if let adapter = dict["AdapterDetails"] as? [String: Any] {
            b.adapterWatts = (adapter["Watts"] as? Int) ?? 0
            b.adapterName = ((adapter["Name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let tempRaw = dict["Temperature"] as? Double, tempRaw > 500, tempRaw < 9000 {
            b.temperatureC = tempRaw / 100.0
        } else {
            b.temperatureC = batteryTempC
        }

        let bdata = dict["BatteryData"] as? [String: Any]
        let rawMax = (dict["AppleRawMaxCapacity"] as? Double)
            ?? (bdata?["AppleRawMaxCapacity"] as? Double) ?? 0
        let design = (dict["DesignCapacity"] as? Double)
            ?? (bdata?["DesignCapacity"] as? Double) ?? 0
        if rawMax > 0 && design > 0 {
            b.healthPercent = min(100, (rawMax / design) * 100.0)
            b.condition = b.healthPercent >= 80 ? "Normal" : "Service Recommended"
        }

        lastKnownBatteryIsCharging = b.isCharging

        // Record battery charge history (debounced disk flush every 20 min + on sleep/stop).
        let now = Date().timeIntervalSince1970
        let shouldAppend =
            batteryHistory.isEmpty
            || Int(batteryHistory.last?.percent ?? -1) != b.percent
            || batteryHistory.last?.isCharging != b.isCharging
            || (batteryHistory.last?.externalConnected ?? b.isCharging) != b.externalConnected
            || (now - lastBatteryHistoryTime) >= 600
        if shouldAppend {
            let cutoff = now - BatteryChartRange.sevenDays.seconds
            batteryHistory.removeAll { $0.timestamp < cutoff }
            batteryHistory.append(
                BatteryHistoryPoint(
                    timestamp: now,
                    percent: Double(b.percent),
                    isCharging: b.isCharging,
                    externalConnected: b.externalConnected))
            if batteryHistory.count > 720 {
                batteryHistory.removeFirst(batteryHistory.count - 720)
            }
            lastBatteryHistoryTime = now
            batteryHistoryDirty = true
            flushBatteryHistoryLocked(force: false)
        }
        if includeHistory {
            b.history = batteryHistory
        }
        return b
    }

    private static func readEnergyMode(externalConnected: Bool) -> EnergyMode {
        let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        var activePrefs: [String: Any]? = nil
        if let dict = copyActivePMPreferencesSymbol?()?.takeRetainedValue() as? [String: Any] {
            let sourceKey = externalConnected ? "AC Power" : "Battery Power"
            activePrefs = dict[sourceKey] as? [String: Any]
        }
        return TelemetryMath.resolveEnergyMode(
            isLowPowerModeEnabled: isLowPower,
            activePowerPrefs: activePrefs
        )
    }

    private func readBluetoothAccessories() -> [BluetoothBattery] {
        let now = CFAbsoluteTimeGetCurrent()
        if let cached = cachedBluetooth, (now - cached.time) < 5.0 {
            return cached.items
        }
        guard let blob = bespokeCopyPowerSourcesByType(4)?.takeRetainedValue(),
            let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            cachedBluetooth = ([], now)
            return []
        }

        var results: [BluetoothBattery] = []
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                let cap = (d[kIOPSCurrentCapacityKey as String] as? NSNumber)?.intValue
            else { continue }
            let type = (d[kIOPSTypeKey as String] as? String) ?? ""
            if type == kIOPSInternalBatteryType { continue }
            let rawName = (d[kIOPSNameKey as String] as? String) ?? "Accessory"
            let part = (d["Part Identifier"] as? String) ?? ""
            let isCharging = (d[kIOPSIsChargingKey as String] as? Bool) ?? false
            results.append(
                BluetoothBattery(
                    name: rawName,
                    percent: max(0, min(100, cap)),
                    part: part,
                    isCharging: isCharging
                ))
        }
        cachedBluetooth = (results, now)
        return results
    }

    // MARK: - CPU (`host_processor_info` Per-Core + Multi-Timeframe History)

    private func readCPU(isLiveTick: Bool, attachHistories: Bool) -> CPUSnapshot {
        var snap = CPUSnapshot()
        snap.efficiencyCoreCount = effCoreCount
        snap.performanceCoreCount = perfCoreCount

        if attachHistories {
            var loads = [Double](repeating: 0, count: 3)
            let nLoads = getloadavg(&loads, 3)
            if nLoads >= 1 { snap.loadAverage1m = loads[0] }
            if nLoads >= 2 { snap.loadAverage5m = loads[1] }
            if nLoads >= 3 { snap.loadAverage15m = loads[2] }
        }

        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let kr = host_processor_info(
            hostPort, PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCPUInfo)
        guard kr == KERN_SUCCESS, let info = cpuInfo else {
            if attachHistories { attachCPUHistories(to: &snap) }
            return snap
        }
        defer {
            let size = vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        let coreCount = Int(numCPUs)
        let stride = Int(CPU_STATE_MAX)
        var currentTicks: [(user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)] = []
        currentTicks.reserveCapacity(coreCount)

        for i in 0..<coreCount {
            let base = i * stride
            let u = UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])
            let s = UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])
            let id = UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])
            let n = UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            currentTicks.append((u, s, id, n))
        }

        if prevCoreTicks.count == coreCount {
            var sumUser: UInt64 = 0
            var sumSys: UInt64 = 0
            var sumTotal: UInt64 = 0
            var coreLoads = attachHistories ? [Double](repeating: 0, count: coreCount) : []

            for i in 0..<coreCount {
                let c = currentTicks[i]
                let p = prevCoreTicks[i]
                let dU = UInt64(c.user &- p.user) &+ UInt64(c.nice &- p.nice)
                let dS = UInt64(c.sys &- p.sys)
                let dI = UInt64(c.idle &- p.idle)
                let tot = dU &+ dS &+ dI
                sumUser &+= dU
                sumSys &+= dS
                sumTotal &+= tot
                if attachHistories && tot > 0 {
                    coreLoads[i] = min(100, Double(dU &+ dS) / Double(tot) * 100.0)
                }
            }
            if sumTotal > 0 {
                snap.userPercent = Double(sumUser) / Double(sumTotal) * 100.0
                snap.systemPercent = Double(sumSys) / Double(sumTotal) * 100.0
                snap.totalPercent = min(100, snap.userPercent + snap.systemPercent)
            }
            if attachHistories {
                snap.perCoreLoads = coreLoads
                if effCoreCount > 0 && effCoreCount < coreCount {
                    let eSlice = coreLoads[0..<effCoreCount]
                    let pSlice = coreLoads[effCoreCount..<coreCount]
                    snap.efficiencyPercent = eSlice.reduce(0, +) / Double(eSlice.count)
                    snap.performancePercent = pSlice.reduce(0, +) / Double(pSlice.count)
                } else {
                    snap.performancePercent = snap.totalPercent
                }
            }
        } else if attachHistories {
            snap.perCoreLoads = [Double](repeating: 0, count: coreCount)
        }

        prevCoreTicks = currentTicks
        let now = CFAbsoluteTimeGetCurrent()
        if isLiveTick {
            cpuUser1m.append(snap.userPercent)
            cpuSys1m.append(snap.systemPercent)
        }
        if lastCPU5mTime == 0 || (now - lastCPU5mTime) >= 2.8 {
            lastCPU5mTime = now
            cpuUser5m.append(snap.userPercent)
            cpuSys5m.append(snap.systemPercent)
        }
        if lastCPU15mTime == 0 || (now - lastCPU15mTime) >= 9.5 {
            lastCPU15mTime = now
            cpuUser15m.append(snap.userPercent)
            cpuSys15m.append(snap.systemPercent)
        }
        if attachHistories {
            attachCPUHistories(to: &snap)
        }
        return snap
    }

    private func attachCPUHistories(to snap: inout CPUSnapshot) {
        snap.userHistory1m = cpuUser1m.orderedValues()
        snap.systemHistory1m = cpuSys1m.orderedValues()
        snap.userHistory5m = cpuUser5m.orderedValues()
        snap.systemHistory5m = cpuSys5m.orderedValues()
        snap.userHistory15m = cpuUser15m.orderedValues()
        snap.systemHistory15m = cpuSys15m.orderedValues()
    }

    // MARK: - Apple Silicon GPU (`IOAccelerator`)

    private func readGPU() -> GPUSnapshot {
        var snap = GPUSnapshot()
        if gpuService == 0 {
            var iter: io_iterator_t = 0
            if IOServiceGetMatchingServices(
                kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == KERN_SUCCESS
            {
                defer { IOObjectRelease(iter) }
                while case let svc = IOIteratorNext(iter), svc != 0 {
                    var propsRef: Unmanaged<CFMutableDictionary>?
                    if IORegistryEntryCreateCFProperties(svc, &propsRef, kCFAllocatorDefault, 0)
                        == KERN_SUCCESS,
                        let props = propsRef?.takeRetainedValue() as? [String: Any],
                        props["PerformanceStatistics"] != nil
                    {
                        gpuService = svc
                        break
                    }
                    IOObjectRelease(svc)
                }
            }
        }
        guard gpuService != 0 else {
            snap.history = gpuHistory.orderedValues()
            return snap
        }

        var propsRef: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(gpuService, &propsRef, kCFAllocatorDefault, 0)
            == KERN_SUCCESS,
            let props = propsRef?.takeRetainedValue() as? [String: Any],
            let stats = props["PerformanceStatistics"] as? [String: Any]
        {
            snap.isAvailable = true
            if let model = props["model"] as? String, !model.isEmpty {
                snap.modelName = model
            }
            snap.devicePercent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue ?? 0
            snap.rendererPercent = (stats["Renderer Utilization %"] as? NSNumber)?.doubleValue ?? 0
            snap.tilerPercent = (stats["Tiler Utilization %"] as? NSNumber)?.doubleValue ?? 0
            snap.inUseMemoryBytes = (stats["In use system memory"] as? NSNumber)?.uint64Value ?? 0
            snap.allocatedMemoryBytes = (stats["Alloc system memory"] as? NSNumber)?.uint64Value ?? 0
        } else {
            IOObjectRelease(gpuService)
            gpuService = 0
        }

        gpuHistory.append(snap.devicePercent)
        snap.history = gpuHistory.orderedValues()
        return snap
    }

    // MARK: - Sensors, Temps, Power & Fans (IOHID + AppleSMC 80-byte + ThermalState)

    private func readSensors() -> SensorsSnapshot {
        var snap = SensorsSnapshot()

        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            snap.thermalStateTitle = "Nominal"; snap.thermalSeverity = 0
        case .fair:
            snap.thermalStateTitle = "Fair"; snap.thermalSeverity = 1
        case .serious:
            snap.thermalStateTitle = "Serious"; snap.thermalSeverity = 2
        case .critical:
            snap.thermalStateTitle = "Critical"; snap.thermalSeverity = 3
        @unknown default:
            snap.thermalStateTitle = "Nominal"; snap.thermalSeverity = 0
        }

        if hidClientObj == nil {
            if let created = bespokeHIDClientCreate(kCFAllocatorDefault)?.takeRetainedValue() {
                let matching: [String: Any] = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5]
                bespokeHIDClientSetMatching(Unmanaged.passUnretained(created).toOpaque(), matching as CFDictionary)
                hidClientObj = created
            }
        }
        if hidThermalSensors == nil, let clientObj = hidClientObj,
            let services = bespokeHIDClientCopyServices(
                Unmanaged.passUnretained(clientObj).toOpaque()
            )?.takeRetainedValue() as? [AnyObject]
        {
            var matched: [(service: AnyObject, kind: HIDThermalKind, name: String)] = []
            matched.reserveCapacity(16)
            for svcObj in services {
                let svcPtr = Unmanaged.passUnretained(svcObj).toOpaque()
                guard let nameObj = bespokeHIDServiceCopyProperty(svcPtr, "Product" as CFString)?
                    .takeRetainedValue() as? String
                else { continue }
                let lower = nameObj.lowercased()
                if lower.contains("tdie") {
                    matched.append((svcObj, .die, nameObj))
                } else if lower.contains("nand") {
                    matched.append((svcObj, .nand, "SSD NAND"))
                } else if lower.contains("battery") || lower.contains("gas gauge") {
                    matched.append((svcObj, .battery, nameObj))
                } else if lower.contains("tdev") {
                    matched.append((svcObj, .device, nameObj))
                }
            }
            hidThermalSensors = matched
        }

        var dieTemps: [Double] = []
        var batTemps: [Double] = []
        var ssdTemps: [Double] = []
        var namedTemps: [String: Double] = [:]

        if let sensors = hidThermalSensors {
            for entry in sensors {
                let svcPtr = Unmanaged.passUnretained(entry.service).toOpaque()
                guard let evObj = bespokeHIDServiceCopyEvent(svcPtr, 15, 0, 0)?.takeRetainedValue()
                else { continue }
                let temp = bespokeHIDEventGetFloatValue(
                    Unmanaged.passUnretained(evObj).toOpaque(), 15 << 16)
                guard temp > 10 && temp < 125 else { continue }

                switch entry.kind {
                case .die:
                    dieTemps.append(temp)
                    namedTemps[entry.name] = temp
                case .nand:
                    ssdTemps.append(temp)
                    namedTemps["SSD NAND"] = max(namedTemps["SSD NAND"] ?? 0, temp)
                case .battery:
                    batTemps.append(temp)
                case .device:
                    namedTemps[entry.name] = temp
                }
            }
        }

        if !dieTemps.isEmpty {
            snap.cpuTempC = dieTemps.reduce(0, +) / Double(dieTemps.count)
            snap.cpuPeakTempC = dieTemps.max()
        }
        if !ssdTemps.isEmpty {
            snap.ssdTempC = ssdTemps.reduce(0, +) / Double(ssdTemps.count)
        }
        if !batTemps.isEmpty {
            snap.batteryTempC = batTemps.reduce(0, +) / Double(batTemps.count)
        }

        if smcConn == 0 {
            let smcSvc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
            if smcSvc != 0 {
                defer { IOObjectRelease(smcSvc) }
                var conn: io_connect_t = 0
                if IOServiceOpen(smcSvc, mach_task_self_, 0, &conn) == KERN_SUCCESS {
                    smcConn = conn
                }
            }
        }
        if smcConn != 0 {
            let conn = smcConn
            if let pstr = readSMCFloat(conn, "PSTR"), pstr > 0.1 && pstr < 300 {
                snap.systemPowerWatts = pstr
            }
            if let pdtr = readSMCFloat(conn, "PDTR"), pdtr > 0.1 && pdtr < 300 {
                snap.dcInPowerWatts = pdtr
            }
            if snap.cpuTempC == nil, let tp = readSMCFloat(conn, "Tp01"), tp > 15 && tp < 120 {
                snap.cpuTempC = tp
            }
            if snap.batteryTempC == nil, let tb = readSMCFloat(conn, "TB0T"), tb > 10 && tb < 80 {
                snap.batteryTempC = tb
            }
            if smcHasFans != false {
                if let fanCount = readSMCUInt8(conn, "FNum") {
                    smcHasFans = fanCount > 0
                    if fanCount > 0 && fanCount <= 4 {
                        for i in 0..<Int(fanCount) {
                            let actual = readSMCFanRPM(conn, "F\(i)Ac") ?? 0
                            let minR = readSMCFanRPM(conn, "F\(i)Mn") ?? 0
                            let maxR = readSMCFanRPM(conn, "F\(i)Mx") ?? 6000
                            snap.fans.append(
                                FanReading(
                                    name: fanCount == 1 ? "Fan" : "Fan \(i + 1)",
                                    rpm: actual,
                                    minRPM: minR,
                                    maxRPM: max(maxR, 1000)
                                ))
                        }
                    }
                } else {
                    smcHasFans = false
                }
            }
        }

        var curated: [SensorReading] = []
        if let cpuAvg = snap.cpuTempC {
            curated.append(SensorReading(name: "CPU Die Average", celsius: cpuAvg))
        }
        if let cpuPeak = snap.cpuPeakTempC {
            curated.append(SensorReading(name: "CPU Die Peak", celsius: cpuPeak))
        }
        if let ssd = snap.ssdTempC {
            curated.append(SensorReading(name: "SSD NAND", celsius: ssd))
        }
        if let bat = snap.batteryTempC {
            curated.append(SensorReading(name: "Battery", celsius: bat))
        }
        let sortedDies = namedTemps.filter { $0.key.lowercased().contains("tdie") }
            .sorted { $0.value > $1.value }
            .prefix(6)
        for (idx, item) in sortedDies.enumerated() {
            curated.append(SensorReading(name: "Core Sensor \(idx + 1)", celsius: item.value))
        }
        snap.temperatures = curated
        return snap
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private struct SMCBuffer80 {
        var b0: UInt64 = 0; var b1: UInt64 = 0; var b2: UInt64 = 0; var b3: UInt64 = 0; var b4: UInt64 = 0
        var b5: UInt64 = 0; var b6: UInt64 = 0; var b7: UInt64 = 0; var b8: UInt64 = 0; var b9: UInt64 = 0
    }

    private func readSMCKey(
        _ conn: io_connect_t, _ key: String
    ) -> (dataType: UInt32, dataSize: Int, b0: UInt8, b1: UInt8, b2: UInt8, b3: UInt8)? {
        let keyCode = Self.fourCC(key)
        var inp = SMCBuffer80()
        var out = SMCBuffer80()

        var dataSize: UInt32
        var dataType: UInt32
        if let cached = smcKeyInfoCache[keyCode] {
            dataSize = cached.dataSize
            dataType = cached.dataType
        } else {
            withUnsafeMutableBytes(of: &inp) { raw in
                raw.storeBytes(of: keyCode, toByteOffset: 0, as: UInt32.self)
                raw[42] = 9  // kSMCGetKeyInfo
            }
            var outSize = 80
            let kr = withUnsafeBytes(of: &inp) { inPtr in
                withUnsafeMutableBytes(of: &out) { outPtr in
                    IOConnectCallStructMethod(conn, 2, inPtr.baseAddress!, 80, outPtr.baseAddress!, &outSize)
                }
            }
            guard kr == KERN_SUCCESS else { return nil }
            let status: UInt8 = withUnsafeBytes(of: &out) { $0[40] }
            guard status == 0 else { return nil }
            dataSize = withUnsafeBytes(of: &out) { $0.load(fromByteOffset: 28, as: UInt32.self) }
            dataType = withUnsafeBytes(of: &out) { $0.load(fromByteOffset: 32, as: UInt32.self) }
            guard dataSize > 0 && dataSize <= 32 else { return nil }
            smcKeyInfoCache[keyCode] = (dataSize, dataType)
        }

        inp = SMCBuffer80()
        out = SMCBuffer80()
        withUnsafeMutableBytes(of: &inp) { raw in
            raw.storeBytes(of: keyCode, toByteOffset: 0, as: UInt32.self)
            raw.storeBytes(of: dataSize, toByteOffset: 28, as: UInt32.self)
            raw[42] = 5  // kSMCReadKey
        }
        var outSize = 80
        let kr2 = withUnsafeBytes(of: &inp) { inPtr in
            withUnsafeMutableBytes(of: &out) { outPtr in
                IOConnectCallStructMethod(conn, 2, inPtr.baseAddress!, 80, outPtr.baseAddress!, &outSize)
            }
        }
        guard kr2 == KERN_SUCCESS else { return nil }
        return withUnsafeBytes(of: &out) { raw in
            guard raw[40] == 0 else { return nil }
            return (dataType, Int(dataSize), raw[48], raw[49], raw[50], raw[51])
        }
    }

    private static let smcTypeFlt = fourCC("flt ")
    private static let smcTypeSp78 = fourCC("sp78")
    private static let smcTypeFpe2 = fourCC("fpe2")

    private func readSMCFloat(_ conn: io_connect_t, _ key: String) -> Double? {
        guard let r = readSMCKey(conn, key) else { return nil }
        if r.dataType == Self.smcTypeFlt && r.dataSize == 4 {
            let bits = UInt32(r.b0) | (UInt32(r.b1) << 8) | (UInt32(r.b2) << 16) | (UInt32(r.b3) << 24)
            let f = Float(bitPattern: bits)
            return f.isFinite ? Double(f) : nil
        }
        if r.dataType == Self.smcTypeSp78 && r.dataSize == 2 {
            let raw = Int16(bitPattern: (UInt16(r.b0) << 8) | UInt16(r.b1))
            return Double(raw) / 256.0
        }
        return nil
    }

    private func readSMCUInt8(_ conn: io_connect_t, _ key: String) -> UInt8? {
        guard let r = readSMCKey(conn, key), r.dataSize >= 1 else { return nil }
        return r.b0
    }

    private func readSMCFanRPM(_ conn: io_connect_t, _ key: String) -> Int? {
        guard let r = readSMCKey(conn, key) else { return nil }
        if r.dataType == Self.smcTypeFlt && r.dataSize == 4 {
            let bits = UInt32(r.b0) | (UInt32(r.b1) << 8) | (UInt32(r.b2) << 16) | (UInt32(r.b3) << 24)
            let f = Float(bitPattern: bits)
            return f.isFinite ? max(0, Int(f.rounded())) : nil
        }
        if r.dataType == Self.smcTypeFpe2 && r.dataSize == 2 {
            return Int((UInt16(r.b0) << 8 | UInt16(r.b1)) >> 2)
        }
        return nil
    }

    // MARK: - Memory (`host_statistics64` + Pressure + Page I/O + Swap)

    private func readMemory() -> MemorySnapshot {
        var snap = MemorySnapshot()
        snap.totalBytes = physicalMemoryBytes

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let pageSize = pageSizeBytes
            let internalPages = UInt64(stats.internal_page_count)
            let purgeablePages = UInt64(stats.purgeable_count)
            let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
            snap.appBytes = appPages * pageSize
            snap.wiredBytes = UInt64(stats.wire_count) * pageSize
            snap.compressedBytes = UInt64(stats.compressor_page_count) * pageSize
            snap.usedBytes = min(physicalMemoryBytes, snap.appBytes + snap.wiredBytes + snap.compressedBytes)
            snap.freeBytes = physicalMemoryBytes > snap.usedBytes ? (physicalMemoryBytes - snap.usedBytes) : 0
            snap.pageInsBytes = UInt64(stats.pageins) * pageSize
            snap.pageOutsBytes = UInt64(stats.pageouts) * pageSize
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            snap.swapUsedBytes = swap.xsu_used
            snap.swapTotalBytes = swap.xsu_total
        }

        var pressure: Int32 = 1
        var pressureSize = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pressureSize, nil, 0) == 0 {
            snap.pressureLevel = Int(pressure)
        }
        snap.pressurePercent = TelemetryMath.memoryPressurePercent(
            totalBytes: snap.totalBytes,
            wiredBytes: snap.wiredBytes,
            compressedBytes: snap.compressedBytes,
            appBytes: snap.appBytes,
            swapUsedBytes: snap.swapUsedBytes,
            kernelPressureLevel: snap.pressureLevel
        )
        return snap
    }

    // MARK: - Network (`getifaddrs` Per-Interface Wrapping Deltas + Cached `CoreWLAN`)

    private func readNetwork(
        includeWiFi: Bool, isLiveTick: Bool, attachHistories: Bool, includeOnlineData: Bool = false
    ) -> NetworkSnapshot {
        var snap = NetworkSnapshot()
        if attachHistories && includeOnlineData {
            let (pubIP, pingMs) = auxLock.withLock { (_cachedPublicIP, _cachedPingMs) }
            snap.publicIP = pubIP
            snap.pingMs = pingMs
        }

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            if attachHistories { attachNetHistories(to: &snap) }
            return snap
        }
        defer { freeifaddrs(ifaddr) }

        var currentByIface: [String: (bytesIn: UInt32, bytesOut: UInt32)] = [:]
        var activeName = "—"
        var activeIP = "Offline"

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let ifa = current.pointee
            let flags = Int32(ifa.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback, let addr = ifa.ifa_addr {
                let family = addr.pointee.sa_family
                if family == UInt8(AF_LINK) || (attachHistories && family == UInt8(AF_INET) && activeIP == "Offline") {
                    // Check C prefix "en" BEFORE allocating a Swift String (skips awdl0/utun*/llw0/bridge* zero-alloc).
                    if let cName = ifa.ifa_name, cName[0] == 0x65, cName[1] == 0x6E {
                        let name = String(cString: cName)
                        if family == UInt8(AF_LINK), let dataPtr = ifa.ifa_data {
                            let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                            currentByIface[name] = (data.ifi_ibytes, data.ifi_obytes)
                        } else if family == UInt8(AF_INET) {
                            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                            if getnameinfo(
                                addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                                nil, 0, NI_NUMERICHOST) == 0
                            {
                                let bytes = host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                                activeIP = String(decoding: bytes, as: UTF8.self)
                                activeName = name == "en0" ? "Wi-Fi" : name
                            }
                        }
                    }
                }
            }
            ptr = ifa.ifa_next
        }

        let now = CFAbsoluteTimeGetCurrent()
        if let prevTime = prevNetTime {
            let dt = max(0.25, now - prevTime)
            var deltaIn: UInt64 = 0
            var deltaOut: UInt64 = 0
            for (iface, cur) in currentByIface {
                if let prev = prevNetByIface[iface] {
                    // Wrapping 32-bit unsigned subtraction handles 4 GiB rollovers cleanly,
                    // and per-interface keys avoid bogus spikes when a secondary interface connects.
                    deltaIn &+= UInt64(cur.bytesIn &- prev.bytesIn)
                    deltaOut &+= UInt64(cur.bytesOut &- prev.bytesOut)
                }
            }
            snap.bytesInPerSec = Double(deltaIn) / dt
            snap.bytesOutPerSec = Double(deltaOut) / dt
        }
        prevNetByIface = currentByIface
        prevNetTime = now
        peakNetIn = max(peakNetIn, snap.bytesInPerSec)
        peakNetOut = max(peakNetOut, snap.bytesOutPerSec)

        snap.peakInBytesPerSec = peakNetIn
        snap.peakOutBytesPerSec = peakNetOut
        snap.interfaceName = activeName
        snap.ipAddress = activeIP

        if isLiveTick {
            netDown1m.append(snap.bytesInPerSec)
            netUp1m.append(snap.bytesOutPerSec)
        }
        if lastNet5mTime == 0 || (now - lastNet5mTime) >= 2.8 {
            lastNet5mTime = now
            netDown5m.append(snap.bytesInPerSec)
            netUp5m.append(snap.bytesOutPerSec)
        }
        if attachHistories {
            attachNetHistories(to: &snap)
        }

        if includeWiFi {
            if let cached = cachedWiFi, (now - cached.time) < 3.0 {
                snap.wifiSSID = cached.ssid
                snap.wifiRSSI = cached.rssi
                snap.wifiNoise = cached.noise
                snap.wifiTxRateMbps = cached.txRate
                snap.wifiChannel = cached.channel
                snap.wifiBandLabel = cached.band
            } else if let iface = CWWiFiClient.shared().interface() {
                let rssi = iface.rssiValue()
                let validRssi = rssi < 0 ? rssi : nil
                let noise = validRssi != nil ? iface.noiseMeasurement() : nil
                let tx = iface.transmitRate()
                let txOpt = tx > 0 ? tx : nil
                let ssid = iface.ssid()
                var chNum: Int?
                var band: String?
                if let ch = iface.wlanChannel() {
                    chNum = ch.channelNumber
                    switch ch.channelBand {
                    case .band2GHz: band = "2.4 GHz"
                    case .band5GHz: band = "5 GHz"
                    case .band6GHz: band = "6 GHz"
                    default: break
                    }
                }
                cachedWiFi = (ssid, validRssi, noise, txOpt, chNum, band, now)
                snap.wifiSSID = ssid
                snap.wifiRSSI = validRssi
                snap.wifiNoise = noise
                snap.wifiTxRateMbps = txOpt
                snap.wifiChannel = chNum
                snap.wifiBandLabel = band
            }
        }
        return snap
    }

    private func attachNetHistories(to snap: inout NetworkSnapshot) {
        snap.downHistory1m = netDown1m.orderedValues()
        snap.upHistory1m = netUp1m.orderedValues()
        snap.downHistory5m = netDown5m.orderedValues()
        snap.upHistory5m = netUp5m.orderedValues()
    }

    // MARK: - Disk (`statfs` + `IOBlockStorageDriver`)

    private func readDisk() -> DiskSnapshot {
        var snap = DiskSnapshot()
        let now = CFAbsoluteTimeGetCurrent()
        // Cache APFS volume capacity for 15 s (`.volumeAvailableCapacityForImportantUsageKey`
        // triggers APFS snapshot / cachedelete XPC that can take 10–100 ms per call).
        if let cached = cachedVolume, (now - cached.time) < 15.0 {
            snap.volumeName = cached.name
            snap.totalBytes = cached.total
            snap.freeBytes = cached.free
        } else {
            if let url = URL(string: "file:///"),
                let vals = try? url.resourceValues(forKeys: [
                    .volumeNameKey,
                    .volumeTotalCapacityKey,
                    .volumeAvailableCapacityForImportantUsageKey,
                ])
            {
                if let name = vals.volumeName, !name.isEmpty { snap.volumeName = name }
                if let tot = vals.volumeTotalCapacity, tot > 0 { snap.totalBytes = UInt64(tot) }
                if let important = vals.volumeAvailableCapacityForImportantUsage, important > 0 {
                    snap.freeBytes = UInt64(important)
                }
            }
            if snap.totalBytes == 0 {
                var fs = statfs()
                if statfs("/", &fs) == 0 {
                    let blockSize = UInt64(fs.f_bsize)
                    snap.totalBytes = UInt64(fs.f_blocks) * blockSize
                    snap.freeBytes = UInt64(fs.f_bavail) * blockSize
                }
            }
            cachedVolume = (snap.volumeName, snap.totalBytes, snap.freeBytes, now)
        }

        var iter: io_iterator_t = 0
        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        if IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == KERN_SUCCESS
        {
            defer { IOObjectRelease(iter) }
            while case let svc = IOIteratorNext(iter), svc != 0 {
                defer { IOObjectRelease(svc) }
                if let stats = IORegistryEntryCreateCFProperty(
                    svc, "Statistics" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? [String: Any] {
                    totalRead &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                    totalWrite &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
                }
            }
        }

        if let prev = prevDisk {
            let dt = max(0.25, now - prev.time)
            if totalRead >= prev.read {
                snap.readBytesPerSec = Double(totalRead - prev.read) / dt
            }
            if totalWrite >= prev.write {
                snap.writeBytesPerSec = Double(totalWrite - prev.write) / dt
            }
        }
        prevDisk = (totalRead, totalWrite, now)
        peakDiskRead = max(peakDiskRead, snap.readBytesPerSec)
        peakDiskWrite = max(peakDiskWrite, snap.writeBytesPerSec)
        snap.peakReadBytesPerSec = peakDiskRead
        snap.peakWriteBytesPerSec = peakDiskWrite
        diskReadHistory.append(snap.readBytesPerSec)
        diskWriteHistory.append(snap.writeBytesPerSec)
        snap.readHistory = diskReadHistory.orderedValues()
        snap.writeHistory = diskWriteHistory.orderedValues()
        return snap
    }

    // MARK: - Top Processes: CPU, Memory & Disk I/O (`proc_pidinfo` + `proc_pid_rusage`)

    private func readTopProcesses(includeDisk: Bool) -> (
        cpu: [ProcessSample], memory: [ProcessSample], disk: [ProcessSample]
    ) {
        let countGuess = proc_listallpids(nil, 0)
        guard countGuess > 0 else { return ([], [], []) }
        var pids = [pid_t](repeating: 0, count: Int(countGuess) + 64)
        // `proc_listallpids` returns the NUMBER of PIDs written (NOT byte count!).
        let pidCount = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard pidCount > 0 else { return ([], [], []) }
        let actualCount = min(Int(pidCount), pids.count)

        let now = CFAbsoluteTimeGetCurrent()
        let prev = prevProc
        let dtSec = prev.map { max(0.2, now - $0.time) } ?? 1.0
        let dtNs = dtSec * 1_000_000_000.0

        var nextCPU: [pid_t: UInt64] = [:]
        var nextRead: [pid_t: UInt64] = [:]
        var nextWrite: [pid_t: UInt64] = [:]
        nextCPU.reserveCapacity(actualCount)

        struct RawProc {
            var pid: pid_t
            var cpuPercent: Double
            var memoryBytes: UInt64
            var diskReadPerSec: Double
            var diskWritePerSec: Double
            var cumulativeDisk: UInt64
        }

        var rawSamples: [RawProc] = []
        rawSamples.reserveCapacity(actualCount)

        var taskInfo = proc_taskinfo()
        let infoSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        var rusage = rusage_info_v4()

        for i in 0..<actualCount {
            let pid = pids[i]
            guard pid > 0 else { continue }
            let written = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, infoSize)
            guard written == infoSize else { continue }

            let totalTime = taskInfo.pti_total_user &+ taskInfo.pti_total_system
            nextCPU[pid] = totalTime

            var cpuPct = 0.0
            if let prevTime = prev?.cpu[pid], totalTime >= prevTime {
                // Convert Mach absolute timebase ticks to nanoseconds (41.667 ns/tick on Apple Silicon!).
                cpuPct = (Double(totalTime - prevTime) * machTickToNs) / dtNs * 100.0
            }
            let mem = taskInfo.pti_resident_size

            var diskR = 0.0
            var diskW = 0.0
            var cumulativeDisk: UInt64 = 0
            if includeDisk {
                let ruRes = withUnsafeMutablePointer(to: &rusage) { ptr in
                    ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                        proc_pid_rusage(pid, RUSAGE_INFO_V4, rPtr)
                    }
                }
                if ruRes == 0 {
                    let curR = rusage.ri_diskio_bytesread
                    let curW = rusage.ri_diskio_byteswritten
                    cumulativeDisk = curR &+ curW
                    nextRead[pid] = curR
                    nextWrite[pid] = curW
                    if let pR = prev?.diskRead[pid], curR >= pR {
                        diskR = Double(curR - pR) / dtSec
                    }
                    if let pW = prev?.diskWrite[pid], curW >= pW {
                        diskW = Double(curW - pW) / dtSec
                    }
                }
            }

            if cpuPct < 0.01 && mem < 8 * 1024 * 1024 && (diskR + diskW) < 1 && cumulativeDisk < 1_048_576 {
                continue
            }
            rawSamples.append(
                RawProc(
                    pid: pid,
                    cpuPercent: cpuPct,
                    memoryBytes: mem,
                    diskReadPerSec: diskR,
                    diskWritePerSec: diskW,
                    cumulativeDisk: cumulativeDisk))
        }

        prevProc = (nextCPU, nextRead, nextWrite, now)
        if pidNameCache.count > 256 {
            pidNameCache.removeAll(keepingCapacity: true)
        }

        // Resolve `proc_name` ONLY for the ~10-20 PIDs that make the final Top-K lists (>90% fewer syscalls/Strings).
        var nameBuf = [CChar](repeating: 0, count: 64)
        func resolveName(_ pid: pid_t) -> String {
            if let cached = pidNameCache[pid] { return cached }
            nameBuf[0] = 0
            let nameLen = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
            let name: String
            if nameLen > 0 {
                let utf8 = nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                name = String(decoding: utf8, as: UTF8.self)
            } else {
                name = "pid \(pid)"
            }
            pidNameCache[pid] = name
            return name
        }

        func toSample(_ r: RawProc) -> ProcessSample {
            ProcessSample(
                pid: r.pid,
                name: resolveName(r.pid),
                cpuPercent: r.cpuPercent,
                memoryBytes: r.memoryBytes,
                diskReadPerSec: r.diskReadPerSec,
                diskWritePerSec: r.diskWritePerSec)
        }

        // Constant top-7 lists (no aggressive threshold drops) so flyout height stays rock-steady.
        let topCPU = rawSamples
            .sorted { lhs, rhs in
                if abs(lhs.cpuPercent - rhs.cpuPercent) > 0.05 {
                    return lhs.cpuPercent > rhs.cpuPercent
                }
                return lhs.memoryBytes > rhs.memoryBytes
            }
            .prefix(7)
            .map(toSample)

        let topMem = rawSamples
            .sorted { $0.memoryBytes > $1.memoryBytes }
            .prefix(7)
            .map(toSample)

        let topDisk: [ProcessSample]
        if includeDisk {
            topDisk = rawSamples
                .sorted { lhs, rhs in
                    let lRate = lhs.diskReadPerSec + lhs.diskWritePerSec
                    let rRate = rhs.diskReadPerSec + rhs.diskWritePerSec
                    if abs(lRate - rRate) > 1.0 {
                        return lRate > rRate
                    }
                    if lhs.cumulativeDisk != rhs.cumulativeDisk {
                        return lhs.cumulativeDisk > rhs.cumulativeDisk
                    }
                    return lhs.memoryBytes > rhs.memoryBytes
                }
                .prefix(6)
                .map(toSample)
        } else {
            topDisk = []
        }
        return (Array(topCPU), Array(topMem), topDisk)
    }
}

// MARK: - Formatting Helpers

enum TelemetryFormat {
    static func bytesPerSec(_ value: Double) -> String {
        if value >= 1_000_000_000 {
            return String(format: "%.1f GB/s", value / 1_000_000_000)
        } else if value >= 1_000_000 {
            return String(format: "%.1f MB/s", value / 1_000_000)
        } else if value >= 1_000 {
            return String(format: "%.0f KB/s", value / 1_000)
        } else {
            return String(format: "%.0f B/s", value)
        }
    }

    static func compactRate(_ value: Double) -> String {
        if value >= 1_000_000_000 {
            return String(format: "%.1f GB/s", value / 1_000_000_000)
        } else if value >= 1_000_000 {
            return String(format: "%.1f MB/s", value / 1_000_000)
        } else if value >= 1_000 {
            return String(format: "%.0f KB/s", value / 1_000)
        } else if value >= 1 {
            return String(format: "%.0f B/s", value)
        } else {
            return "—"
        }
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 10 {
            return String(format: "%.1f GB", gb)
        } else {
            return String(format: "%.2f GB", gb)
        }
    }

    static func megabytesOrGB(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1024 {
            return String(format: "%.1f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }

    static func temp(_ celsius: Double?) -> String {
        guard let c = celsius else { return "—" }
        return String(format: "%.0f°", c)
    }

    static func mbps(_ value: Double) -> String {
        if value >= 100 {
            return String(format: "%.0f Mbps", value)
        }
        return String(format: "%.1f Mbps", value)
    }

    private static let formatterLock = UnfairLock()
    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let longTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, HH:mm"
        return f
    }()

    static func shortTimestamp(_ ts: TimeInterval, longSpan: Bool) -> String {
        let date = Date(timeIntervalSince1970: ts)
        return formatterLock.withLock {
            (longSpan ? longTimeFormatter : shortTimeFormatter).string(from: date)
        }
    }
}
