import Foundation
import Testing
@testable import SweepCore

/// Behaviour added while fixing the audit findings.
@Suite("Audit: YARA failures")
struct YaraFailureTests {
    func engine(_ script: String, in home: TempHome) throws -> YaraEngine {
        let executable = home.url.appendingPathComponent("yara")
        try "#!/bin/sh\n\(script)\n".write(to: executable, atomically: true, encoding: .utf8)
        chmod(executable.path, 0o755)
        return try #require(YaraEngine(rules: [try home.file("rules.yar")], executable: executable))
    }

    @Test("a YARA crash is a failed scan, never a clean one", arguments: ["exit 134", "kill -ABRT $$"])
    func crash(script: String) async throws {
        let home = try TempHome()
        let engine = try engine(script, in: home)
        let file = try home.file("Drop/a.txt")

        await #expect(throws: YaraError.self) { _ = try await engine.scan(file) }
        let groups = await MalwareScanner(engine: engine, locations: [file.deletingLastPathComponent()],
                                          launchItems: LaunchItemScanner(folders: [])).scan()
        #expect(groups.first?.problem?.contains("Could not scan") == true)
    }

    @Test("rules that stop loading during the re-check leave the file unchecked and keep the other matches")
    func rulesBreakDuringRecheck() async throws {
        let home = try TempHome()
        let good = try home.file("Drop/good.bin"), bad = try home.file("Drop/worse.bin")
        let flag = home.url.appendingPathComponent("broken").path
        // The folder scan names both files. Scanning worse.bin alone makes the rules fail, then and in the probe after it.
        let engine = try engine("""
            for last; do :; done
            case "$last" in
              */Drop) echo "Rule_A \(good.path)"; echo "Rule_A \(bad.path)";;
              */good.bin) echo "Rule_A $last";;
              */worse.bin) touch "\(flag)"; echo "rules.yar(1): error: broken" >&2; exit 1;;
              *) if [ -e "\(flag)" ]; then rm "\(flag)"; echo "rules.yar(1): error: broken" >&2; exit 1; fi;;
            esac
            """, in: home)
        let result = try await engine.scan(good.deletingLastPathComponent())
        #expect(result.matches.map(\.url.lastPathComponent) == ["good.bin"])
        #expect(result.unreadable.map(\.lastPathComponent) == ["worse.bin"])

        try? FileManager.default.removeItem(atPath: flag)
        let later = try home.folder("Later")
        for locations in [[good.deletingLastPathComponent()], [good.deletingLastPathComponent(), later]] {
            let groups = await MalwareScanner(engine: engine, locations: locations,
                                              launchItems: LaunchItemScanner(folders: [])).scan()
            #expect(groups.flatMap(\.items).map(\.url.lastPathComponent) == ["good.bin"])
            #expect(!MalwareScanner.scannedEveryLocation(groups))
            #expect(groups.contains { $0.problem?.contains("Later") == true } == (locations.count == 2))
            #expect(!groups.contains { $0.problem?.contains("nothing was scanned") == true })
        }
    }

    @Test("a match whose folder is locked before the re-check is reported as unchecked")
    func lockedBeforeRecheck() async throws {
        let home = try TempHome()
        let evil = try home.file("Drop/sub/evil")
        let folder = evil.deletingLastPathComponent().path
        let engine = try engine("echo \"Rule_A \(evil.path)\"; chmod 000 \"\(folder)\"", in: home)
        defer { chmod(folder, 0o755) }
        let result = try await engine.scan(home.url.appendingPathComponent("Drop"))
        #expect(result.matches.isEmpty)
        #expect(result.unreadable.contains(evil))
    }

