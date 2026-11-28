import Darwin
import Foundation
import IOKit
import IOKit.ps

public struct MemoryStatus: Sendable {
    /// 0 to 100, as Activity Monitor's memory pressure: how hard macOS is working to find free memory.
    public let pressurePercent: Int
    public let total: Int64
    /// The three parts of Activity Monitor's "Memory Used".
    public let appMemory: Int64
    public let wired: Int64
    public let compressed: Int64
    public let swapUsed: Int64
    public let swapTotal: Int64

    public var used: Int64 { appMemory + wired + compressed }
    public var available: Int64 { total - used }

    public static func current() -> MemoryStatus? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0,
              let stats = vmStatistics() else { return nil }
        let pageSize = Int64(sysconf(_SC_PAGESIZE))
        let swap = swapUsage()
        return MemoryStatus(
            pressurePercent: pressure(fromAvailableLevel: Int(level)),
            total: Int64(ProcessInfo.processInfo.physicalMemory),
            appMemory: max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * pageSize,
            wired: Int64(stats.wire_count) * pageSize,
            compressed: Int64(stats.compressor_page_count) * pageSize,
            swapUsed: swap.used, swapTotal: swap.total)
    }

    /// `kern.memorystatus_level` is the percentage of memory still available.
    static func pressure(fromAvailableLevel level: Int) -> Int {
        min(100, max(0, 100 - level))
    }

    static func vmStatistics() -> vm_statistics64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        return result == KERN_SUCCESS ? stats : nil
    }

    static func swapUsage() -> (used: Int64, total: Int64) {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return (0, 0) }
        return (Int64(usage.xsu_used), Int64(usage.xsu_total))
    }
}

public struct CPUTicks: Sendable, Equatable {
    public let busy: UInt64
    public let total: UInt64
    public let user: UInt64
    public let system: UInt64

    public init(busy: UInt64, total: UInt64, user: UInt64 = 0, system: UInt64 = 0) {
        self.busy = busy
        self.total = total
        self.user = user
        self.system = system
    }
}

public struct CPUSplit: Sendable, Equatable {
    public let user: Double
    public let system: Double
    public let idle: Double
}

/// CPU load needs two samples: the kernel reports cumulative ticks since boot.
public enum CPULoad {
    public static func readTicks() -> CPUTicks? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var busy: UInt64 = 0, total: UInt64 = 0, user: UInt64 = 0, system: UInt64 = 0
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            func ticks(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[base + Int(state)])) }
            let used = ticks(CPU_STATE_USER) + ticks(CPU_STATE_SYSTEM) + ticks(CPU_STATE_NICE)
            busy += used
            total += used + ticks(CPU_STATE_IDLE)
            user += ticks(CPU_STATE_USER) + ticks(CPU_STATE_NICE)
            system += ticks(CPU_STATE_SYSTEM)
        }
        return CPUTicks(busy: busy, total: total, user: user, system: system)
    }

    /// User, system and idle shares of the time between two samples (Activity Monitor's CPU split).
    public static func split(from old: CPUTicks, to new: CPUTicks) -> CPUSplit? {
        guard new.total > old.total, new.user >= old.user, new.system >= old.system else { return nil }
        let elapsed = Double(new.total - old.total)
        let user = Double(new.user - old.user) / elapsed
        let system = Double(new.system - old.system) / elapsed
        return CPUSplit(user: user, system: system, idle: max(0, 1 - user - system))
    }

    /// Fraction of time busy between two samples, 0 to 1; nil when no time passed.
    public static func usage(from old: CPUTicks, to new: CPUTicks) -> Double? {
        guard new.total > old.total, new.busy >= old.busy else { return nil }
        return Double(new.busy - old.busy) / Double(new.total - old.total)
    }
}

public struct BatteryStatus: Sendable {
    public let percent: Int
    public let isCharging: Bool
    public let isOnPower: Bool
    /// Minutes until empty (on battery) or full (charging); nil while macOS is still estimating.
    public let minutesRemaining: Int?
    public let cycleCount: Int?

    /// Nil on Macs without a battery.
    public static func current() -> BatteryStatus? {
        let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            let isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
            let minutesKey = isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
            let minutes = (description[minutesKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
            return BatteryStatus(
                percent: Int((Double(current) / Double(maximum) * 100).rounded()),
                isCharging: isCharging,
                isOnPower: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                minutesRemaining: minutes,
                cycleCount: cycleCount())
        }
        return nil
    }

    static func cycleCount() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "CycleCount" as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Int
    }
}

/// macOS's own malware protection. Sweep reports it; it does not replace it.
public struct XProtectStatus: Sendable {
    public let launchScansEnabled: Bool
    public let backgroundScansEnabled: Bool
    public let version: String?

    static let bundle = URL(fileURLWithPath: "/Library/Apple/System/Library/CoreServices/XProtect.bundle")

    public static func current() async -> XProtectStatus? {
        guard let result = try? await ProcessRunner.run(executable: "/usr/bin/xprotect", arguments: ["status"]),
              result.status == 0 else { return nil }
        let version = Bundle(url: bundle)?.infoDictionary?["CFBundleShortVersionString"] as? String
        return parse(result.stdout, version: version)
    }

    static func parse(_ output: String, version: String?) -> XProtectStatus {
        func enabled(_ label: String) -> Bool {
            output.split(separator: "\n").contains { $0.localizedCaseInsensitiveContains(label) && $0.hasSuffix("enabled") }
        }
        return XProtectStatus(launchScansEnabled: enabled("launch scans"),
                              backgroundScansEnabled: enabled("background scans"),
                              version: version)
    }
}
