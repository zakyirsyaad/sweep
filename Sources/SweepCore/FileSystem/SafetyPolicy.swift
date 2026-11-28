import Foundation

public enum SafetyViolation: Error, Equatable, CustomStringConvertible {
    case outsideAllowedRoots(String)
    case protectedLocation(String)
    case permanentDeletionOutsideTrash(String)

    public var description: String {
        switch self {
        case .outsideAllowedRoots(let path): return "\(path) is outside the folders Sweep is allowed to clean."
        case .protectedLocation(let path): return "\(path) is a protected location."
        case .permanentDeletionOutsideTrash(let path): return "\(path) is not in the Trash, so it can only be moved there."
        }
    }
}

/// The last check before anything is removed. Scanners decide what to suggest;
/// this decides what may be touched at all, so a scanner bug or a stray Space Lens
/// selection cannot reach documents, credentials, browser data or iCloud Drive.
///
/// Paths are compared case-folded: APFS is case-insensitive by default, so
/// `~/documents` and `~/Documents` are the same folder.
public struct SafetyPolicy: Sendable {
    let homeRoot: String
    let trashRoot: String
    let applicationRoots: [String]
    /// Folders outside home whose contents (never the folder itself) may be removed.
    let extraRoots: [String]
    let protectedExact: Set<String>
    let forbiddenSubtrees: [String]

    static let protectedUnderHome = [
        "", "Library", "Library/Caches", "Library/Logs", "Library/Application Support",
        "Library/Preferences", "Library/Containers", "Library/Group Containers",
        "Library/LaunchAgents", "Library/Developer", "Library/Developer/Xcode",
        "Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/Archives",
        "Library/Developer/CoreSimulator", "Documents", "Desktop", "Downloads",
        "Pictures", "Movies", "Music", "Applications", ".Trash", "Public",
    ]

    /// Never touched, at any depth: credentials, personal databases and synced storage.
    static let forbiddenUnderHome = [
        "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage",
        "Library/Mail", "Library/Messages", "Library/Photos", "Library/Safari",
        "Library/Calendars", "Library/Application Support/AddressBook",
        ".ssh", ".gnupg",
    ]

    /// Package types that hold a whole personal library; never removed whole or in part.
    static let forbiddenPackageExtensions = [".photoslibrary"]

    public init(home: URL, applicationFolders: [URL], extraRoots: [URL] = []) {
        let resolvedHome = Self.canonical(home)
        homeRoot = resolvedHome
        trashRoot = resolvedHome + "/.trash"
        applicationRoots = applicationFolders.map(Self.canonical)
        self.extraRoots = extraRoots.map(Self.canonical)
        protectedExact = Set(Self.protectedUnderHome.map { Self.join(resolvedHome, $0.lowercased()) })
            .union(applicationRoots)
            .union(self.extraRoots)
        forbiddenSubtrees = Self.forbiddenUnderHome.map { Self.join(resolvedHome, $0.lowercased()) }
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> SafetyPolicy {
        // /Users/Shared is writable by every user, which makes it a common malware drop location.
        SafetyPolicy(home: home, applicationFolders: [
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Applications"),
        ], extraRoots: [URL(fileURLWithPath: "/Users/Shared")])
    }

    public func validate(_ url: URL) throws {
        let path = Self.canonical(url)

        if protectedExact.contains(path) { throw SafetyViolation.protectedLocation(url.path) }
        if forbiddenSubtrees.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            throw SafetyViolation.protectedLocation(url.path)
        }
        if path.split(separator: "/").contains(where: { component in
            Self.forbiddenPackageExtensions.contains { component.hasSuffix($0) }
        }) {
            throw SafetyViolation.protectedLocation(url.path)
        }
        if isApplicationBundle(path) { return }
        if path.hasPrefix(homeRoot + "/") { return }
        if extraRoots.contains(where: { path.hasPrefix($0 + "/") }) { return }
        throw SafetyViolation.outsideAllowedRoots(url.path)
    }

    /// Permanent deletion is only for items already inside the user's Trash.
    public func validatePermanentDeletion(_ url: URL) throws {
        try validate(url)
        guard Self.canonical(url).hasPrefix(trashRoot + "/") else {
            throw SafetyViolation.permanentDeletionOutsideTrash(url.path)
        }
    }

    /// Inside /Applications only a whole `X.app` (or `Utilities/X.app`) may go, never files or nested bundles.
    private func isApplicationBundle(_ path: String) -> Bool {
        guard path.hasSuffix(".app") else { return false }
        return applicationRoots.contains { root in
            guard path.hasPrefix(root + "/") else { return false }
            let components = path.dropFirst(root.count + 1).split(separator: "/")
            return components.count == 1 || (components.count == 2 && components[0] == "utilities")
        }
    }

    /// Lowercased absolute path with `..` removed and symlinks in the parent resolved,
    /// so `~/link-to-Keychains/x` cannot slip past the checks.
    static func canonical(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        guard standardized.path != "/" else { return "/" }
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
        var path = parent.appendingPathComponent(standardized.lastPathComponent).path
        if path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path.lowercased()
    }

    private static func join(_ root: String, _ relative: String) -> String {
        relative.isEmpty ? root : root + "/" + relative
    }
}
