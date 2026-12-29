import Foundation

public struct RemovalFailure: Sendable, Identifiable, Hashable {
    public var id: URL { url }
    public let url: URL
    public let reason: String
}

public struct RemovalReport: Sendable {
    /// Bytes actually returned to the disk (items deleted from the Trash).
    public let freedBytes: Int64
    /// Bytes moved to the Trash. Disk space only comes back once the Trash is emptied.
    public let trashedBytes: Int64
    public let removedCount: Int
    public let failures: [RemovalFailure]
    /// Launch agents whose file is gone while the program they started may still be running.
    public let stillRunning: [URL]

    public init(freedBytes: Int64, trashedBytes: Int64, removedCount: Int, failures: [RemovalFailure],
                stillRunning: [URL] = []) {
        self.freedBytes = freedBytes
        self.trashedBytes = trashedBytes
        self.removedCount = removedCount
        self.failures = failures
        self.stillRunning = stillRunning
    }

    public static let empty = RemovalReport(freedBytes: 0, trashedBytes: 0, removedCount: 0, failures: [])

    public func merged(with other: RemovalReport) -> RemovalReport {
        RemovalReport(freedBytes: freedBytes + other.freedBytes,
                      trashedBytes: trashedBytes + other.trashedBytes,
                      removedCount: removedCount + other.removedCount,
                      failures: failures + other.failures,
                      stillRunning: stillRunning + other.stillRunning)
    }
}

/// Removes items after the safety policy approves each one. Moving to the Trash is
/// the default, so a wrong suggestion can still be undone from Finder.
public struct Remover: Sendable {
    public typealias TrashAction = @Sendable (URL) throws -> Void

    let policy: SafetyPolicy
    /// Replaced in tests, which must not fill the real Trash.
    let trash: TrashAction

    public init(policy: SafetyPolicy = .standard(), trash: @escaping TrashAction = Remover.moveToTrash) {
        self.policy = policy
        self.trash = trash
    }

    public static func moveToTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    public func remove(_ items: [CleanupItem], disposal: Disposal) -> RemovalReport {
        var freed: Int64 = 0
        var trashed: Int64 = 0
        var removed = 0
        var failures: [RemovalFailure] = []

        for item in items {
            do {
                switch disposal {
                case .moveToTrash:
                    try policy.validate(item.url)
                    try trash(item.url)
                    trashed += item.size
                case .deletePermanently:
                    try policy.validatePermanentDeletion(item.url)
                    try FileManager.default.removeItem(at: item.url)
                    freed += item.size
                }
                removed += 1
            } catch let violation as SafetyViolation {
                failures.append(RemovalFailure(url: item.url, reason: violation.description))
            } catch {
                failures.append(RemovalFailure(url: item.url, reason: Self.describe(error, removing: item.url)))
            }
        }
        return RemovalReport(freedBytes: freed, trashedBytes: trashed, removedCount: removed, failures: failures)
    }

    static func describe(_ error: Error, removing url: URL) -> String {
        let nsError = error as NSError
        switch (nsError.domain, nsError.code) {
        case (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue),
             (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue):
            if AppBundle.isBundleName(url.lastPathComponent) {
                return "This app was installed for all users, so removing it needs an administrator password. "
                    + "Sweep does not ask for one: drag the app to the Trash in Finder, which does."
            }
            return "Permission denied. The item may belong to another user or need administrator rights."
        case (NSCocoaErrorDomain, CocoaError.fileNoSuchFile.rawValue):
            return "The item no longer exists."
        default:
            return nsError.localizedDescription
        }
    }
}
