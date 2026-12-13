import Darwin
import Foundation
import Testing
@testable import Flyby

@Suite struct DiskTelemetryTests {
    @Test func usageCalculation() {
        let disk = DiskInfo(totalBytes: 500_000_000_000, freeBytes: 125_000_000_000)
        #expect(disk.usedBytes == 375_000_000_000)
        #expect(disk.usagePercent == 0.75)
    }

    @Test func usageHandlesEdgeCases() {
        let empty = DiskInfo(totalBytes: 0, freeBytes: 0)
        #expect(empty.usedBytes == 0)
        #expect(empty.usagePercent == 0)

        let overFree = DiskInfo(totalBytes: 100_000_000_000, freeBytes: 200_000_000_000)
        #expect(overFree.usedBytes == 0)
        #expect(overFree.usagePercent == 0)

        let negativeFree = DiskInfo(totalBytes: 100_000_000_000, freeBytes: -50)
        #expect(negativeFree.usedBytes == 100_000_000_000)
        #expect(negativeFree.usagePercent == 1.0)
    }

    @Test func formatStorageMatchesDecimalUnitsAndLocale() {
        let pt = Language.ptBR.locale
        let en = Language.en.locale

        #expect(DiskInfo.formatStorage(0, locale: pt) == "0 MB")
        #expect(DiskInfo.formatStorage(-100, locale: pt) == "0 MB")
        #expect(DiskInfo.formatStorage(512_000_000, locale: pt) == "512 MB")
        #expect(DiskInfo.formatStorage(999_500_000, locale: pt) == "1,0 GB")
        #expect(DiskInfo.formatStorage(63_312_991_596, locale: pt) == "63,3 GB")
        #expect(DiskInfo.formatStorage(63_312_991_596, locale: en) == "63.3 GB")
        #expect(DiskInfo.formatStorage(99_950_000_000, locale: en) == "100 GB")
        #expect(DiskInfo.formatStorage(245_107_195_904, locale: pt) == "245 GB")
        #expect(DiskInfo.formatStorage(999_500_000_000, locale: pt) == "1,0 TB")
        #expect(DiskInfo.formatStorage(1_240_000_000_000, locale: pt) == "1,2 TB")
        #expect(DiskInfo.formatStorage(1_240_000_000_000, locale: en) == "1.2 TB")
    }

    @Test func formatStorageCompactMode() {
        let pt = Language.ptBR.locale
        let en = Language.en.locale

        #expect(DiskInfo.formatStorage(4_200_000_000, locale: pt, compact: true) == "4,2 GB")
        #expect(DiskInfo.formatStorage(9_950_000_000, locale: en, compact: true) == "10 GB")
        #expect(DiskInfo.formatStorage(63_312_991_596, locale: pt, compact: true) == "63 GB")
        #expect(DiskInfo.formatStorage(1_240_000_000_000, locale: en, compact: true) == "1.2 TB")
    }

    @Test func menuBarTitleIncludesDiskAndFollowsLanguage() {
        Language.$override.withValue(.ptBR) {
            let title = SystemMonitorService.menuBarTitle(
                monitorCPU: true, cpuUsage: 0.12,
                monitorRAM: true, ramUsage: 0.47,
                monitorDisk: true, diskFreeBytes: 63_312_991_596,
                monitorThermal: true, thermalState: .nominal,
                showMenuBarIcon: true, locale: Language.ptBR.locale
            )
            #expect(title == " CPU 12% · RAM 47% · Disco 63 GB")
        }

        Language.$override.withValue(.en) {
            let title = SystemMonitorService.menuBarTitle(
                monitorCPU: true, cpuUsage: 0.12,
                monitorRAM: true, ramUsage: 0.47,
                monitorDisk: true, diskFreeBytes: 63_312_991_596,
                monitorThermal: true, thermalState: .fair,
                showMenuBarIcon: true, locale: Language.en.locale
            )
            #expect(title == " CPU 12% · RAM 47% · Disk 63 GB · ◐")
        }
    }

    @Test func menuBarTitleDropsLabelWhenOnlyDiskIsActive() {
        Language.$override.withValue(.ptBR) {
            let title = SystemMonitorService.menuBarTitle(
                monitorCPU: false, cpuUsage: 0.5,
                monitorRAM: false, ramUsage: 0.5,
                monitorDisk: true, diskFreeBytes: 63_312_991_596,
                monitorThermal: true, thermalState: .nominal,
                showMenuBarIcon: true, locale: Language.ptBR.locale
            )
            #expect(title == " 63 GB")
        }
    }

    @Test func menuBarTitleFallsBackWhenAllMonitorsAreOff() {
        let withIcon = SystemMonitorService.menuBarTitle(
            monitorCPU: false, cpuUsage: 0,
            monitorRAM: false, ramUsage: 0,
            monitorDisk: false, diskFreeBytes: 0,
            monitorThermal: false, thermalState: .nominal,
            showMenuBarIcon: true, locale: Language.en.locale
        )
        #expect(withIcon == "")

        let withoutIcon = SystemMonitorService.menuBarTitle(
            monitorCPU: false, cpuUsage: 0,
            monitorRAM: false, ramUsage: 0,
            monitorDisk: false, diskFreeBytes: 0,
            monitorThermal: false, thermalState: .nominal,
            showMenuBarIcon: false, locale: Language.en.locale
        )
        #expect(withoutIcon == "Flyby")
    }

