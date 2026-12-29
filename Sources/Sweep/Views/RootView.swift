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
                explanation: "Finds caches, logs, Xcode build data, simulator caches and the Trash. Archives, backups, AI models and the Trash are listed but left unselected.",
                actionTitle: "Scan for Junk",
                emptyTitle: "No junk found", emptyDetail: "There are no caches or logs to clean right now.",
                onFinished: app.refreshDisk)
        case .largeFiles:
            CleanupSessionView(
                module: .largeFiles, session: app.largeFiles,
                explanation: "Lists files over 50 MB in your home folder, sorted by size, with when each was last opened. Library, Applications, hidden folders and packages such as photo libraries are not searched.",
                actionTitle: "Find Large Files",
                emptyTitle: "No large files", emptyDetail: "No file over 50 MB in the folders that were searched.",
                onFinished: app.refreshDisk)
        case .duplicates:
            CleanupSessionView(
                module: .duplicates, session: app.duplicates,
                explanation: "Compares file contents in Downloads byte for byte. Files only count as duplicates when they are identical and take up their own space.",
                actionTitle: "Find Duplicates in Downloads",
                emptyTitle: "No duplicates", emptyDetail: "No duplicates over 1 KB in Downloads. Hidden files and the contents of packages are not compared.",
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
                Text(app.diskName).font(.caption.weight(.medium))
                CapacityBar(total: disk.total, used: disk.used, reclaimable: app.junk.selectedSize)
                Text("\(ByteFormat.string(disk.available)) free").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }
}
