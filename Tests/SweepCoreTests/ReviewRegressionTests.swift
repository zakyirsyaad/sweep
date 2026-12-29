import Foundation
import Testing
@testable import SweepCore

/// Regressions for the code review: each test names the scenario that could
/// remove data the user did not choose.
@Suite("Review regressions")
struct ReviewRegressionTests {
    @Test("a sibling app's preferences, agents and ByHost files are never matched")
    func siblingAppsExcluded() throws {
        let home = try TempHome()
        try home.file("Library/Preferences/com.jetbrains.intellij.plist")
        try home.file("Library/Preferences/com.jetbrains.intellij.ce.plist")
        try home.file("Library/Preferences/ByHost/com.jetbrains.intellij.ce.0A1B2C3D-0000-0000-0000-000000000000.plist")
        try home.file("Library/LaunchAgents/com.jetbrains.intellij.ce.updater.plist")

        let names = Set(LeftoverFinder(home: home.url).leftovers(
            bundleID: "com.jetbrains.intellij", appName: "IntelliJ IDEA",
            otherApps: [OtherApp(bundleID: "com.jetbrains.intellij.ce", name: "IntelliJ IDEA CE")]
        ).map(\.name))

        #expect(names == ["com.jetbrains.intellij.plist"])
    }

    @Test("helper-named files are found but not preselected; exact matches are")
    func prefixMatchesNotPreselected() throws {
        let home = try TempHome()
        try home.file("Library/Preferences/com.vendor.app.plist")
        try home.file("Library/LaunchAgents/com.vendor.app.updater.plist")

        let items = LeftoverFinder(home: home.url).leftovers(bundleID: "com.vendor.app", appName: "Vendor")
        let selected = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.isSelectedByDefault) })

        #expect(selected == ["com.vendor.app.plist": true, "com.vendor.app.updater.plist": false])
    }

    @Test("ByHost matches require the UUID form")
    func byHostUUIDOnly() throws {
        let home = try TempHome()
        try home.file("Library/Preferences/ByHost/com.vendor.app.0A1B2C3D-1111-2222-3333-444455556666.plist")
        try home.file("Library/Preferences/ByHost/com.vendor.app.other.plist")

        let names = LeftoverFinder(home: home.url).leftovers(bundleID: "com.vendor.app", appName: "Vendor").map(\.name)

        #expect(names == ["com.vendor.app.0A1B2C3D-1111-2222-3333-444455556666.plist"])
    }

    @Test("name-based folders are skipped when another installed app has the same name")
    func sharedDisplayName() throws {
        let home = try TempHome()
        try home.file("Library/Application Support/Notebook/data.db")

        let found = LeftoverFinder(home: home.url).leftovers(
            bundleID: "com.a.notebook", appName: "Notebook",
            otherApps: [OtherApp(bundleID: "com.b.notebook", name: "Notebook")])

        #expect(found.isEmpty)
    }

    @Test("group containers need a team-ID prefix and the exact bundle ID")
    func groupContainerExactness() throws {
        let home = try TempHome()
        try home.file("Library/Group Containers/ABCDE12345.com.vendor.app/x")
        try home.file("Library/Group Containers/group.shared.com.vendor.app/x")

        let names = LeftoverFinder(home: home.url).leftovers(bundleID: "com.vendor.app", appName: "Vendor").map(\.name)

        #expect(names == ["ABCDE12345.com.vendor.app"])
    }

    @Test("leftovers are left alone when the app itself cannot be removed")
    func uninstallStopsOnAppFailure() async throws {
        let home = try TempHome()
        let leftover = try home.file("Library/Preferences/com.vendor.app.plist")
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])
        let appOutsideRoots = URL(fileURLWithPath: "/System/Applications/Vendor.app")

        let report = await Uninstaller(remover: Remover(policy: policy)).uninstall(
            app: CleanupItem(url: appOutsideRoots, size: 1),
            leftovers: [CleanupItem(url: leftover, size: 1)])

        #expect(report.removedCount == 0)
        #expect(report.failures.map(\.url) == [appOutsideRoots])
        #expect(FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test("protected folders are matched regardless of letter case", arguments: ["documents", "DOCUMENTS", "library/KEYCHAINS/x"])
    func caseInsensitiveProtection(relative: String) throws {
        let home = try TempHome()
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])
        #expect(throws: SafetyViolation.self) { try policy.validate(home.url.appendingPathComponent(relative)) }
    }

    @Test("credentials, browser data and photo libraries are off limits", arguments: [
        ".ssh/id_ed25519", ".gnupg/pubring.kbx", "Library/Safari/History.db",
        "Pictures/Photos Library.photoslibrary", "Pictures/Photos Library.photoslibrary/database/x",
    ])
    func sensitiveSubtrees(relative: String) throws {
        let home = try TempHome()
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])
        #expect(throws: SafetyViolation.self) { try policy.validate(home.url.appendingPathComponent(relative)) }
    }

    @Test("permanent deletion is refused outside the Trash")
    func permanentOnlyInTrash() throws {
        let home = try TempHome()
        let cache = try home.file("Library/Caches/com.example/x.bin")
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])

        let report = Remover(policy: policy).remove([CleanupItem(url: cache, size: 1)], disposal: .deletePermanently)

        #expect(report.removedCount == 0)
        #expect(FileManager.default.fileExists(atPath: cache.path))
    }

    @Test("an app nested inside another bundle under Utilities is refused")
    func nestedUtilitiesBundle() {
        let policy = SafetyPolicy(home: URL(fileURLWithPath: "/Users/nobody"),
                                  applicationFolders: [URL(fileURLWithPath: "/Applications")])
        #expect(throws: SafetyViolation.self) {
            try policy.validate(URL(fileURLWithPath: "/Applications/Utilities/Foo.app/Contents/Helpers/Bar.app"))
        }
    }

    @Test("trashing reports moved bytes, not freed bytes")
    func trashedVersusFreed() throws {
        let home = try TempHome()
        let trashed = try home.file(".Trash/old.zip", bytes: 8192)
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])

        let report = Remover(policy: policy).remove([CleanupItem(url: trashed, size: 8192)], disposal: .deletePermanently)

        #expect(report.freedBytes == 8192)
        #expect(report.trashedBytes == 0)
    }

    @Test("hardlinks are not duplicates, and copies in different folders are not preselected")
    func duplicateSelection() throws {
        let home = try TempHome()
        let original = try home.file("Downloads/a/report.pdf", bytes: 50_000, fill: 3)
        try FileManager.default.linkItem(at: original, to: home.url.appendingPathComponent("Downloads/a/report-link.pdf"))
        try home.file("Downloads/b/report.pdf", bytes: 50_000, fill: 3)

        let sets = DuplicateFinder(roots: [home.url.appendingPathComponent("Downloads")]).find().sets

        let set = try #require(sets.first)
        #expect(sets.count == 1)
        #expect(set.files.count == 2)
        #expect(set.files.allSatisfy { !$0.isSelectedByDefault })
    }
}

@Suite("Shared folder policy")
struct SharedFolderPolicyTests {
    @Test("files inside an extra root are allowed, the root itself is not")
    func extraRoots() throws {
        let home = try TempHome()
        let shared = try home.folder("SharedOutsideHome")
        let policy = SafetyPolicy(home: URL(fileURLWithPath: "/Users/nobody"), applicationFolders: [], extraRoots: [shared])

        try policy.validate(shared.appendingPathComponent("dropped.pkg"))
        #expect(throws: SafetyViolation.self) { try policy.validate(shared) }
    }

    @Test("the standard policy includes /Users/Shared")
    func standardIncludesUsersShared() throws {
        try SafetyPolicy.standard().validate(URL(fileURLWithPath: "/Users/Shared/dropped.pkg"))
    }
}
