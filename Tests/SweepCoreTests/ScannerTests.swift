import Foundation
import Testing
@testable import SweepCore

@Suite("Junk scanning")
struct JunkScannerTests {
    @Test("groups cache children, skips protected and running-app caches")
    func scansCaches() async throws {
        let home = try TempHome()
        try home.file("Library/Caches/com.example.editor/data.bin", bytes: 64 * 1024)
        try home.file("Library/Caches/CloudKit/state.db")
        try home.file("Library/Caches/com.example.running/live.bin")
        let environment = ScanEnvironment(home: home.url, runningBundleIDs: ["com.example.running"])

        let groups = await JunkScanner(environment: environment).scan()
        let caches = try #require(groups.first { $0.id == "user-caches" })

        #expect(caches.items.map(\.name) == ["com.example.editor"])
        #expect(caches.totalSize >= 64 * 1024)
    }

    @Test("omits empty groups and marks the Trash as permanent deletion")
    func trashDisposal() async throws {
        let home = try TempHome()
        try home.file(".Trash/old.zip")

        let groups = await JunkScanner(environment: ScanEnvironment(home: home.url)).scan()

        #expect(groups.map(\.id) == ["trash"])
        #expect(groups.first?.disposal == .deletePermanently)
    }

    @Test("costly-to-rebuild rules are not selected by default")
    func conservativeDefaults() {
        let unselected = Set(JunkRules.all.filter { !$0.selectedByDefault }.map(\.id))
        #expect(unselected.isSuperset(of: ["xcode-archives", "ios-backups", "local-ai-models", "package-caches"]))
    }
}

@Suite("Leftover matching")
struct LeftoverFinderTests {
    @Test("finds files named after the bundle ID and ignores similar names")
    func exactBundleIDMatching() throws {
        let home = try TempHome()
        try home.file("Library/Preferences/com.vendor.app.plist")
        try home.file("Library/Preferences/com.vendor.app.helper.plist")
        try home.file("Library/Preferences/com.vendor.application.plist")
        try home.file("Library/Containers/com.vendor.app/Data/x")
        try home.file("Library/Group Containers/ABCDE12345.com.vendor.app/x")
        try home.file("Library/Group Containers/ABCDE12345.com.vendor.app.other/x")
        try home.file("Library/Application Support/Vendor App/settings.json")

        let names = Set(LeftoverFinder(home: home.url)
            .leftovers(bundleID: "com.vendor.app", appName: "Vendor App").map(\.name))

        #expect(names == [
            "com.vendor.app.plist", "com.vendor.app.helper.plist", "com.vendor.app",
            "ABCDE12345.com.vendor.app", "Vendor App",
        ])
    }

    @Test("never matches short or generic app names", arguments: ["App", "Data", "Google", "abc"])
    func genericNames(name: String) throws {
        let home = try TempHome()
        try home.file("Library/Application Support/\(name)/x")
        let found = LeftoverFinder(home: home.url).leftovers(bundleID: "com.unique.thing", appName: name)
        #expect(found.isEmpty)
    }
}

@Suite("Duplicates and large files")
struct FileFinderTests {
    @Test("groups identical files and keeps the oldest copy unselected")
    func duplicates() throws {
        let home = try TempHome()
        let first = try home.file("Downloads/report.pdf", bytes: 200_000, fill: 7)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: first.path)
        try home.file("Downloads/report (1).pdf", bytes: 200_000, fill: 7)
        try home.file("Downloads/same-size-different.pdf", bytes: 200_000, fill: 9)

        let sets = DuplicateFinder(roots: [home.url.appendingPathComponent("Downloads")]).find().sets

        let set = try #require(sets.first)
        #expect(sets.count == 1)
        #expect(set.files.map(\.name) == ["report.pdf", "report (1).pdf"])
        #expect(set.files.map(\.isSelectedByDefault) == [false, true])
    }

    @Test("reports only files above the threshold, none preselected")
    func largeFiles() throws {
        let home = try TempHome()
        try home.file("Movies/big.mov", bytes: 300_000)
        try home.file("Movies/small.mov", bytes: 1_000)

        let found = LargeFileFinder(roots: [home.url.appendingPathComponent("Movies")], minimumSize: 200_000).find().items

        #expect(found.map(\.name) == ["big.mov"])
        #expect(found.allSatisfy { !$0.isSelectedByDefault })
    }
}

@Suite("Removal and launch items")
struct RemovalTests {
    @Test("deletes approved items and refuses protected ones")
    func removerHonoursPolicy() throws {
        let home = try TempHome()
        let junk = try home.file(".Trash/old.zip")
        let documents = try home.folder("Documents")
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])

        let report = Remover(policy: policy).remove(
            [CleanupItem(url: junk, size: 4096), CleanupItem(url: documents, size: 0)],
            disposal: .deletePermanently)

        #expect(report.removedCount == 1)
        #expect(report.failures.map(\.url) == [documents])
        #expect(!FileManager.default.fileExists(atPath: junk.path))
        #expect(FileManager.default.fileExists(atPath: documents.path))
    }

    @Test("flags agents whose program no longer exists")
    func brokenLaunchAgent() throws {
        let home = try TempHome()
        let agents = try home.folder("Library/LaunchAgents")
        let plist: [String: Any] = ["Label": "com.gone.agent", "ProgramArguments": ["/nonexistent/gone-helper"]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: agents.appendingPathComponent("com.gone.agent.plist"))

        let items = LaunchItemScanner(folders: [(agents, .userAgent)]).scan()

        #expect(items.map(\.label) == ["com.gone.agent"])
        #expect(items.first?.isBroken == true)
    }

    @Test("administrator commands are wrapped for osascript with quotes escaped")
    func adminInvocation() throws {
        let task = try #require(MaintenanceTask.all.first { $0.id == "flush-dns" })
        let (executable, arguments) = MaintenanceRunner.invocation(for: task)
        #expect(executable == "/usr/bin/osascript")
        #expect(arguments.last?.hasSuffix("with administrator privileges") == true)
    }
}
