import Foundation
import Testing
@testable import Sweep
@testable import SweepCore

/// A throwaway home with its own Trash, so removal can be tested without touching the user's.
final class ModelHome: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sweep-model-tests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var trash: URL { url.appendingPathComponent(".Trash") }

    var remover: Remover {
        let trash = trash
        return Remover(policy: SafetyPolicy(home: url, applicationFolders: [])) {
            try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent))
        }
    }

    func file(_ path: String, _ contents: String = "data") throws -> URL {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
        return file
    }

    /// An executable that stands in for YARA.
    func engine(script: String, maximumFileSize: Int = 1024) throws -> YaraEngine {
        let executable = try file("bin/yara", "#!/bin/sh\n\(script)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return try #require(YaraEngine(rules: [try file("bin/rules.yar")], maximumFileSize: maximumFileSize,
                                       executable: executable))
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

actor Recorder {
    private(set) var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}

/// Keeps the one setting the model stores in memory, so tests write no preference file.
private final class MemoryDefaults: UserDefaults {
    private var enabled = false

    convenience init(enabled: Bool) {
        self.init(suiteName: nil)!
        self.enabled = enabled
    }

    override func object(forKey defaultName: String) -> Any? { enabled }
    override func set(_ value: Bool, forKey defaultName: String) { enabled = value }
}

@MainActor
private func isolatedDefaults(enabled: Bool) -> UserDefaults { MemoryDefaults(enabled: enabled) }

@MainActor
@Suite("Cleanup session")
struct CleanupSessionTests {
    @Test("removing a launch agent stops it before its file goes to the Trash")
    func stopsAgents() async throws {
        let home = try ModelHome(), stopped = Recorder()
        let agent = try home.file("Library/LaunchAgents/evil.plist")
        let other = try home.file("Downloads/evil.bin")
        let session = CleanupSession(initialMessage: "", remover: home.remover, unload: { url in
            #expect(FileManager.default.fileExists(atPath: url.path))
            await stopped.add(url)
            return .stopped
        }, scanner: { _ in
            [CleanupGroup(id: "g", title: "", detail: "", disposal: .moveToTrash,
                          items: [CleanupItem(url: agent, size: 1), CleanupItem(url: other, size: 1)])]
        })
        session.scan()
        while session.isScanning { await Task.yield() }
        await session.removeSelected()

        #expect(await stopped.urls == [agent])
        #expect(!home.exists(agent) && !home.exists(other))
        guard case .finished(let report) = session.phase else { Issue.record("not finished"); return }
        #expect(report.removedCount == 2 && report.trashedBytes == 2 && report.freedBytes == 0)
    }
}

@MainActor
@Suite("Duplicate removal")
struct DuplicateRemovalTests {
    @Test("a copy is kept when the original was edited after the scan", arguments: [true, false])
    func originalChanged(edited: Bool) async throws {
        let home = try ModelHome()
        let contents = String(repeating: "x", count: 5000)
        let original = try home.file("D/a.txt", contents)
        _ = try home.file("D/b.txt", contents)
        let folder = original.deletingLastPathComponent()
        let session = CleanupSession(initialMessage: "", remover: home.remover, unload: { _ in .stopped }) { _ in
            DuplicateFinder(roots: [folder]).groups()
        }
        session.scan()
        while session.isScanning { await Task.yield() }
        let group = try #require(session.groups.first)
        let kept = try #require(group.keptItem)
        let copy = try #require(group.bulkSelectableItems.first?.url)
        #expect(session.selection == [copy] && session.setsLosingEveryCopy == 0)
        if edited { try Data("new".utf8).write(to: kept) }

        await session.removeSelected()

        #expect(home.exists(copy) == edited)
        guard case .finished(let report) = session.phase else { Issue.record("not finished"); return }
        #expect(report.failures.count == (edited ? 1 : 0))
    }

    @Test("selecting every copy is counted so the dialog can warn")
    func everyCopy() async throws {
        let home = try ModelHome()
        let contents = String(repeating: "x", count: 5000)
        let folder = try home.file("D/a.txt", contents).deletingLastPathComponent()
        _ = try home.file("D/b.txt", contents)
        let session = CleanupSession(initialMessage: "", remover: home.remover) { _ in DuplicateFinder(roots: [folder]).groups() }
        session.scan()
        while session.isScanning { await Task.yield() }
        session.selection = Set(session.allItems.map(\.url))
        #expect(session.setsLosingEveryCopy == 1)
    }
}

