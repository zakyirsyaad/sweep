import CryptoKit
import Foundation

public struct DuplicateSet: Identifiable, Sendable {
    public let id: String
    /// Oldest copy first. That copy is never preselected.
    public let files: [CleanupItem]

    public var wastedSize: Int64 { files.dropFirst().reduce(0) { $0 + $1.size } }
}

public struct DuplicateScan: Sendable {
    public let sets: [DuplicateSet]
    public let unreadable: [URL]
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
        .fileContentIdentifierKey,
    ]

    public func find() -> DuplicateScan {
        let log = AccessLog()
        let sets = duplicateSets(among: regularFiles(log: log), log: log)
        return DuplicateScan(sets: sets, unreadable: log.unreadable)
    }

    /// One reviewable group per set, plus one that names the folders that could not be read.
    public func groups() -> [CleanupGroup] {
        let scan = find()
        let sets = scan.sets.map { set in
            CleanupGroup(
                id: set.id, title: set.files.first?.name ?? "Duplicate",
                detail: "\(set.files.count) identical copies. The oldest copy is kept unless you select it yourself.",
                disposal: .moveToTrash, items: set.files, keptItem: set.files.first?.url)
        }
        guard !scan.unreadable.isEmpty else { return sets }
        return sets + [CleanupGroup(
            id: "duplicates-unreadable", title: "Not Compared",
            detail: "These may have duplicates that are not listed.",
            disposal: .moveToTrash, items: [], accessDenied: true,
            problem: "Not checked: \(FolderAccess.summary(scan.unreadable)).")]
    }

    private func duplicateSets(among files: [Candidate], log: AccessLog) -> [DuplicateSet] {
        let bySize = Dictionary(grouping: files, by: \.byteCount).values.filter { $0.count > 1 }

        var sets: [DuplicateSet] = []
        for sameSize in bySize {
            if Task.isCancelled { return [] }
            let byPrefix = Dictionary(grouping: sameSize) { Self.hash($0, limit: Self.prefixLength, log: log) }
            for (prefix, candidates) in byPrefix where candidates.count > 1 {
                guard let prefix else { continue }
                // A file no longer than the prefix was hashed whole already.
                let fullyHashed = candidates[0].byteCount <= Int64(Self.prefixLength)
                let byContent = fullyHashed
                    ? [prefix: candidates]
                    : Dictionary(grouping: candidates) { Self.hash($0, limit: nil, log: log) }.compactMapKeys { $0 }
                for (digest, copies) in byContent where copies.count > 1 {
                    if Task.isCancelled { return [] }
                    let separate = Self.withoutClones(copies)
                    if separate.count > 1 { sets.append(Self.makeSet(id: digest, copies: separate)) }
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
        /// Equal for APFS clones, which share their storage until one of them changes.
        let contentID: Int64?
    }

    /// Keeps the oldest of each group of clones. Removing the others would free nothing.
    /// Callers pass files with identical contents, so a shared content ID means shared storage.
    static func withoutClones(_ copies: [Candidate]) -> [Candidate] {
        var seen = Set<Int64>()
        return copies.sorted { ($0.created, $0.url.path) < ($1.created, $1.url.path) }
            .filter { copy in copy.contentID.map { seen.insert($0).inserted } ?? true }
    }

    private func regularFiles(log: AccessLog) -> [Candidate] {
        var files: [Candidate] = []
        // Hardlinks share one inode: removing one frees nothing, so count each inode once.
        var seenInodes = Set<NSObject>()
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: Self.keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: log.record
            ) else { continue }
            while let url = enumerator.nextObject() as? URL {
                if Task.isCancelled { return [] }
                guard let values = try? url.resourceValues(forKeys: Set(Self.keys)),
                      values.isRegularFile == true,
                      let byteCount = values.fileSize, Int64(byteCount) >= minimumSize else { continue }
                if let inode = values.fileResourceIdentifier as? NSObject, !seenInodes.insert(inode).inserted { continue }
                files.append(Candidate(url: url, byteCount: Int64(byteCount),
                                       allocated: Int64(values.totalFileAllocatedSize ?? byteCount),
                                       created: values.creationDate ?? .distantPast,
                                       contentID: values.fileContentIdentifier))
            }
        }
        return files
    }

    /// The chosen items of a duplicate group that may go. Unless the user chose every copy, one of
    /// the others must still exist with the same contents: it may have been deleted or edited since the scan.
    public static func removable(_ chosen: [CleanupItem], in group: CleanupGroup) -> (items: [CleanupItem], refused: RemovalReport) {
        let others = group.items.filter { item in !chosen.contains { $0.url == item.url } }
        guard group.keptItem != nil, !others.isEmpty, !others.contains(where: { digest(of: $0.url) == group.id }) else {
            return (chosen, .empty)
        }
        let failures = chosen.map {
            RemovalFailure(url: $0.url, reason: "The copies you kept have changed or are gone, so this one was left alone. Scan again.")
        }
        return ([], RemovalReport(freedBytes: 0, trashedBytes: 0, removedCount: 0, failures: failures))
    }

    private static func digest(of url: URL) -> String? {
        let url = URL(fileURLWithPath: url.path)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return hash(Candidate(url: url, byteCount: Int64(size), allocated: 0, created: .distantPast, contentID: nil), limit: nil)
    }

    static func makeSet(id: String, copies: [Candidate]) -> DuplicateSet {
        let ordered = copies.sorted { ($0.created, $0.url.path) < ($1.created, $1.url.path) }
        let keptFolder = ordered[0].url.deletingLastPathComponent()
        let files = ordered.enumerated().map { index, copy in
            CleanupItem(url: copy.url, size: copy.allocated, created: copy.created,
                        isSelectedByDefault: index > 0 && copy.url.deletingLastPathComponent() == keptFolder)
        }
        return DuplicateSet(id: id, files: files)
    }

    /// SHA-256 of the first `limit` bytes, or of the whole file when `limit` is nil.
    /// Returns nil on any read error, short read or cancellation, so unreadable files never match each other.
    static func hash(_ candidate: Candidate, limit: Int?, log: AccessLog? = nil) -> String? {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: candidate.url)
        } catch {
            _ = log?.record(candidate.url, error)
            return nil
        }
        defer { try? handle.close() }
        let expected = Int(min(Int64(limit ?? Int.max), candidate.byteCount))
        var hasher = SHA256()
        var readCount = 0
        do {
            while readCount < expected {
                if Task.isCancelled { return nil }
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
