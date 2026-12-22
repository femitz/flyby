import AppKit
import SwiftUI

/// UI state that outlives a single show/hide of the panel window.
final class PanelState: ObservableObject {
    @Published var showingPreferences = false
    /// Kept here, not in the view, so coming back from the profile editor lands on the same tab.
    @Published var preferencesTab = PreferencesTab.general
    /// The dock profile editor, a page below Preferences.
    @Published var showingDockProfiles = false
    /// Room between the status item and the bottom of the screen, set each time the panel opens.
    @Published var availableHeight: CGFloat = 800
    /// Called with the panel content's size whenever it changes; the controller resizes the window.
    var onSizeChange: ((CGSize) -> Void)?
}

/// The menu bar panel: header, telemetry rings, mixer and footer (see the "Painel na
/// barra de menus" design). Preferences replace the content inside the same panel.
struct PanelView: View {
    @ObservedObject var service: SystemMonitorService
    @ObservedObject var state: PanelState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var appVolume = AppVolumeService.shared
    @ObservedObject private var output = OutputVolumeService.shared
    @ObservedObject private var updater = UpdateService.shared
    @State private var inspectedMetric: TopProcessMetric?
    @State private var topProcesses: [ProcessEntry] = []
    @State private var loadingProcesses = false

    private let maxVisibleMixerRows = 6

