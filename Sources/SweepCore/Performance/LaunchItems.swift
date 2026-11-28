import Foundation

public struct LaunchItem: Identifiable, Hashable, Sendable {
    public enum Scope: String, Sendable, CaseIterable {
        case userAgent = "Your Launch Agents"
        case systemAgent = "Launch Agents for All Users"
        case systemDaemon = "System Launch Daemons"

        /// Only the user's own agents can be removed without administrator rights.
        public var isRemovable: Bool { self == .userAgent }
    }

    public var id: URL { plistURL }
    public let plistURL: URL
    public let label: String
    public let program: String?
    public let scope: Scope
    public let isDisabled: Bool
    public let runsAtLoad: Bool

    /// The agent points at an executable that no longer exists, usually after an app was deleted by hand.
    /// Computed once when the plist is read, not on every sort comparison.
    public let isBroken: Bool

    static func programIsMissing(_ program: String?) -> Bool {
        guard let program, program.hasPrefix("/") else { return false }
        return !FileManager.default.fileExists(atPath: program)
    }
}

public struct LaunchItemScanner: Sendable {
    let folders: [(URL, LaunchItem.Scope)]

    public init(folders: [(URL, LaunchItem.Scope)]) {
        self.folders = folders
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> LaunchItemScanner {
        LaunchItemScanner(folders: [
            (home.appendingPathComponent("Library/LaunchAgents"), .userAgent),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), .systemAgent),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), .systemDaemon),
        ])
    }

    public func scan() -> [LaunchItem] {
        folders.flatMap { folder, scope in
            DirectoryListing.children(of: folder).urls
                .filter { $0.pathExtension == "plist" }
                .compactMap { Self.parse($0, scope: scope) }
        }
        .sorted { ($0.isBroken ? 0 : 1, $0.label) < ($1.isBroken ? 0 : 1, $1.label) }
    }

    static func parse(_ url: URL, scope: LaunchItem.Scope) -> LaunchItem? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let arguments = plist["ProgramArguments"] as? [String]
        let program = plist["Program"] as? String ?? arguments?.first
        return LaunchItem(
            plistURL: url,
            label: plist["Label"] as? String ?? url.deletingPathExtension().lastPathComponent,
            program: program,
            scope: scope,
            isDisabled: plist["Disabled"] as? Bool ?? false,
            runsAtLoad: plist["RunAtLoad"] as? Bool ?? false,
            isBroken: LaunchItem.programIsMissing(program))
    }
}

public enum LaunchItemRemover {
    /// Checks the policy, unloads the agent from the user's launchd domain, then moves its plist to the Trash.
    public static func remove(_ item: LaunchItem, remover: Remover = Remover()) async -> RemovalReport {
        guard item.scope.isRemovable else {
            return failure(item.plistURL, "System-wide items need administrator rights to remove.")
        }
        do {
            try remover.policy.validate(item.plistURL)
        } catch {
            return failure(item.plistURL, String(describing: error))
        }
        await unload(item.plistURL)
        let size = SizeCalculator.allocatedSize(of: item.plistURL)
        return remover.remove([CleanupItem(url: item.plistURL, size: size)], disposal: .moveToTrash)
    }

    /// Stops a user agent so it does not keep running from a plist that is about to be trashed.
    /// Fails harmlessly when the agent is not loaded.
    public static func unload(_ plistURL: URL) async {
        _ = try? await ProcessRunner.run(executable: "/bin/launchctl",
                                         arguments: ["bootout", "gui/\(getuid())", plistURL.path])
    }

    private static func failure(_ url: URL, _ reason: String) -> RemovalReport {
        RemovalReport(freedBytes: 0, trashedBytes: 0, removedCount: 0,
                      failures: [RemovalFailure(url: url, reason: reason)])
    }
}
