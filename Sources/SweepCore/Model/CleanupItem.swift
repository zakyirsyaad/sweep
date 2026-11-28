import Foundation

/// How a selected item leaves the disk.
public enum Disposal: Sendable, Equatable {
    /// Recoverable: the item goes to the user's Trash.
    case moveToTrash
    /// Not recoverable. Only used for items that are already in a Trash.
    case deletePermanently
}

public struct CleanupItem: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let size: Int64
    public let lastAccess: Date?
    public let isSelectedByDefault: Bool

    public init(url: URL, size: Int64, lastAccess: Date? = nil, isSelectedByDefault: Bool = true) {
        self.url = url
        self.size = size
        self.lastAccess = lastAccess
        self.isSelectedByDefault = isSelectedByDefault
    }

    public var name: String { url.lastPathComponent }
}

/// One category of scan results, for example "User Cache Files".
public struct CleanupGroup: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let disposal: Disposal
    public let items: [CleanupItem]
    /// True when part of the location could not be read, usually for lack of Full Disk Access.
    public let accessDenied: Bool

    public init(id: String, title: String, detail: String, disposal: Disposal,
                items: [CleanupItem], accessDenied: Bool = false) {
        self.id = id
        self.title = title
        self.detail = detail
        self.disposal = disposal
        self.items = items
        self.accessDenied = accessDenied
    }

    public var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
}

public enum ByteFormat {
    public static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
