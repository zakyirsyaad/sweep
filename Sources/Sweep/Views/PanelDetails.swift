import SwiftUI
import SweepCore

enum PanelPage: Hashable {
    case memory, cpu, battery, disk
}

// MARK: - Memory

struct MemoryDetail: View {
    @Bindable var app: AppModel
    let back: () -> Void

    private var purgeTask: MaintenanceTask? { MaintenanceTask.all.first { $0.id == "purge-memory" } }

    var body: some View {
        DetailPage(title: "Memory", back: back) {
            if let memory = app.stats.memory {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ByteFormat.memory(memory.available)).font(Theme.headlineSize)
                    Text("of \(ByteFormat.memory(memory.total)) available").foregroundStyle(.secondary)
                }
                SegmentedBar(segments: [
                    BarSegment(id: "app", value: Double(memory.appMemory), color: SeriesColor.first),
                    BarSegment(id: "wired", value: Double(memory.wired), color: SeriesColor.second),
                    BarSegment(id: "compressed", value: Double(memory.compressed), color: SeriesColor.third),
                ], total: Double(memory.total))
                VStack(spacing: 4) {
                    LegendRow(color: SeriesColor.first, label: "App memory", value: ByteFormat.memory(memory.appMemory))
                    LegendRow(color: SeriesColor.second, label: "Wired (kept for macOS)", value: ByteFormat.memory(memory.wired))
                    LegendRow(color: SeriesColor.third, label: "Compressed", value: ByteFormat.memory(memory.compressed))
                    LegendRow(color: nil, label: "Available", value: ByteFormat.memory(memory.available))
                }
                StatTile(title: "Pressure", value: "\(memory.pressurePercent)%",
                         valueStyle: memory.pressurePercent >= HealthCheck.highMemoryPressure
                            ? AnyShapeStyle(Theme.warningText) : AnyShapeStyle(.primary),
                         detail: PressureAdvice.text(for: memory.pressurePercent))
                StatTile(title: "Swap Used", value: ByteFormat.memory(memory.swapUsed),
                         detail: "Memory macOS moved to the startup disk because RAM was full"
                            + (memory.swapTotal > 0 ? " (\(ByteFormat.memory(memory.swapTotal)) set aside)." : ".")
                            + " Some swap is normal; a lot of it makes the Mac feel slow.")
                if let purgeTask { PurgeButton(maintenance: app.maintenance, task: purgeTask) }
            } else {
                Text("Memory figures are not available.").foregroundStyle(.secondary)
            }
            TopConsumers(stats: app.stats, apps: app.stats.topByMemory, metric: { ByteFormat.memory($0.memory) })
        }
        .task { await app.stats.sampleDetails() }
    }
}

enum PressureAdvice {
    static let elevated = 50

    static func text(for pressure: Int) -> String {
        if pressure >= HealthCheck.highMemoryPressure {
            return "High: macOS is compressing and swapping heavily. Quit apps you are not using."
        }
        if pressure >= elevated {
            return "Moderate: quitting apps you are not using gives macOS more room."
        }
        return "Low: there is enough memory for what is running."
    }
}

private struct PurgeButton: View {
    let maintenance: MaintenanceModel
    let task: MaintenanceTask

    var body: some View {
        switch maintenance.status(of: task) {
        case .running:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Freeing inactive memory") }
                .font(.callout).foregroundStyle(.secondary)
        case .succeeded(let date):
            Text("Inactive memory freed at \(date.formatted(date: .omitted, time: .shortened)).")
                .font(.callout).foregroundStyle(Theme.reclaimText)
            runButton
        case .failed(let message):
            Text(message).font(.callout).foregroundStyle(Theme.warningText)
            runButton
        case .idle:
            runButton
        }
    }

    private var runButton: some View {
        Button("Free Up Inactive Memory") { Task { await maintenance.run(task) } }
            .help("Runs purge, which asks for your administrator password.")
    }
}

// MARK: - CPU

struct CPUDetail: View {
    @Bindable var app: AppModel
    let back: () -> Void

