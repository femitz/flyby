import AppKit
import SwiftUI

/// The pages of the panel. Each one knows the page it came from, so Back and Esc agree.
enum PanelPage: Equatable {
    case main
    case preferences
    /// The dock profile editor, below Preferences.
    case dockProfiles
    /// The app picker of one dock profile, below the editor.
    case appPicker(profileID: UUID)

    /// The page one level up, or nil on the main page, where Esc closes the panel.
    var parent: PanelPage? {
        switch self {
        case .main: return nil
        case .preferences: return .main
        case .dockProfiles: return .preferences
        case .appPicker: return .dockProfiles
        }
    }
}

/// UI state that outlives a single show/hide of the panel window.
final class PanelState: ObservableObject {
    @Published var page = PanelPage.main
    /// Whether the panel is on screen. The views stay alive while it is closed, so work done
    /// on every refresh has to check this.
    @Published var isVisible = false
    /// The ring whose process drawer is open.
    @Published var inspectedMetric: TopProcessMetric?
    /// Kept here, not in the view, so coming back from the profile editor lands on the same tab.
    @Published var preferencesTab = PreferencesTab.general
    /// Room between the status item and the bottom of the screen, set each time the panel opens.
    @Published var availableHeight: CGFloat = 800
    /// Called with the panel content's size whenever it changes; the controller resizes the window.
    var onSizeChange: ((CGSize) -> Void)?

    /// Goes one page up. Returns false on the main page, where there is nowhere to go.
    @discardableResult
    func goBack() -> Bool {
        guard let parent = page.parent else { return false }
        page = parent
        return true
    }
}

/// The menu bar panel: header, telemetry rings, mixer and footer (see the "Painel na
/// barra de menus" design). Preferences replace the content inside the same panel.
struct PanelView: View {
    @ObservedObject var service: SystemMonitorService
    @ObservedObject var state: PanelState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var updater = UpdateService.shared
    /// Nil until read, and again whenever nothing shows it, so old rows never reappear.
    @State private var processes: ProcessSnapshot?
    @State private var processRefresh: Task<Void, Never>?

