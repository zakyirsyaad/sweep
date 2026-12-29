import SwiftUI
import SweepCore

struct UninstallerView: View {
    @Bindable var model: UninstallerModel
    @State private var confirming = false

    var body: some View {
        switch model.listState {
        case .idle, .loading:
            WorkingState(message: "Reading installed apps")
                .task { if case .idle = model.listState { await model.loadApps() } }
        case .failed(let message):
            Text(message).foregroundStyle(.secondary)
        case .loaded:
            HSplitView {
                appList.frame(minWidth: 260, idealWidth: 300, maxWidth: 380)
                detail.frame(minWidth: 380, maxWidth: .infinity)
            }
        }
    }

    private var appList: some View {
        List(model.filteredApps, selection: $model.selectedAppID) { app in
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                    .resizable().frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).lineLimit(1)
                    if model.needsLocation(app) {
                        Text((app.url.path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                    Text(app.lastUsed.map { "Opened \($0.formatted(.relative(presentation: .named)))" } ?? "Never opened, or not recorded")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(ByteFormat.string(app.size)).font(Theme.rowSize).foregroundStyle(.secondary)
            }
            .tag(app.url)
        }
        .searchable(text: $model.search, placement: .sidebar, prompt: "Search apps")
        .overlay {
            if model.filteredApps.isEmpty {
                Text(model.search.isEmpty ? "No third-party apps found in Applications." : "No apps match \u{201C}\(model.search)\u{201D}.")
                    .foregroundStyle(.secondary).padding()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.detailState {
        case .none:
            Text("Choose an app to see what it left on your Mac.")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading:
            WorkingState(message: "Looking for support files")
        case .removing:
            WorkingState(message: "Moving to the Trash")
        case .finished(let report):
            CompletionState(report: report, againTitle: "Choose Another App") {
                model.dismissResult()
            }
        case .blocked(let message):
            VStack(spacing: 12) {
                Text(message).font(.title3)
                Button("Back") { model.dismissResult() }.keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            if let app = model.selectedApp { appDetail(app) }
        }
    }

    private func appDetail(_ app: InstalledApp) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.title.weight(.semibold))
                Text([app.bundleID, app.version.map { "Version \($0)" }].compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding(20)
            List {
                Section("Application") {
                    ItemRow(item: CleanupItem(url: app.url, size: app.size), isOn: .constant(true))
                        .disabled(true)
                }
                Section(model.leftovers.isEmpty ? "No support files to remove" : "Support files (\(model.leftovers.count))") {
                    if model.selectedAppHasOtherCopy {
                        Text("Another copy of \(app.name) is installed and uses the same support files, so they stay.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.leftovers) { item in
                        ItemRow(item: item, isOn: Binding(
                            get: { model.leftoverSelection.contains(item.url) },
                            set: { if $0 { model.leftoverSelection.insert(item.url) } else { model.leftoverSelection.remove(item.url) } }))
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Text(ByteFormat.string(model.removalSize))
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.reclaimText)
                Spacer()
                Button("Uninstall \(app.name)") { confirming = true }
                    .buttonStyle(.borderedProminent).tint(Theme.reclaimFill).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .confirmationDialog("Uninstall \(app.name)?", isPresented: $confirming) {
            Button("Move to Trash") { Task { await model.uninstallSelected() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.leftoverSelection.isEmpty
                 ? "The app moves to the Trash, so you can put it back."
                 : "The app and \(model.leftoverSelection.count) support files move to the Trash, so you can put them back.")
        }
    }
}