    var body: some View {
        DetailPage(title: "CPU", back: back) {
            VStack(alignment: .leading, spacing: 2) {
                Text(app.stats.cpuLoad.map(Percent.string) ?? "Measuring").font(Theme.headlineSize)
                Text("in use across all cores, last 2 seconds").foregroundStyle(.secondary)
            }
            if let split = app.stats.cpuSplit {
                SegmentedBar(segments: [
                    BarSegment(id: "user", value: split.user, color: SeriesColor.first),
                    BarSegment(id: "system", value: split.system, color: SeriesColor.second),
                ], total: 1)
                VStack(spacing: 4) {
                    LegendRow(color: SeriesColor.first, label: "Apps (user)", value: Percent.string(split.user))
                    LegendRow(color: SeriesColor.second, label: "macOS (system)", value: Percent.string(split.system))
                    LegendRow(color: nil, label: "Idle", value: Percent.string(split.idle))
                }
            }
            let info = app.stats.cpuInfo
            if info.loadAverages.count == 3 {
                StatTile(title: "Load Average",
                         value: info.loadAverages.map { String(format: "%.2f", $0) }.joined(separator: "  "),
                         detail: "Threads waiting for a core over 1, 5 and 15 minutes. Above \(info.logicalCores), work is queueing.")
            }
            StatTile(title: "Cores", value: "\(info.logicalCores)", detail: CoreText.text(info))
            StatTile(title: "Uptime", value: Uptime.string(info.uptime), detail: "Time since the Mac last started, sleep included.")
            TopConsumers(stats: app.stats, apps: app.stats.topByCPU,
                         metric: { $0.cpuPercent.map { String(format: "%.1f%%", $0) } ?? "" },
                         emptyText: "Measuring. CPU use per app appears after two samples.")
        }
        .task { await app.stats.sampleDetails() }
    }
}

enum Percent {
    static func string(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }
}

enum CoreText {
    static func text(_ info: CPUInfo) -> String {
        guard let performance = info.performanceCores, let efficiency = info.efficiencyCores else {
            return "Logical cores available to macOS."
        }
        return "\(performance) performance and \(efficiency) efficiency cores."
    }
}

enum Uptime {
    static func string(_ interval: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = interval >= 86_400 ? [.day, .hour] : [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: interval) ?? ""
    }
}

// MARK: - Battery

struct BatteryDetail: View {
    @Bindable var app: AppModel
    let back: () -> Void

    var body: some View {
        DetailPage(title: "Battery", back: back) {
            if let battery = app.stats.battery {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(battery.percent)%").font(Theme.headlineSize)
                    Text(BatteryText.state(battery)).foregroundStyle(.secondary)
                }
                if let health = app.stats.batteryHealth {
                    StatTile(title: "Condition", value: health.condition ?? "Unknown",
                             valueStyle: health.condition == "Normal" ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.warningText),
                             detail: health.maximumCapacityPercent.map {
                                 "Maximum capacity is \($0)% of what the battery held when new."
                             } ?? "Maximum capacity is not reported.")
                } else if app.stats.isBatteryHealthUnavailable {
                    Text("macOS did not report the battery condition.").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Reading battery condition").font(.callout).foregroundStyle(.secondary)
                }
                if let cycles = battery.cycleCount {
                    StatTile(title: "Charge Cycles", value: "\(cycles)",
                             detail: "One cycle is 100% of capacity used, in any number of charges.")
                }
                if let power = app.stats.power {
                    if let watts = power.adapterWatts {
                        StatTile(title: "Power Adapter", value: "\(watts) W",
                                 detail: power.adapterName.map { "Connected: \($0)." } ?? "Connected.")
                    }
                    if let flow = power.batteryWatts, abs(flow) >= BatteryText.minimumFlowWatts {
                        StatTile(title: BatteryText.flowTitle(flow, battery: battery),
                                 value: String(format: "%.1f W", abs(flow)),
                                 valueStyle: battery.isOnPower && flow < 0 ? AnyShapeStyle(Theme.warningText) : AnyShapeStyle(.primary),
                                 detail: BatteryText.flowDetail(flow, battery: battery, adapterWatts: power.adapterWatts))
                    }
                }
            } else {
                Text("This Mac has no battery.").foregroundStyle(.secondary)
            }
        }
        .task { await app.stats.sampleDetails() }
    }
}

