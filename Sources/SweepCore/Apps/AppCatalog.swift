import Foundation

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let bundleID: String
    public let version: String?
    public let size: Int64
    public let lastUsed: Date?

    public init(url: URL, name: String, bundleID: String, version: String?, size: Int64, lastUsed: Date?) {
        self.url = url
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.size = size
        self.lastUsed = lastUsed
    }
}

/// Lists third-party apps the user can uninstall. Apple apps are excluded because
/// macOS protects most of them and the rest are part of the system experience.
public struct AppCatalog: Sendable {
    let folders: [URL]

    public init(folders: [URL]) {
        self.folders = folders
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> AppCatalog {
        AppCatalog(folders: [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            home.appendingPathComponent("Applications"),
        ])
    }

    public func installedApps() -> [InstalledApp] {
        let bundles = folders.flatMap { DirectoryListing.children(of: $0).urls }
            .filter { $0.pathExtension == "app" }
        var seen = Set<String>()
        return bundles
            .compactMap(Self.describe)
            .filter { seen.insert($0.bundleID).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func describe(_ url: URL) -> InstalledApp? {
        guard let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.hasPrefix("com.apple.") else { return nil }
        let info = bundle.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let lastUsed = NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date
        return InstalledApp(url: url, name: name, bundleID: bundleID,
                            version: info["CFBundleShortVersionString"] as? String,
                            size: SizeCalculator.allocatedSize(of: url), lastUsed: lastUsed)
    }
}
