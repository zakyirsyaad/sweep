import Foundation
import Observation
import SweepCore

@MainActor
@Observable
final class LaunchItemsModel {
    enum State { case idle, loading, loaded }

    private(set) var state: State = .idle
    private(set) var items: [LaunchItem] = []
    private(set) var lastFailure: String?
    private(set) var removingID: URL?

    var brokenCount: Int { items.filter(\.isBroken).count }

    func items(in scope: LaunchItem.Scope) -> [LaunchItem] { items.filter { $0.scope == scope } }

    func load() async {
        state = .loading
        items = await Task.detached { LaunchItemScanner.standard().scan() }.value
        state = .loaded
    }

    func remove(_ item: LaunchItem) async {
        removingID = item.id
        lastFailure = nil
        let report = await LaunchItemRemover.remove(item)
        removingID = nil
        lastFailure = report.failures.first.map { "\($0.url.lastPathComponent): \($0.reason)" }
        await load()
    }
}

@MainActor
@Observable
final class MaintenanceModel {
    enum TaskStatus: Equatable {
        case idle, running, succeeded, failed(String)
    }

    private(set) var statuses: [String: TaskStatus] = [:]

    func status(of task: MaintenanceTask) -> TaskStatus { statuses[task.id] ?? .idle }

    var isAnyRunning: Bool { statuses.values.contains(.running) }

    func run(_ task: MaintenanceTask) async {
        statuses[task.id] = .running
        do {
            try await MaintenanceRunner.run(task)
            statuses[task.id] = .succeeded
        } catch let error as MaintenanceError {
            statuses[task.id] = error == .cancelledByUser ? .idle : .failed(error.description)
        } catch {
            statuses[task.id] = .failed(error.localizedDescription)
        }
    }
}

@MainActor
@Observable
final class SpaceLensModel {
    enum State { case idle, measuring, ready, removing }

    private(set) var path: [URL] = []
    private(set) var listing: DirectoryListingResult?
    /// The path `listing` was measured for. Cancelling a drill-down returns here,
    /// so the breadcrumb never names a folder other than the one listed.
    private var listedPath: [URL] = []
    private(set) var state: State = .idle
    private(set) var lastReport: RemovalReport?
    var selection: Set<URL> = []
    private var measureTask: Task<Void, Never>?

    var current: URL? { path.last }
    var selectedNodes: [SpaceNode] { listing?.nodes.filter { selection.contains($0.url) } ?? [] }
    var selectedSize: Int64 { selectedNodes.reduce(0) { $0 + $1.size } }

    func open(_ folder: URL) {
        path = [folder]
        measure()
    }

    func drill(into node: SpaceNode) {
        guard node.isDirectory else { return }
        path.append(node.url)
        measure()
    }

    func goUp(to index: Int) {
        guard path.indices.contains(index), index < path.count - 1 else { return }
        path = Array(path.prefix(index + 1))
        measure()
    }

    func cancel() {
        measureTask?.cancel()
        guard listing != nil else { return close() }
        path = listedPath
        state = .ready
    }

    func close() {
        measureTask?.cancel()
        path = []
        listedPath = []
        listing = nil
        selection = []
        state = .idle
    }

    private func measure() {
        guard let folder = current else { return }
        measureTask?.cancel()
        state = .measuring
        selection = []
        lastReport = nil
        measureTask = Task {
            let result = await SpaceLens.children(of: folder)
            guard !Task.isCancelled else { return }
            listing = result
            listedPath = path
            state = .ready
        }
    }

    func removeSelected() async {
        let items = selectedNodes.map { CleanupItem(url: $0.url, size: $0.size) }
        state = .removing
        lastReport = await Task.detached { Remover().remove(items, disposal: .moveToTrash) }.value
        let report = lastReport
        measure()
        lastReport = report
    }
}