    var body: some View {
        Group {
            switch state.page {
            case .main:
                mainContent
            case .preferences:
                PreferencesView(
                    service: service,
                    tab: $state.preferencesTab,
                    maxScrollHeight: state.availableHeight - 40 - 64 - 64,   // panel padding, header, tab bar
                    onBack: { state.goBack() },
                    onOpenDockProfiles: { state.page = .dockProfiles }
                )
            case .dockProfiles, .appPicker:
                DockProfilesView(state: state)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(Brand.casco)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
        .preferredColorScheme(.dark)
        .onAppear { refreshProcesses() }
        .onChange(of: needsProcesses) { needed in
            if needed {
                refreshProcesses()
            } else {
                processes = nil
            }
        }
        .onReceive(service.didUpdate) { _ in refreshProcesses() }
        // Not a preference: on the macOS 27 SDK, onPreferenceChange at the root of this
        // hosting controller stopped firing after the first value, so Preferences never
        // got a taller window.
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { state.onSizeChange?(proxy.size) }
                .onChange(of: proxy.size) { state.onSizeChange?($0) }
        })
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            header

            if !metrics.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    BrandLabel(L10n.telemetry)
                    telemetryRings
                    if let metric = openDrawer {
                        topProcessesDrawer(for: metric)
                    }
                }
                BrandDivider()
            }

            if settings.monitorAppVolume {
                MixerView()
                BrandDivider()
            }

            footer
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            HStack(spacing: 10) {
                FlybyGlyph(ink: Brand.lua, dot: Brand.ignicao, weight: .medium)
                    .frame(width: 24, height: 24)
                Text("flyby")
                    .font(Brand.sans(18, .semibold))
                    .tracking(-0.5)
                    .foregroundStyle(Brand.lua)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                BrandLabel(L10n.missionTime)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("T+ \(Self.missionTime(at: context.date))")
                        .font(Brand.mono(14))
                        .foregroundStyle(Brand.lua)
                }
            }
            .accessibilityElement(children: .combine)
            .help(L10n.sinceBoot)
        }
    }

    /// Time since the Mac booted, formatted like "3d 04:12:07".
    private static func missionTime(at date: Date) -> String {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0 else { return "0d 00:00:00" }

        let total = max(0, Int(date.timeIntervalSince1970) - Int(boot.tv_sec))
        let days = total / 86_400
        let hours = (total / 3_600) % 24
        let minutes = (total / 60) % 60
        let seconds = total % 60
        return String(format: "%dd %02d:%02d:%02d", days, hours, minutes, seconds)
    }

    // MARK: - Telemetry

    private struct Metric: Identifiable {
        let id: String
        let label: String
        let value: String
        let detail: String
        let fraction: Double
        let inspectable: TopProcessMetric?
        var segments: Int? = nil
    }

    private var metrics: [Metric] {
        var result: [Metric] = []
        let locale = settings.language.locale

        if settings.monitorCPU {
            result.append(Metric(
                id: "cpu", label: "CPU",
                value: "\(Int(service.cpuUsage * 100))%",
                detail: "\(ProcessInfo.processInfo.activeProcessorCount) \(L10n.cores)",
                fraction: service.cpuUsage,
                inspectable: .cpu
            ))
        }

        if settings.monitorRAM {
            let used = service.ramUsedGB.formatted(.number.precision(.fractionLength(1)).locale(locale))
            let total = service.ramTotalGB.formatted(.number.precision(.fractionLength(0)).locale(locale))
            result.append(Metric(
                id: "ram", label: L10n.memory,
                value: "\(Int(service.ramUsage * 100))%",
                detail: "\(used) / \(total) GB",
                fraction: service.ramUsage,
                inspectable: .memory
            ))
        }

        if settings.monitorDisk {
            let free = DiskInfo.formatStorage(service.diskFreeBytes, locale: locale)
            result.append(Metric(
                id: "disk", label: L10n.disk,
                value: "\(Int(service.diskUsage * 100))%",
                detail: L10n.diskFree(free),
                fraction: service.diskUsage,
                inspectable: nil
            ))
        }

        if settings.monitorThermal {
            result.append(Metric(
                id: "thermal", label: L10n.thermal,
                value: service.thermalState.shortName,
                detail: L10n.thermalMeaning(service.thermalState),
                fraction: Double(service.thermalState.step) / Double(SystemThermalState.allCases.count),
                inspectable: nil,
                segments: SystemThermalState.allCases.count
            ))
        }

        if settings.monitorBattery && service.battery.isPresent {
            let detail: String
            if let minutes = service.battery.timeRemainingMinutes {
                detail = BatteryInfo.formatTimeRemaining(minutes)
            } else if service.battery.isCharging {
                detail = L10n.batteryCharging
            } else if service.battery.isPluggedIn {
                detail = L10n.batteryPlugged
            } else {
                detail = L10n.batteryOnBattery
            }
            result.append(Metric(
                id: "battery", label: L10n.battery,
                value: "\(Int((service.battery.chargePercent * 100).rounded()))%",
                detail: detail,
                fraction: service.battery.chargePercent,
                inspectable: nil
            ))
        }

        if settings.monitorNetwork {
            let down = NetworkInfo.formatRate(service.network.bytesInPerSecond, locale: locale)
            let up = NetworkInfo.formatRate(service.network.bytesOutPerSecond, locale: locale, compact: true)
            result.append(Metric(
                id: "network", label: L10n.network,
                value: NetworkInfo.formatRate(service.network.bytesInPerSecond, locale: locale, compact: true),
                detail: "↓\(down) · ↑\(up)",
                fraction: service.network.gaugeFraction,
                inspectable: nil
            ))
        }

        return result
    }

    @ViewBuilder
    private var telemetryRings: some View {
        let items = metrics
        if items.count <= 3 {
            HStack(alignment: .top, spacing: 8) {
                ForEach(items) { ring(for: $0) }
            }
        } else if items.count == 4 {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(items.prefix(2)) { ring(for: $0) }
                }
                HStack(alignment: .top, spacing: 8) {
                    ForEach(items.dropFirst(2)) { ring(for: $0) }
                }
            }
        } else {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(items.prefix(3)) { ring(for: $0) }
                }
                HStack(alignment: .top, spacing: 8) {
                    ForEach(items.dropFirst(3)) { ring(for: $0) }
                }
            }
        }
    }

    @ViewBuilder
    private func ring(for metric: Metric) -> some View {
        let selected = metric.inspectable.map { state.inspectedMetric == $0 }
        let content = TelemetryRing(
            fraction: metric.fraction,
            value: metric.value,
            label: metric.label,
            detail: metric.detail,
            segments: metric.segments,
            isExpanded: selected
        )
        .padding(.vertical, 4)

        if let inspectable = metric.inspectable, let selected {
            Button {
                toggleInspection(inspectable)
            } label: {
                content.modifier(InspectableSurface(isSelected: selected))
            }
            .buttonStyle(.plain)
            .help(inspectable == .cpu ? L10n.showTopCPU : L10n.showTopMemory)
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            content
        }
    }

    /// The box behind a clickable ring: filled when its drawer is open, fainter under the pointer.
    private struct InspectableSurface: ViewModifier {
        let isSelected: Bool
        @State private var hovering = false

        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            content
                .background(shape.fill(Brand.vacuo.opacity(isSelected ? 1 : hovering ? 0.5 : 0)))
                .overlay(shape.strokeBorder(Brand.orbita.opacity(isSelected ? 1 : hovering ? 0.7 : 0), lineWidth: 1))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }

    private func toggleInspection(_ metric: TopProcessMetric) {
        state.inspectedMetric = state.inspectedMetric == metric ? nil : metric
    }

    /// The metric whose process drawer shows: turning its monitor off takes the drawer along.
    private var openDrawer: TopProcessMetric? {
        switch state.inspectedMetric {
        case .cpu: return settings.monitorCPU ? .cpu : nil
        case .memory: return settings.monitorRAM ? .memory : nil
        case nil: return nil
        }
    }

    /// `ps` runs only while something on screen shows its result.
    private var needsProcesses: Bool {
        state.isVisible && state.page == .main
            && (openDrawer != nil || service.signal.culpritMetric != nil)
    }

    private func refreshProcesses() {
        guard needsProcesses else { return }
        processRefresh?.cancel()   // so a slow older read never replaces a newer one
        processRefresh = Task {
            let result = await ProcessMonitor.snapshot()
            guard !Task.isCancelled, needsProcesses else { return }
            processes = result
        }
    }

    private func topProcessesDrawer(for metric: TopProcessMetric) -> some View {
        let locale = settings.language.locale
        let rows = processes?[metric] ?? []
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                BrandLabel(metric == .cpu ? L10n.topCPU : L10n.topMemory)
                Spacer()
                Button {
                    ProcessMonitor.openActivityMonitor()
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.activityMonitor)
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(Brand.mono(11))
                    .foregroundStyle(Brand.poeira)
                }
                .buttonStyle(.plain)
            }

            if processes == nil {
                Text(L10n.loadingProcesses)
                    .font(Brand.mono(11))
                    .foregroundStyle(Brand.poeira)
            } else if rows.isEmpty {
                Text(L10n.noActiveProcesses)
                    .font(Brand.mono(11))
                    .foregroundStyle(Brand.poeira)
            } else {
                VStack(spacing: 5) {
                    ForEach(rows) { proc in
                        HStack(spacing: 8) {
                            Text(proc.name)
                                .font(Brand.sans(12, .medium))
                                .foregroundStyle(Brand.lua)
                                .lineLimit(1)
                            Spacer()
                            Text(formatProcessValue(proc, for: metric, locale: locale))
                                .font(Brand.mono(11))
                                .foregroundStyle(Brand.textSoft)
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.vacuo))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
    }

    private func formatProcessValue(_ proc: ProcessEntry, for metric: TopProcessMetric, locale: Locale) -> String {
        switch metric {
        case .cpu:
            let formatted = proc.cpuPercent.formatted(.number.precision(.fractionLength(1)).locale(locale))
            return "\(formatted)%"
        case .memory:
            return DiskInfo.formatStorage(Int64(proc.memoryBytes), locale: locale)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            signalReadout

            Spacer()

            HStack(spacing: 4) {
                Button {
                    state.page = .preferences
                } label: {
                    HStack(spacing: 6) {
                        Text(L10n.preferences)
                        if updater.updateAvailable {
                            Circle().fill(Brand.ignicao).frame(width: 6, height: 6)
                                .accessibilityLabel(L10n.updateAvailable)
                        }
                    }
                }
                Button(L10n.quit) { NSApp.terminate(nil) }
            }
            .buttonStyle(BrandButtonStyle())
        }
    }

    /// The verdict beside the footer buttons: one quiet line when all is well, else a headline
    /// and what is behind it.
    @ViewBuilder
    private var signalReadout: some View {
        let signal = service.signal
        if signal == .steady {
            Text(L10n.steadySignal(interval: Int(service.refreshInterval)))
                .font(Brand.mono(11))
                .foregroundStyle(Brand.poeira)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(Brand.ignicao).frame(width: 6, height: 6)
                    Text(L10n.signalHeadline(signal))
                        .foregroundStyle(Brand.lua)
                        .lineLimit(1)
                }
                signalDetail(signal)
                    .foregroundStyle(Brand.poeira)
                    .lineLimit(1)
                    .padding(.leading, 12)   // in line with the headline, past the dot
            }
            .font(Brand.mono(11))
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func signalDetail(_ signal: SystemSignal) -> some View {
        let locale = settings.language.locale
        switch signal {
        case .steady:
            EmptyView()
        case .thermal(let thermal):
            Text(L10n.thermalMeaning(thermal))
        case .memory, .cpu:
            if let metric = signal.culpritMetric, let top = processes?[metric].first {
                // The name gives way first, so the number is never the part cut off.
                HStack(spacing: 0) {
                    Text(top.name)
                    Text(" · \(formatProcessValue(top, for: metric, locale: locale))")
                        .fixedSize()
                }
            } else {
                Text(verbatim: " ")   // holds the line until the process list arrives
            }
        case .disk:
            Text(L10n.diskFree(DiskInfo.formatStorage(service.diskFreeBytes, locale: locale)))
        case .battery:
            Text("\(Int((service.battery.chargePercent * 100).rounded()))%")
        }
    }
}
