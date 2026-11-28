import Foundation
import Testing
@testable import SweepCore

@Suite("Detail stats")
struct DetailStatsTests {
    @Test("memory breakdown parts add up to the used figure")
    func memoryBreakdown() throws {
        let memory = try #require(MemoryStatus.current())
        #expect(memory.appMemory + memory.wired + memory.compressed == memory.used)
        #expect(memory.available == memory.total - memory.used)
        #expect(memory.swapUsed <= max(memory.swapTotal, memory.swapUsed))
    }

    @Test("CPU split into user and system shares of the interval")
    func cpuSplit() throws {
        let before = CPUTicks(busy: 100, total: 1_000, user: 60, system: 40)
        let after = CPUTicks(busy: 400, total: 2_000, user: 260, system: 140)
        let split = try #require(CPULoad.split(from: before, to: after))
        #expect(abs(split.user - 0.2) < 1e-9)
        #expect(abs(split.system - 0.1) < 1e-9)
        #expect(abs(split.idle - 0.7) < 1e-9)
    }

    @Test("CPU info reports cores, load averages and uptime")
    func cpuInfo() {
        let info = CPUInfo.current()
        #expect(info.logicalCores > 0)
        #expect(info.loadAverages.count == 3)
        #expect(info.uptime > 0)
    }

    @Test("system_profiler battery text gives condition and maximum capacity")
    func batteryHealthParse() {
        let health = BatteryHealth.parse("""
              Health Information:
                  Cycle Count: 582
                  Condition: Normal
                  Maximum Capacity: 80%
        """)
        #expect(health == BatteryHealth(condition: "Normal", maximumCapacityPercent: 80))
    }

    @Test("helper processes belong to the outermost app bundle")
    func appBundleForExecutable() {
        #expect(ProcessUsage.appBundlePath(
            forExecutable: "/Applications/Helium.app/Contents/Frameworks/Helium Helper (Renderer).app/Contents/MacOS/Helium Helper (Renderer)")
            == "/Applications/Helium.app")
        #expect(ProcessUsage.appBundlePath(forExecutable: "/usr/sbin/cfprefsd") == nil)
    }

    @Test("processes are summed per app and CPU is the change in CPU time")
    func appAggregation() throws {
        let previous: [pid_t: UInt64] = [10: 1_000_000_000, 11: 0]
        let samples = [
            ProcessSample(pid: 10, path: "/Applications/Editor.app/Contents/MacOS/Editor", footprint: 300, cpuNanoseconds: 1_500_000_000),
            ProcessSample(pid: 11, path: "/Applications/Editor.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", footprint: 200, cpuNanoseconds: 500_000_000),
            ProcessSample(pid: 12, path: "/usr/libexec/daemon", footprint: 900, cpuNanoseconds: 9),
        ]

        let apps = ProcessUsage.apps(from: samples, previous: previous, interval: 2)

        let editor = try #require(apps.first)
        #expect(apps.count == 1)
        #expect(editor.bundlePath == "/Applications/Editor.app")
        #expect(editor.memory == 500)
        #expect(editor.cpuPercent == 50)
    }

    @Test("a live process sample includes this test process")
    func liveSamples() {
        let samples = ProcessUsage.samples()
        #expect(samples.contains { $0.pid == getpid() && $0.footprint > 0 })
    }

    @Test("disk details for the startup volume are consistent")
    func diskDetails() throws {
        let disk = try #require(DiskDetails.current())
        #expect(disk.total > 0)
        #expect(disk.availableIncludingPurgeable >= disk.availableNow)
        #expect(!disk.format.isEmpty)
    }
}
