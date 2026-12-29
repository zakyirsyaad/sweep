import AppKit
import Observation
import SweepCore

enum SessionPhase {
    case idle
    case scanning(String)
    case ready
    case removing
    case finished(RemovalReport)
}

/// Scan, review, remove: the flow shared by System Junk, Large Files and Duplicates.
@MainActor
@Observable
final class CleanupSession {
    typealias Scanner = @Sendable (@escaping @Sendable (String) -> Void) async -> [CleanupGroup]

    private(set) var phase: SessionPhase = .idle
    private(set) var groups: [CleanupGroup] = []
    var selection: Set<URL> = []

    private let scanner: Scanner
    private let initialMessage: String
    private let remover: Remover
    private let unload: AgentUnloader
    private var scanTask: Task<Void, Never>?

    init(initialMessage: String, remover: Remover = Remover(),
         unload: @escaping AgentUnloader = LaunchItemRemover.unload, scanner: @escaping Scanner) {
        self.initialMessage = initialMessage
        self.remover = remover
        self.unload = unload
        self.scanner = scanner
    }

    var allItems: [CleanupItem] { groups.flatMap(\.items) }
    var selectedItems: [CleanupItem] { allItems.filter { selection.contains($0.url) } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
    var hasAccessProblems: Bool { groups.contains(where: \.accessDenied) }
    var isScanning: Bool { if case .scanning = phase { true } else { false } }

    /// Called when a scan starts, and with its results when it finishes. Not called for a cancelled scan's results.
    var onScanStart: (() -> Void)?
    var onScanFinish: (([CleanupGroup]) -> Void)?

    /// Duplicate sets where every copy is selected, so none would be left.
    var setsLosingEveryCopy: Int {
        groups.filter { group in
            group.keptItem != nil && group.items.allSatisfy { selection.contains($0.url) }
        }.count
    }

    /// Size of selected items that will be deleted rather than trashed.
    var permanentSize: Int64 {
        groups.filter { $0.disposal == .deletePermanently }
            .flatMap(\.items).filter { selection.contains($0.url) }
            .reduce(0) { $0 + $1.size }
    }

    func scan() {
        scanTask?.cancel()
        // Old results may describe files that are gone; never fall back to them.
        groups = []
        selection = []
        phase = .scanning(initialMessage)
        onScanStart?()
        let scanner = scanner
        let progress: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor in self?.showProgress(message) }
        }
        scanTask = Task {
            let result = await scanner(progress)
            guard !Task.isCancelled else { return }
            groups = result
            selection = Set(result.flatMap(\.items).filter(\.isSelectedByDefault).map(\.url))
            phase = .ready
            onScanFinish?(result)
        }
    }

    private func showProgress(_ message: String) {
        guard isScanning else { return }
        phase = .scanning(message)
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        phase = groups.isEmpty ? .idle : .ready
    }

    func removeSelected() async {
        let batches = groups.map { group in
            (group: group, items: group.items.filter { selection.contains($0.url) })
        }.filter { !$0.items.isEmpty }
        phase = .removing

        let remover = remover, unload = unload
        let report = await Task.detached {
            var report = RemovalReport.empty
            for (group, chosen) in batches {
                let (items, refused) = DuplicateFinder.removable(chosen, in: group)
                report = report.merged(with: refused)
                    .merged(with: await remover.removeStoppingAgents(items, disposal: group.disposal, unload: unload))
            }
            return report
        }.value

        groups = []
        selection = []
        phase = .finished(report)
    }
}

extension CleanupSession {
    static func junk() -> CleanupSession {
        CleanupSession(initialMessage: "Looking through caches and logs") { progress in
            let (ids, names) = await MainActor.run {
                let running = NSWorkspace.shared.runningApplications
                return (Set(running.compactMap(\.bundleIdentifier)), Set(running.compactMap(\.localizedName)))
            }
            let environment = ScanEnvironment(home: FileManager.default.homeDirectoryForCurrentUser,
                                              runningBundleIDs: ids, runningAppNames: names)
            return await JunkScanner(environment: environment).scan(progress: progress)
        }
    }

    static func largeFiles() -> CleanupSession {
        CleanupSession(initialMessage: "Walking your folders") { _ in
            LargeFileFinder.standard().groups()
        }
    }

    static func duplicates(in folder: URL) -> CleanupSession {
        CleanupSession(initialMessage: "Comparing file contents") { _ in
            DuplicateFinder(roots: [folder]).groups()
        }
    }
}
