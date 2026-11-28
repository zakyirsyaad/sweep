import Foundation
import Testing
@testable import SweepCore

@Suite("SafetyPolicy")
struct SafetyPolicyTests {
    let home: TempHome
    let policy: SafetyPolicy

    init() throws {
        home = try TempHome()
        policy = SafetyPolicy(home: home.url, applicationFolders: [URL(fileURLWithPath: "/Applications")])
    }

    @Test("allows a cache folder inside the home folder")
    func allowsCacheFolder() throws {
        try policy.validate(home.url.appendingPathComponent("Library/Caches/com.example.app"))
    }

    @Test("rejects protected folders themselves", arguments: [
        "", "Library", "Library/Caches", "Documents", "Desktop", "Downloads", ".Trash",
    ])
    func rejectsProtectedFolders(relative: String) {
        let url = relative.isEmpty ? home.url : home.url.appendingPathComponent(relative)
        #expect(throws: SafetyViolation.self) { try policy.validate(url) }
    }

    @Test("rejects anything inside Keychains, iCloud Drive and cloud storage", arguments: [
        "Library/Keychains/login.keychain-db",
        "Library/Mobile Documents/com~apple~CloudDocs/report.pdf",
        "Library/CloudStorage/Dropbox/file.txt",
    ])
    func rejectsForbiddenSubtrees(relative: String) {
        #expect(throws: SafetyViolation.self) {
            try policy.validate(home.url.appendingPathComponent(relative))
        }
    }

    @Test("rejects system paths outside the home folder")
    func rejectsSystemPaths() {
        #expect(throws: SafetyViolation.self) { try policy.validate(URL(fileURLWithPath: "/System/Library/Caches/x")) }
        #expect(throws: SafetyViolation.self) { try policy.validate(URL(fileURLWithPath: "/usr/bin/ls")) }
    }

    @Test("rejects parent-directory escapes")
    func rejectsDotDotEscape() {
        let escape = home.url.appendingPathComponent("Library/Caches/../../../../etc/hosts")
        #expect(throws: SafetyViolation.self) { try policy.validate(escape) }
    }

    @Test("rejects a path that reaches Keychains through a symlinked cache folder")
    func rejectsSymlinkIntoKeychains() throws {
        let keychains = try home.folder("Library/Keychains")
        let link = home.url.appendingPathComponent("Library/Caches/sneaky")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: keychains)
        #expect(throws: SafetyViolation.self) {
            try policy.validate(link.appendingPathComponent("login.keychain-db"))
        }
    }

    @Test("allows whole app bundles in /Applications but not other files there")
    func applicationsFolderRules() throws {
        try policy.validate(URL(fileURLWithPath: "/Applications/Example.app"))
        try policy.validate(URL(fileURLWithPath: "/Applications/Utilities/Example.app"))
        #expect(throws: SafetyViolation.self) { try policy.validate(URL(fileURLWithPath: "/Applications/notes.txt")) }
        #expect(throws: SafetyViolation.self) {
            try policy.validate(URL(fileURLWithPath: "/Applications/Example.app/Contents/Info.plist.app"))
        }
    }
}
