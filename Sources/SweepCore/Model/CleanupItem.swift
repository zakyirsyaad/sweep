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
    /// Set instead of `lastAccess` where age decides which copy is the original.
    public let created: Date?
    public let isSelectedByDefault: Bool
    /// Why the item was flagged, when the group title alone does not say (a matched rule, a signature problem).
    public let note: String?

    public init(url: URL, size: Int64, lastAccess: Date? = nil, created: Date? = nil,
                isSelectedByDefault: Bool = true, note: String? = nil) {
        self.url = url
        self.size = size
        self.lastAccess = lastAccess
        self.created = created
        self.isSelectedByDefault = isSelectedByDefault
        self.note = note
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
    /// Set when the check behind this group failed or was incomplete, so an empty list is not mistaken for "clean".
    public let problem: String?
    /// The copy that selecting the whole group must leave out, so "select all" never removes the last one.
    public let keptItem: URL?

    public init(id: String, title: String, detail: String, disposal: Disposal,
                items: [CleanupItem], accessDenied: Bool = false, problem: String? = nil,
                keptItem: URL? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.disposal = disposal
        self.items = items
        self.accessDenied = accessDenied
        self.problem = problem
        self.keptItem = keptItem
    }

    func replacingItems(_ items: [CleanupItem]) -> CleanupGroup {
        CleanupGroup(id: id, title: title, detail: detail, disposal: disposal, items: items,
                     accessDenied: accessDenied, problem: problem, keptItem: keptItem)
    }

    /// The items the group's own checkbox selects.
    public var bulkSelectableItems: [CleanupItem] { items.filter { $0.url != keptItem } }

    public var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
}

extension CleanupItem {
    func replacingNote(_ note: String) -> CleanupItem {
        CleanupItem(url: url, size: size, lastAccess: lastAccess, created: created,
                    isSelectedByDefault: isSelectedByDefault, note: note)
    }
}

public enum ByteFormat {
    public static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
