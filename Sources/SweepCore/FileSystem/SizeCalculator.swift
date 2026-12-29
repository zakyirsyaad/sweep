import Foundation

/// Measures on-disk (allocated) size, which is what the user gets back when a file goes away.
public enum SizeCalculator {
    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .linkCountKey,
    ]
    private static let cancellationCheckInterval = 2048
    /// Holds the same files as /Users, /Applications and others through firmlinks, so a walk
    /// that starts above it would count them twice.
    static let mirroredFolders: Set<String> = ["/System/Volumes/Data"]

    struct Measurement: Sendable {
        let bytes: Int64
        /// Some of the contents could not be read, so the real size is larger.
        let isIncomplete: Bool
    }

    public static func allocatedSize(of url: URL) -> Int64 { measure(url).bytes }

    static func measure(_ url: URL, skipping skipped: Set<String> = mirroredFolders) -> Measurement {
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return Measurement(bytes: 0, isIncomplete: false) }
        if values.isSymbolicLink == true { return Measurement(bytes: 0, isIncomplete: false) }
        guard values.isDirectory == true else { return Measurement(bytes: fileSize(values), isIncomplete: false) }

        let log = AccessLog()
        // Hardlinks share one copy on disk, so each is counted once.
        var seenLinks = Set<NSObject>()
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: log.record
        ) else { return Measurement(bytes: 0, isIncomplete: true) }

        var total: Int64 = 0
        var visited = 0
        while let child = enumerator.nextObject() as? URL {
            visited += 1
            if visited % cancellationCheckInterval == 0, Task.isCancelled { break }
            guard let childValues = try? child.resourceValues(forKeys: Set(keys)) else { continue }
            if childValues.isDirectory == true {
                if skipped.contains(child.path) { enumerator.skipDescendants() }
                continue
            }
            guard childValues.isSymbolicLink != true else { continue }
            if (childValues.linkCount ?? 1) > 1, let identifier = linkIdentifier(child),
               !seenLinks.insert(identifier).inserted { continue }
            total += fileSize(childValues)
        }
        return Measurement(bytes: total, isIncomplete: !log.unreadable.isEmpty)
    }

    private static func linkIdentifier(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }

    static func fileSize(_ values: URLResourceValues) -> Int64 {
        Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
    }
}

/// Directory listing that tells "empty" apart from "not allowed to look".
public enum DirectoryListing {
    public struct Result: Sendable {
        public let urls: [URL]
        public let accessDenied: Bool
    }

    private static let ignoredNames: Set<String> = [".DS_Store", ".localized"]

    public static func children(of directory: URL) -> Result {
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: SizeCalculator.keys, options: []
            )
            return Result(urls: urls.filter { !ignoredNames.contains($0.lastPathComponent) }, accessDenied: false)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            return Result(urls: [], accessDenied: true)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EPERM) {
            return Result(urls: [], accessDenied: true)
        } catch {
            return Result(urls: [], accessDenied: false)
        }
    }
}
