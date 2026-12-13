import Combine
import Darwin
import Foundation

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

    @Published private(set) var refreshInterval: Double

    /// Emits once after each metrics cycle finishes applying new values.
    let didUpdate = PassthroughSubject<Void, Never>()

    private var timer: Timer?
    private var previousCPUInfo: host_cpu_load_info?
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

    private func makeMetricsRequest() -> MetricsRequest {
        let settings = AppSettings.shared
        return MetricsRequest(
            monitorCPU: settings.monitorCPU,
            monitorRAM: settings.monitorRAM,
            monitorDisk: settings.monitorDisk,
            monitorThermal: settings.monitorThermal,
            previousCPU: settings.monitorCPU ? previousCPUInfo : nil
        )
    }

    private func apply(_ result: MetricsResult) {
        previousCPUInfo = result.nextCPUInfo
        cpuUsage = result.cpu
        ramUsage = result.ram.usagePercent
        ramUsedGB = result.ram.usedGB
        ramTotalGB = result.ram.totalGB
        diskUsage = result.disk.usagePercent
        diskFreeBytes = result.disk.freeBytes
        diskTotalBytes = result.disk.totalBytes
        thermalState = result.thermal
        didUpdate.send()
    }

    private struct MetricsRequest: Sendable {
        let monitorCPU: Bool
        let monitorRAM: Bool
        let monitorDisk: Bool
        let monitorThermal: Bool
        let previousCPU: host_cpu_load_info?
    }

    private struct MetricsResult: Sendable {
        let cpu: Double
        let nextCPUInfo: host_cpu_load_info?
        let ram: RAMInfo
        let disk: DiskInfo
        let thermal: SystemThermalState
    }

    nonisolated private static func gatherMetrics(_ request: MetricsRequest) -> MetricsResult {
        let (cpu, nextCPUInfo): (Double, host_cpu_load_info?)
        if request.monitorCPU {
            (cpu, nextCPUInfo) = getCPUMetrics(previous: request.previousCPU)
        } else {
            (cpu, nextCPUInfo) = (0, nil)
        }

        let ram = request.monitorRAM ? getRAMMetrics() : RAMInfo(totalGB: 0, usedGB: 0, freeGB: 0)
        let disk = request.monitorDisk ? getDiskMetrics() : DiskInfo(totalBytes: 0, freeBytes: 0)
        let thermal = request.monitorThermal ? getThermalState() : .nominal
        return MetricsResult(cpu: cpu, nextCPUInfo: nextCPUInfo, ram: ram, disk: disk, thermal: thermal)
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

        let pageSize = Double(systemPageSize())
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalBytes / 1_073_741_824

        // Approximate the memory footprint shown by Activity Monitor:
        // treat free, inactive, and speculative pages as available memory.
        let freePages = Double(vmStats.free_count)
        let inactivePages = Double(vmStats.inactive_count)
        let speculativePages = Double(vmStats.speculative_count)

        let availableBytes = (freePages + inactivePages + speculativePages) * pageSize
        let usedBytes = max(0, totalBytes - min(availableBytes, totalBytes))
        let usedGB = usedBytes / 1_073_741_824
        let freeGB = max(0, totalBytes - usedBytes) / 1_073_741_824

        return RAMInfo(totalGB: totalGB, usedGB: usedGB, freeGB: freeGB)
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
        showMenuBarIcon: Bool,
        locale: Locale
    ) -> String {
        var parts: [String] = []
        let labeled = [monitorCPU, monitorRAM, monitorDisk].filter { $0 }.count > 1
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
        if monitorThermal && thermalState != .nominal {
            parts.append(thermalState.icon)   // only shown when the Mac is running warm
        }

        return parts.isEmpty ? (showMenuBarIcon ? "" : "Flyby") : " " + parts.joined(separator: " · ")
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

    /// Ring fill for the thermal gauge (there is no public temperature API).
    var fraction: Double {
        switch self {
        case .nominal: return 0.25
        case .fair: return 0.5
        case .serious: return 0.75
        case .critical: return 1.0
        }
    }
}
