import Foundation
import Observation
import SweepCore
import UserNotifications

struct Detection: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let rule: String
    let date: Date
    /// Moving a file out of an app would only break the app, so the whole app goes.
    /// Worked out once, while the app is still there.
    let removalTarget: URL

    init(url: URL, rule: String, date: Date) {
        self.url = url
        self.rule = rule
        self.date = date
        removalTarget = AppBundle.removalTarget(for: url)
    }

    var isInsideApp: Bool { removalTarget.path != url.path }
}

/// A new file the real-time check could not vouch for.
struct UncheckedFile: Equatable {
    let url: URL
    let reason: String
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
    /// Files that were skipped or kept failing, newest first. A later successful check removes them.
    private(set) var unchecked: [UncheckedFile] = []
    /// Files that never entered the queue because too many arrived at once.
    private(set) var droppedCount = 0
    private var acknowledgedDrops = 0
    private var dropsBeforeFullScan = 0
    private(set) var detections: [Detection] = []
    /// Why the last attempt to trash a detection failed, keyed by detection.
    private(set) var removalErrors: [Detection.ID: String] = [:]
    /// Agents trashed from here whose program may still be running, until the user dismisses the warning.
    private(set) var stillRunning: [URL] = []
    private(set) var watchedFolderCount = 0
    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            apply()
        }
    }

    private var monitor: FileMonitor?
    private var worker: Task<Void, Never>?
    private let queue = RealtimeScanQueue()
    private let engine: YaraEngine?
    private let folders: [URL]
    private let defaults: UserDefaults
    private let remover: Remover
    private let unload: AgentUnloader

    static let maximumUncheckedListed = 100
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

    init(engine: YaraEngine? = RealtimeMonitorModel.makeEngine(), folders: [URL] = RealtimeMonitorModel.watchedFolders,
         defaults: UserDefaults = .standard, remover: Remover = Remover(),
         unload: @escaping AgentUnloader = LaunchItemRemover.unload) {
        self.engine = engine
        self.folders = folders
        self.defaults = defaults
        self.remover = remover
        self.unload = unload
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        apply()
    }

    /// XProtect rules, plus an optional extra rule file for testing detection end to end
    /// without real malware: SWEEP_TEST_RULES=/path/to/rules.yar.
    static func makeEngine() -> YaraEngine? {
        let testRules = ProcessInfo.processInfo.environment["SWEEP_TEST_RULES"].map { [URL(fileURLWithPath: $0)] } ?? []
        let xprotectRules = YaraEngine.xprotectRules.map(URL.init(fileURLWithPath:))
        return YaraEngine(rules: xprotectRules + testRules)
    }

    private func existingFolders() -> [URL] {
        folders.filter { FileManager.default.fileExists(atPath: $0.path) }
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
        let failure = await probe(engine)
        // Turned off while the rules were loading: `apply` already set the state.
        guard !Task.isCancelled else { return }
        if let failure {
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
            droppedCount = await queue.droppedCount - acknowledgedDrops
            guard !Task.isCancelled else { return }
            if ContinuousClock.now - lastFolderCheck >= Self.folderRecheckInterval {
                lastFolderCheck = .now
                forgetMissingFiles()
                if existingFolders().count != watchedFolderCount { _ = startMonitor() }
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
        let newMonitor = FileMonitor(folders: folders) { urls in
            Task { await queue.enqueue(urls) }
        }
        guard newMonitor.start() else { return false }
        monitor = newMonitor
        watchedFolderCount = existingFolders().count
        return true
    }

    func check(_ url: URL, engine: YaraEngine) async {
        do {
            let result = try await engine.scan(url)
            for match in result.matches { await record(match) }
            if let failure = result.rulesFailure { throw YaraError.rulesFailed(failure) }
            await queue.markScanned([url])
            if let reason = result.skippedReason {
                noteUnchecked(url, reason)
            } else if !result.unreadable.isEmpty {
                noteUnchecked(url, "Part of it could not be read.")
            } else if let large = result.oversized.first {
                noteUnchecked(url, "It holds files too large to scan, such as \(large.lastPathComponent).")
            } else {
                unchecked.removeAll { $0.url == url }
                lastChecked = url
                checkedCount += 1
            }
        } catch {
            // Turning the check off stops the scan; that is not a failure of the file.
            guard !Task.isCancelled else { return }
            if case YaraError.rulesFailed = error {
                monitor?.stop()
                state = .unavailable(String(describing: error))
                worker?.cancel()
                return
            }
            if case YaraError.timedOut = error {
                // Another try would hold up every newer file for just as long.
                await queue.markScanned([url])
                noteUnchecked(url, String(describing: error))
                return
            }
            let willRetry = await queue.markFailed(url)
            if !willRetry { noteUnchecked(url, (error as? YaraError)?.description ?? error.localizedDescription) }
        }
    }

    private func record(_ match: YaraMatch) async {
        guard !detections.contains(where: { $0.url == match.url && $0.rule == match.rule }) else { return }
        let detection = Detection(url: match.url, rule: match.rule, date: .now)
        detections.insert(detection, at: 0)
        await notify(detection)
    }

    /// A file deleted before its check, such as a temporary file, needs no warning.
    private func noteUnchecked(_ url: URL, _ reason: String) {
        guard !FolderAccess.isGone(url) else { return }
        let others = unchecked.filter { $0.url != url }
        unchecked = [UncheckedFile(url: url, reason: reason)] + others.prefix(Self.maximumUncheckedListed - 1)
    }

    private func forgetMissingFiles() {
        unchecked.removeAll { FolderAccess.isGone($0.url) }
    }

    func trash(_ detection: Detection) async {
        let target = detection.removalTarget
        let remover = remover, unload = unload
        let report = await Task.detached {
            let item = CleanupItem(url: target, size: SizeCalculator.allocatedSize(of: target))
            return await remover.removeStoppingAgents([item], disposal: .moveToTrash, unload: unload)
        }.value
        if let failure = report.failures.first, !FolderAccess.isGone(target) {
            // A second click can finish after the first one already removed the detection.
            if detections.contains(where: { $0.id == detection.id }) { removalErrors[detection.id] = failure.reason }
            return
        }
        for removed in detections where removed.removalTarget == target { removalErrors[removed.id] = nil }
        detections.removeAll { $0.removalTarget == target }
        stillRunning = stillRunning.filter { $0 != target } + report.stillRunning
        forgetMissingFiles()
    }

    func dismissStillRunning() { stillRunning = [] }

    func fullScanStarted() { dropsBeforeFullScan = droppedCount }

    /// A full scan covers every watched folder, so files dropped before it started are now checked.
    func fullScanFinished() {
        acknowledgedDrops += dropsBeforeFullScan
        droppedCount -= dropsBeforeFullScan
        dropsBeforeFullScan = 0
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
