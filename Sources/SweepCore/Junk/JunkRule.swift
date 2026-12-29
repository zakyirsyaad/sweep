import Foundation

/// Facts about the machine that scanners need. Injected so tests can point at a temp folder.
public struct ScanEnvironment: Sendable {
    public let home: URL
    public let runningApps: RunningApps

    public init(home: URL, runningBundleIDs: Set<String> = [], runningAppNames: Set<String> = []) {
        self.home = home
        runningApps = RunningApps(bundleIDs: runningBundleIDs, names: runningAppNames)
    }
}

/// A declarative description of one junk category: where to look and what to skip.
public struct JunkRule: Sendable, Identifiable {
    public enum Source: Sendable {
        /// Every direct child of these folders (relative to home) is one item.
        case childrenOf([String])
        /// Each of these paths (relative to home), if it exists, is one item.
        case paths([String])
    }

    public let id: String
    public let title: String
    public let detail: String
    public let selectedByDefault: Bool
    public let disposal: Disposal
    public let source: Source
    public let excludedNames: Set<String>
    /// Skip children that belong to a running app, so live caches are left alone.
    public let skipsRunningApps: Bool

    public init(id: String, title: String, detail: String, selectedByDefault: Bool = true,
                disposal: Disposal = .moveToTrash, source: Source,
                excludedNames: Set<String> = [], skipsRunningApps: Bool = false) {
        self.id = id
        self.title = title
        self.detail = detail
        self.selectedByDefault = selectedByDefault
        self.disposal = disposal
        self.source = source
        self.excludedNames = excludedNames
        self.skipsRunningApps = skipsRunningApps
    }

    struct Candidates {
        let urls: [URL]
        let accessDenied: Bool
    }

    func candidates(in environment: ScanEnvironment) -> Candidates {
        switch source {
        case .childrenOf(let folders):
            var urls: [URL] = []
            var denied = false
            for folder in folders {
                let listing = DirectoryListing.children(of: environment.home.appendingPathComponent(folder))
                urls += listing.urls
                denied = denied || listing.accessDenied
            }
            return Candidates(urls: urls.filter { isIncluded($0, environment: environment) }, accessDenied: denied)
        case .paths(let paths):
            let urls = paths
                .map { environment.home.appendingPathComponent($0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            return Candidates(urls: urls, accessDenied: false)
        }
    }

    private func isIncluded(_ url: URL, environment: ScanEnvironment) -> Bool {
        let name = url.lastPathComponent
        if excludedNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return false }
        return !(skipsRunningApps && environment.runningApps.owns(cacheNamed: name))
    }
}
