import Foundation

public enum SafetyViolation: Error, Equatable, CustomStringConvertible {
    case outsideAllowedRoots(String)
    case protectedLocation(String)
    case permanentDeletionOutsideTrash(String)
    /// Part of the folder could not be read, so it may hold a protected library.
    case uncheckedContents(String)

    public var description: String {
        switch self {
        case .outsideAllowedRoots(let path): return "\(path) is outside the folders Sweep is allowed to clean."
        case .protectedLocation(let path): return "\(path) is a protected location."
        case .permanentDeletionOutsideTrash(let path): return "\(path) is not in the Trash, so it can only be moved there."
        case .uncheckedContents(let path): return "\(path) holds folders Sweep may not read, so it cannot tell whether they are safe to remove."
        }
    }
}

/// The last check before anything is removed. Scanners decide what to suggest;
/// this decides what may be touched at all, so a scanner bug or a stray Space Lens
/// selection cannot reach credentials, browser profiles, personal databases, photo
/// libraries or iCloud Drive. Ordinary documents can be selected in Large Files,
/// Duplicates and Space Lens; those only ever go to the Trash.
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
    let forbiddenSubtrees: [ForbiddenSubtree]

    struct ForbiddenSubtree: Sendable {
        let url: URL
        let canonicalPath: String
    }

    static let protectedUnderHome = [
        "", "Library", "Library/Caches", "Library/Logs", "Library/Application Support",
        "Library/Preferences", "Library/Containers", "Library/Group Containers",
        "Library/LaunchAgents", "Library/Developer", "Library/Developer/Xcode",
        "Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/Archives",
        "Library/Developer/CoreSimulator", "Documents", "Desktop", "Downloads",
        "Pictures", "Movies", "Music", "Applications", ".Trash", "Public",
        "Library/Cookies",
    ]

    /// Never touched, at any depth: credentials, personal databases and synced storage.
    static let forbiddenUnderHome = [
        "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage",
        "Library/Mail", "Library/Messages", "Library/Photos", "Library/Safari",
        "Library/Calendars", "Library/Accounts", "Library/Cookies/Cookies.binarycookies",
        "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
        "Library/Containers/com.apple.Safari", "Library/Containers/com.apple.Notes",
        "Library/Group Containers/group.com.apple.notes", "Library/Group Containers/group.com.apple.reminders",
    ] + browserProfiles + credentialFiles

    /// Saved passwords, cookies, history and bookmarks. Browser caches live in Library/Caches and stay removable.
    static let browserProfiles = [
        "Google/Chrome", "Google/Chrome Beta", "Google/Chrome Dev", "Google/Chrome Canary", "Chromium",
        "Firefox", "BraveSoftware", "Microsoft Edge", "Arc", "Vivaldi", "com.operasoftware.Opera",
    ].map { "Library/Application Support/" + $0 }

    static let credentialFiles = [
        "Library/Thunderbird", "Library/Application Support/Signal", "Library/Application Support/1Password",
        "Library/Application Support/Bitwarden", "Library/Application Support/KeePassXC",
        ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".config", ".password-store",
        ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".gitconfig",
        ".zshrc", ".zshenv", ".zprofile", ".zlogin", ".bashrc", ".bash_profile", ".profile",
    ]

    /// Package types that hold a whole personal library. Never moved to the Trash, whole or in part.
    /// One the user put in the Trash can be emptied from there.
    static let personalLibraryEndings = [
        ".photoslibrary", ".aplibrary", ".musiclibrary", ".tvlibrary", ".imovielibrary", ".fcpbundle",
        "photo booth library",
    ]

    public init(home: URL, applicationFolders: [URL], extraRoots: [URL] = []) {
        let resolvedHome = Self.canonical(home)
        homeRoot = resolvedHome
        trashRoot = resolvedHome + "/.trash"
        applicationRoots = applicationFolders.map(Self.canonical)
        self.extraRoots = extraRoots.map(Self.canonical)
        // Both forms: ~/.ssh may be a link into a dotfiles folder, and the real files need the same protection.
        protectedExact = Set(Self.protectedUnderHome.flatMap { relative in
            [Self.join(resolvedHome, relative.lowercased()), Self.resolved(home.appendingPathComponent(relative))]
        })
            .union(applicationRoots)
            .union(self.extraRoots)
        forbiddenSubtrees = Self.forbiddenUnderHome.flatMap { relative in
            let url = home.appendingPathComponent(relative)
            return Set([Self.join(resolvedHome, relative.lowercased()), Self.resolved(url)])
                .map { ForbiddenSubtree(url: url, canonicalPath: $0) }
        }
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> SafetyPolicy {
        // /Users/Shared is writable by every user, which makes it a common malware drop location.
        SafetyPolicy(home: home, applicationFolders: [
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Applications"),
        ], extraRoots: [URL(fileURLWithPath: "/Users/Shared")])
    }

    public func validate(_ url: URL) throws {
        try validateLocation(url)
        guard !Self.isInsidePersonalLibrary(Self.canonical(url)) else {
            throw SafetyViolation.protectedLocation(url.path)
        }
        // Libraries are not kept in apps, and malware could use an unreadable folder to block its own removal.
        if !AppBundle.isBundleName(url.lastPathComponent) { try Self.checkForPersonalLibraries(in: url) }
    }

    private func validateLocation(_ url: URL) throws {
        let path = Self.canonical(url)

        if protectedExact.contains(where: { $0 == path || PathContainment.isInside($0, folder: path) }) {
            throw SafetyViolation.protectedLocation(url.path)
        }
        if forbiddenSubtrees.contains(where: { $0.isTouched(byRemoving: path) }) {
            throw SafetyViolation.protectedLocation(url.path)
        }
        if isApplicationBundle(path) { return }
        if PathContainment.isInside(path, folder: homeRoot) { return }
        if extraRoots.contains(where: { PathContainment.isInside(path, folder: $0) }) { return }
        throw SafetyViolation.outsideAllowedRoots(url.path)
    }

    /// Permanent deletion is only for items already inside the user's Trash. Personal libraries there are
    /// allowed, alone or in a folder: the user put them there, and the Trash is never preselected.
    public func validatePermanentDeletion(_ url: URL) throws {
        try validateLocation(url)
        guard PathContainment.isInside(Self.canonical(url), folder: trashRoot) else {
            throw SafetyViolation.permanentDeletionOutsideTrash(url.path)
        }
    }

    private static func isInsidePersonalLibrary(_ path: String) -> Bool {
        PathContainment.components(of: path).contains(where: isPersonalLibraryName)
    }

    private static func isPersonalLibraryName(_ name: String) -> Bool {
        personalLibraryEndings.contains { name.lowercased().hasSuffix($0) }
    }

    /// Looks through a folder for a personal library, so removing a parent folder cannot take one along.
    private static func checkForPersonalLibraries(in url: URL) throws {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return }
        let log = AccessLog()
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [], options: [], errorHandler: log.record) else {
            throw SafetyViolation.uncheckedContents(url.path)
        }
        var visited = 0
        while let child = enumerator.nextObject() as? URL {
            visited += 1
            if visited % FolderAccess.cancellationCheckInterval == 0, Task.isCancelled {
                throw SafetyViolation.uncheckedContents(url.path)
            }
            if isPersonalLibraryName(child.lastPathComponent) { throw SafetyViolation.protectedLocation(child.path) }
        }
        if !log.unreadable.isEmpty { throw SafetyViolation.uncheckedContents(url.path) }
    }

    /// Inside /Applications only a whole app may go, directly there or in a vendor folder.
    /// Never loose files, folders or bundles nested inside another app.
    private func isApplicationBundle(_ path: String) -> Bool {
        guard path.hasSuffix(".app") else { return false }
        return applicationRoots.contains { root in
            guard PathContainment.isInside(path, folder: root) else { return false }
            let components = PathContainment.components(of: path)
                .dropFirst(PathContainment.components(of: root).count)
            return !components.dropLast().contains { $0.hasSuffix(".app") }
        }
    }

    func isUserLaunchAgent(_ url: URL) -> Bool {
        let path = Self.canonical(url)
        return path.hasSuffix(".plist") && (path as NSString).deletingLastPathComponent == homeRoot + "/library/launchagents"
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

    /// Like `canonical`, but follows the last component too.
    private static func resolved(_ url: URL) -> String {
        canonical(url.standardizedFileURL.resolvingSymlinksInPath())
    }

    private static func join(_ root: String, _ relative: String) -> String {
        relative.isEmpty ? root : root + "/" + relative
    }
}

private extension SafetyPolicy.ForbiddenSubtree {
    /// True for the location itself, anything in it, and any folder that currently holds it.
    func isTouched(byRemoving path: String) -> Bool {
        if path == canonicalPath || PathContainment.isInside(path, folder: canonicalPath) { return true }
        return PathContainment.isInside(canonicalPath, folder: path) && FileManager.default.fileExists(atPath: url.path)
    }
}