    @Test("a location that is a symbolic link is reported as not scanned")
    func linkedLocation() async throws {
        let home = try TempHome()
        try home.file("Elsewhere/x")
        let link = home.url.appendingPathComponent("Downloads")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home.url.appendingPathComponent("Elsewhere"))
        let groups = await MalwareScanner(engine: try engine("exit 0", in: home), locations: [link],
                                          launchItems: LaunchItemScanner(folders: [])).scan()
        #expect(!MalwareScanner.scannedEveryLocation(groups))
    }

    @Test("a name that starts with a combining character does not hide a match", arguments: ["\u{301}evil", "\u{FE0F}vs", "\u{200D}zwj"])
    func combiningName(name: String) async throws {
        let home = try TempHome()
        let evil = try home.file("Drop/\(name)")
        let engine = try engine("echo \"Rule_A \(evil.path)\"", in: home)
        #expect(try await engine.scan(evil.deletingLastPathComponent()).matches.count == 1)
    }

    @Test("a file YARA could not open is reported")
    func unreadableFile() async throws {
        let home = try TempHome()
        let locked = try home.file("Drop/no: access.txt")
        let engine = try engine("echo \"error scanning \(locked.path): could not open file\" >&2", in: home)
        #expect(try await engine.scan(locked.deletingLastPathComponent()).unreadable == [locked])
    }

    @Test("a match inside an app lists the whole app once, unselected outside the drop folders")
    func matchInsideApp() throws {
        let home = try TempHome()
        let matches = try ["a", "b"].map {
            YaraMatch(rule: "Rule_A", url: try home.file("Applications/X.app/Contents/MacOS/\($0)"))
        }
        let items = MalwareScanner.items(for: matches, preselectedRoots: [URL(fileURLWithPath: "/Users/me/Downloads")])
        #expect(items.map(\.url.path) == [home.url.appendingPathComponent("Applications/X.app").path])
        #expect(items.first?.isSelectedByDefault == false)
        #expect(items.first?.note?.contains("a, b") == true)
    }
}

@Suite("Audit: background item review")
struct LaunchItemReviewTests {
    @Test("a program signed without a developer identity is not reported as valid")
    func adHocSignature() async throws {
        let home = try TempHome()
        let copy = home.url.appendingPathComponent("tool")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/ls"), to: copy)
        let signed = try await ProcessRunner.run(executable: "/usr/bin/codesign", arguments: ["-f", "-s", "-", copy.path])
        #expect(signed.status == 0)
        #expect(CodeSignature.check(copy) == .adHoc)
        #expect(CodeSignature.check(copy).isConcerning)
    }

    @Test("interpreters are recognised by name, versions included", arguments: [
        ("/bin/bash", true), ("/usr/bin/python3", true), ("/opt/homebrew/bin/python3.12", true), ("osascript", true),
        ("/usr/local/bin/python-helper", false), ("/bin/ls", false),
    ])
    func interpreters(program: String, expected: Bool) {
        #expect(LaunchItem.isInterpreter(program) == expected)
    }

    @Test("an unreadable agent is listed and flagged, not dropped")
    func unreadablePlist() throws {
        let home = try TempHome()
        try home.file("LA/broken.plist")
        let item = try #require(LaunchItemScanner(folders: [(home.url.appendingPathComponent("LA"), .userAgent)]).scan().first)
        #expect(item.isUnreadable)
        #expect(item.signatureConcern != nil)
    }

    @Test("items to review inside an app list that app once, because its files cannot be removed alone")
    func embeddedReviewTargetsApp() async throws {
        let home = try TempHome()
        try home.folder("Apps/X.app/Contents/Library/LoginItems/One.app")
        try home.folder("Apps/X.app/Contents/Library/LoginItems/Two.app")
        let scanner = MalwareScanner(engine: nil, locations: [], launchItems: LaunchItemScanner(
            folders: [], appFolders: [home.url.appendingPathComponent("Apps")]))

        let group = try #require(await scanner.scan().first { $0.id == "unsigned-background-items" })

        #expect(group.items.map(\.url.lastPathComponent) == ["X.app"])
        #expect(group.items.first?.isSelectedByDefault == false)
        #expect(group.items.first?.note?.contains("One") == true)
        #expect(group.items.first?.note?.contains("Two") == true)
    }

    @Test("agents and login items inside an app are listed but cannot be removed on their own")
    func embeddedItems() throws {
        let home = try TempHome()
        let agent = try home.file("Apps/X.app/Contents/Library/LaunchAgents/x.agent.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": "x.agent", "BundleProgram": "Contents/MacOS/x"],
                                           format: .xml, options: 0).write(to: agent)
        let binary = try home.file("Apps/X.app/Contents/MacOS/x")
        try home.folder("Apps/X.app/Contents/Library/LoginItems/Helper.app")

        let items = LaunchItemScanner(folders: [], appFolders: [home.url.appendingPathComponent("Apps")]).scan()

