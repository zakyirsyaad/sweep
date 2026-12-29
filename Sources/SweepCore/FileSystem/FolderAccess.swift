import Foundation

/// Collects paths a folder walk was refused, so a scan can say what it did not see.
final class AccessLog {
    private(set) var unreadable: [URL] = []

    /// Pass to `FileManager.enumerator(errorHandler:)`. Items that vanished mid-walk are not a problem.
    func record(_ url: URL, _ error: any Error) -> Bool {
        if Self.isPermissionError(error) { unreadable.append(url) }
        return true
    }

    static func isPermissionError(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain {
            // FileHandle reports a file it may not read with the "write" code.
            return [CocoaError.fileReadNoPermission.rawValue, CocoaError.fileWriteNoPermission.rawValue].contains(error.code)
        }
        return error.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(error.code)
    }
}

public enum FolderAccess {
    /// True only when the item no longer exists. An item in a locked folder is not gone, although
    /// `FileManager.fileExists` says so.
    public static func isGone(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && [ENOENT, ENOTDIR].contains(errno)
    }

    static let cancellationCheckInterval = 2048

    struct Survey: Sendable {
        /// Folders whose contents could not be listed.
        var unreadable: [URL] = []
        /// Regular files with a control character or backslash in their path, which YARA prints escaped or
        /// over several lines, so its output cannot name them reliably.
        var ambiguouslyNamed: [URL] = []
        var oversized: [URL] = []
    }

    /// What a line-based scanner run on `folder` would silently miss.
    static func survey(_ folder: URL, maximumFileSize: Int) -> Survey {
        let log = AccessLog()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys), options: [], errorHandler: log.record) else {
            return Survey(unreadable: [folder])
        }
        var survey = Survey()
        var visited = 0
        while let url = enumerator.nextObject() as? URL {
            visited += 1
            if visited % cancellationCheckInterval == 0, Task.isCancelled { break }
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            if (values.fileSize ?? 0) > maximumFileSize {
                survey.oversized.append(url)
            } else if url.path.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F || $0 == UInt8(ascii: "\\") }) {
                survey.ambiguouslyNamed.append(url)
            }
        }
        survey.unreadable = log.unreadable
        return survey
    }

    private static let listedNames = 3

    /// "~/A, ~/B and 4 more", short enough for a caption however many paths failed.
    static func summary(_ urls: [URL]) -> String {
        let names = urls.prefix(listedNames).map { ($0.path as NSString).abbreviatingWithTildeInPath }
        let rest = urls.count - names.count
        return names.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
    }
}
