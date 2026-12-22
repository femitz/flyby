import Testing
@testable import Flyby

@Suite struct SystemSignalTests {
    private static let fullDisk = DiskInfo(totalBytes: 1_000, freeBytes: 49)
    private static let lowBattery = BatteryInfo(
        isPresent: true, chargePercent: 0.10, isCharging: false, isPluggedIn: false, timeRemainingMinutes: nil
    )

    private static func everythingWrong() -> SystemSignal.Reading {
        SystemSignal.Reading(
            thermal: .critical, memoryPressure: .critical, highCPUSamples: 3,
            disk: fullDisk, battery: lowBattery
        )
    }

    @Test func aHealthyMacIsSteady() {
        #expect(SystemSignal.evaluate(SystemSignal.Reading()) == .steady)
    }

    /// Fixes the worst condition one at a time and watches the next one surface.
    @Test func theMostSeriousConditionWins() {
        var reading = Self.everythingWrong()
        #expect(SystemSignal.evaluate(reading) == .thermal(.critical))
        reading.thermal = .serious
        #expect(SystemSignal.evaluate(reading) == .memory)
        reading.memoryPressure = .warning
        #expect(SystemSignal.evaluate(reading) == .thermal(.serious))
        reading.thermal = .fair
        #expect(SystemSignal.evaluate(reading) == .memory)
        reading.memoryPressure = .normal
        #expect(SystemSignal.evaluate(reading) == .battery)
        reading.battery.isPluggedIn = true
        #expect(SystemSignal.evaluate(reading) == .disk)
        reading.disk.freeBytes = 50
        #expect(SystemSignal.evaluate(reading) == .cpu)
        reading.highCPUSamples = 2
        #expect(SystemSignal.evaluate(reading) == .steady)
    }

    @Test func disabledMonitorsAreIgnored() {
        var reading = Self.everythingWrong()
        reading.monitorThermal = false
        reading.monitorRAM = false
        reading.monitorBattery = false
        reading.monitorDisk = false
        reading.monitorCPU = false
        #expect(SystemSignal.evaluate(reading) == .steady)
    }

    @Test func cpuNeedsThreeHighSamplesInARow() {
        func signal(after usages: [Double], monitoring: [Bool]? = nil) -> SystemSignal {
            var samples = 0
            for (index, usage) in usages.enumerated() {
                samples = SystemSignal.highCPUSamples(
                    after: samples, monitoring: monitoring?[index] ?? true, usage: usage
                )
            }
            return SystemSignal.evaluate(SystemSignal.Reading(highCPUSamples: samples))
        }

        #expect(signal(after: [0.95, 0.99]) == .steady)
        #expect(signal(after: [0.90, 0.95, 0.99]) == .cpu)
        #expect(signal(after: [0.95, 0.95, 0.89]) == .steady)
        #expect(signal(after: [0.95, 0.95, 0.5, 0.95, 0.95]) == .steady)
        #expect(signal(after: [0.95, 0.95, 0.95], monitoring: [true, false, true]) == .steady)
    }

    @Test func aDiskOfUnknownSizeIsNotFull() {
        let reading = SystemSignal.Reading(disk: DiskInfo(totalBytes: 0, freeBytes: 0))
        #expect(SystemSignal.evaluate(reading) == .steady)
    }
}