        #expect(Set(items.map(\.label)) == ["x.agent", "Helper"])
        #expect(items.first { $0.label == "x.agent" }?.program?.hasSuffix(binary.path) == true)
        #expect(items.allSatisfy { $0.scope == .embedded && !$0.scope.isRemovable })
    }
}

@Suite("Audit: scan queue limits")
struct ScanQueueLimitTests {
    let base = ContinuousClock.now

    @Test("a failed file is retried a limited number of times")
    func retries() async throws {
        let home = try TempHome()
        let file = try home.file("a.bin")
        let queue = RealtimeScanQueue(quietPeriod: .zero)
        await queue.enqueue([file], at: base)
        for attempt in 1...RealtimeScanQueue.maximumAttempts {
            #expect(await queue.takeReady(at: base) == [file])
            #expect(await queue.markFailed(file, at: base) == (attempt < RealtimeScanQueue.maximumAttempts))
        }
        #expect(await queue.pendingCount == 0)
    }

    @Test("files in a folder that is waiting collapse to the folder")
    func folderCollapse() async throws {
        let home = try TempHome()
        let files = try (0..<5).map { try home.file("pack/sub/f\($0)") }
        let folder = home.url.appendingPathComponent("pack")
        let queue = RealtimeScanQueue(quietPeriod: .zero)
        await queue.enqueue([files[0], folder] + files, at: base)
        #expect(await queue.takeReady(at: base).map(\.path) == [folder.path])
    }

    @Test("a file in a folder that was locked is handed out, a deleted one is not")
    func lockedParent() async throws {
        let home = try TempHome()
        let file = try home.file("locked/a.bin"), deleted = try home.file("b.bin")
        let queue = RealtimeScanQueue(quietPeriod: .zero)
        await queue.enqueue([file, deleted], at: base)
        try FileManager.default.removeItem(at: deleted)
        let folder = file.deletingLastPathComponent().path
        chmod(folder, 0)
        defer { chmod(folder, 0o755) }
        #expect(await queue.takeReady(at: base) == [file])
    }

    @Test("the memory of scanned files is bounded")
    func boundedMemory() async throws {
        let home = try TempHome()
        let queue = RealtimeScanQueue(quietPeriod: .zero, maxRemembered: 3)
        for index in 0..<10 {
            await queue.enqueue([try home.file("f\(index)")], at: base)
            await queue.markScanned(await queue.takeReady(at: base))
        }
        #expect(await queue.rememberedCount <= 3)
    }
}

@Suite("Audit: finders report what they skipped")
struct FinderHonestyTests {
    @Test("an unreadable folder appears in both finders' results")
    func unreadableFolders() throws {
        let home = try TempHome()
        try home.file("D/locked/a.bin", bytes: 100_000)
        let locked = home.url.appendingPathComponent("D/locked")
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755) }
        let root = home.url.appendingPathComponent("D")

        for groups in [DuplicateFinder(roots: [root]).groups(), LargeFileFinder(roots: [root]).groups(),
                       DuplicateFinder(roots: [locked]).groups(), LargeFileFinder(roots: [locked]).groups()] {
            #expect(groups.count == 1)
            #expect(groups.first?.problem?.contains("locked") == true)
        }
    }

    @Test("a readable folder without findings gives no groups")
    func cleanFolder() throws {
        let home = try TempHome()
        try home.file("D/a.bin")
        let root = home.url.appendingPathComponent("D")
        #expect(DuplicateFinder(roots: [root]).groups().isEmpty)
        #expect(LargeFileFinder(roots: [root]).groups().isEmpty)
    }

    @Test("the large file list says when it was cut short")
    func truncation() throws {
        let home = try TempHome()
        for index in 0..<4 { try home.file("D/f\(index)", bytes: 100_000) }
        let finder = LargeFileFinder(roots: [home.url.appendingPathComponent("D")], minimumSize: 50_000, resultLimit: 3)
        #expect(finder.groups().first?.detail.contains("3 largest of 4") == true)
    }

    @Test("selecting a whole duplicate group leaves the oldest copy out")
    func keepsOriginal() throws {
        let home = try TempHome()
        try home.file("D/a.bin")
        try home.file("D/b.bin")
        let group = try #require(DuplicateFinder(roots: [home.url.appendingPathComponent("D")]).groups().first)
        #expect(group.items.count == 2)
        #expect(group.bulkSelectableItems.map(\.url) == [group.items[1].url])
        #expect(group.items[0].lastAccess == nil && group.items[0].created != nil)
    }

    @Test("an APFS clone is not a duplicate worth removing, a real copy is")
    func clones() throws {
        let home = try TempHome()
        let original = try home.file("D/a.bin", bytes: 1_000_000)
        #expect(clonefile(original.path, home.url.appendingPathComponent("D/clone.bin").path, 0) == 0)
        let finder = DuplicateFinder(roots: [home.url.appendingPathComponent("D")])
        #expect(finder.find().sets.isEmpty)
        try home.file("D/copy.bin", bytes: 1_000_000)
        #expect(finder.find().sets.map(\.files.count) == [2])
    }

    @Test("Space Lens marks folders it could only partly read")
    func spaceLens() async throws {
        let home = try TempHome()
        try home.file("Top/locked/a.bin")
        let locked = home.url.appendingPathComponent("Top/locked")
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755) }
        let listing = await SpaceLens.children(of: home.url)
        #expect(listing.accessDenied)
        #expect(listing.nodes.first { $0.name == "Top" }?.isIncomplete == true)
    }

    @Test("a folder mirrored elsewhere by a firmlink is not measured twice")
    func mirroredFolder() throws {
        let home = try TempHome()
        try home.file("R/real.bin", bytes: 100_000)
        try home.file("R/mirror/real.bin", bytes: 100_000)
        let root = home.url.appendingPathComponent("R")
        // Folder walks report /private/var for the temporary folder, which TempHome names /var.
        let mirror = "/private" + root.appendingPathComponent("mirror").path
        #expect(SizeCalculator.measure(root, skipping: [mirror]).bytes * 2 == SizeCalculator.measure(root).bytes)
    }
}

