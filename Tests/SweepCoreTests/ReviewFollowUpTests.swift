import Foundation
import Testing
@testable import SweepCore

/// Regressions for the findings of the second code review.
@Suite("Review: YARA output cannot be forged by file names", .enabled(if: YaraEngine.executableURL() != nil))
struct YaraFileNameTests {
    static let marker = "SWEEP-REVIEW-MARKER"

    func engine(in home: TempHome) throws -> YaraEngine {
        let rule = home.url.appendingPathComponent("test.yar")
        try "rule Marker { strings: $a = \"\(Self.marker)\" condition: $a }".write(to: rule, atomically: true, encoding: .utf8)
        return try #require(YaraEngine(rules: [rule]))
    }

    func marked(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(Self.marker.utf8).write(to: url)
        return url
    }

    @Test("a marked file is found whatever control characters its name holds",
          arguments: ["evil\npayload", "evil\r", "evil\n", "notes.txt\nz", "é\nü", "a\\b", "tab\there", "🙂 é.bin"])
    func oddNames(name: String) async throws {
        let home = try TempHome()
        let engine = try engine(in: home)
        let folder = try home.folder("Drop")
        try home.file("Drop/notes.txt")
        let odd = try marked(name, in: folder)
        let plain = try marked("plain.bin", in: folder)

        #expect(Set(try await engine.scan(folder).matches.map(\.url.path)) == [odd.path, plain.path])
        #expect(try await engine.scan(odd).matches.map(\.url.path) == [odd.path])
    }

    @Test("an unreadable file named like a rule error does not switch protection off")
    func forgedRuleError() async throws {
        let home = try TempHome()
        let engine = try engine(in: home)
        let folder = try home.folder("Drop")
        let locked = folder.appendingPathComponent("x\ntest.yar")
        try Data("x".utf8).write(to: locked)
        chmod(locked.path, 0)
        let plain = try marked("plain.bin", in: folder)

        let result = try await engine.scan(folder)

        #expect(result.matches.map(\.url.path) == [plain.path])
        #expect(result.unreadable.map(\.lastPathComponent) == [locked.lastPathComponent])
    }
}

@Suite("Review: safety policy")
struct PolicyReviewTests {
    @Test("protected folders that are symlinks protect what they point at", arguments: [
        ".ssh/id", "dotfiles/ssh/id", "dotfiles/ssh", "dotfiles", "dotfiles/zshrc", "Stuff/Documents", "Stuff",
    ])
    func symlinkedFolders(path: String) throws {
        let home = try TempHome()
        try home.file("dotfiles/ssh/id")
        try home.file("dotfiles/zshrc")
        try home.file("Stuff/Documents/a")
        try home.file("Stuff/other")
        for (link, target) in [(".ssh", "dotfiles/ssh"), (".zshrc", "dotfiles/zshrc"), ("Documents", "Stuff/Documents")] {
            try FileManager.default.createSymbolicLink(at: home.url.appendingPathComponent(link),
                                                       withDestinationURL: home.url.appendingPathComponent(target))
        }
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])
        #expect(throws: SafetyViolation.self) { try policy.validate(home.url.appendingPathComponent(path)) }
        #expect(throws: Never.self) { try policy.validate(home.url.appendingPathComponent("Stuff/other")) }
    }

    @Test("personal libraries are refused, whole or in part, also inside another package", arguments: [
        "Music/Music/Music Library.musiclibrary", "Pictures/Photo Booth Library", "Movies/Film.fcpbundle",
        "Movies/iMovie Library.imovielibrary", "Old.bundle/Deep/P.photoslibrary",
    ])
    func personalLibraries(path: String) throws {
        let home = try TempHome()
        try home.file("Keep/\(path)/data")
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])
        #expect(throws: SafetyViolation.self) { try policy.validate(home.url.appendingPathComponent("Keep")) }
        #expect(throws: SafetyViolation.self) { try policy.validate(home.url.appendingPathComponent("Keep/\(path)")) }
    }

    @Test("a folder that cannot be looked through is left alone, an app is not")
    func unreadableContents() throws {
        let home = try TempHome()
        try home.file("Downloads/Old/locked/x")
        try home.file("Downloads/Evil.app/Contents/locked/x")
        let locked = ["Downloads/Old/locked", "Downloads/Evil.app/Contents/locked"].map(home.url.appendingPathComponent)
        locked.forEach { chmod($0.path, 0) }
        defer { locked.forEach { chmod($0.path, 0o755) } }
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])
        #expect(throws: SafetyViolation.self) { try policy.validate(home.url.appendingPathComponent("Downloads/Old")) }
        #expect(throws: Never.self) { try policy.validate(home.url.appendingPathComponent("Downloads/Evil.app")) }
    }

    @Test("a name that starts with a combining character is still inside its folder")
    func combiningNames() throws {
        let home = try TempHome()
        let policy = SafetyPolicy(home: home.url, applicationFolders: [home.url.appendingPathComponent("Applications")])
        for path in [".ssh/\u{301}id", "Library/Keychains/\u{200D}x/y", "Pictures/P.photoslibrary/\u{301}db"] {
            let file = try home.file(path)
            #expect(throws: SafetyViolation.self) { try policy.validate(file) }
        }
        let ordinary = try home.file("Downloads/\u{301}x")
        #expect(throws: Never.self) { try policy.validate(ordinary) }
    }

    @Test("both Unicode forms of an accented folder name are the same folder")
    func unicodeForms() {
        #expect(PathContainment.isInside("/Users/jos\u{E9}/a", folder: "/Users/jose\u{301}"))
        #expect(!PathContainment.isInside("/Users/joseph", folder: "/Users/jose"))
        #expect(PathContainment.isInside("/a", folder: "/"))
        #expect(!PathContainment.isInside("/a", folder: "/a"))
    }

    @Test("a cancelled look through a folder counts as not looked through")
    func cancelledWalk() async throws {
        let home = try TempHome()
        for index in 0..<2100 { try home.file("Big/\(index)", bytes: 1) }
        let policy = SafetyPolicy(home: home.url, applicationFolders: [])
        let folder = home.url.appendingPathComponent("Big")
        try policy.validate(folder)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            try policy.validate(folder)
        }
        task.cancel()
        await #expect(throws: SafetyViolation.self) { try await task.value }
    }

    @Test("a data folder whose name ends in .app is not treated as an app")
    func dataFolderNamedApp() throws {
        let home = try TempHome()
        let file = try home.file("Library/Application Support/com.vendor.app/cache/bad.bin")
        #expect(AppBundle.removalTarget(for: file) == file)
    }
}

