import Darwin
import Foundation

public struct ProcessSample: Sendable {
    public let pid: pid_t
    public let path: String
    /// Physical footprint, the figure Activity Monitor shows in its Memory column.
    public let footprint: UInt64
    /// User plus system CPU time since the process started.
    public let cpuNanoseconds: UInt64
}

/// One app with all of its helper processes counted together, the way people think of it.
public struct AppUsage: Identifiable, Sendable, Equatable {
    public var id: String { bundlePath }
    public let bundlePath: String
    public let name: String
    public let memory: Int64
    /// Percent of one core, as Activity Monitor shows it (can pass 100 on multi-core work); nil on the first sample.
    public let cpuPercent: Double?
    public let pids: [pid_t]
}

public enum ProcessUsage {
    /// Reads every process this user can inspect. Other users' processes are skipped: reading them needs root.
    public static func samples() -> [ProcessSample] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(capacity) * 2)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let ticksToNanos = timebase()
        return pids.prefix(max(0, count)).compactMap { pid in
            guard pid > 0, let path = executablePath(pid), let usage = resourceUsage(pid) else { return nil }
            let ticks = usage.ri_user_time + usage.ri_system_time
            return ProcessSample(pid: pid, path: path, footprint: usage.ri_phys_footprint,
                                 cpuNanoseconds: UInt64(Double(ticks) * ticksToNanos))
        }
    }

    /// Groups processes by app bundle. CPU is the change in CPU time since `previous` over `interval` seconds.
    public static func apps(from samples: [ProcessSample], previous: [pid_t: UInt64]?, interval: Double) -> [AppUsage] {
        let byApp = Dictionary(grouping: samples.compactMap { sample in
            appBundlePath(forExecutable: sample.path).map { ($0, sample) }
        }, by: \.0)
        return byApp.map { bundlePath, entries in
            let processes = entries.map(\.1)
            var cpu: Double?
            if let previous, interval > 0 {
                let nanos = processes.reduce(0.0) { sum, process in
                    guard let before = previous[process.pid], process.cpuNanoseconds >= before else { return sum }
                    return sum + Double(process.cpuNanoseconds - before)
                }
                cpu = nanos / (interval * 1_000_000_000) * 100
            }
            return AppUsage(bundlePath: bundlePath, name: displayName(bundlePath),
                            memory: Int64(processes.reduce(0) { $0 + $1.footprint }),
                            cpuPercent: cpu, pids: processes.map(\.pid))
        }
    }

    /// The outermost `.app` in an executable's path: a browser's renderer helper counts as the browser.
    static func appBundlePath(forExecutable path: String) -> String? {
        let components = (path as NSString).pathComponents
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return NSString.path(withComponents: Array(components[...index]))
    }

    static func displayName(_ bundlePath: String) -> String {
        let name = FileManager.default.displayName(atPath: bundlePath)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func resourceUsage(_ pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info : nil
    }

    /// `ri_user_time` and `ri_system_time` are Mach ticks; on Apple silicon a tick is not a nanosecond.
    private static func timebase() -> Double {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom != 0 else { return 1 }
        return Double(info.numer) / Double(info.denom)
    }
}
