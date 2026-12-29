import SwiftUI
import SweepCore

/// The recurring motif: a disk bar where the green segment is what Sweep can give back.
struct CapacityBar: View {
    let total: Int64
    let used: Int64
    let reclaimable: Int64

    /// Reclaimable space is often under 1% of a disk; below this width the segment would vanish.
    private static let minimumReclaimWidth: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let usedWidth = width * fraction(used)
            let reclaimWidth = reclaimable > 0
                ? min(usedWidth, max(Self.minimumReclaimWidth, width * fraction(reclaimable)))
                : 0
            ZStack(alignment: .leading) {
                Rectangle().fill(.quaternary)
                Rectangle().fill(.secondary.opacity(0.55)).frame(width: usedWidth)
                Rectangle().fill(Theme.reclaimFill)
                    .frame(width: reclaimWidth)
                    .offset(x: usedWidth - reclaimWidth)
            }
            .clipShape(Capsule())
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("Disk usage")
        .accessibilityValue("\(ByteFormat.string(used)) used of \(ByteFormat.string(total)), \(ByteFormat.string(reclaimable)) can be freed")
    }

    private func fraction(_ value: Int64) -> CGFloat {
        total > 0 ? CGFloat(Double(max(0, value)) / Double(total)) : 0
    }
}

/// The idle screen of a module: what it does, what it will not touch, and the one action.
struct ModuleIntro: View {
    let module: Module
    let explanation: String
    let safetyNote: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: module.symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(module.title).font(.largeTitle.weight(.semibold))
            Text(explanation).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Label(safetyNote, systemImage: "arrow.uturn.backward.circle")
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
                .tint(Theme.reclaimFill)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 10)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(.horizontal, 40)
        .padding(.top, 72)
    }
}

struct WorkingState: View {
    let message: String
    var cancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text(message).font(.title3).foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
            if let cancel {
                Button("Stop Scanning", action: cancel).keyboardShortcut(.cancelAction)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct CompletionState: View {
    let report: RemovalReport
    let againTitle: String
    let again: () -> Void

    var body: some View {
        ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(RemovalSummary.headline(report))
                .font(Theme.headlineSize)
                .foregroundStyle(report.removedCount == 0 ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.reclaimText))
            Text(RemovalSummary.detail(report))
                .font(.title3).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            StillRunningNote(agents: report.stillRunning)
            if !report.failures.isEmpty {
                FailureList(failures: report.failures)
            }
            Button(againTitle, action: again)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 8)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.horizontal, 40)
        .padding(.top, 72)
    }
}

/// Says what actually happened to the disk: trashing moves bytes, only deleting from the Trash frees them.
enum RemovalSummary {
    static func headline(_ report: RemovalReport) -> String {
        guard report.removedCount > 0 else { return "Nothing was removed" }
        let freed = report.freedBytes, trashed = report.trashedBytes
        switch (freed > 0, trashed > 0) {
        case (true, true): return "Freed \(ByteFormat.string(freed)), moved \(ByteFormat.string(trashed)) to the Trash"
        case (true, false): return "Freed \(ByteFormat.string(freed))"
        default: return "Moved \(ByteFormat.string(trashed)) to the Trash"
        }
    }

    static func detail(_ report: RemovalReport) -> String {
        let count = "\(Plural.items(report.removedCount)) removed."
        return report.trashedBytes > 0 ? count + " Empty the Trash to get the space back." : count
    }

    /// Nil when every agent was stopped.
    static func stillRunning(_ agents: [URL]) -> String? {
        guard !agents.isEmpty else { return nil }
        let names = agents.map(\.lastPathComponent).joined(separator: ", ")
        return agents.count == 1
            ? "\(names) is gone, but the program it started may still be running. Log out to stop it."
            : "\(names) are gone, but the programs they started may still be running. Log out to stop them."
    }
}

struct StillRunningNote: View {
    let agents: [URL]
    var dismiss: (() -> Void)?

    var body: some View {
        if let text = RemovalSummary.stillRunning(agents) {
            HStack(alignment: .firstTextBaseline) {
                Text(text).foregroundStyle(Theme.warningText).textSelection(.enabled)
                if let dismiss {
                    Spacer()
                    Button("Dismiss", action: dismiss)
                }
            }
        }
    }
}

struct FailureList: View {
    let failures: [RemovalFailure]

    var body: some View {
        DisclosureGroup("\(failures.count) could not be removed") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(failures) { failure in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failure.url.lastPathComponent).font(.body.weight(.medium))
                        Text(failure.reason).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 6)
        }
        .foregroundStyle(Theme.warningText)
    }
}

struct AccessBanner: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock").accessibilityHidden(true)
            Text("Some folders could not be read, so these results are incomplete. Full Disk Access lets Sweep read most of them.")
            Spacer()
            Button("Open Privacy Settings") { openURL(SystemLinks.fullDiskAccess) }
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ItemRow: View {
    let item: CleanupItem
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $isOn) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel("Select \(item.name)")
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(SystemLinks.abbreviated(item.url)).lineLimit(1).truncationMode(.head)
                    if let date = item.lastAccess {
                        Text("Opened \(date.formatted(.relative(presentation: .named)))")
                    } else if let date = item.created {
                        Text("Created \(date.formatted(.relative(presentation: .named)))")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let note = item.note {
                    Text(note).font(.caption).foregroundStyle(Theme.warningText)
                        .lineLimit(2).truncationMode(.middle)
                }
            }
            Spacer(minLength: 12)
            Text(ByteFormat.string(item.size)).font(Theme.rowSize).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Show in Finder") { SystemLinks.revealInFinder([item.url]) }
        }
    }
}
