import Darwin
import Foundation
import IOKit
import IOKit.ps

public struct CPUInfo: Sendable {
    public let logicalCores: Int
    /// Apple silicon reports performance and efficiency cores separately; nil on Intel.
    public let performanceCores: Int?
    public let efficiencyCores: Int?
    /// 1, 5 and 15 minute load averages: runnable threads, as `uptime` reports them.
    public let loadAverages: [Double]
    /// Time since the Mac started, sleep included.
    public let uptime: TimeInterval

    public static func current() -> CPUInfo {
        var averages = [Double](repeating: 0, count: 3)
        let count = getloadavg(&averages, 3)
        return CPUInfo(
            logicalCores: ProcessInfo.processInfo.activeProcessorCount,
            performanceCores: sysctlInt("hw.perflevel0.logicalcpu"),
            efficiencyCores: sysctlInt("hw.perflevel1.logicalcpu"),
            loadAverages: count == 3 ? averages : [],
            uptime: timeSinceBoot() ?? ProcessInfo.processInfo.systemUptime)
    }

    /// `systemUptime` stops while the Mac sleeps, so the boot date is used instead.
    private static func timeSinceBoot() -> TimeInterval? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        return Date().timeIntervalSince1970 - TimeInterval(boot.tv_sec)
    }

    static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }
}

/// Battery condition as System Settings shows it. macOS 27 no longer exposes the raw
/// capacities in the IORegistry, so this comes from Apple's `system_profiler`.
public struct BatteryHealth: Sendable, Equatable {
    public let condition: String?
    public let maximumCapacityPercent: Int?

    public static func current() async -> BatteryHealth? {
        guard let result = try? await ProcessRunner.run(
            executable: "/usr/sbin/system_profiler", arguments: ["SPPowerDataType"], timeout: .seconds(10)),
            result.status == 0 else { return nil }
        let health = parse(result.stdout)
        return health.condition == nil && health.maximumCapacityPercent == nil ? nil : health
    }

    static func parse(_ text: String) -> BatteryHealth {
        func value(_ label: String) -> String? {
            text.split(separator: "\n")
                .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix(label + ":") }
                .map { String($0.split(separator: ":", maxSplits: 1)[1]).trimmingCharacters(in: .whitespaces) }
        }
        let capacity = value("Maximum Capacity").flatMap { Int($0.replacingOccurrences(of: "%", with: "")) }
        return BatteryHealth(condition: value("Condition"), maximumCapacityPercent: capacity)
    }
}

/// Live electrical readings for the battery and the connected adapter.
public struct PowerDetails: Sendable {
    public let adapterWatts: Int?
    public let adapterName: String?
    /// Positive while charging, negative while discharging.
    public let batteryWatts: Double?

    public static func current() -> PowerDetails {
        var watts: Int?, name: String?
        if let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            watts = adapter[kIOPSPowerAdapterWattsKey] as? Int
            name = adapter["Description"] as? String
        }
        return PowerDetails(adapterWatts: watts, adapterName: name, batteryWatts: batteryWatts())
    }

    static func batteryWatts() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func property(_ key: String) -> Int? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int
        }
        guard let millivolts = property("Voltage"), let milliamps = property("Amperage") else { return nil }
        return Double(millivolts) * Double(milliamps) / 1_000_000
    }
}

public struct DiskDetails: Sendable {
    public let name: String
    public let format: String
    public let total: Int64
    /// Free right now.
    public let availableNow: Int64
    /// Free once macOS clears purgeable files (caches, iCloud copies) it can remove on demand.
    public let availableIncludingPurgeable: Int64

    public var used: Int64 { total - availableIncludingPurgeable }
    public var purgeable: Int64 { max(0, availableIncludingPurgeable - availableNow) }

    public static func current(volume: URL = URL(fileURLWithPath: "/")) -> DiskDetails? {
        guard let values = try? volume.resourceValues(forKeys: [
            .volumeLocalizedNameKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ]), let total = values.volumeTotalCapacity, let now = values.volumeAvailableCapacity,
              let important = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return DiskDetails(name: values.volumeLocalizedName ?? "Startup Disk",
                           format: values.volumeLocalizedFormatDescription ?? "",
                           total: Int64(total), availableNow: Int64(now),
                           availableIncludingPurgeable: max(important, Int64(now)))
    }
}
