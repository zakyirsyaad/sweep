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

    public init(freedBytes: Int64, trashedBytes: Int64, removedCount: Int, failures: [RemovalFailure]) {
        self.freedBytes = freedBytes
        self.trashedBytes = trashedBytes
        self.removedCount = removedCount
        self.failures = failures
    }

    public static let empty = RemovalReport(freedBytes: 0, trashedBytes: 0, removedCount: 0, failures: [])

    public func merged(with other: RemovalReport) -> RemovalReport {
        RemovalReport(freedBytes: freedBytes + other.freedBytes,
                      trashedBytes: trashedBytes + other.trashedBytes,
                      removedCount: removedCount + other.removedCount,
                      failures: failures + other.failures)
    }
}

/// Removes items after the safety policy approves each one. Moving to the Trash is
/// the default, so a wrong suggestion can still be undone from Finder.
public struct Remover: Sendable {
    let policy: SafetyPolicy

    public init(policy: SafetyPolicy = .standard()) {
        self.policy = policy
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
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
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
                failures.append(RemovalFailure(url: item.url, reason: Self.describe(error)))
            }
        }
        return RemovalReport(freedBytes: freed, trashedBytes: trashed, removedCount: removed, failures: failures)
    }

    static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        switch (nsError.domain, nsError.code) {
        case (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue),
             (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue):
            return "Permission denied. The item may belong to another user or need administrator rights."
        case (NSCocoaErrorDomain, CocoaError.fileNoSuchFile.rawValue):
            return "The item no longer exists."
        default:
            return nsError.localizedDescription
        }
    }
}