    @Test func cpuUsageFractionComputesDeltasAndHandlesZeroDelta() {
        let prev = host_cpu_load_info(cpu_ticks: (100, 50, 250, 0))
        let curr = host_cpu_load_info(cpu_ticks: (130, 70, 300, 0))
        // active delta = 30 + 20 = 50, idle delta = 50, total = 100 -> 0.5
        #expect(SystemMonitorService.cpuUsageFraction(previous: prev, current: curr) == 0.5)

        // Identical snapshots yield 0 instead of NaN.
        #expect(SystemMonitorService.cpuUsageFraction(previous: prev, current: prev) == 0)
    }

    @Test func ramUsagePercentHandlesNormalAndZeroTotal() {
        let normal = RAMInfo(totalGB: 16, usedGB: 12, freeGB: 4)
        #expect(normal.usagePercent == 0.75)

        let zero = RAMInfo(totalGB: 0, usedGB: 4, freeGB: 0)
        #expect(zero.usagePercent == 0)
    }

    @Test func ramInfoMatchesActivityMonitorFormula() {
        var stats = vm_statistics64()
        // 16 KiB pages (Apple Silicon): 65_536 pages = 1 GiB.
        let pageSize: UInt64 = 16_384
        let oneGiB: UInt64 = 1_073_741_824
        stats.internal_page_count = 65_536 * 5      // 5 GiB internal
        stats.purgeable_count = 65_536 * 1          // 1 GiB purgeable -> 4 GiB App Memory
        stats.wire_count = 65_536 * 2               // 2 GiB Wired
        stats.compressor_page_count = 65_536 * 2    // 2 GiB Compressed
        // Total Used = 4 + 2 + 2 = 8 GiB out of 16 GiB (50%).

        let info = SystemMonitorService.ramInfo(from: stats, totalBytes: oneGiB * 16, pageSize: pageSize)
        #expect(abs(info.totalGB - 16.0) < 0.001)
        #expect(abs(info.usedGB - 8.0) < 0.001)
        #expect(abs(info.freeGB - 8.0) < 0.001)
        #expect(abs(info.usagePercent - 0.5) < 0.001)
    }

    @Test func batteryTimeFormattingAndMenuBarTitle() {
        #expect(BatteryInfo.formatTimeRemaining(185) == "3h 05m")
        #expect(BatteryInfo.formatTimeRemaining(42) == "42m")
        #expect(BatteryInfo.formatTimeRemaining(-5) == "0m")

        let bat = BatteryInfo(isPresent: true, chargePercent: 0.84, isCharging: true, isPluggedIn: true, timeRemainingMinutes: 30)
        let net = NetworkInfo(bytesInPerSecond: 1_500_000, bytesOutPerSecond: 240_000)

        Language.$override.withValue(.en) {
            let title = SystemMonitorService.menuBarTitle(
                monitorCPU: true, cpuUsage: 0.1,
                monitorRAM: false, ramUsage: 0,
                monitorDisk: false, diskFreeBytes: 0,
                monitorThermal: false, thermalState: .nominal,
                monitorBattery: true, battery: bat,
                monitorNetwork: true, network: net,
                showMenuBarIcon: true, locale: Language.en.locale
            )
            #expect(title == " CPU 10% · Bat 84%+ · ↓1.5M ↑240K")
        }
    }

    @Test func networkRateAndFormatting() {
        let rate = NetworkInfo.rate(previousIn: 1_000, previousOut: 500, currentIn: 2_001_000, currentOut: 500_500, elapsed: 2.0)
        #expect(abs(rate.bytesInPerSecond - 1_000_000) < 0.01)
        #expect(abs(rate.bytesOutPerSecond - 250_000) < 0.01)

        // Counter wrap / reset yields zero instead of negative/overflow.
        let wrapped = NetworkInfo.rate(previousIn: 5_000, previousOut: 5_000, currentIn: 100, currentOut: 200, elapsed: 1.0)
        #expect(wrapped == .zero)

        let en = Language.en.locale
        #expect(NetworkInfo.formatRate(0, locale: en) == "0 KB/s")
        #expect(NetworkInfo.formatRate(240_000, locale: en) == "240 KB/s")
        #expect(NetworkInfo.formatRate(2_400_000, locale: en) == "2.4 MB/s")
        #expect(NetworkInfo.formatRate(12_400_000, locale: en, compact: true) == "12M")
        #expect(NetworkInfo.formatRate(1_200_000_000, locale: en) == "1.2 GB/s")
    }

    @Test func processMonitorGroupsAppHelpersAndSortsByMetric() {
        let sample = """
          101  12.5  524288 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
          102  25.0  1048576 /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper
          200  40.0  262144 /usr/bin/swift-frontend
          300   0.0  2097152 /Applications/Xcode.app/Contents/MacOS/Xcode
        """

        let topCPU = ProcessMonitor.topProcesses(fromPSOutput: sample, for: .cpu, limit: 2)
        #expect(topCPU.map(\.name) == ["swift-frontend", "Google Chrome"])
        #expect(abs(topCPU[1].cpuPercent - 37.5) < 0.01)

        let topRAM = ProcessMonitor.topProcesses(fromPSOutput: sample, for: .memory, limit: 2)
        #expect(topRAM.map(\.name) == ["Xcode", "Google Chrome"])
        #expect(topRAM[1].memoryBytes == (524_288 + 1_048_576) * 1024)
    }
}
