import CryptoKit
import Foundation

public struct DuplicateSet: Identifiable, Sendable {
    public let id: String
    /// Oldest copy first. That copy is never preselected.
    public let files: [CleanupItem]

    public var wastedSize: Int64 { files.dropFirst().reduce(0) { $0 + $1.size } }
}

/// Finds byte-identical files. Candidates are narrowed by size, then by a hash of
/// the first 64 KB, and only then fully hashed, so most files are read once at most.
///
/// Extra copies are preselected only when they sit in the same folder as the
/// original (`report.pdf`, `report (1).pdf`). The same file in two different
/// folders is often part of two different projects, so the user decides.
public struct DuplicateFinder: Sendable {
    let roots: [URL]
    let minimumSize: Int64

    public static let defaultMinimumSize: Int64 = 1024
    static let prefixLength = 64 * 1024
    static let chunkLength = 1024 * 1024

    public init(roots: [URL], minimumSize: Int64 = defaultMinimumSize) {
        self.roots = roots
        self.minimumSize = minimumSize
    }

    static let keys: [URLResourceKey] = [
        .isRegularFileKey, .fileSizeKey, .creationDateKey, .totalFileAllocatedSizeKey, .fileResourceIdentifierKey,
    ]

    public func find() -> [DuplicateSet] {
        let bySize = Dictionary(grouping: regularFiles(), by: \.byteCount).values.filter { $0.count > 1 }

        var sets: [DuplicateSet] = []
        for sameSize in bySize {
            if Task.isCancelled { return [] }
            let byPrefix = Dictionary(grouping: sameSize) { Self.hash($0, limit: Self.prefixLength) }
            for (prefix, candidates) in byPrefix where candidates.count > 1 {
                guard let prefix else { continue }
                // A file no longer than the prefix was hashed whole already.
                let fullyHashed = candidates[0].byteCount <= Int64(Self.prefixLength)
                let byContent = fullyHashed
                    ? [prefix: candidates]
                    : Dictionary(grouping: candidates) { Self.hash($0, limit: nil) }.compactMapKeys { $0 }
                for (digest, copies) in byContent where copies.count > 1 {
                    if Task.isCancelled { return [] }
                    sets.append(Self.makeSet(id: digest, copies: copies))
                }
            }
        }
        return sets.sorted { $0.wastedSize > $1.wastedSize }
    }

    struct Candidate {
        let url: URL
        let byteCount: Int64
        let allocated: Int64
        let created: Date
    }

    private func regularFiles() -> [Candidate] {
        var files: [Candidate] = []
        // Hardlinks share one inode: removing one frees nothing, so count each inode once.
        var seenInodes = Set<NSObject>()
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: Self.keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }
            ) else { continue }
            while let url = enumerator.nextObject() as? URL {
                guard let values = try? url.resourceValues(forKeys: Set(Self.keys)),
                      values.isRegularFile == true,
                      let byteCount = values.fileSize, Int64(byteCount) >= minimumSize else { continue }
                if let inode = values.fileResourceIdentifier as? NSObject, !seenInodes.insert(inode).inserted { continue }
                files.append(Candidate(url: url, byteCount: Int64(byteCount),
                                       allocated: Int64(values.totalFileAllocatedSize ?? byteCount),
                                       created: values.creationDate ?? .distantPast))
            }
        }
        return files
    }

    static func makeSet(id: String, copies: [Candidate]) -> DuplicateSet {
        let ordered = copies.sorted { ($0.created, $0.url.path) < ($1.created, $1.url.path) }
        let keptFolder = ordered[0].url.deletingLastPathComponent()
        let files = ordered.enumerated().map { index, copy in
            CleanupItem(url: copy.url, size: copy.allocated, lastAccess: copy.created,
                        isSelectedByDefault: index > 0 && copy.url.deletingLastPathComponent() == keptFolder)
        }
        return DuplicateSet(id: id, files: files)
    }

    /// SHA-256 of the first `limit` bytes, or of the whole file when `limit` is nil.
    /// Returns nil on any read error or short read, so unreadable files never match each other.
    static func hash(_ candidate: Candidate, limit: Int?) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: candidate.url) else { return nil }
        defer { try? handle.close() }
        let expected = Int(min(Int64(limit ?? Int.max), candidate.byteCount))
        var hasher = SHA256()
        var readCount = 0
        do {
            while readCount < expected {
                guard let chunk = try handle.read(upToCount: min(chunkLength, expected - readCount)),
                      !chunk.isEmpty else { break }
                hasher.update(data: chunk)
                readCount += chunk.count
            }
        } catch {
            return nil
        }
        guard readCount == expected else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private extension Dictionary {
    func compactMapKeys<NewKey: Hashable>(_ transform: (Key) -> NewKey?) -> [NewKey: Value] {
        var result: [NewKey: Value] = [:]
        for (key, value) in self {
            if let newKey = transform(key) { result[newKey] = value }
        }
        return result
    }
}