enum BatteryText {
    static let minimumFlowWatts = 0.1

    static func flowTitle(_ watts: Double, battery: BatteryStatus) -> String {
        if watts > 0 { return "Charging At" }
        return battery.isOnPower ? "Net Drain" : "Drawing"
    }

    /// macOS can report "charging" while the battery still drains: the adapter is connected
    /// but supplies less than the Mac uses. Say that plainly instead of showing both as true.
    static func flowDetail(_ watts: Double, battery: BatteryStatus, adapterWatts: Int?) -> String {
        if watts > 0 { return "Power going into the battery right now." }
        guard battery.isOnPower else { return "Power the Mac is using from the battery right now." }
        let adapter = adapterWatts.map { "the \($0) W adapter" } ?? "the adapter"
        return "Plugged in, but the Mac is using more than \(adapter) supplies, so the battery is still going down. A higher-wattage adapter would charge it."
    }

    static func state(_ battery: BatteryStatus) -> String {
        let time = battery.minutesRemaining.map { ", \($0 / 60)h \($0 % 60)m \(battery.isCharging ? "to full" : "left")" } ?? ""
        if battery.isCharging { return "Charging" + time }
        return (battery.isOnPower ? "On power, not charging" : "On battery") + time
    }
}

// MARK: - Disk

struct DiskDetail: View {
    @Bindable var app: AppModel
    let back: () -> Void
    let open: (Module) -> Void

    var body: some View {
        DetailPage(title: "Disk", back: back) {
            if let disk = app.stats.disk {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ByteFormat.string(disk.availableIncludingPurgeable)).font(Theme.headlineSize)
                    Text("of \(ByteFormat.string(disk.total)) available on \(disk.name)").foregroundStyle(.secondary)
                }
                SegmentedBar(segments: [
                    BarSegment(id: "used", value: Double(disk.used), color: SeriesColor.first),
                    BarSegment(id: "purgeable", value: Double(disk.purgeable), color: SeriesColor.third),
                ], total: Double(disk.total))
                VStack(spacing: 4) {
                    LegendRow(color: SeriesColor.first, label: "Used", value: ByteFormat.string(disk.used))
                    LegendRow(color: SeriesColor.third, label: "Purgeable (macOS frees on demand)", value: ByteFormat.string(disk.purgeable))
                    LegendRow(color: nil, label: "Free now", value: ByteFormat.string(disk.availableNow))
                }
                StatTile(title: "Format", value: disk.format, detail: "The file system of the startup disk.")
            } else {
                Text("Disk figures are not available.").foregroundStyle(.secondary)
            }
            SectionTitle(text: "Free Up Space")
            VStack(alignment: .leading, spacing: 6) {
                Button("Review System Junk") { open(.systemJunk) }
                Button("Find Large Files") { open(.largeFiles) }
                Button("See What Takes Space in Space Lens") { open(.spaceLens) }
            }
            .buttonStyle(.link)
        }
        .task { await app.stats.sampleDetails() }
    }
}

// MARK: - Shared

private struct TopConsumers: View {
    let stats: SystemStatsModel
    let apps: [AppUsage]
    let metric: (AppUsage) -> String
    var emptyText = "Reading running apps."

    var body: some View {
        SectionTitle(text: "Top Apps")
        if apps.isEmpty {
            Text(emptyText).font(.callout).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 8) {
                ForEach(apps) { usage in
                    AppUsageRow(usage: usage, metric: metric(usage), canQuit: stats.runningApp(for: usage) != nil) {
                        stats.quit(usage)
                    }
                }
            }
            Text("Includes each app's helper processes. Apps owned by other users are not listed.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
