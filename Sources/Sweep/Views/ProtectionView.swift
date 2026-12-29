import SwiftUI
import SweepCore

struct ProtectionView: View {
    @Bindable var app: AppModel

    var body: some View {
        // The status bar is a top inset on the scan view rather than a VStack sibling:
        // on this macOS a non-scrolling top-level container in the detail column
        // collapses the sidebar rows.
        CleanupSessionView(
            module: .malware, session: app.malware,
            explanation: "Checks Downloads, Desktop, Applications, launch agents and other places Mac malware hides, against Apple's XProtect signatures. Background items that run a script or have no signature from an identified developer are listed for you to review.",
            actionTitle: "Scan for Malware",
            emptyTitle: "No threats found",
            emptyDetail: "Nothing matched Apple's XProtect signatures, and every background item is signed by an identified developer.")
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                RealtimeStatusBar(monitor: app.realtime, xprotect: app.stats.xprotect)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                if YaraEngine.executableURL() == nil {
                    Text("YARA is not installed, so files cannot be checked against malware signatures. Install it with: brew install yara")
                        .foregroundStyle(Theme.warningText).textSelection(.enabled)
                        .padding(.horizontal, 20).padding(.bottom, 12)
                }
                Divider()
            }
            .background(.background)
        }
        .task { await app.stats.sample() }
    }
}

/// The real-time check's state, macOS's own protection, and anything the check found.
struct RealtimeStatusBar: View {
    @Bindable var monitor: RealtimeMonitorModel
    let xprotect: XProtectStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Real-Time File Check").font(.headline)
                    Text(stateText).font(.callout)
                        .foregroundStyle(isWarning ? AnyShapeStyle(Theme.warningText) : AnyShapeStyle(.secondary))
                }
                Spacer()
                Toggle("Real-time file check", isOn: $monitor.isEnabled)
                    .toggleStyle(.switch).labelsHidden()
            }
            if let xprotect {
                Text(XProtectSummary.text(xprotect)).font(.caption).foregroundStyle(.secondary)
            }
            if let latest = monitor.unchecked.first {
                Text("\(uncheckedCount) not checked. Latest: \(latest.url.lastPathComponent). \(latest.reason)")
                    .font(.caption).foregroundStyle(Theme.warningText).textSelection(.enabled)
            }
            if monitor.droppedCount > 0 {
                Text("\(Plural.files(monitor.droppedCount)) not checked because too many arrived at once. Scan for malware to check them.")
                    .font(.caption).foregroundStyle(Theme.warningText)
            }
            StillRunningNote(agents: monitor.stillRunning, dismiss: monitor.dismissStillRunning)
            ForEach(monitor.detections) { detection in
                DetectionRow(detection: detection, monitor: monitor)
            }
        }
    }

    private var uncheckedCount: String {
        let count = monitor.unchecked.count
        return count < RealtimeMonitorModel.maximumUncheckedListed ? Plural.files(count) : "\(count) or more new files"
    }

    private var isWarning: Bool {
        if case .unavailable = monitor.state { return true }
        return !monitor.detections.isEmpty
    }

    private var stateText: String {
        switch monitor.state {
        case .off:
            return "Off. New files are not checked."
        case .starting:
            return "Starting: checking that the malware rules load."
        case .unavailable(let reason):
            return reason
        case .watching:
            let base = "Watching \(monitor.watchedFolderCount) folders. New files are checked when they arrive; this cannot stop a file from opening."
            guard let last = monitor.lastChecked else { return base }
            return base + " Last checked: \(last.lastPathComponent)."
        }
    }
}

struct DetectionRow: View {
    let detection: Detection
    let monitor: RealtimeMonitorModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warningText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(detection.url.lastPathComponent).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text("Matches \(detection.rule), found \(detection.date.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if detection.isInsideApp {
                    Text("Inside \(detection.removalTarget.lastPathComponent). Move to Trash removes the whole app.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let error = monitor.removalErrors[detection.id] {
                    Text("Could not move to the Trash: \(error)").font(.caption).foregroundStyle(Theme.warningText)
                        .lineLimit(2).textSelection(.enabled)
                }
            }
            Spacer()
            Button("Show in Finder") { SystemLinks.revealInFinder([detection.url]) }
            Button("Move to Trash") { Task { await monitor.trash(detection) } }
                .buttonStyle(.borderedProminent).tint(Theme.reclaimFill)
        }
        .padding(8)
        .background(Theme.warningText.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

enum XProtectSummary {
    static func text(_ status: XProtectStatus) -> String {
        let version = status.version.map { " (rules \($0))" } ?? ""
        switch (status.launchScansEnabled, status.backgroundScansEnabled) {
        case (true, true): return "macOS XProtect is on: launch and background scans\(version)."
        case (false, false): return "macOS XProtect scans are off\(version)."
        default:
            return "macOS XProtect: launch scans \(status.launchScansEnabled ? "on" : "off"), background scans \(status.backgroundScansEnabled ? "on" : "off")\(version)."
        }
    }
}
