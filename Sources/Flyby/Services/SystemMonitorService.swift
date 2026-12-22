import Combine
import Darwin
import Foundation
import IOKit.ps

@MainActor
final class SystemMonitorService: ObservableObject {
    static let shared = SystemMonitorService()

    @Published var cpuUsage: Double = 0
    @Published var ramUsage: Double = 0
    @Published var ramUsedGB: Double = 0
    @Published var ramTotalGB: Double = 0
    @Published var diskUsage: Double = 0
    @Published var diskFreeBytes: Int64 = 0
    @Published var diskTotalBytes: Int64 = 0
    @Published var thermalState: SystemThermalState = .nominal
    @Published var battery: BatteryInfo = .unavailable
    @Published var network: NetworkInfo = .zero
    @Published var memoryPressure: MemoryPressure = .normal
    /// How many CPU samples in a row have been high.
    @Published var highCPUSamples = 0

    @Published private(set) var refreshInterval: Double

    /// Emits once after each metrics cycle finishes applying new values.
    let didUpdate = PassthroughSubject<Void, Never>()

    private var timer: Timer?
    private var previousCPUInfo: host_cpu_load_info?
    private var previousNetwork: NetworkCounterSample?
    private var isRunning = false
    private var isRefreshing = false
    private var cancellables = Set<AnyCancellable>()

