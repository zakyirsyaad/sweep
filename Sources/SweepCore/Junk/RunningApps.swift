import Foundation

/// Decides whether a cache folder belongs to a running app. Many apps do not use their
/// bundle ID: Chrome caches in `Google`, Firefox in `Firefox`, helpers in `<id>.helper`.
/// A wrong "yes" only leaves a cache for next time, so the match is generous.
public struct RunningApps: Sendable {
    private let bundleIDs: Set<String>
    private let otherNames: Set<String>

    init(bundleIDs: Set<String>, names: Set<String>) {
        let ids = Set(bundleIDs.map { $0.lowercased() })
        self.bundleIDs = ids
        // `com.google.Chrome` gives "google" and "chrome"; the first part is only a domain suffix.
        let parts = ids.flatMap { $0.split(separator: ".").dropFirst().map(String.init) }
        otherNames = Set(parts).union(names.map { $0.lowercased() })
    }

    func owns(cacheNamed name: String) -> Bool {
        let name = name.lowercased()
        if otherNames.contains(name) || bundleIDs.contains(name) { return true }
        return bundleIDs.contains { name.hasPrefix($0 + ".") }
    }
}
