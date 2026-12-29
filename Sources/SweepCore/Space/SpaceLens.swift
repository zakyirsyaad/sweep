import Foundation

public struct SpaceNode: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let size: Int64
    public let isDirectory: Bool
    /// Part of this folder could not be read, so `size` is too low.
    public let isIncomplete: Bool

    public var name: String { url.lastPathComponent }
}

/// Measures one folder level at a time, so the user can drill down without
/// waiting for the whole disk to be walked.
public enum SpaceLens {
    static let maxConcurrentMeasurements = 8

    public static func children(of folder: URL) async -> DirectoryListingResult {
        let listing = DirectoryListing.children(of: folder)
        let nodes = await withTaskGroup(of: SpaceNode.self) { group in
            var pending = listing.urls.makeIterator()
            var running = 0
            var collected: [SpaceNode] = []

            while running < maxConcurrentMeasurements, let next = pending.next() {
                group.addTask { measure(next) }
                running += 1
            }
            for await node in group {
                collected.append(node)
                if let next = pending.next(), !Task.isCancelled { group.addTask { measure(next) } }
            }
            return collected
        }
        return DirectoryListingResult(nodes: nodes.sorted { $0.size > $1.size },
                                      accessDenied: listing.accessDenied || nodes.contains(where: \.isIncomplete))
    }

    static func measure(_ url: URL) -> SpaceNode {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]))
            .map { $0.isDirectory == true && $0.isPackage != true } ?? false
        let size = SizeCalculator.measure(url)
        return SpaceNode(url: url, size: size.bytes, isDirectory: isDirectory, isIncomplete: size.isIncomplete)
    }
}

public struct DirectoryListingResult: Sendable {
    public let nodes: [SpaceNode]
    public let accessDenied: Bool

    public var totalSize: Int64 { nodes.reduce(0) { $0 + $1.size } }
}

public struct DiskStatus: Sendable {
    public let total: Int64
    public let available: Int64

    public var used: Int64 { total - available }

    public static func current(volume: URL = URL(fileURLWithPath: "/")) -> DiskStatus? {
        guard let values = try? volume.resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ]), let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return DiskStatus(total: Int64(total), available: available)
    }
}
