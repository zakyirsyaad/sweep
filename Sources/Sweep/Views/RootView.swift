import SwiftUI
import SweepCore

struct RootView: View {
    @Bindable var app: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: $app.selectedModule) {
                ForEach(Module.Section.allCases, id: \.self) { section in
                    Section(section.rawValue) {
                        ForEach(Module.allCases.filter { $0.section == section }) { module in
                            Label(module.title, systemImage: module.symbol).tag(module)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { diskFooter }
        } detail: {
            detail
                .navigationTitle(app.selectedModule?.title ?? "Sweep")
        }
    }

    @ViewBuilder private var detail: some View {
        switch app.selectedModule ?? .smartCare {
        case .smartCare:
            SmartCareView(app: app)
        case .systemJunk:
            CleanupSessionView(
                module: .systemJunk, session: app.junk,
                explanation: "Finds caches, logs, Xcode build data, simulator caches and the Trash. Archives, backups and AI models are listed but left unselected.",
                actionTitle: "Scan for Junk",
                emptyTitle: "No junk found", emptyDetail: "Caches and logs are already small.",
                onFinished: app.refreshDisk)
        case .largeFiles:
            CleanupSessionView(
                module: .largeFiles, session: app.largeFiles,
                explanation: "Lists files over 50 MB in your home folder, outside Library, sorted by size, with when each was last opened.",
                actionTitle: "Find Large Files",
                emptyTitle: "No large files", emptyDetail: "Nothing in your home folder is over 50 MB.",
                onFinished: app.refreshDisk)
        case .duplicates:
            CleanupSessionView(
                module: .duplicates, session: app.duplicates,
                explanation: "Compares file contents in Downloads byte for byte. Files only count as duplicates when they are identical.",
                actionTitle: "Find Duplicates in Downloads",
                emptyTitle: "No duplicates", emptyDetail: "Every file in Downloads is unique.",
                onFinished: app.refreshDisk)
        case .uninstaller:
            UninstallerView(model: app.uninstaller)
        case .malware:
            ProtectionView(app: app)
        case .launchItems:
            LaunchItemsView(model: app.launchItems)
        case .maintenance:
            MaintenanceView(model: app.maintenance)
        case .spaceLens:
            SpaceLensView(model: app.spaceLens)
        }
    }

    @ViewBuilder private var diskFooter: some View {
        if let disk = app.disk {
            VStack(alignment: .leading, spacing: 6) {
                Text("Macintosh HD").font(.caption.weight(.medium))
                CapacityBar(total: disk.total, used: disk.used, reclaimable: app.junk.selectedSize)
                Text("\(ByteFormat.string(disk.available)) free").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }
}
