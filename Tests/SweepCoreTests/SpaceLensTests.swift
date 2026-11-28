import Foundation
import Testing
@testable import SweepCore

@Suite("Space Lens")
struct SpaceLensTests {
    @Test("measures each child, largest first, folders marked as drillable")
    func measuresChildren() async throws {
        let home = try TempHome()
        try home.file("Projects/big/a.bin", bytes: 400_000)
        try home.file("Projects/big/b.bin", bytes: 400_000)
        try home.file("Projects/notes.txt", bytes: 10_000)

        let result = await SpaceLens.children(of: home.url.appendingPathComponent("Projects"))

        #expect(result.nodes.map(\.name) == ["big", "notes.txt"])
        #expect(result.nodes.map(\.isDirectory) == [true, false])
        #expect(result.nodes[0].size >= 800_000)
        #expect(result.totalSize == result.nodes.reduce(0) { $0 + $1.size })
        #expect(!result.accessDenied)
    }

    @Test("an empty folder yields no nodes")
    func emptyFolder() async throws {
        let home = try TempHome()
        let result = await SpaceLens.children(of: try home.folder("Empty"))
        #expect(result.nodes.isEmpty)
    }
}
