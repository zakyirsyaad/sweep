import Foundation

/// A fixed maintenance command. Commands are constants, never built from user
/// input, so passing them to a shell with administrator rights cannot be injected.
public struct MaintenanceTask: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let command: String
    public let needsAdministrator: Bool

    public static let all: [MaintenanceTask] = [
        MaintenanceTask(
            id: "flush-dns", title: "Flush DNS Cache",
            detail: "Clears cached domain lookups. Helps when websites fail to load after a network change.",
            command: "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder",
            needsAdministrator: true),
        MaintenanceTask(
            id: "purge-memory", title: "Free Up Inactive Memory",
            detail: "Asks macOS to drop file caches held in RAM. Apps may feel slower for a moment while caches refill.",
            command: "/usr/sbin/purge", needsAdministrator: true),
        MaintenanceTask(
            id: "thin-snapshots", title: "Thin Time Machine Local Snapshots",
            detail: "Reclaims up to 20 GB held by local Time Machine snapshots. Backups on your backup disk are not touched.",
            command: "/usr/bin/tmutil thinlocalsnapshots / 21474836480 4", needsAdministrator: true),
        MaintenanceTask(
            id: "reindex-spotlight", title: "Reindex Spotlight",
            detail: "Rebuilds the search index for the startup disk. Searches are incomplete until indexing finishes.",
            command: "/usr/bin/mdutil -E /", needsAdministrator: true),
        MaintenanceTask(
            id: "rebuild-launch-services", title: "Rebuild Launch Services",
            detail: "Fixes duplicate entries in the Open With menu and apps opening the wrong file types.",
            command: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain system -domain user",
            needsAdministrator: false),
    ]
}

public enum MaintenanceError: Error, Equatable, CustomStringConvertible {
    case cancelledByUser
    case failed(status: Int32, message: String)

    public var description: String {
        switch self {
        case .cancelledByUser: return "The administrator prompt was cancelled."
        case .failed(let status, let message):
            return message.isEmpty ? "The command exited with status \(status)." : message
        }
    }
}

public enum MaintenanceRunner {
    /// osascript's error, as printed, when the user dismisses the password prompt.
    static let userCancelledCode = "(-128)"

    public static func run(_ task: MaintenanceTask) async throws {
        let (executable, arguments) = invocation(for: task)
        let result = try await ProcessRunner.run(executable: executable, arguments: arguments)
        guard result.status != 0 else { return }
        if result.stderr.contains(userCancelledCode) { throw MaintenanceError.cancelledByUser }
        throw MaintenanceError.failed(status: result.status, message: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func invocation(for task: MaintenanceTask) -> (String, [String]) {
        guard task.needsAdministrator else { return ("/bin/sh", ["-c", task.command]) }
        let escaped = task.command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return ("/usr/bin/osascript", ["-e", "do shell script \"\(escaped)\" with administrator privileges"])
    }
}