    private init() {
        refreshInterval = AppSettings.shared.refreshInterval
        AppSettings.shared.$refreshInterval
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] interval in
                self?.applyInterval(interval)
            }
            .store(in: &cancellables)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        // First synchronous refresh so initial values are available immediately.
        refreshNow()
        startTimer()
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }

    func updateInterval(_ interval: Double) {
        AppSettings.shared.refreshInterval = interval
        applyInterval(AppSettings.shared.refreshInterval)
    }

    private func applyInterval(_ interval: Double) {
        refreshInterval = interval
        if isRunning {
            timer?.invalidate()
            startTimer()
        }
    }

    private func startTimer() {
        let timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAsync() }
        }
        timer.tolerance = min(refreshInterval * 0.1, 1.0)
        self.timer = timer
    }

    private func refreshAsync() {
        guard !isRefreshing else { return }
        isRefreshing = true

        let request = makeMetricsRequest()
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Self.gatherMetrics(request)
            }.value
            guard let self else { return }
            self.apply(result)
            self.isRefreshing = false
        }
    }

    /// Updates immediately (used on startup and when toggling a monitor).
    func refreshNow() {
        apply(Self.gatherMetrics(makeMetricsRequest()))
    }

    /// The footer's verdict on the current readings.
    var signal: SystemSignal {
        let settings = AppSettings.shared
        return SystemSignal.evaluate(SystemSignal.Reading(
            monitorThermal: settings.monitorThermal,
            thermal: thermalState,
            monitorRAM: settings.monitorRAM,
            memoryPressure: memoryPressure,
            monitorCPU: settings.monitorCPU,
            highCPUSamples: highCPUSamples,
            monitorDisk: settings.monitorDisk,
            disk: DiskInfo(totalBytes: diskTotalBytes, freeBytes: diskFreeBytes),
            monitorBattery: settings.monitorBattery,
            battery: battery
        ))
    }

    private func makeMetricsRequest() -> MetricsRequest {
        let settings = AppSettings.shared
        return MetricsRequest(
            monitorCPU: settings.monitorCPU,
            monitorRAM: settings.monitorRAM,
            monitorDisk: settings.monitorDisk,
            monitorThermal: settings.monitorThermal,
            monitorBattery: settings.monitorBattery,
            monitorNetwork: settings.monitorNetwork,
            previousCPU: settings.monitorCPU ? previousCPUInfo : nil,
            previousNetwork: settings.monitorNetwork ? previousNetwork : nil
        )
    }

    private func apply(_ result: MetricsResult) {
        previousCPUInfo = result.nextCPUInfo
        previousNetwork = result.nextNetwork
        cpuUsage = result.cpu
        highCPUSamples = SystemSignal.highCPUSamples(
            after: highCPUSamples, monitoring: AppSettings.shared.monitorCPU, usage: result.cpu
        )
        memoryPressure = result.memoryPressure
        ramUsage = result.ram.usagePercent
        ramUsedGB = result.ram.usedGB
        ramTotalGB = result.ram.totalGB
        diskUsage = result.disk.usagePercent
        diskFreeBytes = result.disk.freeBytes
        diskTotalBytes = result.disk.totalBytes
        thermalState = result.thermal
        battery = result.battery
        network = result.network
        didUpdate.send()
    }

    private struct MetricsRequest: Sendable {
        let monitorCPU: Bool
        let monitorRAM: Bool
        let monitorDisk: Bool
        let monitorThermal: Bool
        let monitorBattery: Bool
        let monitorNetwork: Bool
        let previousCPU: host_cpu_load_info?
        let previousNetwork: NetworkCounterSample?
    }

    private struct MetricsResult: Sendable {
        let cpu: Double
        let nextCPUInfo: host_cpu_load_info?
        let ram: RAMInfo
        let memoryPressure: MemoryPressure
        let disk: DiskInfo
        let thermal: SystemThermalState
        let battery: BatteryInfo
        let network: NetworkInfo
        let nextNetwork: NetworkCounterSample?
    }

    nonisolated private static func gatherMetrics(_ request: MetricsRequest) -> MetricsResult {
        let (cpu, nextCPUInfo): (Double, host_cpu_load_info?)
        if request.monitorCPU {
            (cpu, nextCPUInfo) = getCPUMetrics(previous: request.previousCPU)
        } else {
            (cpu, nextCPUInfo) = (0, nil)
        }

        let ram = request.monitorRAM ? getRAMMetrics() : RAMInfo(totalGB: 0, usedGB: 0, freeGB: 0)
        let memoryPressure = request.monitorRAM ? MemoryPressure.current() : .normal
        let disk = request.monitorDisk ? getDiskMetrics() : DiskInfo(totalBytes: 0, freeBytes: 0)
        let thermal = request.monitorThermal ? getThermalState() : .nominal
        let battery = request.monitorBattery ? getBatteryMetrics() : .unavailable
        let (network, nextNetwork): (NetworkInfo, NetworkCounterSample?) = request.monitorNetwork
            ? getNetworkMetrics(previous: request.previousNetwork)
            : (.zero, nil)

        return MetricsResult(
            cpu: cpu,
            nextCPUInfo: nextCPUInfo,
            ram: ram,
            memoryPressure: memoryPressure,
            disk: disk,
            thermal: thermal,
            battery: battery,
            network: network,
            nextNetwork: nextNetwork
        )
    }

    nonisolated private static func getCPUMetrics(previous: host_cpu_load_info?) -> (Double, host_cpu_load_info?) {
        var cpuLoadInfo = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)

        let result = withUnsafeMutablePointer(to: &cpuLoadInfo) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { pointer in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, pointer, &count)
            }
        }

        guard result == KERN_SUCCESS else { return (0, previous) }

        // First reading: seed `previous` before calculating a delta.
        guard let previous else {
            return (0, cpuLoadInfo)
        }

        let usage = cpuUsageFraction(previous: previous, current: cpuLoadInfo)
        return (usage, cpuLoadInfo)
    }

    /// Computes CPU utilization (0...1) from two consecutive Mach tick snapshots.
    nonisolated static func cpuUsageFraction(previous: host_cpu_load_info, current: host_cpu_load_info) -> Double {
        let deltaUser = max(0, Double(current.cpu_ticks.0) - Double(previous.cpu_ticks.0))
        let deltaSystem = max(0, Double(current.cpu_ticks.1) - Double(previous.cpu_ticks.1))
        let deltaIdle = max(0, Double(current.cpu_ticks.2) - Double(previous.cpu_ticks.2))
        let deltaNice = max(0, Double(current.cpu_ticks.3) - Double(previous.cpu_ticks.3))

        let deltaTotal = deltaUser + deltaSystem + deltaIdle + deltaNice
        guard deltaTotal > 0 else { return 0 }
        return min((deltaUser + deltaSystem + deltaNice) / deltaTotal, 1.0)
    }

    nonisolated private static func getRAMMetrics() -> RAMInfo {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)

        let result = withUnsafeMutablePointer(to: &vmStats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { pointer in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, pointer, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return RAMInfo(totalGB: 0, usedGB: 0, freeGB: 0)
        }

        return ramInfo(
            from: vmStats,
            totalBytes: ProcessInfo.processInfo.physicalMemory,
            pageSize: UInt64(systemPageSize())
        )
    }

    /// Matches macOS Activity Monitor's "Memory Used":
    /// App Memory (`internal - purgeable`) + Wired + Compressed.
    nonisolated static func ramInfo(from vmStats: vm_statistics64, totalBytes: UInt64, pageSize: UInt64) -> RAMInfo {
        guard totalBytes > 0, pageSize > 0 else {
            return RAMInfo(totalGB: 0, usedGB: 0, freeGB: 0)
        }
        let appPages = max(0, Int64(vmStats.internal_page_count) - Int64(vmStats.purgeable_count))
        let wiredPages = Int64(vmStats.wire_count)
        let compressedPages = Int64(vmStats.compressor_page_count)

        let total = Double(totalBytes)
        let usedBytes = min(max(0, Double(appPages + wiredPages + compressedPages) * Double(pageSize)), total)
        let freeBytes = max(0, total - usedBytes)
        let gib: Double = 1_073_741_824

        return RAMInfo(totalGB: total / gib, usedGB: usedBytes / gib, freeGB: freeBytes / gib)
    }

    nonisolated private static func systemPageSize() -> vm_size_t {
        var pageSize: vm_size_t = 0
        let result = host_page_size(mach_host_self(), &pageSize)
        return result == KERN_SUCCESS && pageSize > 0 ? pageSize : vm_kernel_page_size
    }

    nonisolated private static func getDiskMetrics() -> DiskInfo {
        let url = URL(fileURLWithPath: "/")
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]), let total = values.volumeTotalCapacity, total > 0 else {
            return DiskInfo(totalBytes: 0, freeBytes: 0)
        }

        // Matches Finder and macOS Storage (includes purgeable APFS space); falls back to strict free capacity.
        let available = values.volumeAvailableCapacityForImportantUsage
            ?? values.volumeAvailableCapacity.map(Int64.init)
            ?? 0
        let totalBytes = Int64(total)
        let freeBytes = min(max(0, available), totalBytes)

        return DiskInfo(totalBytes: totalBytes, freeBytes: freeBytes)
    }

    nonisolated private static func getThermalState() -> SystemThermalState {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            return .nominal
        case .fair:
            return .fair
        case .serious:
            return .serious
        case .critical:
            return .critical
        @unknown default:
            return .nominal
        }
    }

    nonisolated private static func getBatteryMetrics() -> BatteryInfo {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return .unavailable
        }

        for source in list {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey as String] as? String) == (kIOPSInternalBatteryType as String) else {
                continue
            }
            let current = description[kIOPSCurrentCapacityKey as String] as? Int ?? 0
            let maxCapacity = description[kIOPSMaxCapacityKey as String] as? Int ?? 100
            let charge = maxCapacity > 0 ? min(max(Double(current) / Double(maxCapacity), 0), 1) : 0
            let isCharging = (description[kIOPSIsChargingKey as String] as? Bool) ?? false
            let powerSource = description[kIOPSPowerSourceStateKey as String] as? String
            let isPluggedIn = powerSource == (kIOPSACPowerValue as String)

            let rawTime: Int? = if isCharging {
                description[kIOPSTimeToFullChargeKey as String] as? Int
            } else if !isPluggedIn {
                description[kIOPSTimeToEmptyKey as String] as? Int
            } else {
                nil
            }
            let minutes = rawTime.flatMap { $0 > 0 ? $0 : nil }

            return BatteryInfo(
                isPresent: true,
                chargePercent: charge,
                isCharging: isCharging,
                isPluggedIn: isPluggedIn,
                timeRemainingMinutes: minutes
            )
        }
        return .unavailable
    }

    nonisolated private static func getNetworkMetrics(previous: NetworkCounterSample?) -> (NetworkInfo, NetworkCounterSample?) {
        guard let sample = readNetworkCounters(at: Date()) else { return (.zero, previous) }
        guard let previous else { return (.zero, sample) }
        let elapsed = sample.timestamp.timeIntervalSince(previous.timestamp)
        let info = NetworkInfo.rate(
            previousIn: previous.bytesIn,
            previousOut: previous.bytesOut,
            currentIn: sample.bytesIn,
            currentOut: sample.bytesOut,
            elapsed: elapsed
        )
        return (info, sample)
    }

    nonisolated private static func readNetworkCounters(at date: Date) -> NetworkCounterSample? {
        var ifaddrsPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrsPtr) == 0, let first = ifaddrsPtr else { return nil }
        defer { freeifaddrs(ifaddrsPtr) }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let ifa = current.pointee
            let flags = Int32(ifa.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback,
               let addr = ifa.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let dataPtr = ifa.ifa_data {
                let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                totalIn &+= UInt64(data.ifi_ibytes)
                totalOut &+= UInt64(data.ifi_obytes)
            }
            cursor = ifa.ifa_next
        }
        return NetworkCounterSample(bytesIn: totalIn, bytesOut: totalOut, timestamp: date)
    }

    /// Builds the menu bar title for the enabled monitors. Drops metric labels when only one primary
    /// monitor is active, and appends the thermal icon only when the Mac is running warm.
    nonisolated static func menuBarTitle(
        monitorCPU: Bool,
        cpuUsage: Double,
        monitorRAM: Bool,
        ramUsage: Double,
        monitorDisk: Bool,
        diskFreeBytes: Int64,
        monitorThermal: Bool,
        thermalState: SystemThermalState,
        monitorBattery: Bool = false,
        battery: BatteryInfo = .unavailable,
        monitorNetwork: Bool = false,
        network: NetworkInfo = .zero,
        showMenuBarIcon: Bool,
        locale: Locale
    ) -> String {
        var parts: [String] = []
        let showBattery = monitorBattery && battery.isPresent
        let labeled = [monitorCPU, monitorRAM, monitorDisk, showBattery, monitorNetwork].filter { $0 }.count > 1
        if monitorCPU {
            parts.append("\(labeled ? "CPU " : "")\(Int(cpuUsage * 100))%")
        }
        if monitorRAM {
            parts.append("\(labeled ? "RAM " : "")\(Int(ramUsage * 100))%")
        }
        if monitorDisk {
            let free = DiskInfo.formatStorage(diskFreeBytes, locale: locale, compact: true)
            parts.append("\(labeled ? "\(L10n.disk) " : "")\(free)")
        }
        if showBattery {
            let suffix = battery.isCharging ? "+" : ""
            parts.append("\(labeled ? "\(L10n.batteryShort) " : "")\(Int((battery.chargePercent * 100).rounded()))%\(suffix)")
        }
        if monitorNetwork {
            let down = NetworkInfo.formatRate(network.bytesInPerSecond, locale: locale, compact: true)
            let up = NetworkInfo.formatRate(network.bytesOutPerSecond, locale: locale, compact: true)
            parts.append("↓\(down) ↑\(up)")
        }
        if monitorThermal && thermalState != .nominal {
            parts.append(thermalState.icon)   // only shown when the Mac is running warm
        }

        return parts.isEmpty ? (showMenuBarIcon ? "" : "Flyby") : " " + parts.joined(separator: " · ")
    }
}