@Suite("Review: dropped file events")
struct DroppedEventTests {
    @Test("an event for a parent of the watched folders only queues those folders")
    func rescanTargets() throws {
        let home = try TempHome()
        let watched = try ["A", "B/C"].map { try home.folder($0).path }
        try home.file("A/sub/x")
        func targets(_ path: String) -> [String] {
            FileMonitor.rescanTargets(at: path, watching: watched + [home.url.path + "/Missing"]).map(\.path)
        }
        #expect(targets("/") == watched)
        #expect(targets(home.url.path) == watched)
        #expect(targets(home.url.path + "/B") == [watched[1]])
        #expect(targets(watched[0]) == [watched[0]])
        #expect(targets(watched[0] + "/sub") == [watched[0] + "/sub"])
        // Files in such folders are scanned on ordinary events, so they must not be lost here.
        for name in [".hidden", "x.download"] {
            let folder = try home.folder("A/\(name)").path
            #expect(targets(folder) == [folder])
        }
    }
}

@Suite("Review: malware results")
struct MalwareReviewTests {
    @Test("an app with a match and a background item is listed once")
    func oneEntryPerApp() async throws {
        let home = try TempHome()
        let binary = try home.file("Apps/Bad.app/Contents/MacOS/bad")
        try home.folder("Apps/Bad.app/Contents/Library/LoginItems/Helper.app")
        let executable = home.url.appendingPathComponent("yara")
        try "#!/bin/sh\necho \"Rule_A \(binary.path)\"\n".write(to: executable, atomically: true, encoding: .utf8)
        chmod(executable.path, 0o755)
        let apps = home.url.appendingPathComponent("Apps")
        let engine = try #require(YaraEngine(rules: [try home.file("r.yar")], executable: executable))

        let groups = await MalwareScanner(engine: engine, locations: [apps],
                                          launchItems: LaunchItemScanner(folders: [], appFolders: [apps])).scan()

        let items = groups.flatMap(\.items)
        #expect(items.map(\.url.lastPathComponent) == ["Bad.app"])
        #expect(items.first?.note?.contains("Rule_A") == true)
        #expect(items.first?.note?.contains("Helper") == true)
    }

    @Test("a file the duplicate check could not open is named")
    func unreadableDuplicate() throws {
        let home = try TempHome()
        try home.file("D/a.bin")
        let locked = try home.file("D/b.bin")
        chmod(locked.path, 0)
        let groups = DuplicateFinder(roots: [home.url.appendingPathComponent("D")]).groups()
        #expect(groups.first?.problem?.contains("b.bin") == true)
    }
}
