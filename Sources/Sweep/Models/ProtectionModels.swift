import Foundation
import Observation
import SweepCore
import UserNotifications

/// Live machine readings for the menu bar panel. Sampled only while something shows them.
@MainActor
@Observable
final class SystemStatsModel {
    private(set) var memory: MemoryStatus?
    private(set) var cpuLoad: Double?
    private(set) var battery: BatteryStatus?
    private(set) var xprotect: XProtectStatus?
    private var lastTicks: CPUTicks?
    private var lastRefresh: ContinuousClock.Instant?

    static let sampleInterval: Duration = .seconds(2)
    /// When the panel and the Malware screen both sample, the second loop's calls are skipped,
    /// so CPU load is always measured over a full interval.
    static let minimumRefreshGap: Duration = .milliseconds(1500)

    /// Runs until the calling task is cancelled (the view disappears).
    func sample() async {
        if xprotect == nil { xprotect = await XProtectStatus.current() }
        while !Task.isCancelled {
            refresh()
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
        if let lastTicks, let load = CPULoad.usage(from: lastTicks, to: ticks) { cpuLoad = load }
        lastTicks = ticks
    }
}

struct Detection: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let rule: String
    let date: Date
}

/// Checks new files in the folders malware usually arrives in or installs to,
/// against Apple's XProtect rules, shortly after FSEvents reports them.
/// One worker drains a bounded queue, so a burst of events never runs more than one scan at a time.
@MainActor
@Observable
final class RealtimeMonitorModel {
    enum State: Equatable {
        case off
        case starting
        case watching
        case unavailable(String)
    }

    private(set) var state: State = .off
    private(set) var lastChecked: URL?
    private(set) var checkedCount = 0
    private(set) var lastScanError: String?
    private(set) var detections: [Detection] = []
    /// Why the last attempt to trash a detection failed, keyed by detection.
    private(set) var removalErrors: [Detection.ID: String] = [:]
    private(set) var watchedFolderCount = 0
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            apply()
        }
    }

    private var monitor: FileMonitor?
    private var worker: Task<Void, Never>?
    private let queue = RealtimeScanQueue()
    private let engine: YaraEngine?

    static let enabledKey = "realtimeMonitorEnabled"
    static let idleInterval: Duration = .seconds(1)
    /// Folders such as ~/Library/LaunchAgents may only appear later; recheck this often.
    static let folderRecheckInterval: Duration = .seconds(60)
    static let watchedFolders: [URL] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Downloads", "Desktop", "Applications", "Library/LaunchAgents"].map { home.appendingPathComponent($0) }
            + ["/Applications", "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Users/Shared"]
                .map(URL.init(fileURLWithPath:))
    }()

    init() {
        engine = Self.makeEngine()
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        apply()
    }

    /// XProtect rules, plus an optional extra rule file for testing detection end to end
    /// without real malware: SWEEP_TEST_RULES=/path/to/rules.yar.
    private static func makeEngine() -> YaraEngine? {
        let testRules = ProcessInfo.processInfo.environment["SWEEP_TEST_RULES"].map { [URL(fileURLWithPath: $0)] } ?? []
        let xprotectRules = YaraEngine.xprotectRules.map(URL.init(fileURLWithPath:))
        return YaraEngine(rules: xprotectRules + testRules)
    }

    private static func existingFolders() -> [URL] {
        watchedFolders.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func apply() {
        worker?.cancel()
        worker = nil
        monitor?.stop()
        monitor = nil
        guard isEnabled else {
            state = .off
            return
        }
        guard let engine else {
            state = .unavailable(MalwareScanner.unavailableGroup().detail)
            return
        }
        state = .starting
        worker = Task { await self.run(engine: engine) }
    }

    /// Starts watching only after the rules are proven to load, then drains the queue until cancelled.
    private func run(engine: YaraEngine) async {
        if let failure = await probe(engine) {
            state = .unavailable(failure)
            return
        }
        guard startMonitor() else {
            state = .unavailable("None of the watched folders could be opened.")
            return
        }
        state = .watching
        var lastFolderCheck = ContinuousClock.now
        while !Task.isCancelled {
            let ready = await queue.takeReady()
            if ready.isEmpty {
                try? await Task.sleep(for: Self.idleInterval)
            }
            for url in ready where !Task.isCancelled {
                await check(url, engine: engine)
            }
            await queue.markScanned(ready)
            if ContinuousClock.now - lastFolderCheck >= Self.folderRecheckInterval {
                lastFolderCheck = .now
                if Self.existingFolders().count != watchedFolderCount { _ = startMonitor() }
            }
        }
    }

    /// Scans one throwaway file so broken rules surface as "unavailable", not as silent clean results.
    private func probe(_ engine: YaraEngine) async -> String? {
        let probe = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-probe-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: probe) }
        do {
            try Data("probe".utf8).write(to: probe)
            _ = try await engine.scan(probe)
            return nil
        } catch {
            return String(describing: error)
        }
    }

    private func startMonitor() -> Bool {
        monitor?.stop()
        let queue = queue
        let newMonitor = FileMonitor(folders: Self.watchedFolders) { urls in
            Task { await queue.enqueue(urls) }
        }
        guard newMonitor.start() else { return false }
        monitor = newMonitor
        watchedFolderCount = Self.existingFolders().count
        return true
    }

    private func check(_ url: URL, engine: YaraEngine) async {
        do {
            let result = try await engine.scan(url)
            lastChecked = url
            checkedCount += 1
            lastScanError = nil
            for match in result.matches where !detections.contains(where: { $0.url == match.url && $0.rule == match.rule }) {
                let detection = Detection(url: match.url, rule: match.rule, date: .now)
                detections.insert(detection, at: 0)
                await notify(detection)
            }
        } catch let error as YaraError {
            if case .rulesFailed = error {
                monitor?.stop()
                state = .unavailable(error.description)
                worker?.cancel()
            } else {
                lastScanError = error.description
            }
        } catch {
            lastScanError = "Could not check \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func trash(_ detection: Detection) {
        let size = SizeCalculator.allocatedSize(of: detection.url)
        let report = Remover().remove([CleanupItem(url: detection.url, size: size)], disposal: .moveToTrash)
        if let failure = report.failures.first, FileManager.default.fileExists(atPath: detection.url.path) {
            removalErrors[detection.id] = failure.reason
            return
        }
        removalErrors[detection.id] = nil
        detections.removeAll { $0.url == detection.url }
    }

    func dismiss(_ detection: Detection) {
        detections.removeAll { $0.id == detection.id }
    }

    /// Notifications need a bundle identifier; a bare `swift run` binary has none.
    private func notify(_ detection: Detection) async {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "Malware found: \(detection.url.lastPathComponent)"
        content.body = "It matches Apple's XProtect rule \(detection.rule). Open Sweep to move it to the Trash."
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: detection.id.uuidString, content: content, trigger: nil))
    }
}