@MainActor
@Suite("Real-time monitor model")
struct RealtimeMonitorModelTests {
    @Test("turning the check off while the rules load leaves it off")
    func toggledOffWhileStarting() async throws {
        let home = try ModelHome()
        let model = RealtimeMonitorModel(engine: try home.engine(script: "sleep 1"), folders: [home.url],
                                         defaults: isolatedDefaults(enabled: true), remover: home.remover)
        #expect(model.state == .starting)
        try await Task.sleep(for: .milliseconds(200))
        model.isEnabled = false
        try await Task.sleep(for: .seconds(2))
        #expect(model.state == .off)
        #expect(model.watchedFolderCount == 0)
    }

    @Test("a skipped file is reported as unchecked, not as the last file checked")
    func skippedFile() async throws {
        let home = try ModelHome()
        let engine = try home.engine(script: "exit 0", maximumFileSize: 16)
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false))
        let big = try home.file("big.bin", String(repeating: "x", count: 64))
        let small = try home.file("small.bin", "x")

        await model.check(big, engine: engine)
        #expect(model.lastChecked == nil && model.checkedCount == 0)
        #expect(model.unchecked.map(\.url) == [big])

        await model.check(small, engine: engine)
        #expect(model.lastChecked == small && model.checkedCount == 1)
        #expect(model.unchecked.map(\.url) == [big])
    }

    @Test("a file in a folder that was locked is listed as unchecked")
    func lockedParent() async throws {
        let home = try ModelHome()
        let engine = try home.engine(script: "exit 0")
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false))
        let file = try home.file("locked/a.bin")
        let folder = file.deletingLastPathComponent().path
        chmod(folder, 0)
        defer { chmod(folder, 0o755) }
        await model.check(file, engine: engine)
        #expect(model.unchecked.map(\.url) == [file] && model.checkedCount == 0)
    }

    @Test("a detection that could not be removed because its folder is locked stays listed")
    func lockedDetection() async throws {
        let home = try ModelHome()
        let engine = try home.engine(script: "for last; do :; done; echo \"Rule_A $last\"")
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false),
                                         remover: home.remover, unload: { _ in .stopped })
        let file = try home.file("Downloads/locked/evil")
        await model.check(file, engine: engine)
        let detection = try #require(model.detections.first)
        let folder = file.deletingLastPathComponent().path
        chmod(folder, 0)
        defer { chmod(folder, 0o755) }
        await model.trash(detection)
        #expect(model.detections.count == 1)
        #expect(model.removalErrors[detection.id] != nil)
    }

    @Test("a detected agent that was trashed but not stopped leaves a warning")
    func agentStillRunning() async throws {
        let home = try ModelHome()
        let engine = try home.engine(script: "for last; do :; done; echo \"Rule_A $last\"")
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false),
                                         remover: home.remover, unload: { _ in .mayStillRun })
        let agent = try home.file("Library/LaunchAgents/evil.plist")
        await model.check(agent, engine: engine)
        await model.trash(try #require(model.detections.first))
        #expect(model.detections.isEmpty && !home.exists(agent))
        #expect(model.stillRunning == [agent])
        #expect(HealthCheck.protectionIssues(model).contains("A removed program may still be running"))
        model.dismissStillRunning()
        #expect(model.stillRunning.isEmpty)
        #expect(!HealthCheck.protectionIssues(model).contains("A removed program may still be running"))
    }

    @Test("a later removal that does stop the agent clears its warning")
    func agentStoppedLater() async throws {
        let home = try ModelHome(), attempts = Recorder()
        let engine = try home.engine(script: "for last; do :; done; echo \"Rule_A $last\"")
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false),
                                         remover: Remover(policy: SafetyPolicy(home: home.url, applicationFolders: [])) {
                                             try FileManager.default.removeItem(at: $0)
                                         }, unload: { url in
            await attempts.add(url)
            return await attempts.urls.count == 1 ? .mayStillRun : .stopped
        })
        for expected in [1, 0] {
            let agent = try home.file("Library/LaunchAgents/evil.plist")
            await model.check(agent, engine: engine)
            await model.trash(try #require(model.detections.first))
            #expect(model.stillRunning.count == expected)
        }
    }

    @Test("removing another background item keeps the warning about the first")
    func backgroundItems() async throws {
        let home = try ModelHome()
        let folder = home.url.appendingPathComponent("Library/LaunchAgents")
        for name in ["a", "b"] { _ = try home.file("Library/LaunchAgents/\(name).plist") }
        let model = LaunchItemsModel(scanner: LaunchItemScanner(folders: [(folder, .userAgent)]), remover: home.remover,
                                     unload: { $0.lastPathComponent == "a.plist" ? .mayStillRun : .stopped })
        await model.load()
        for item in model.items { await model.remove(item) }
        #expect(model.items.isEmpty && model.lastFailure == nil)
        #expect(model.stillRunning.map(\.lastPathComponent) == ["a.plist"])
        model.dismissStillRunning()
        #expect(model.stillRunning.isEmpty)
    }

    @Test("rules that break while a folder is re-checked keep its match and stop the real-time check")
    func rulesBreakInFolder() async throws {
        let home = try ModelHome()
        let good = try home.file("Drop/good.bin"), bad = try home.file("Drop/worse.bin")
        let flag = good.deletingLastPathComponent().path + "-broken"
        let engine = try home.engine(script: """
            for last; do :; done
            case "$last" in
              */Drop) echo "Rule_A \(good.path)"; echo "Rule_A \(bad.path)";;
              */good.bin) echo "Rule_A $last";;
              */worse.bin) touch "\(flag)"; echo "rules.yar(1): error: broken" >&2; exit 1;;
              *) if [ -e "\(flag)" ]; then echo "rules.yar(1): error: broken" >&2; exit 1; fi;;
            esac
            """)
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false))
        await model.check(good.deletingLastPathComponent(), engine: engine)
        #expect(model.checkedCount == 0)
        guard case .unavailable = model.state else { Issue.record("still \(model.state)"); return }
    }

    @Test("files inside a folder that are too large to scan are reported")
    func oversizedInFolder() async throws {
        let home = try ModelHome()
        let engine = try home.engine(script: "exit 0", maximumFileSize: 16)
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false))
        let big = try home.file("Drop/big.bin", String(repeating: "x", count: 64))
        await model.check(big.deletingLastPathComponent(), engine: engine)
        #expect(model.checkedCount == 0)
        #expect(model.unchecked.first?.reason.contains("big.bin") == true)
    }

    @Test("a file that keeps failing is listed as unchecked after the last try")
    func failingFile() async throws {
        let home = try ModelHome()
        let engine = try home.engine(script: "echo boom >&2; exit 134")
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false))
        let file = try home.file("a.bin")
        for _ in 1..<RealtimeScanQueue.maximumAttempts { await model.check(file, engine: engine) }
        #expect(model.unchecked.isEmpty)
        await model.check(file, engine: engine)
        #expect(model.unchecked.map(\.url) == [file])
        #expect(model.checkedCount == 0)
    }

    @Test("trashing a detection inside an app moves the whole app")
    func trashInsideApp() async throws {
        let home = try ModelHome()
        let binary = try home.file("Downloads/Evil.app/Contents/MacOS/evil")
        let engine = try home.engine(script: "for last; do :; done; echo \"Rule_A \(binary.path)\"")
        let model = RealtimeMonitorModel(engine: engine, folders: [], defaults: isolatedDefaults(enabled: false),
                                         remover: home.remover)
        let app = home.url.appendingPathComponent("Downloads/Evil.app")
        await model.check(app, engine: engine)
        let detection = try #require(model.detections.first)
        #expect(detection.isInsideApp)

        await model.trash(detection)

        #expect(model.detections.isEmpty && model.removalErrors.isEmpty)
        #expect(!home.exists(app))
        #expect(home.exists(home.trash.appendingPathComponent("Evil.app/Contents/MacOS/evil")))
    }
}

@MainActor
@Suite("Performance models")
struct PerformanceModelTests {
    @Test("background items have no broken count until they were read")
    func brokenCountNeedsLoad() async {
        let model = LaunchItemsModel(scanner: LaunchItemScanner(folders: []))
        #expect(model.checkedBrokenCount == nil)
        #expect(SmartCareText.backgroundItems(brokenCount: model.checkedBrokenCount).value == "")
        await model.load()
        #expect(model.checkedBrokenCount == 0)
    }

    @Test("a finished maintenance task records when it ran and can run again")
    func maintenanceRunsAgain() async throws {
        let model = MaintenanceModel(runner: { _ in })
        let task = try #require(MaintenanceTask.all.first)
        await model.run(task)
        guard case .succeeded(let first) = model.status(of: task) else { Issue.record("not succeeded"); return }
        #expect(!model.isAnyRunning)
        await model.run(task)
        guard case .succeeded(let second) = model.status(of: task) else { Issue.record("not succeeded"); return }
        #expect(second > first)
    }
}
