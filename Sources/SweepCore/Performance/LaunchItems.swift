import Foundation

public struct LaunchItem: Identifiable, Hashable, Sendable {
    public enum Scope: String, Sendable, CaseIterable {
        case userAgent = "Your Launch Agents"
        case systemAgent = "Launch Agents for All Users"
        case systemDaemon = "System Launch Daemons"
        /// Registered by an app from inside its own bundle, so it goes away with the app.
        case embedded = "Items Inside Apps"

        /// Only the user's own agents can be removed without administrator rights.
        public var isRemovable: Bool { self == .userAgent }
    }

    public var id: URL { plistURL }
    public let plistURL: URL
    public let label: String
    public let program: String?
    /// What follows the program on its command line.
    public let arguments: [String]
    public let scope: Scope
    public let isDisabled: Bool
    public let runsAtLoad: Bool

    /// The agent points at an executable that no longer exists, usually after an app was deleted by hand.
    /// Computed once when the plist is read, not on every sort comparison.
    public let isBroken: Bool
    /// The plist could not be read, so nothing about its program is known.
    public let isUnreadable: Bool

    static func programIsMissing(_ program: String?) -> Bool {
        guard let program, program.hasPrefix("/") else { return false }
        return !FileManager.default.fileExists(atPath: program)
    }
}

public struct LaunchItemScanner: Sendable {
    let folders: [(URL, LaunchItem.Scope)]
    /// Folders whose apps are searched for items they carry inside their bundles.
    let appFolders: [URL]

    public init(folders: [(URL, LaunchItem.Scope)], appFolders: [URL] = []) {
        self.folders = folders
        self.appFolders = appFolders
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> LaunchItemScanner {
        LaunchItemScanner(folders: [
            (home.appendingPathComponent("Library/LaunchAgents"), .userAgent),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), .systemAgent),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), .systemDaemon),
        ], appFolders: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")])
    }

    public func scan() -> [LaunchItem] {
        let installed = folders.flatMap { folder, scope in
            Self.plists(in: folder).map { Self.parse($0, scope: scope) }
        }
        let embedded = appFolders.flatMap { AppBundle.bundles(in: $0) }.flatMap(Self.embeddedItems)
        return (installed + embedded).sorted { ($0.isBroken ? 0 : 1, $0.label) < ($1.isBroken ? 0 : 1, $1.label) }
    }

    private static func plists(in folder: URL) -> [URL] {
        DirectoryListing.children(of: folder).urls.filter { $0.pathExtension == "plist" }
    }

    /// Agents, daemons and login items that an app ships in `Contents/Library`.
    static func embeddedItems(in app: URL) -> [LaunchItem] {
        let library = app.appendingPathComponent("Contents/Library")
        let jobs = ["LaunchAgents", "LaunchDaemons"]
            .flatMap { plists(in: library.appendingPathComponent($0)) }
            .map { parse($0, scope: .embedded, bundle: app) }
        let loginItems = DirectoryListing.children(of: library.appendingPathComponent("LoginItems")).urls
            .filter { AppBundle.isBundleName($0.lastPathComponent) }
            .map(loginItem)
        return jobs + loginItems
    }

    private static func loginItem(_ url: URL) -> LaunchItem {
        let bundle = Bundle(url: url)
        let program = bundle?.executableURL?.path
        return LaunchItem(plistURL: url, label: bundle?.bundleIdentifier ?? url.deletingPathExtension().lastPathComponent,
                          program: program, arguments: [], scope: .embedded, isDisabled: false, runsAtLoad: true,
                          isBroken: LaunchItem.programIsMissing(program), isUnreadable: bundle == nil)
    }

    /// `BundleProgram` is relative to the app that ships the plist.
    static func parse(_ url: URL, scope: LaunchItem.Scope, bundle: URL? = nil) -> LaunchItem {
        let contents = (try? Data(contentsOf: url))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
        let plist = contents ?? [:]
        let arguments = plist["ProgramArguments"] as? [String] ?? []
        let bundled = (plist["BundleProgram"] as? String).flatMap { bundle?.appendingPathComponent($0).path }
        let program = bundled ?? plist["Program"] as? String ?? arguments.first
        return LaunchItem(
            plistURL: url,
            label: plist["Label"] as? String ?? url.deletingPathExtension().lastPathComponent,
            program: program,
            arguments: Array(arguments.dropFirst()),
            scope: scope,
            isDisabled: plist["Disabled"] as? Bool ?? false,
            runsAtLoad: plist["RunAtLoad"] as? Bool ?? false,
            isBroken: LaunchItem.programIsMissing(program),
            isUnreadable: contents == nil)
    }
}

/// Returns whether a running agent was stopped.
public typealias AgentUnloader = @Sendable (URL) async -> Bool

extension Remover {
    /// `remove`, but first stops any of the user's launch agents among the items. Trashing only the
    /// plist would leave the program running until the next login. Items the policy refuses are not stopped.
    public func removeStoppingAgents(_ items: [CleanupItem], disposal: Disposal,
                                     unload: AgentUnloader = LaunchItemRemover.unload) async -> RemovalReport {
        var stopped = Set<URL>()
        if disposal == .moveToTrash {
            for item in items where policy.isUserLaunchAgent(item.url) && (try? policy.validate(item.url)) != nil {
                // Before trashing, because launchctl needs the file to find the agent.
                if await unload(item.url) { stopped.insert(item.url) }
            }
        }
        let report = remove(items, disposal: disposal)
        let failures = report.failures.map { failure in
            guard stopped.contains(failure.url), !FolderAccess.isGone(failure.url) else { return failure }
            return RemovalFailure(url: failure.url, reason: failure.reason
                + " The agent was stopped, but it can start again at your next login.")
        }
        return RemovalReport(freedBytes: report.freedBytes, trashedBytes: report.trashedBytes,
                             removedCount: report.removedCount, failures: failures)
    }
}

public enum LaunchItemRemover {
    /// Unloads the agent from the user's launchd domain, then moves its plist to the Trash.
    public static func remove(_ item: LaunchItem, remover: Remover = Remover()) async -> RemovalReport {
        guard item.scope.isRemovable else {
            return failure(item.plistURL, "System-wide items need administrator rights to remove.")
        }
        let size = SizeCalculator.allocatedSize(of: item.plistURL)
        return await remover.removeStoppingAgents([CleanupItem(url: item.plistURL, size: size)], disposal: .moveToTrash)
    }

    /// Stops a user agent so it does not keep running from a plist that is about to be trashed.
    /// Fails harmlessly when the agent is not loaded.
    public static func unload(_ plistURL: URL) async -> Bool {
        let result = try? await ProcessRunner.run(executable: "/bin/launchctl",
                                                  arguments: ["bootout", "gui/\(getuid())", plistURL.path])
        return result?.status == 0
    }

    private static func failure(_ url: URL, _ reason: String) -> RemovalReport {
        RemovalReport(freedBytes: 0, trashedBytes: 0, removedCount: 0,
                      failures: [RemovalFailure(url: url, reason: reason)])
    }
}
