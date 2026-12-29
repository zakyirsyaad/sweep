import Foundation

/// Another installed app, so its files are never mistaken for leftovers.
public struct OtherApp: Sendable, Hashable {
    public let bundleID: String
    public let name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// Finds support files an app leaves in ~/Library. A wrong match deletes another
/// app's data, which is worse than a missed leftover, so:
/// - exact bundle-ID matches are preselected;
/// - helper-style matches (`<id>.helper.plist`) are listed but not preselected;
/// - anything that also belongs to another installed app is dropped, which is everything
///   when a second copy of the same app is installed;
/// - locations the safety policy protects, such as browser profiles, are never offered.
public struct LeftoverFinder: Sendable {
    let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// Names shorter than this, or in the generic list, are never matched by name.
    static let minimumNameMatchLength = 4
    static let genericNames: Set<String> = [
        "google", "microsoft", "adobe", "apple", "default", "data", "cache", "caches", "logs", "app",
    ]

    /// Folders where an app's files are named exactly after its bundle ID.
    static let bundleIDFolders = [
        "Library/Application Support", "Library/Caches", "Library/Containers",
        "Library/Logs", "Library/HTTPStorages", "Library/WebKit", "Library/Application Scripts",
    ]
    /// Folders where vendors often use the app's display name instead.
    static let nameFolders = ["Library/Application Support", "Library/Caches", "Library/Logs"]

    static let teamIDLength = 10

    public func leftovers(bundleID: String, appName: String, otherApps: [OtherApp] = []) -> [CleanupItem] {
        let id = bundleID.lowercased()
        let otherIDs = Set(otherApps.map { $0.bundleID.lowercased() })
        guard !otherIDs.contains(id) else { return [] }
        var exact = Set<URL>()
        var related = Set<URL>()

        for folder in Self.bundleIDFolders {
            exact.formUnion(children(of: folder) { $0 == id })
        }
        let nameIsShared = otherApps.contains { $0.name.caseInsensitiveCompare(appName) == .orderedSame }
        if Self.isMatchableName(appName) && !nameIsShared {
            let name = appName.lowercased()
            for folder in Self.nameFolders {
                exact.formUnion(children(of: folder) { $0 == name })
            }
        }
        exact.formUnion(children(of: "Library/Preferences") { $0 == id + ".plist" })
        exact.formUnion(children(of: "Library/Preferences/ByHost") { Self.isByHostFile($0, bundleID: id) })
        exact.formUnion(children(of: "Library/Saved Application State") { $0 == id + ".savedstate" })
        exact.formUnion(children(of: "Library/Cookies") { $0 == id + ".binarycookies" })
        exact.formUnion(children(of: "Library/LaunchAgents") { $0 == id + ".plist" })
        exact.formUnion(children(of: "Library/Group Containers") { Self.isTeamGroupContainer($0, bundleID: id) })

        for folder in ["Library/Preferences", "Library/LaunchAgents"] {
            related.formUnion(children(of: folder) { name in
                Self.isHelperPlist(name, bundleID: id) && !Self.belongsToOther(name, otherIDs: otherIDs, ownID: id)
            })
        }

        let exactItems = exact.map { CleanupItem(url: $0, size: SizeCalculator.allocatedSize(of: $0)) }
        let relatedItems = related.subtracting(exact).map {
            CleanupItem(url: $0, size: SizeCalculator.allocatedSize(of: $0), isSelectedByDefault: false)
        }
        let policy = SafetyPolicy(home: home, applicationFolders: [])
        return (exactItems + relatedItems)
            .filter { (try? policy.validate($0.url)) != nil }
            .sorted { $0.size > $1.size }
    }

    static func isMatchableName(_ name: String) -> Bool {
        name.count >= minimumNameMatchLength && !genericNames.contains(name.lowercased())
    }

    /// `com.vendor.app.helper.plist`, but not `com.vendor.app.plist` (exact) or `com.vendor.application.plist`.
    static func isHelperPlist(_ lowercasedName: String, bundleID: String) -> Bool {
        lowercasedName.hasPrefix(bundleID + ".") && lowercasedName.hasSuffix(".plist") && lowercasedName != bundleID + ".plist"
    }

    /// ByHost preferences are `<bundle id>.<hardware UUID>.plist`.
    static func isByHostFile(_ lowercasedName: String, bundleID: String) -> Bool {
        let prefix = bundleID + ".", suffix = ".plist"
        guard lowercasedName.hasPrefix(prefix), lowercasedName.hasSuffix(suffix) else { return false }
        let middle = lowercasedName.dropFirst(prefix.count).dropLast(suffix.count)
        return UUID(uuidString: String(middle)) != nil
    }

    /// Group containers are `<10-character team ID>.<bundle id>`.
    static func isTeamGroupContainer(_ lowercasedName: String, bundleID: String) -> Bool {
        let teamID = lowercasedName.prefix(teamIDLength)
        guard teamID.count == teamIDLength, teamID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return false
        }
        return lowercasedName.dropFirst(teamIDLength) == "." + bundleID
    }

    /// True when a longer installed bundle ID (a sibling like `<id>.ce`) owns this file.
    static func belongsToOther(_ lowercasedName: String, otherIDs: Set<String>, ownID: String) -> Bool {
        otherIDs.contains { other in
            other != ownID && other.count > ownID.count
                && (lowercasedName == other + ".plist" || lowercasedName.hasPrefix(other + "."))
        }
    }

    /// Calls `matches` with the lowercased file name; APFS volumes are case-insensitive by default.
    private func children(of folder: String, where matches: (String) -> Bool) -> [URL] {
        DirectoryListing.children(of: home.appendingPathComponent(folder)).urls
            .filter { matches($0.lastPathComponent.lowercased()) }
    }
}

/// Removes an app and, only if that worked, stops its agents and removes its leftovers.
/// Doing either for an app that is still installed would break it.
public struct Uninstaller: Sendable {
    let remover: Remover
    let unload: AgentUnloader

    public init(remover: Remover = Remover(), unload: @escaping AgentUnloader = LaunchItemRemover.unload) {
        self.remover = remover
        self.unload = unload
    }

    public func uninstall(app: CleanupItem, leftovers: [CleanupItem]) async -> RemovalReport {
        let appReport = remover.remove([app], disposal: .moveToTrash)
        guard appReport.failures.isEmpty else { return appReport }
        return appReport.merged(with: await remover.removeStoppingAgents(leftovers, disposal: .moveToTrash, unload: unload))
    }
}
