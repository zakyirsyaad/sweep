import SwiftUI
import SweepCore

/// One pass over the checks that are safe to act on together: default-selected
/// junk and broken background items. Everything else stays in its own module.
struct SmartCareView: View {
    @Bindable var app: AppModel
    @State private var confirming = false

    private var junk: CleanupSession { app.junk }

    var body: some View {
        switch junk.phase {
        case .idle:
            ModuleIntro(module: .smartCare,
                        explanation: "Checks your caches, logs, developer leftovers and background items in one pass.",
                        safetyNote: "You review everything before it is removed. Removed items go to the Trash.",
                        actionTitle: "Run Smart Care") { run() }
        case .scanning(let message):
            WorkingState(message: message) { junk.cancelScan() }
        case .removing:
            WorkingState(message: "Cleaning")
        case .finished(let report):
            CompletionState(report: report, againTitle: "Run Smart Care Again") { run() }
                .onAppear { app.refreshDisk() }
        case .ready:
            // Runs here, not in `run()`: the junk scan can also be started from System Junk or the menu bar.
            summary.task { await app.launchItems.load() }
        }
    }

    private func run() {
        junk.scan()
    }

    private var summary: some View {
        ScrollView {
            summaryContent.frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Clean \(ByteFormat.string(junk.selectedSize))?", isPresented: $confirming) {
            Button("Clean", role: junk.permanentSize > 0 ? .destructive : nil) { Task { await junk.removeSelected() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(junk.permanentSize > 0
                 ? "\(ByteFormat.string(junk.permanentSize)) already in the Trash will be deleted permanently. Everything else moves to the Trash."
                 : "Selected items move to the Trash.")
        }
    }

    private var summaryContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(junk.selectedSize > 0 ? "\(ByteFormat.string(junk.selectedSize)) ready to clean" : "Nothing selected to clean")
                    .font(Theme.headlineSize)
                    .foregroundStyle(junk.selectedSize > 0 ? AnyShapeStyle(Theme.reclaimText) : AnyShapeStyle(.primary))
                if let disk = app.disk {
                    CapacityBar(total: disk.total, used: disk.used, reclaimable: junk.selectedSize)
                        .frame(maxWidth: 520)
                    Text("\(ByteFormat.string(disk.available)) free of \(ByteFormat.string(disk.total))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                finding(title: "System Junk",
                        detail: "\(Plural.items(junk.selectedItems.count)) selected across \(junk.groups.count) categories",
                        value: ByteFormat.string(junk.selectedSize), module: .systemJunk)
                Divider()
                let background = SmartCareText.backgroundItems(brokenCount: app.launchItems.checkedBrokenCount)
                finding(title: "Broken Background Items", detail: background.detail, value: background.value,
                        module: .launchItems)
            }
            .frame(maxWidth: 620)

            if junk.hasAccessProblems { AccessBanner().frame(maxWidth: 620) }

            HStack {
                Button("Clean \(ByteFormat.string(junk.selectedSize))") { confirming = true }
                    .buttonStyle(.borderedProminent).tint(Theme.reclaimFill).controlSize(.large)
                    .disabled(junk.selection.isEmpty)
                    .keyboardShortcut(.defaultAction)
                Button("Scan Again") { run() }.controlSize(.large)
            }
        }
        .padding(40)
    }

    private func finding(title: String, detail: String, value: String, module: Module) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(value).font(Theme.rowSize.weight(.medium))
            Button("Review") { app.selectedModule = module }
                .accessibilityLabel("Review \(title)")
        }
        .padding(.vertical, 12)
    }
}

enum SmartCareText {
    /// `brokenCount` is nil until the background items have been read.
    static func backgroundItems(brokenCount: Int?) -> (detail: String, value: String) {
        switch brokenCount {
        case nil: ("Checking background items", "")
        case 0: ("Every launch agent and daemon points at a program that exists", "0")
        case let count?: ("Point at programs that no longer exist. Review them before removing.", "\(count)")
        }
    }
}
