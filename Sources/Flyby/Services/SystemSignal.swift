import Darwin

/// The kernel's own verdict on memory (`kern.memorystatus_vm_pressure_level`). Used % says little:
/// macOS healthily sits above 80%.
enum MemoryPressure: Int32, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4

    static func current() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        return MemoryPressure(rawValue: level) ?? .normal
    }
}

/// What the footer says about the Mac right now.
enum SystemSignal: Equatable, Sendable {
    case steady
    case thermal(SystemThermalState)
    case memory
    case cpu
    case disk
    case battery

    /// Everything the verdict depends on. The defaults describe a healthy Mac.
    struct Reading {
        var monitorThermal = true
        var thermal = SystemThermalState.nominal
        var monitorRAM = true
        var memoryPressure = MemoryPressure.normal
        var monitorCPU = true
        var highCPUSamples = 0
        var monitorDisk = true
        var disk = DiskInfo(totalBytes: 0, freeBytes: 0)
        var monitorBattery = true
        var battery = BatteryInfo.unavailable
    }

    /// How many CPU samples in a row must be high: a single one is noise.
    nonisolated static let sustainedCPUSamples = 3

    /// The length of the current run of high CPU samples, after one more sample.
    nonisolated static func highCPUSamples(after previous: Int, monitoring: Bool, usage: Double) -> Int {
        monitoring && usage >= 0.9 ? previous + 1 : 0
    }

    /// The most serious condition among the monitors the user enabled.
    nonisolated static func evaluate(_ reading: Reading) -> SystemSignal {
        let thermal = reading.monitorThermal ? reading.thermal : .nominal
        let pressure = reading.monitorRAM ? reading.memoryPressure : .normal

        if thermal == .critical { return .thermal(thermal) }
        if pressure == .critical { return .memory }
        if thermal == .serious { return .thermal(thermal) }
        if pressure == .warning { return .memory }
        if reading.monitorBattery, reading.battery.isPresent, !reading.battery.isPluggedIn,
           reading.battery.chargePercent <= 0.10 {
            return .battery
        }
        if reading.monitorDisk, reading.disk.totalBytes > 0,
           Double(reading.disk.freeBytes) < Double(reading.disk.totalBytes) * 0.05 {
            return .disk
        }
        if reading.monitorCPU, reading.highCPUSamples >= sustainedCPUSamples { return .cpu }
        return .steady
    }

    /// The process list that names who is behind this signal, when one does.
    var culpritMetric: TopProcessMetric? {
        switch self {
        case .memory: return .memory
        case .cpu: return .cpu
        case .steady, .thermal, .disk, .battery: return nil
        }
    }
}