struct NetworkCounterSample: Sendable {
    let bytesIn: UInt64
    let bytesOut: UInt64
    let timestamp: Date
}

struct BatteryInfo: Equatable, Sendable {
    var isPresent: Bool
    var chargePercent: Double
    var isCharging: Bool
    var isPluggedIn: Bool
    var timeRemainingMinutes: Int?

    static let unavailable = BatteryInfo(
        isPresent: false,
        chargePercent: 0,
        isCharging: false,
        isPluggedIn: false,
        timeRemainingMinutes: nil
    )

    static func formatTimeRemaining(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        let hours = clamped / 60
        let mins = clamped % 60
        if hours > 0 {
            return "\(hours)h \(String(format: "%02d", mins))m"
        }
        return "\(mins)m"
    }
}

struct NetworkInfo: Equatable, Sendable {
    var bytesInPerSecond: Double
    var bytesOutPerSecond: Double

    static let zero = NetworkInfo(bytesInPerSecond: 0, bytesOutPerSecond: 0)

    /// Total throughput normalized against 10 MB/s for the telemetry ring gauge.
    var gaugeFraction: Double {
        let total = bytesInPerSecond + bytesOutPerSecond
        guard total > 0 else { return 0 }
        // Logarithmic fill from 1 KB/s to 100 MB/s so both light browsing and fast downloads read clearly.
        let logMin = log10(1_000.0)
        let logMax = log10(100_000_000.0)
        let normalized = (log10(max(total, 1_000.0)) - logMin) / (logMax - logMin)
        return min(max(normalized, 0.05), 1.0)
    }

