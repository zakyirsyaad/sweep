import Foundation

public struct LargeFileScan: Sendable {
    /// Largest first, at most the finder's result limit.
    public let items: [CleanupItem]
    public let totalFound: Int
    public let unreadable: [URL]
}

/// Finds big files in the user's own folders. ~/Library and app bundles are skipped:
/// the junk rules cover the first, and the uninstaller covers the second.
public struct LargeFileFinder: Sendable {
    let roots: [URL]
    let minimumSize: Int64
    let resultLimit: Int

    public static let defaultMinimumSize: Int64 = 50 * 1024 * 1024
    public static let defaultResultLimit = 500
    private static let cancellationCheckInterval = 1024
    static let skippedTopLevelNames: Set<String> = ["Library", "Applications", ".Trash"]

    public init(roots: [URL], minimumSize: Int64 = defaultMinimumSize, resultLimit: Int = defaultResultLimit) {
        self.roots = roots
        self.minimumSize = minimumSize
        self.resultLimit = resultLimit
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> LargeFileFinder {
        let roots = DirectoryListing.children(of: home).urls
            .filter { !skippedTopLevelNames.contains($0.lastPathComponent) && !$0.lastPathComponent.hasPrefix(".") }
        return LargeFileFinder(roots: roots)
    }

    static let keys: [URLResourceKey] = [
        .isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .contentAccessDateKey,
    ]

    public func find() -> LargeFileScan {
        var found: [CleanupItem] = []
        let log = AccessLog()
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: Self.keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: log.record
            ) else { continue }

            var visited = 0
            while let url = enumerator.nextObject() as? URL {
                visited += 1
                if visited % Self.cancellationCheckInterval == 0, Task.isCancelled {
                    return LargeFileScan(items: [], totalFound: 0, unreadable: [])
                }
                guard let values = try? url.resourceValues(forKeys: Set(Self.keys)),
                      values.isRegularFile == true else { continue }
                let size = SizeCalculator.fileSize(values)
                guard size >= minimumSize else { continue }
                // Nothing is preselected: a large file is only junk if the user says so.
                found.append(CleanupItem(url: url, size: size, lastAccess: values.contentAccessDate,
                                         isSelectedByDefault: false))
            }
        }
        return LargeFileScan(items: Array(found.sorted { $0.size > $1.size }.prefix(resultLimit)),
                             totalFound: found.count, unreadable: log.unreadable)
    }

    /// The scan as one reviewable group. Empty only when every folder was read and nothing was large enough.
    public func groups() -> [CleanupGroup] {
        let scan = find()
        guard !scan.items.isEmpty || !scan.unreadable.isEmpty else { return [] }
        let limited = scan.totalFound > scan.items.count
            ? " Showing the \(scan.items.count) largest of \(scan.totalFound)." : ""
        return [CleanupGroup(
            id: "large-files", title: "Files Larger Than \(ByteFormat.string(minimumSize))",
            detail: "Nothing here is selected for you. Check each file before removing it." + limited,
            disposal: .moveToTrash, items: scan.items, accessDenied: !scan.unreadable.isEmpty,
            problem: scan.unreadable.isEmpty ? nil : "Not checked: \(FolderAccess.summary(scan.unreadable)).")]
    }
}
