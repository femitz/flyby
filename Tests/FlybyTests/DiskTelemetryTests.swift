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
}