    static func rate(
        previousIn: UInt64,
        previousOut: UInt64,
        currentIn: UInt64,
        currentOut: UInt64,
        elapsed: TimeInterval
    ) -> NetworkInfo {
        guard elapsed > 0 else { return .zero }
        let deltaIn = currentIn >= previousIn ? Double(currentIn - previousIn) : 0
        let deltaOut = currentOut >= previousOut ? Double(currentOut - previousOut) : 0
        return NetworkInfo(
            bytesInPerSecond: deltaIn / elapsed,
            bytesOutPerSecond: deltaOut / elapsed
        )
    }

    static func formatRate(_ bytesPerSecond: Double, locale: Locale, compact: Bool = false) -> String {
        let clamped = max(0, bytesPerSecond)
        let kb: Double = 1_000
        let mb: Double = 1_000_000
        let gb: Double = 1_000_000_000

        if clamped >= gb {
            let value = clamped / gb
            let formatted = value.formatted(.number.precision(.fractionLength(1)).locale(locale))
            return compact ? "\(formatted)G" : "\(formatted) GB/s"
        }
        if clamped >= mb {
            let value = clamped / mb
            let decimals = value >= 10 ? 0 : 1
            let formatted = value.formatted(.number.precision(.fractionLength(decimals)).locale(locale))
            return compact ? "\(formatted)M" : "\(formatted) MB/s"
        }
        let value = clamped / kb
        let formatted = value.formatted(.number.precision(.fractionLength(0)).locale(locale))
        return compact ? "\(formatted)K" : "\(formatted) KB/s"
    }
}

