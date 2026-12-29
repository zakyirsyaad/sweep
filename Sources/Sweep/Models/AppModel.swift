import Foundation
import Observation
import SweepCore

enum Module: String, CaseIterable, Identifiable, Hashable {
    case smartCare, systemJunk, uninstaller, largeFiles, duplicates, malware, launchItems, maintenance, spaceLens

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartCare: "Smart Care"
        case .systemJunk: "System Junk"
        case .uninstaller: "Uninstaller"
        case .largeFiles: "Large Files"
        case .duplicates: "Duplicates"
        case .malware: "Malware"
        case .launchItems: "Background Items"
        case .maintenance: "Maintenance"
        case .spaceLens: "Space Lens"
        }
    }

    /// Each glyph names the job, not the brand: a checkup, a folder losing files, an app being removed.
    var symbol: String {
        switch self {
        case .smartCare: "stethoscope"
        case .systemJunk: "folder.badge.minus"
        case .uninstaller: "xmark.app"
        case .largeFiles: "doc.text.magnifyingglass"
        case .duplicates: "doc.on.doc"
        case .malware: "shield.lefthalf.filled"
        case .launchItems: "power"
        case .maintenance: "wrench.and.screwdriver"
        case .spaceLens: "chart.bar.xaxis"
        }
    }

    enum Section: String, CaseIterable {
        case care = "Care", clean = "Clean", protect = "Protect", speed = "Speed", space = "Space"
    }

    var section: Section {
        switch self {
        case .smartCare: .care
        case .systemJunk, .uninstaller, .largeFiles, .duplicates: .clean
        case .malware: .protect
        case .launchItems, .maintenance: .speed
        case .spaceLens: .space
        }
    }
}

@MainActor
@Observable
final class AppModel {
    var selectedModule: Module? = .smartCare
    private(set) var disk: DiskStatus? = DiskStatus.current()
    let diskName = DiskDetails.current()?.name ?? "Startup Disk"

    let junk = CleanupSession.junk()
    let largeFiles = CleanupSession.largeFiles()
    let duplicates = CleanupSession.duplicates(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
    let uninstaller = UninstallerModel()
    let launchItems = LaunchItemsModel()
    let maintenance = MaintenanceModel()
    let spaceLens = SpaceLensModel()
    let loginItem = LoginItemModel()
    let malware = CleanupSession(initialMessage: "Loading XProtect rules") { progress in
        await MalwareScanner.standard().scan(progress: progress)
    }
    let stats = SystemStatsModel()
    let realtime = RealtimeMonitorModel()

    init() {
        malware.onScanStart = { [realtime] in realtime.fullScanStarted() }
        malware.onScanFinish = { [realtime] groups in
            if MalwareScanner.scannedEveryLocation(groups) { realtime.fullScanFinished() }
        }
    }

    func refreshDisk() {
        disk = DiskStatus.current()
    }
}
