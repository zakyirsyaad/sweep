import AppKit
import Foundation
import Observation
import SweepCore

/// Live machine readings for the menu bar panel. Sampled only while something shows them;
/// the per-process readings, which cost more, only while a detail page is open.
@MainActor
@Observable
final class SystemStatsModel {
    private(set) var memory: MemoryStatus?
    private(set) var cpuLoad: Double?
    private(set) var cpuSplit: CPUSplit?
    private(set) var battery: BatteryStatus?
    private(set) var xprotect: XProtectStatus?
    private(set) var apps: [AppUsage] = []
    private(set) var cpuInfo = CPUInfo.current()
    private(set) var power: PowerDetails?
    private(set) var batteryHealth: BatteryHealth?
    /// macOS was asked for the battery condition and gave no answer.
    private(set) var isBatteryHealthUnavailable = false
    private(set) var disk: DiskDetails?
    private var lastTicks: CPUTicks?
    private var lastRefresh: ContinuousClock.Instant?
    private var lastProcessSample: (at: ContinuousClock.Instant, cpu: [pid_t: UInt64])?

    static let sampleInterval: Duration = .seconds(2)
    /// When the panel and the Malware screen both sample, the second loop's calls are skipped,
    /// so CPU load is always measured over a full interval.
    static let minimumRefreshGap: Duration = .milliseconds(1500)
    static let topAppCount = 5

    /// Runs until the calling task is cancelled (the view disappears).
    func sample() async {
        if xprotect == nil { xprotect = await XProtectStatus.current() }
        while !Task.isCancelled {
            refresh()
            try? await Task.sleep(for: Self.sampleInterval)
        }
    }

    /// The detail pages' loop: everything `sample()` reads, plus per-app usage and device details.
    func sampleDetails() async {
        refresh()
        if batteryHealth == nil, battery != nil {
            isBatteryHealthUnavailable = false
            batteryHealth = await BatteryHealth.current()
            isBatteryHealthUnavailable = batteryHealth == nil && !Task.isCancelled
        }
        while !Task.isCancelled {
            refresh()
            await refreshProcesses()
            power = PowerDetails.current()
            disk = DiskDetails.current()
            cpuInfo = CPUInfo.current()
            try? await Task.sleep(for: Self.sampleInterval)
        }
    }

    func refresh() {
        let now = ContinuousClock.now
        if let lastRefresh, now - lastRefresh < Self.minimumRefreshGap { return }
        lastRefresh = now
        memory = MemoryStatus.current()
        battery = BatteryStatus.current()
        guard let ticks = CPULoad.readTicks() else { return }
        if let lastTicks {
            if let load = CPULoad.usage(from: lastTicks, to: ticks) { cpuLoad = load }
            if let split = CPULoad.split(from: lastTicks, to: ticks) { cpuSplit = split }
        }
        lastTicks = ticks
    }

    private func refreshProcesses() async {
        let samples = await Task.detached(priority: .utility) { ProcessUsage.samples() }.value
        let now = ContinuousClock.now
        let interval = lastProcessSample.map { (now - $0.at).seconds } ?? 0
        apps = ProcessUsage.apps(from: samples, previous: lastProcessSample?.cpu, interval: interval)
            .filter { $0.bundlePath != Bundle.main.bundlePath }
        lastProcessSample = (now, Dictionary(samples.map { ($0.pid, $0.cpuNanoseconds) }, uniquingKeysWith: { a, _ in a }))
    }

    var topByMemory: [AppUsage] {
        Array(apps.sorted { $0.memory > $1.memory }.prefix(Self.topAppCount))
    }

    var topByCPU: [AppUsage] {
        Array(apps.filter { $0.cpuPercent != nil }.sorted { ($0.cpuPercent ?? 0) > ($1.cpuPercent ?? 0) }
            .prefix(Self.topAppCount))
    }

    /// Apps that may be quit from the panel: running, regular, and not ones macOS restarts or needs.
    static let unquittableBundleIDs: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow"]

    func runningApp(for usage: AppUsage) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.path == usage.bundlePath
                && !Self.unquittableBundleIDs.contains($0.bundleIdentifier ?? "")
                && $0.processIdentifier != getpid()
        }
    }

    /// Asks the app to quit normally, so it can still ask to save open documents.
    func quit(_ usage: AppUsage) {
        runningApp(for: usage)?.terminate()
    }
}

private extension Duration {
    var seconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