struct RAMInfo: Sendable {
    var totalGB: Double
    var usedGB: Double
    var freeGB: Double

    var usagePercent: Double {
        guard totalGB > 0 else { return 0 }
        return usedGB / totalGB
    }
}

struct DiskInfo: Equatable, Sendable {
    var totalBytes: Int64
    var freeBytes: Int64

    var usedBytes: Int64 {
        guard totalBytes > 0 else { return 0 }
        let clampedFree = min(max(0, freeBytes), totalBytes)
        return totalBytes - clampedFree
    }

    var usagePercent: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes)
    }

    /// Formats a byte count using macOS decimal storage units (1 GB = 10⁹ bytes, 1 TB = 10¹² bytes),
    /// matching Finder and System Settings → Storage.
    static func formatStorage(_ bytes: Int64, locale: Locale, compact: Bool = false) -> String {
        let clamped = max(0, bytes)
        let megabyte: Double = 1_000_000
        let gigabyte: Double = 1_000_000_000
        let terabyte: Double = 1_000_000_000_000

        if Double(clamped) >= 999.5 * gigabyte {
            let value = Double(clamped) / terabyte
            let decimals = value >= 99.95 ? 0 : 1
            let formatted = value.formatted(.number.precision(.fractionLength(decimals)).locale(locale))
            return "\(formatted) TB"
        }

        if Double(clamped) >= 999.5 * megabyte {
            let value = Double(clamped) / gigabyte
            let decimals: Int
            if compact {
                decimals = value >= 9.95 ? 0 : 1
            } else {
                decimals = value >= 99.95 ? 0 : 1
            }
            let formatted = value.formatted(.number.precision(.fractionLength(decimals)).locale(locale))
            return "\(formatted) GB"
        }

        let value = Double(clamped) / megabyte
        let formatted = value.formatted(.number.precision(.fractionLength(0)).locale(locale))
        return "\(formatted) MB"
    }
}

enum SystemThermalState: String, CaseIterable, Sendable {
    case nominal = "Nominal"
    case fair = "Fair"
    case serious = "Serious"
    case critical = "Critical"

    var icon: String {
        switch self {
        case .nominal: return "●"
        case .fair: return "◐"
        case .serious: return "◑"
        case .critical: return "◉"
        }
    }

    /// Short label that fits inside a telemetry ring.
    var shortName: String {
        L10n.thermalName(self)
    }

    /// How far up the four states this one is, 1...4 (there is no public temperature API).
    var step: Int {
        (Self.allCases.firstIndex(of: self) ?? 0) + 1
    }
}
