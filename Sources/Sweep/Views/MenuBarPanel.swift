import SwiftUI
import SweepCore

/// The menu bar panel: protection, disk, memory, battery and CPU at a glance.
/// It never removes files itself; junk goes through the reviewed list in the main window.
struct MenuBarPanel: View {
    @Bindable var app: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HealthHeader(issues: HealthCheck.issues(app: app))
            ProtectionCard(app: app) { show(.malware) }
            LazyVGrid(columns: columns, spacing: 10) {
                DiskCard(app: app) { show(.systemJunk) }
                MemoryCard(app: app)
                if let battery = app.stats.battery { BatteryCard(battery: battery) }
                CPUCard(load: app.stats.cpuLoad)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 380)
        .task {
            app.refreshDisk()
            app.loginItem.refresh()
            await app.stats.sample()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Open Sweep at Login", isOn: Binding(
                get: { app.loginItem.isEnabled || app.loginItem.needsApproval },
                set: { app.loginItem.setEnabled($0) }))
                .toggleStyle(.checkbox)
            if app.loginItem.needsApproval {
                Button("Approve in Login Items Settings") { app.loginItem.openLoginItemsSettings() }
                    .buttonStyle(.link)
            }
            if let error = app.loginItem.lastError {
                Text(error).font(.caption).foregroundStyle(Theme.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Open Sweep") { show(app.selectedModule ?? .smartCare) }
                Spacer()
                Button("Quit Sweep") { NSApplication.shared.terminate(nil) }
            }
        }
    }

    private func show(_ module: Module) {
        app.selectedModule = module
        openWindow(id: SweepApp.mainWindowID)
        NSApplication.shared.activate()
        dismiss()
    }
}

/// Named thresholds, so "needs attention" always points at a measured fact.
enum HealthCheck {
    static let lowDiskFraction = 0.10
    static let highMemoryPressure = 80
    static let lowBatteryPercent = 20

    @MainActor
    static func issues(app: AppModel) -> [String] {
        var issues: [String] = []
        if !app.realtime.detections.isEmpty { issues.append("Malware found") }
        if app.realtime.state == .off { issues.append("Real-time check is off") }
        if case .unavailable = app.realtime.state { issues.append("Real-time check is not working") }
        if let disk = app.disk, Double(disk.available) < Double(disk.total) * lowDiskFraction {
            issues.append("Less than 10% disk space free")
        }
        if let memory = app.stats.memory, memory.pressurePercent >= highMemoryPressure {
            issues.append("High memory pressure")
        }
        if let battery = app.stats.battery, !battery.isOnPower, battery.percent <= lowBatteryPercent {
            issues.append("Low battery")
        }
        return issues
    }
}

private struct HealthHeader: View {
    let issues: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Mac Health").font(.title3.weight(.semibold))
            Text(issues.isEmpty ? "No problems found in the checks below." : issues.joined(separator: " · "))
                .font(.callout)
                .foregroundStyle(issues.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.warningText))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A panel tile. Flat fill, no shadow: the tiles are peers, none is elevated above the others.
private struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct CardTitle: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol).font(.headline).labelStyle(.titleAndIcon)
    }
}