@Suite("Audit: removing apps")
struct AppRemovalTests {
    func remover(_ home: TempHome, trashError: CocoaError.Code? = nil) throws -> Remover {
        let trash = try home.folder(".Trash")
        return Remover(policy: SafetyPolicy(home: home.url, applicationFolders: [])) { url in
            if let trashError, url.pathExtension == "app" { throw CocoaError(trashError) }
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        }
    }

    actor Log {
        private(set) var stopped: [URL] = []
        func add(_ url: URL) { stopped.append(url) }
    }

    @Test("agents are stopped only once the app itself is gone", arguments: [true, false])
    func agentOrder(appCanBeRemoved: Bool) async throws {
        let home = try TempHome(), log = Log()
        try home.file("Applications/X.app/Contents/Info.plist")
        let app = home.url.appendingPathComponent("Applications/X.app")
        let agent = try home.file("Library/LaunchAgents/x.plist")
        let uninstaller = Uninstaller(
            remover: try remover(home, trashError: appCanBeRemoved ? nil : .fileWriteNoPermission),
            unload: { url in
                #expect(!FileManager.default.fileExists(atPath: app.path))
                await log.add(url)
                return .stopped
            })

        let report = await uninstaller.uninstall(app: CleanupItem(url: app, size: 5), leftovers: [CleanupItem(url: agent, size: 1)])

        #expect(await log.stopped == (appCanBeRemoved ? [agent] : []))
        #expect(FileManager.default.fileExists(atPath: agent.path) == !appCanBeRemoved)
        #expect(report.removedCount == (appCanBeRemoved ? 2 : 0))
        if !appCanBeRemoved { #expect(report.failures.first?.reason.contains("administrator password") == true) }
    }

    @Test("an agent that was stopped but could not be trashed says so", arguments: [AgentStopOutcome.stopped, .notLoaded, .mayStillRun])
    func stoppedButKept(outcome: AgentStopOutcome) async throws {
        let home = try TempHome()
        let agent = try home.file("Library/LaunchAgents/x.plist"), other = try home.file("Downloads/y")
        let remover = Remover(policy: SafetyPolicy(home: home.url, applicationFolders: [])) { _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        let report = await remover.removeStoppingAgents(
            [agent, other].map { CleanupItem(url: $0, size: 1) }, disposal: .moveToTrash, unload: { _ in outcome })
        #expect(report.failures.map { $0.reason.contains("next login") } == [outcome == .stopped, false])
        #expect(report.stillRunning.isEmpty)

        try FileManager.default.removeItem(at: agent)
        let gone = await remover.removeStoppingAgents(
            [CleanupItem(url: agent, size: 1)], disposal: .moveToTrash, unload: { _ in .stopped })
        #expect(gone.failures.map { $0.reason.contains("next login") } == [false])
        // The file was deleted elsewhere, but its program can still be running.
        let orphan = await remover.removeStoppingAgents(
            [CleanupItem(url: agent, size: 1)], disposal: .moveToTrash, unload: { _ in outcome })
        #expect(orphan.stillRunning == (outcome == .mayStillRun ? [agent] : []))
    }

    @Test("an agent that was trashed but not stopped is reported", arguments: [AgentStopOutcome.stopped, .notLoaded, .mayStillRun])
    func trashedButRunning(outcome: AgentStopOutcome) async throws {
        let home = try TempHome()
        let agent = try home.file("Library/LaunchAgents/x.plist"), other = try home.file("Downloads/y")
        let report = try await remover(home).removeStoppingAgents(
            [agent, other].map { CleanupItem(url: $0, size: 1) }, disposal: .moveToTrash, unload: { _ in outcome })
        #expect(report.removedCount == 2 && report.failures.isEmpty)
        #expect(report.stillRunning == (outcome == .mayStillRun ? [agent] : []))
        #expect(RemovalReport.empty.merged(with: report).merged(with: .empty).stillRunning == report.stillRunning)
    }

    /// Exit codes seen from launchctl on macOS 27: `bootout` gives 5 both for an agent that is not loaded and
    /// for one it could not stop; `print` gives 0 for a loaded agent and 113 for one that is not.
    @Test("the answer of launchctl decides whether an agent was stopped", arguments: [
        ("bootout*) exit 0;; print*) exit 1;;", AgentStopOutcome.stopped),
        ("bootout*) exit 5;; print*) exit 113;;", .notLoaded),
        ("bootout*) exit 5;; print*) exit 0;;", .mayStillRun),
        ("bootout*) exit 5;; print*) exit 1;;", .mayStillRun),
        // Background agents live in the user domain, which the gui domain knows nothing about.
        ("bootout\\ user*) exit 0;; bootout*) exit 5;; print*) exit 113;;", .stopped),
        ("bootout*) exit 5;; print\\ user*) exit 0;; print*) exit 113;;", .mayStillRun),
        ("bootout\\ gui*) exit 0;; bootout*) exit 5;; print*) exit 0;;", .mayStillRun),
        // Still shutting down at the first check, gone at the second.
        ("bootout*) exit 36;; print*) if [ -e \"$0.seen\" ]; then exit 113; fi; touch \"$0.seen\";;", .stopped),
    ])
    func launchctlAnswers(cases: String, expected: AgentStopOutcome) async throws {
        let home = try TempHome()
        let agent = home.url.appendingPathComponent("file-name.plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": "the.label"], format: .xml, options: 0).write(to: agent)
        let tool = home.url.appendingPathComponent("launchctl")
        try "#!/bin/sh\necho \"$@\" >> \"$0.log\"\ncase \"$1 $2\" in \(cases) esac\n".write(to: tool, atomically: true, encoding: .utf8)
        chmod(tool.path, 0o755)

        let outcome = await LaunchItemRemover.stop(agent, launchctl: tool.path, checkInterval: .milliseconds(10))

        #expect(outcome == expected)
        let calls = try String(contentsOfFile: tool.path + ".log", encoding: .utf8).split(separator: "\n")
        let domains = ["gui/\(getuid())", "user/\(getuid())"]
        #expect(calls.filter { $0.hasPrefix("bootout") } == domains.map { "bootout \($0) \(agent.path)" })
        #expect(Set(calls.filter { $0.hasPrefix("print") }.map(String.init)).isSubset(of: domains.map { "print \($0)/the.label" }))
    }

    @Test("an agent the policy refuses is not stopped")
    func refusedAgent() async throws {
        let home = try TempHome(), log = Log()
        let outside = URL(fileURLWithPath: "/Library/LaunchAgents/x.plist")
        let report = try await remover(home).removeStoppingAgents(
            [CleanupItem(url: outside, size: 1)], disposal: .moveToTrash, unload: { await log.add($0); return .stopped })
        #expect(report.failures.count == 1)
        #expect(await log.stopped.isEmpty)
    }
}
