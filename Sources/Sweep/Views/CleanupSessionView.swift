import SwiftUI
import SweepCore

/// Scan, review, remove: the screen behind System Junk, Large Files and Duplicates.
struct CleanupSessionView: View {
    let module: Module
    @Bindable var session: CleanupSession
    let explanation: String
    let actionTitle: String
    let emptyTitle: String
    let emptyDetail: String
    var onFinished: () -> Void = {}

    var body: some View {
        switch session.phase {
        case .idle:
            ModuleIntro(module: module, explanation: explanation,
                        safetyNote: "Removed items go to the Trash, so you can put them back.",
                        actionTitle: actionTitle) { session.scan() }
        case .scanning(let message):
            WorkingState(message: message) { session.cancelScan() }
        case .removing:
            WorkingState(message: "Removing \(ByteFormat.string(session.selectedSize))")
        case .finished(let report):
            CompletionState(report: report, againTitle: actionTitle) { session.scan() }
                .onAppear(perform: onFinished)
        case .ready where session.groups.isEmpty:
            EmptyResults(title: emptyTitle, detail: emptyDetail, againTitle: actionTitle) { session.scan() }
        case .ready:
            ResultsView(session: session)
        }
    }
}

private struct EmptyResults: View {
    let title: String
    let detail: String
    let againTitle: String
    let again: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(.title.weight(.semibold))
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(againTitle, action: again).padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ResultsView: View {
    @Bindable var session: CleanupSession
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            List {
                if session.hasAccessProblems {
                    AccessBanner().listRowSeparator(.hidden)
                }
                ForEach(session.groups) { group in
                    GroupSection(session: session, group: group)
                }
            }
            .listStyle(.inset)
            Divider()
            footer
        }
        .confirmationDialog(confirmationTitle, isPresented: $confirming) {
            Button(removeTitle, role: session.permanentSize > 0 ? .destructive : nil) {
                Task { await session.removeSelected() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmationMessage)
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                Text(ByteFormat.string(session.selectedSize))
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.reclaimText)
                Text("\(session.selectedItems.count) of \(session.allItems.count) items selected")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Scan Again") { session.scan() }
            Button(removeTitle) { confirming = true }
                .buttonStyle(.borderedProminent)
                .tint(Theme.reclaimFill)
                .controlSize(.large)
                .disabled(session.selection.isEmpty)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var removeTitle: String {
        session.permanentSize > 0 ? "Clean \(ByteFormat.string(session.selectedSize))" : "Move to Trash"
    }

    private var confirmationTitle: String {
        "Remove \(Plural.items(session.selectedItems.count)) (\(ByteFormat.string(session.selectedSize)))?"
    }

    private var confirmationMessage: String {
        let permanent = session.permanentSize
        let sets = session.setsLosingEveryCopy
        guard sets == 0 else {
            return "You selected every copy in \(sets == 1 ? "1 set" : "\(sets) sets") of duplicates, so no copy stays where it was. They will move to the Trash. You can put them back from there."
        }
        guard permanent > 0 else { return "They will move to the Trash. You can put them back from there." }
        return "\(ByteFormat.string(permanent)) already in the Trash will be deleted permanently and cannot be recovered. Everything else moves to the Trash."
    }
}

private struct GroupSection: View {
    @Bindable var session: CleanupSession
    let group: CleanupGroup
    @State private var expanded = false

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(group.items) { item in
                    ItemRow(item: item, isOn: Binding(
                        get: { session.selection.contains(item.url) },
                        set: { isOn in
                            if isOn { session.selection.insert(item.url) } else { session.selection.remove(item.url) }
                        }))
                }
            } label: {
                header
            }
        }
    }

    private var itemBindings: [Binding<Bool>] {
        group.bulkSelectableItems.map { item in
            Binding(get: { session.selection.contains(item.url) },
                    set: { isOn in
                        if isOn { session.selection.insert(item.url) } else { session.selection.remove(item.url) }
                    })
        }
    }

    /// Toggle(sources:) gives the native mixed state when only some items are selected.
    /// The copy a duplicate group keeps is left out, so this can never select every copy.
    /// An empty group (unreadable folder) would read as "all on", so it gets a disabled, empty box.
    @ViewBuilder private var groupToggle: some View {
        Group {
            if group.bulkSelectableItems.isEmpty {
                Toggle(isOn: .constant(false)) { EmptyView() }.disabled(true)
            } else {
                Toggle(sources: itemBindings, isOn: \.self) { EmptyView() }
            }
        }
        .toggleStyle(.checkbox)
        .labelsHidden()
        .accessibilityLabel(group.keptItem == nil ? "Select all in \(group.title)" : "Select all copies of \(group.title) except the oldest")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            groupToggle
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.title).font(.headline)
                    if group.disposal == .deletePermanently {
                        Text("Deleted permanently").font(.caption).foregroundStyle(Theme.warningText)
                    }
                }
                Text(group.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = group.problem {
                    Text(problem).font(.caption).foregroundStyle(Theme.warningText).textSelection(.enabled)
                } else if group.accessDenied {
                    Text(group.items.isEmpty
                         ? "Could not be read without Full Disk Access."
                         : "Part of this could not be read, so sizes may be too low.").font(.caption).foregroundStyle(Theme.warningText)
                }
            }
            Spacer(minLength: 12)
            if !group.items.isEmpty || !(group.accessDenied || group.problem != nil) {
                Text(ByteFormat.string(group.totalSize)).font(Theme.rowSize.weight(.medium))
            }
        }
        .padding(.vertical, 4)
    }
}