    var body: some View {
        Group {
            if state.showingDockProfiles {
                DockProfilesView(onBack: { state.showingDockProfiles = false })
            } else if state.showingPreferences {
                PreferencesView(
                    service: service,
                    tab: $state.preferencesTab,
                    maxScrollHeight: state.availableHeight - 40 - 64 - 64,   // panel padding, header, tab bar
                    onBack: { state.showingPreferences = false },
                    onOpenDockProfiles: { state.showingDockProfiles = true }
                )
            } else {
                mainContent
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(Brand.casco)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
        .preferredColorScheme(.dark)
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
                    if let metric = inspectedMetric {
                        topProcessesDrawer(for: metric)
                    }
                }
                BrandDivider()
            }

            if settings.monitorAppVolume {
                mixer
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
                detail: L10n.system,
                fraction: service.thermalState.fraction,
                inspectable: nil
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
        let content = TelemetryRing(
            fraction: metric.fraction,
            value: metric.value,
            label: metric.label,
            detail: metric.detail
        )
        if let inspectable = metric.inspectable {
            let selected = inspectedMetric == inspectable
            Button {
                toggleInspection(inspectable)
            } label: {
                content
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? Brand.vacuo : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? Brand.orbita : Color.clear, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            content.padding(.vertical, 4)
        }
    }

    private func toggleInspection(_ metric: TopProcessMetric) {
        if inspectedMetric == metric {
            inspectedMetric = nil
            topProcesses = []
            loadingProcesses = false
            return
        }
        inspectedMetric = metric
        loadingProcesses = true
        Task {
            let result = await ProcessMonitor.topProcesses(for: metric, limit: 4)
            guard inspectedMetric == metric else { return }
            topProcesses = result
            loadingProcesses = false
        }
    }

    private func topProcessesDrawer(for metric: TopProcessMetric) -> some View {
        let locale = settings.language.locale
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

            if loadingProcesses && topProcesses.isEmpty {
                Text(L10n.loadingProcesses)
                    .font(Brand.mono(11))
                    .foregroundStyle(Brand.poeira)
            } else if topProcesses.isEmpty {
                Text(L10n.noActiveProcesses)
                    .font(Brand.mono(11))
                    .foregroundStyle(Brand.poeira)
            } else {
                VStack(spacing: 5) {
                    ForEach(topProcesses) { proc in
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
        .onReceive(service.didUpdate) { _ in
            guard inspectedMetric == metric else { return }
            Task {
                let result = await ProcessMonitor.topProcesses(for: metric, limit: 4)
                guard inspectedMetric == metric else { return }
                topProcesses = result
            }
        }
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

    // MARK: - Mixer

    private var mixer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                BrandLabel(L10n.mixer)
                Spacer()
                outputDeviceSelector
            }
            .padding(.bottom, 4)

            if output.isAvailable {
                MixerRow(
                    initials: "Σ",
                    name: L10n.mainOutput,
                    volume: Binding(get: { output.volume }, set: { output.setVolume($0) }),
                    range: 0...1,
                    isMuted: output.isMuted,
                    onToggleMute: { output.setMuted(!output.isMuted) }
                )
            }

            if appVolume.isSupported {
                let rows = appVolume.apps
                if rows.isEmpty {
                    Text(L10n.mixerEmpty)
                        .font(Brand.sans(12))
                        .foregroundStyle(Brand.poeira)
                        .padding(.top, 4)
                } else if rows.count > maxVisibleMixerRows {
                    ScrollView { appRows(rows) }
                        .frame(height: CGFloat(maxVisibleMixerRows) * 50)
                } else {
                    appRows(rows)
                }
            } else {
                Text(L10n.mixerUnsupported)
                    .font(Brand.sans(12))
                    .foregroundStyle(Brand.poeira)
                    .padding(.top, 4)
            }

            if let error = appVolume.error {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.appVolumeError(error))
                        .font(Brand.sans(11))
                        .foregroundStyle(Brand.ignicao)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L10n.openSettings) { appVolume.openAudioCaptureSettings() }
                        .buttonStyle(.plain)
                        .font(Brand.sans(12, .medium))
                        .foregroundStyle(Brand.lua)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private var outputDeviceSelector: some View {
        let title = output.deviceName ?? L10n.audioOutput
        if output.outputDevices.count > 1 {
            Menu {
                ForEach(output.outputDevices) { device in
                    Button {
                        output.selectOutputDevice(device.id)
                    } label: {
                        if device.id == output.currentDeviceID {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(Brand.sans(12))
                        .foregroundStyle(Brand.poeira)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Brand.poeira)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("\(L10n.selectAudioOutput): \(title)")
        } else {
            Text(title)
                .font(Brand.sans(12))
                .foregroundStyle(Brand.poeira)
                .lineLimit(1)
        }
    }

    private func appRows(_ apps: [AudioApp]) -> some View {
        VStack(spacing: 6) {
            ForEach(apps) { app in
                MixerRow(
                    initials: Self.initials(for: app.name),
                    name: app.name,
                    volume: Binding(
                        get: { appVolume.volume(for: app.id) },
                        set: { appVolume.setVolume($0, for: app.id) }
                    ),
                    range: 0...appVolume.activeMaxVolume,
                    isMuted: appVolume.isMuted(app.id),
                    onToggleMute: { appVolume.setMuted(!appVolume.isMuted(app.id), for: app.id) }
                )
            }
        }
    }

    private static func initials(for name: String) -> String {
        let word = name.split(separator: " ").last.map(String.init) ?? name
        return String(word.prefix(2)).capitalized
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(L10n.steadySignal(interval: Int(service.refreshInterval)))
                .font(Brand.mono(11))
                .foregroundStyle(Brand.poeira)

            Spacer()

            HStack(spacing: 4) {
                Button {
                    state.showingPreferences = true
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
}

/// One mixer line: initials tile, name + value, slider and a mute button.
struct MixerRow: View {
    let initials: String
    let name: String
    @Binding var volume: Double
    let range: ClosedRange<Double>
    let isMuted: Bool
    let onToggleMute: () -> Void

    /// Not read, but observing it redraws the row (its texts) when the language changes.
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        HStack(spacing: 12) {
            Text(initials)
                .font(Brand.mono(12, .medium))
                .foregroundStyle(Brand.lua)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.orbita))

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(name)
                        .font(Brand.sans(13, .medium))
                        .foregroundStyle(Brand.lua)
                        .lineLimit(1)
                    Spacer()
                    Text(isMuted ? L10n.muted : "\(Int(volume * 100))%")
                        .font(Brand.mono(12))
                        .foregroundStyle(Brand.textSoft)
                }
                BrandSlider(
                    value: $volume,
                    range: range,
                    fill: isMuted ? Brand.muted : Brand.ignicao,
                    accessibilityName: L10n.volume(of: name)
                )
            }

            Button(action: onToggleMute) {
                Image(systemName: isMuted ? "speaker.slash" : "speaker.wave.2")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(isMuted ? Brand.poeira : Brand.lua)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(BrandButtonStyle())
            .padding(.horizontal, -14)
            .accessibilityLabel(isMuted ? L10n.unmute(name) : L10n.mute(name))
        }
        .opacity(isMuted ? 0.6 : 1)
    }
}

