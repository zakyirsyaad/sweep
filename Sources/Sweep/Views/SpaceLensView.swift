import SwiftUI
import SweepCore

/// Space Lens as a ranked bar list rather than a bubble map: bars compare sizes
/// more accurately than circle areas, and every row stays keyboard-selectable.
struct SpaceLensView: View {
    @Bindable var model: SpaceLensModel
    @State private var confirming = false

    var body: some View {
        switch model.state {
        case .idle:
            ModuleIntro(module: .spaceLens,
                        explanation: "See which folders take the most room, then open them to find out why.",
                        safetyNote: "Nothing is removed unless you select it, and it goes to the Trash.",
                        actionTitle: "Measure Home Folder") {
                model.open(FileManager.default.homeDirectoryForCurrentUser)
            }
            .toolbar { chooseFolderButton }
        case .measuring:
            WorkingState(message: "Measuring \(model.current?.lastPathComponent ?? "folder")") { model.cancel() }
        case .removing:
            WorkingState(message: "Moving to the Trash")
        case .ready:
            ready.toolbar { chooseFolderButton }
        }
    }

    private var chooseFolderButton: some View {
        Button("Choose Folder\u{2026}") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "Measure"
            if panel.runModal() == .OK, let url = panel.url { model.open(url) }
        }
    }

    private var ready: some View {
        VStack(spacing: 0) {
            breadcrumbs
            if let report = model.lastReport, report.removedCount > 0 || !report.failures.isEmpty {
                VStack(alignment: .leading) {
                    Text(RemovalSummary.headline(report) + ".").foregroundStyle(Theme.reclaimText)
                    StillRunningNote(agents: report.stillRunning)
                    if !report.failures.isEmpty { FailureList(failures: report.failures) }
                }
                .padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.listing?.accessDenied == true {
                AccessBanner().padding(.horizontal, 20)
            }
            nodeList
            Divider()
            footer
        }
        .confirmationDialog("Move \(Plural.items(model.selectedNodes.count)) to the Trash?", isPresented: $confirming) {
            Button("Move to Trash") { Task { await model.removeSelected() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(ByteFormat.string(model.selectedSize)) will move to the Trash.")
        }
    }

    private var breadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(model.path.enumerated()), id: \.offset) { index, url in
                    if index > 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
                    Button(url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent) { model.goUp(to: index) }
                        .buttonStyle(.link)
                        .disabled(index == model.path.count - 1)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
    }

    private var nodeList: some View {
        let nodes = model.listing?.nodes ?? []
        let largest = max(nodes.first?.size ?? 1, 1)
        return List(nodes, selection: $model.selection) { node in
            HStack(spacing: 10) {
                Image(systemName: node.isDirectory ? "folder" : "doc")
                    .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(node.name).lineLimit(1).truncationMode(.middle)
                        if node.isIncomplete {
                            Text("Partly unreadable, real size is larger").font(.caption).foregroundStyle(Theme.warningText)
                        }
                    }
                    GeometryReader { proxy in
                        Capsule().fill(.secondary.opacity(0.45))
                            .frame(width: max(2, proxy.size.width * CGFloat(Double(node.size) / Double(largest))))
                    }
                    .frame(height: 5)
                    .accessibilityHidden(true)
                }
                Text(ByteFormat.string(node.size)).font(Theme.rowSize).foregroundStyle(.secondary)
                    .frame(minWidth: 80, alignment: .trailing)
                if node.isDirectory {
                    Button("Open") { model.drill(into: node) }
                        .accessibilityLabel("Open \(node.name)")
                }
            }
            .tag(node.url)
            .contextMenu { Button("Show in Finder") { SystemLinks.revealInFinder([node.url]) } }
        }
        .listStyle(.inset)
        .overlay {
            if nodes.isEmpty { Text("This folder is empty.").foregroundStyle(.secondary) }
        }
    }

    private var footer: some View {
        HStack {
            Text("Total \(ByteFormat.string(model.listing?.totalSize ?? 0))")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            Button("Close") { model.close() }
            Button(model.selection.isEmpty ? "Move to Trash" : "Move \(ByteFormat.string(model.selectedSize)) to Trash") {
                confirming = true
            }
            .buttonStyle(.borderedProminent).tint(Theme.reclaimFill)
            .disabled(model.selection.isEmpty)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}
