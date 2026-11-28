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
        if !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty {
            detailState = .blocked("\(app.name) is running. Quit it, then try again.")
            return
        }
        detailState = .removing
        let chosen = leftovers.filter { leftoverSelection.contains($0.url) }
        for agent in chosen where agent.url.deletingLastPathComponent().lastPathComponent == "LaunchAgents" {
            await LaunchItemRemover.unload(agent.url)
        }
        let appItem = CleanupItem(url: app.url, size: app.size)
        let report = await Task.detached { Uninstaller().uninstall(app: appItem, leftovers: chosen) }.value
        // Reloading can clear the selection, which resets the detail; set the result afterwards so it stays visible.
        await loadApps()
        detailState = .finished(report)
    }

    func dismissResult() {
        if case .finished = detailState { selectedAppID = nil }
        detailState = selectedApp == nil ? .none : .ready
    }
}
