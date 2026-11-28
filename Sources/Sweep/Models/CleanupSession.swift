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
    private var scanTask: Task<Void, Never>?

    init(initialMessage: String, scanner: @escaping Scanner) {
        self.initialMessage = initialMessage
        self.scanner = scanner
    }

    var allItems: [CleanupItem] { groups.flatMap(\.items) }
    var selectedItems: [CleanupItem] { allItems.filter { selection.contains($0.url) } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
    var hasAccessProblems: Bool { groups.contains(where: \.accessDenied) }
    var isScanning: Bool { if case .scanning = phase { true } else { false } }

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
        let scanner = scanner
        scanTask = Task {
            let result = await scanner { message in
                Task { @MainActor [weak self] in
                    guard let self, self.isScanning else { return }
                    self.phase = .scanning(message)
                }
            }
            guard !Task.isCancelled else { return }
            groups = result
            selection = Set(result.flatMap(\.items).filter(\.isSelectedByDefault).map(\.url))
            phase = .ready
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        phase = groups.isEmpty ? .idle : .ready
    }

    func removeSelected() async {
        let batches = groups.map { group in
            (group.disposal, group.items.filter { selection.contains($0.url) })
        }.filter { !$0.1.isEmpty }
        phase = .removing

        let report = await Task.detached {
            let remover = Remover()
            return batches.reduce(RemovalReport.empty) { $0.merged(with: remover.remove($1.1, disposal: $1.0)) }
        }.value

        groups = []
        selection = []
        phase = .finished(report)
    }
}

extension CleanupSession {
    static func junk() -> CleanupSession {
        CleanupSession(initialMessage: "Looking through caches and logs") { progress in
            let running = await MainActor.run {
                Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            }
            let environment = ScanEnvironment(home: FileManager.default.homeDirectoryForCurrentUser,
                                              runningBundleIDs: running)
            return await JunkScanner(environment: environment).scan(progress: progress)
        }
    }

    static func largeFiles() -> CleanupSession {
        CleanupSession(initialMessage: "Walking your folders") { _ in
            let items = LargeFileFinder.standard().find()
            guard !items.isEmpty else { return [] }
            return [CleanupGroup(
                id: "large-files", title: "Files Larger Than \(ByteFormat.string(LargeFileFinder.defaultMinimumSize))",
                detail: "Nothing here is selected for you. Check each file before removing it.",
                disposal: .moveToTrash, items: items)]
        }
    }

    static func duplicates(in folder: URL) -> CleanupSession {
        CleanupSession(initialMessage: "Comparing file contents") { _ in
            DuplicateFinder(roots: [folder]).find().map { set in
                CleanupGroup(
                    id: set.id, title: set.files.first?.name ?? "Duplicate",
                    detail: "\(set.files.count) identical copies. The oldest copy is kept.",
                    disposal: .moveToTrash, items: set.files)
            }
        }
    }
}
