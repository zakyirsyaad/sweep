import AppKit
import Observation
import SweepCore

@MainActor
@Observable
final class UninstallerModel {
    enum ListState { case idle, loading, loaded, failed(String) }
    enum DetailState { case none, loading, ready, removing, finished(RemovalReport), blocked(String) }

    private(set) var listState: ListState = .idle
    private(set) var apps: [InstalledApp] = []
    var search = ""
    var selectedAppID: URL? {
        didSet { if selectedAppID != oldValue { loadLeftovers() } }
    }

    private(set) var detailState: DetailState = .none
    private(set) var leftovers: [CleanupItem] = []
    var leftoverSelection: Set<URL> = []
    private var leftoverTask: Task<Void, Never>?

    var filteredApps: [InstalledApp] {
        guard !search.isEmpty else { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.bundleID.localizedCaseInsensitiveContains(search) }
    }

    var selectedApp: InstalledApp? { apps.first { $0.url == selectedAppID } }

    /// Another installed copy still uses the same support files, so none are offered.
    var selectedAppHasOtherCopy: Bool { selectedApp.map(hasOtherCopy) ?? false }

    func hasOtherCopy(_ app: InstalledApp) -> Bool {
        apps.contains { $0.url != app.url && $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame }
    }

    /// Two rows would look the same without their location.
    func needsLocation(_ app: InstalledApp) -> Bool {
        hasOtherCopy(app) || apps.contains { $0.url != app.url && $0.name == app.name }
    }

    var removalSize: Int64 {
        (selectedApp?.size ?? 0) + leftovers.filter { leftoverSelection.contains($0.url) }.reduce(0) { $0 + $1.size }
    }

    func loadApps() async {
        // Only show the full-screen loader the first time; a reload after uninstalling keeps the list visible.
        if apps.isEmpty { listState = .loading }
        apps = await Task.detached { AppCatalog.standard().installedApps() }.value
        listState = .loaded
        if let selectedAppID, !apps.contains(where: { $0.url == selectedAppID }) { self.selectedAppID = nil }
    }

    private func loadLeftovers() {
        leftoverTask?.cancel()
        guard let app = selectedApp else {
            detailState = .none
            return
        }
        detailState = .loading
        leftovers = []
        let otherApps = apps.filter { $0.url != app.url }.map { OtherApp(bundleID: $0.bundleID, name: $0.name) }
        leftoverTask = Task {
            let found = await Task.detached {
                LeftoverFinder().leftovers(bundleID: app.bundleID, appName: app.name, otherApps: otherApps)
            }.value
            guard !Task.isCancelled else { return }
            leftovers = found
            leftoverSelection = Set(found.filter(\.isSelectedByDefault).map(\.url))
            detailState = .ready
        }
    }

    func uninstallSelected() async {
        guard let app = selectedApp else { return }
        let chosen = leftovers.filter { leftoverSelection.contains($0.url) }
        if let running = runningCopy(of: app, includingOthers: !chosen.isEmpty) {
            let location = running.path == app.url.path ? "" : " from \(SystemLinks.abbreviated(running))"
            detailState = .blocked("\(app.name) is running\(location). Quit it, then try again.")
            return
        }
        detailState = .removing
        let appItem = CleanupItem(url: app.url, size: app.size)
        let report = await Task.detached { await Uninstaller().uninstall(app: appItem, leftovers: chosen) }.value
        // Reloading can clear the selection, which resets the detail; set the result afterwards so it stays visible.
        await loadApps()
        detailState = .finished(report)
    }

    /// A copy running from another folder, such as a disk image, uses the same support files.
    /// It only matters when those are about to be removed.
    private func runningCopy(of app: InstalledApp, includingOthers: Bool) -> URL? {
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
            .map { $0.bundleURL ?? app.url }
            .first { includingOthers || $0.resolvingSymlinksInPath().path == app.url.resolvingSymlinksInPath().path }
    }

    func dismissResult() {
        if case .finished = detailState { selectedAppID = nil }
        detailState = selectedApp == nil ? .none : .ready
    }
}
