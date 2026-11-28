import Foundation

/// Measures on-disk (allocated) size, which is what the user gets back when a file goes away.
public enum SizeCalculator {
    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
    ]
    private static let cancellationCheckInterval = 2048

    public static func allocatedSize(of url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
        if values.isSymbolicLink == true { return 0 }
        guard values.isDirectory == true else { return fileSize(values) }

        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        var visited = 0
        while let child = enumerator.nextObject() as? URL {
            visited += 1
            if visited % cancellationCheckInterval == 0, Task.isCancelled { break }
            guard let childValues = try? child.resourceValues(forKeys: Set(keys)),
                  childValues.isDirectory != true,
                  childValues.isSymbolicLink != true else { continue }
            total += fileSize(childValues)
        }
        return total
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