private struct ProtectionCard: View {
    @Bindable var app: AppModel
    let review: () -> Void

    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                CardTitle(title: "Malware Protection", symbol: "shield.lefthalf.filled")
                Spacer()
                Toggle("Real-time file check", isOn: Binding(get: { app.realtime.isEnabled }, set: { app.realtime.isEnabled = $0 }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            Text(statusLine).font(.callout)
                .foregroundStyle(app.realtime.state == .watching && app.realtime.detections.isEmpty
                                 ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.warningText))
                .fixedSize(horizontal: false, vertical: true)
            if let last = app.realtime.lastChecked {
                Text("Last file checked: \(last.lastPathComponent)").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            if let xprotect = app.stats.xprotect {
                Text(XProtectSummary.text(xprotect)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !app.realtime.detections.isEmpty {
                Button("Review \(Plural.threats(app.realtime.detections.count))", action: review)
                    .buttonStyle(.borderedProminent).tint(Theme.reclaimFill).padding(.top, 4)
            }
        }
    }

    private var statusLine: String {
        if !app.realtime.detections.isEmpty { return "\(Plural.threats(app.realtime.detections.count)) found in new files." }
        switch app.realtime.state {
        case .watching: return "Real-time file check is on: new files in \(app.realtime.watchedFolderCount) folders are checked."
        case .off: return "Real-time file check is off."
        case .starting: return "Real-time file check is starting."
        case .unavailable(let reason): return reason
        }
    }
}

private struct DiskCard: View {
    @Bindable var app: AppModel
    let review: () -> Void

    var body: some View {
        Card {
            CardTitle(title: "Disk", symbol: "internaldrive")
            if let disk = app.disk {
                Text("\(ByteFormat.string(disk.available)) free").font(Theme.rowSize)
                    .foregroundStyle(Double(disk.available) < Double(disk.total) * HealthCheck.lowDiskFraction
                                     ? AnyShapeStyle(Theme.warningText) : AnyShapeStyle(.primary))
                CapacityBar(total: disk.total, used: disk.used, reclaimable: readySize)
                    .padding(.vertical, 2)
            }
            junkAction
        }
    }

    private var readySize: Int64 {
        if case .ready = app.junk.phase { return app.junk.selectedSize }
        return 0
    }

    @ViewBuilder private var junkAction: some View {
        switch app.junk.phase {
        case .scanning:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Scanning junk").font(.caption).foregroundStyle(.secondary)
            }
        case .ready where !app.junk.groups.isEmpty:
            Button("Review \(ByteFormat.string(app.junk.selectedSize))", action: review).buttonStyle(.link)
        case .removing:
            Text("Cleaning").font(.caption).foregroundStyle(.secondary)
        default:
            Button("Free Up") { app.junk.scan() }.buttonStyle(.link)
        }
    }
}

private struct MemoryCard: View {
    @Bindable var app: AppModel

    private var purgeTask: MaintenanceTask? { MaintenanceTask.all.first { $0.id == "purge-memory" } }

    var body: some View {
        Card {
            CardTitle(title: "Memory", symbol: "memorychip")
            if let memory = app.stats.memory {
                Text("Pressure \(memory.pressurePercent)%").font(Theme.rowSize)
                    .foregroundStyle(memory.pressurePercent >= HealthCheck.highMemoryPressure
                                     ? AnyShapeStyle(Theme.warningText) : AnyShapeStyle(.primary))
                Text("\(ByteFormat.memory(memory.used)) of \(ByteFormat.memory(memory.total)) used")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let purgeTask { purgeControl(purgeTask) }
        }
    }

    @ViewBuilder private func purgeControl(_ task: MaintenanceTask) -> some View {
        switch app.maintenance.status(of: task) {
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Freeing memory").font(.caption).foregroundStyle(.secondary)
            }
        case .succeeded:
            Text("Inactive memory freed").font(.caption).foregroundStyle(Theme.reclaimText)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(Theme.warningText).lineLimit(2)
        case .idle:
            Button("Free Up") { Task { await app.maintenance.run(task) } }
                .buttonStyle(.link)
                .help("Runs purge, which asks for your administrator password.")
        }
    }
}

private struct BatteryCard: View {
    let battery: BatteryStatus

    var body: some View {
        Card {
            CardTitle(title: "Battery", symbol: battery.isCharging ? "battery.100percent.bolt" : "battery.75percent")
            Text("\(battery.percent)%").font(Theme.rowSize)
                .foregroundStyle(!battery.isOnPower && battery.percent <= HealthCheck.lowBatteryPercent
                                 ? AnyShapeStyle(Theme.warningText) : AnyShapeStyle(.primary))
            Text(stateText).font(.caption).foregroundStyle(.secondary)
            if let cycles = battery.cycleCount {
                Text("\(cycles) charge cycles").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var stateText: String {
        let time = battery.minutesRemaining.map { " · \($0 / 60)h \($0 % 60)m \(battery.isCharging ? "to full" : "left")" } ?? ""
        if battery.isCharging { return "Charging" + time }
        return (battery.isOnPower ? "On power, not charging" : "On battery") + time
    }
}

private struct CPUCard: View {
    let load: Double?

    var body: some View {
        Card {
            CardTitle(title: "CPU", symbol: "cpu")
            Text(load.map { "Load \(Int(($0 * 100).rounded()))%" } ?? "Measuring").font(Theme.rowSize)
            // Temperature needs private SMC interfaces; Sweep shows only what public APIs report.
            Text("All cores, last 2 seconds").font(.caption).foregroundStyle(.secondary)
        }
    }
}
