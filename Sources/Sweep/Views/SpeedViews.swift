import SwiftUI
import SweepCore

struct LaunchItemsView: View {
    @Bindable var model: LaunchItemsModel
    @State private var pendingRemoval: LaunchItem?

    var body: some View {
        switch model.state {
        case .idle, .loading:
            WorkingState(message: "Reading launch agents and daemons")
                .task { if case .idle = model.state { await model.load() } }
        case .loaded:
            list
        }
    }

    private var list: some View {
        List {
            Section {
                Text("Programs macOS starts in the background at login or on a schedule. A broken item points at a program that no longer exists, usually left behind by an app deleted by hand.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let failure = model.lastFailure {
                    Text(failure).foregroundStyle(Theme.warningText)
                }
                StillRunningNote(agents: model.stillRunning, dismiss: model.dismissStillRunning)
            }
            ForEach(LaunchItem.Scope.allCases, id: \.self) { scope in
                let items = model.items(in: scope)
                Section {
                    if items.isEmpty {
                        Text("None").foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in row(item) }
                } header: {
                    Text(scope.rawValue)
                } footer: {
                    if !items.isEmpty, let note = reviewNote(for: scope) { Text(note) }
                }
            }
        }
        .listStyle(.inset)
        .toolbar {
            Button("Reload") { Task { await model.load() } }
        }
        .confirmationDialog("Remove \(pendingRemoval?.label ?? "")?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
            Button("Stop and Move to Trash") {
                if let item = pendingRemoval { Task { await model.remove(item) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Sweep unloads the agent and moves its file to the Trash. The app it belongs to may add it back the next time it runs.")
        }
    }

    private func reviewNote(for scope: LaunchItem.Scope) -> String? {
        switch scope {
        case .userAgent: nil
        case .systemAgent, .systemDaemon:
            "Shown for review. Removing these needs administrator rights, so use the app that installed them."
        case .embedded:
            "These come with an app and go away when you uninstall it. Turn them on or off in System Settings, under General > Login Items. Sweep cannot tell which ones are on."
        }
    }

    private func row(_ item: LaunchItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.label).lineLimit(1).truncationMode(.middle)
                    if item.isBroken { Text("Broken").font(.caption.weight(.semibold)).foregroundStyle(Theme.warningText) }
                    if item.isDisabled { Text("Disabled").font(.caption).foregroundStyle(.secondary) }
                }
                Text(item.isUnreadable ? "This file could not be read" : item.program ?? "No program listed").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head).textSelection(.enabled)
            }
            Spacer()
            if model.removingID == item.id {
                ProgressView().controlSize(.small)
            } else if item.scope.isRemovable {
                Button("Remove") { pendingRemoval = item }
                    .disabled(model.removingID != nil)
                    .accessibilityLabel("Remove \(item.label)")
            }
        }
        .contextMenu {
            Button("Show in Finder") { SystemLinks.revealInFinder([item.plistURL]) }
        }
    }
}

struct MaintenanceView: View {
    @Bindable var model: MaintenanceModel

    var body: some View {
        List {
            Section {
                Text("One-off fixes for specific problems. Run a task when you have the problem it describes. None of them need to run on a schedule.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                ForEach(MaintenanceTask.all) { task in row(task) }
            }
        }
        .listStyle(.inset)
    }

    private func row(_ task: MaintenanceTask) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title).font(.headline)
                Text(task.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                statusText(model.status(of: task))
            }
            Spacer(minLength: 16)
            Button {
                Task { await model.run(task) }
            } label: {
                if model.status(of: task) == .running {
                    ProgressView().controlSize(.small).frame(width: 60)
                } else {
                    Text(task.needsAdministrator ? "Run\u{2026}" : "Run").frame(width: 60)
                }
            }
            .disabled(model.isAnyRunning)
            .accessibilityLabel("Run \(task.title)")
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private func statusText(_ status: MaintenanceModel.TaskStatus) -> some View {
        switch status {
        case .idle:
            EmptyView()
        case .running:
            Text("Running").font(.callout).foregroundStyle(.secondary)
        case .succeeded(let date):
            Text("Done at \(date.formatted(date: .omitted, time: .shortened))").font(.callout.weight(.medium)).foregroundStyle(Theme.reclaimText)
        case .failed(let message):
            Text(message).font(.callout).foregroundStyle(Theme.warningText).textSelection(.enabled)
        }
    }
}
