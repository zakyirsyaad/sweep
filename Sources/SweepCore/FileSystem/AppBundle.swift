import Foundation

public enum AppBundle {
    /// How many plain folders deep to look for apps, enough for `/Applications/Vendor/Suite/Tool.app`.
    static let maximumFolderDepth = 2

    /// The outermost `.app` bundle containing `url` (or `url` itself when it is one), nil outside any bundle.
    static func outermost(containing url: URL) -> URL? {
        let components = url.standardizedFileURL.pathComponents
        guard let index = components.indices.first(where: { index in
            isBundleName(components[index]) && isBundle(components[...index])
        }) else { return nil }
        // Without `isDirectory` the URL depends on whether the app still exists, so it would
        // no longer equal itself once the app is in the Trash.
        return URL(fileURLWithPath: NSString.path(withComponents: Array(components[...index])), isDirectory: true)
    }

    /// What to remove for a detection. Deleting one file inside an app breaks the app and leaves
    /// the rest of it behind, so anything inside a bundle maps to the whole bundle.
    public static func removalTarget(for url: URL) -> URL {
        outermost(containing: url) ?? url
    }

    /// Every app in `folder` and its subfolders, without looking inside the apps themselves.
    static func bundles(in folder: URL, depth: Int = maximumFolderDepth) -> [URL] {
        DirectoryListing.children(of: folder).urls.flatMap { url -> [URL] in
            if isBundleName(url.lastPathComponent) { return [url] }
            guard depth > 0,
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                  values.isDirectory == true, values.isSymbolicLink != true, values.isPackage != true else { return [] }
            return bundles(in: url, depth: depth - 1)
        }
    }

    /// Some data folders are named after a bundle ID that ends in `.app`. A real app has
    /// `Contents`, or `Wrapper` when it is an iPhone app on an Apple silicon Mac.
    private static func isBundle(_ components: ArraySlice<String>) -> Bool {
        ["Contents", "Wrapper"].contains { marker in
            FileManager.default.fileExists(atPath: NSString.path(withComponents: components + [marker]))
        }
    }

    static func isBundleName(_ name: String) -> Bool { name.lowercased().hasSuffix(".app") }
}
