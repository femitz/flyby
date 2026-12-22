import AppKit
import SwiftUI

/// The pages of Preferences, in the order of the tab bar.
enum PreferencesTab: CaseIterable, Identifiable {
    case general, monitors, dock, scrolling, permissions, updates

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .monitors: return "speedometer"
        case .dock: return "dock.rectangle"
        case .scrolling: return "computermouse"
        case .permissions: return "lock.shield"
        case .updates: return "arrow.down.circle"
        }
    }
}

/// Preferences, shown inside the panel in the same visual language as the main view.
struct PreferencesView: View {
    @ObservedObject var service: SystemMonitorService
    @Binding var tab: PreferencesTab
    /// Tallest the sections may get before they scroll, so the panel never runs off screen.
    let maxScrollHeight: CGFloat
    let onBack: () -> Void
    let onOpenDockProfiles: () -> Void

    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var updater = UpdateService.shared
    @ObservedObject private var scrollReverser = ScrollReverserService.shared
    @State private var sectionsHeight: CGFloat = 0
    /// Held by @State without being observed: a scroll only redraws the indicator, not the sections.
    @State private var scrollMetrics = ScrollMetrics()
    @State private var backupStatus: FlybyBackupStatus?
    @State private var permissionSnapshots: [PermissionSnapshot] = []

    private let intervals: [Double] = [1, 2, 5, 10, 30]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Button(action: onBack) {
                    Label(L10n.back, systemImage: "chevron.left")
                }
                .buttonStyle(BrandButtonStyle())
                .padding(.leading, -14)

                Spacer()

                Text(L10n.preferences)
                    .font(Brand.sans(18, .semibold))
                    .tracking(-0.5)
                    .foregroundStyle(Brand.lua)
            }

            tabBar

            // The system scroller sits on top of the switches when a mouse is connected,
            // so it is hidden and a thin indicator is drawn in the panel's margin instead.
            ScrollView(.vertical, showsIndicators: false) {
                sections
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { proxy in
                        Color.clear
                            .preference(key: SectionsHeightKey.self, value: proxy.size.height)
                            .preference(key: ScrollOffsetKey.self, value: -proxy.frame(in: .named(Self.scrollSpace)).minY)
                    })
            }
            .id(tab)   // each tab opens at the top
            .coordinateSpace(name: Self.scrollSpace)
            .frame(height: visibleHeight)
            .onPreferenceChange(SectionsHeightKey.self) { sectionsHeight = $0 }
            .onPreferenceChange(ScrollOffsetKey.self) { scrollMetrics.offset = $0 }
            .overlay(alignment: .topTrailing) {
                ScrollIndicator(metrics: scrollMetrics, contentHeight: sectionsHeight, visibleHeight: visibleHeight)
                    .offset(x: 12)
            }
        }
        .onAppear {
            settings.refreshLaunchAtLogin()
            permissionSnapshots = PermissionsDiagnostics.snapshot()
        }
        .onChange(of: tab) { _ in
            permissionSnapshots = PermissionsDiagnostics.snapshot()
        }
        .onChange(of: scrollReverser.hasPermission) { _ in
            permissionSnapshots = PermissionsDiagnostics.snapshot()
        }
    }

    private static let scrollSpace = "preferencesScroll"

    private var visibleHeight: CGFloat {
        max(0, min(sectionsHeight, maxScrollHeight))
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(PreferencesTab.allCases) { item in
                PreferencesTabButton(tab: item, selected: tab == item, needsAttention: needsAttention(item)) {
                    tab = item
                }
            }
        }
    }

    private func needsAttention(_ tab: PreferencesTab) -> Bool {
        switch tab {
        case .permissions: return permissionSnapshots.contains(where: \.needsAttention)
        case .updates: return updater.updateAvailable
        case .general, .monitors, .dock, .scrolling: return false
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch tab {
            case .general:
                section(L10n.language) {
                    languagePicker
                }

                BrandDivider()

                section(L10n.appIcon) {
                    HStack(spacing: 12) {
                        ForEach(AppIconStyle.allCases) { style in
                            iconTile(style)
                        }
                    }
                    toggle(L10n.menuBarIcon, isOn: $settings.showMenuBarIcon)
                        .padding(.top, 4)
                }

                BrandDivider()

                section(L10n.system) {
                    toggle(L10n.launchAtLogin, isOn: Binding(
                        get: { settings.launchAtLogin },
                        set: { settings.setLaunchAtLogin($0) }
                    ))
                    backupRow
                }
            case .monitors:
                section(L10n.monitors) {
                    toggle("CPU", isOn: $settings.monitorCPU)
                    toggle(L10n.memory, isOn: $settings.monitorRAM)
                    toggle(L10n.disk, isOn: $settings.monitorDisk)
                    toggle(L10n.thermal, isOn: $settings.monitorThermal)
                    toggle(L10n.battery, isOn: $settings.monitorBattery)
                    toggle(L10n.network, isOn: $settings.monitorNetwork)
                    toggle(L10n.perAppVolume, isOn: $settings.monitorAppVolume)
                    if settings.monitorAppVolume {
                        toggle(L10n.appVolumeBoost, isOn: $settings.appVolumeBoostEnabled)
                    }
                }

                BrandDivider()

                section(L10n.refresh) {
                    HStack(spacing: 6) {
                        ForEach(intervals, id: \.self) { interval in
                            let selected = Int(service.refreshInterval) == Int(interval)
                            Button("\(Int(interval)) s") { service.updateInterval(interval) }
                                .buttonStyle(.plain)
                                .font(Brand.mono(12, selected ? .medium : .regular))
                                .foregroundStyle(selected ? Brand.lua : Brand.poeira)
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? Brand.orbita : Color.clear)
                                )
                                .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            case .dock:
                section(L10n.dock) {
                    toggle(L10n.flybyDock, isOn: $settings.customDockEnabled)
                    Text(L10n.flybyDockNote)
                        .font(Brand.sans(12))
                        .foregroundStyle(Brand.poeira)
                        .fixedSize(horizontal: false, vertical: true)
                    // Nothing below does anything while the dock is off.
                    if settings.customDockEnabled {
                        Button(action: onOpenDockProfiles) {
                            HStack {
                                Text(L10n.profiles)
                                    .font(Brand.sans(13, .medium))
                                    .foregroundStyle(Brand.lua)
                                Spacer()
                                Text("\(DockService.shared.profiles.count)")
                                    .font(Brand.mono(12))
                                    .foregroundStyle(Brand.poeira)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Brand.poeira)
                            }
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.editDockProfiles)
                        toggle(L10n.dockAutoHide, isOn: $settings.dockAutoHide)
                        if !settings.dockAutoHide, NSScreen.screens.count > 1 {
                            dockDisplayPicker
                        }
                        dockPositionPicker
                        dockIconSizeSlider
                        toggle(L10n.dockShowDownloads, isOn: $settings.dockShowDownloads)
                        toggle(L10n.dockShowTrash, isOn: $settings.dockShowTrash)
                        toggle(L10n.dockOtherProfiles, isOn: $settings.dockShowRunningFromOtherProfiles)
                        toggle(L10n.dockHoverEffects, isOn: $settings.dockHoverEffectsEnabled)
                        if settings.dockHoverEffectsEnabled {
                            hoverEffectPicker
                        }
                    }
                }
            case .scrolling:
                section(L10n.scrolling) {
                    toggle(L10n.reverseMouse, isOn: $settings.reverseMouseScroll)
                    toggle(L10n.reverseTrackpad, isOn: $settings.reverseTrackpadScroll)
                    Text(L10n.scrollNote)
                        .font(Brand.sans(12))
                        .foregroundStyle(Brand.poeira)
                        .fixedSize(horizontal: false, vertical: true)
                    if (settings.reverseMouseScroll || settings.reverseTrackpadScroll) && !scrollReverser.hasPermission {
                        permissionRow
                    }
                }
            case .permissions:
                section(L10n.permissions) {
                    permissionsBox
                    if permissionSnapshots.contains(where: { $0.state == .onDemand }) {
                        Text(L10n.permissionOnDemandNote)
                            .font(Brand.sans(12))
                            .foregroundStyle(Brand.poeira)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            case .updates:
                section(L10n.appUpdates) {
                    updateRow
                    if case .available = updater.state,
                       updater.availableNotes != nil || updater.availableReleaseURL != nil {
                        releaseNotesBox
                    }
                }
            }
        }
    }

    private var permissionsBox: some View {
        VStack(spacing: 6) {
            ForEach(permissionSnapshots) { item in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(item.needsAttention ? Brand.ignicao : (item.state == .granted ? Brand.lua : Brand.orbita))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(L10n.permissionName(item.permission))
                            .font(Brand.sans(12, .medium))
                            .foregroundStyle(Brand.lua)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Text(L10n.permissionState(item.state))
                            .font(Brand.mono(11))
                            .foregroundStyle(item.needsAttention ? Brand.ignicao : Brand.poeira)
                        Button {
                            PermissionsDiagnostics.openSettings(for: item.permission)
                        } label: {
                            HStack(spacing: 2) {
                                Text(L10n.settingsShort)
                                Image(systemName: "arrow.up.forward")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .font(Brand.mono(11))
                            .foregroundStyle(Brand.textSoft)
                            .padding(.horizontal, 7)
                            .frame(minHeight: 24)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(L10n.openSettings): \(L10n.permissionName(item.permission)). \(L10n.permissionPurpose(item.permission))")
                    }
                    Text(L10n.permissionPurpose(item.permission))
                        .font(Brand.sans(11))
                        .foregroundStyle(Brand.poeira)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 14)   // under the name, past the status dot
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.vacuo))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
    }

    private var backupRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(L10n.exportSettings) {
                    if let status = FlybyBackup.exportInteractive() {
                        backupStatus = status
                    }
                }
                .buttonStyle(.plain)
                .font(Brand.sans(12, .medium))
                .foregroundStyle(Brand.lua)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
                .contentShape(Rectangle())

                Button(L10n.importSettings) {
                    if let status = FlybyBackup.importInteractive() {
                        backupStatus = status
                    }
                }
                .buttonStyle(.plain)
                .font(Brand.sans(12, .medium))
                .foregroundStyle(Brand.lua)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
                .contentShape(Rectangle())
            }
            if let status = backupStatus {
                let isError: Bool = if case .failed = status { true } else { false }
                Text(L10n.backupStatus(status))
                    .font(Brand.mono(11))
                    .foregroundStyle(isError ? Brand.ignicao : Brand.poeira)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var updateRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.version(updater.currentVersion))
                    .font(Brand.sans(13, .medium))
                    .foregroundStyle(Brand.lua)
                Text(updateStatus)
                    .font(Brand.mono(11))
                    .foregroundStyle(updateStatusIsError ? Brand.ignicao : Brand.poeira)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if case .available = updater.state {
                Button(L10n.install) { Task { await updater.install() } }
                    .buttonStyle(.plain)
                    .font(Brand.sans(13, .semibold))
                    .foregroundStyle(Brand.vacuo)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.ignicao))
            } else {
                Button(L10n.check) { Task { await updater.check() } }
                    .buttonStyle(.plain)
                    .font(Brand.sans(13, .medium))
                    .foregroundStyle(Brand.lua)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
                    .disabled(updater.isBusy)
                    .opacity(updater.isBusy ? 0.5 : 1)
            }
        }
    }

    private var releaseNotesBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notes = updater.availableNotes {
                ScrollView {
                    Text(notes)
                        .font(Brand.sans(12))
                        .foregroundStyle(Brand.textSoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 110)
            }
            if let url = updater.availableReleaseURL {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.viewOnGitHub)
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(Brand.mono(11))
                    .foregroundStyle(Brand.poeira)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.vacuo))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
    }

    private var permissionRow: some View {
        HStack(spacing: 12) {
            Text(L10n.accessibilityPrompt)
                .font(Brand.mono(11))
                .foregroundStyle(Brand.ignicao)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(L10n.openSettings) { scrollReverser.openAccessibilitySettings() }
                .buttonStyle(.plain)
                .font(Brand.sans(13, .medium))
                .foregroundStyle(Brand.lua)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
        }
    }

    private var updateStatusIsError: Bool {
        if case .failed = updater.state { return true }
        return false
    }

    private var updateStatus: String {
        L10n.updateStatus(updater.state, lastCheck: updater.lastCheck)
    }

    private var dockPositionPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.dockPosition)
                .font(Brand.sans(13, .medium))
                .foregroundStyle(Brand.lua)
            HStack(spacing: 6) {
                ForEach(DockPosition.allCases) { position in
                    let selected = settings.dockPosition == position
                    Button(position.displayName) { settings.dockPosition = position }
                        .buttonStyle(.plain)
                        .font(Brand.sans(12, selected ? .medium : .regular))
                        .foregroundStyle(selected ? Brand.lua : Brand.poeira)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Brand.orbita : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Brand.orbita, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var dockIconSizeSlider: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.dockIconSize)
                    .font(Brand.sans(13, .medium))
                    .foregroundStyle(Brand.lua)
                Spacer()
                Text("\(Int(settings.dockIconSize)) pt")
                    .font(Brand.mono(12))
                    .foregroundStyle(Brand.textSoft)
            }
            BrandSlider(
                value: Binding(
                    get: { settings.dockIconSize },
                    set: { settings.dockIconSize = $0.rounded() }
                ),
                range: AppSettings.dockIconSizeRange,
                accessibilityName: L10n.dockIconSize,
                accessibilityValueText: "\(Int(settings.dockIconSize)) pt"
            )
        }
    }

    private var dockDisplayPicker: some View {
        let screens = NSScreen.screens
        let selectedIndex = DockPanelController.selectScreenIndex(
            displayIDs: screens.map(\.flybyDisplayID),
            preferredDisplayID: settings.dockDisplayID
        ) ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.dockDisplay)
                .font(Brand.sans(13, .medium))
                .foregroundStyle(Brand.lua)
            VStack(spacing: 4) {
                ForEach(Array(screens.enumerated()), id: \.offset) { index, screen in
                    let selected = index == selectedIndex
                    let title = index == 0 ? "\(screen.localizedName) (\(L10n.primaryDisplay))" : screen.localizedName
                    Button {
                        settings.dockDisplayID = index == 0 ? 0 : screen.flybyDisplayID
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(selected ? Brand.ignicao : Brand.orbita)
                                .frame(width: 6, height: 6)
                            Text(title)
                                .font(Brand.sans(12, selected ? .medium : .regular))
                                .foregroundStyle(selected ? Brand.lua : Brand.poeira)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Brand.orbita : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Brand.orbita, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    /// One tile per effect; hovering a tile plays its effect on the Flyby icon.
    private var hoverEffectPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(DockHoverEffect.allCases) { effect in
                    HoverEffectTile(effect: effect, selected: settings.dockHoverEffect == effect, iconStyle: settings.appIcon) {
                        settings.dockHoverEffect = effect
                    }
                }
            }
            Text(L10n.hoverEffectPreviewNote)
                .font(Brand.sans(12))
                .foregroundStyle(Brand.poeira)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var languagePicker: some View {
        HStack(spacing: 6) {
            ForEach(Language.allCases) { language in
                let selected = settings.language == language
                Button { settings.language = language } label: {
                    Text(language.nativeName)
                        .font(Brand.sans(12, selected ? .medium : .regular))
                        .foregroundStyle(selected ? Brand.lua : Brand.poeira)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Brand.orbita : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                    .accessibilityLabel(L10n.language + ": " + language.nativeName)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            BrandLabel(title)
            content()
        }
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(Brand.sans(13, .medium))
                .foregroundStyle(Brand.lua)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Brand.ignicao)
        }
        .frame(minHeight: 28)
    }

    private func iconTile(_ style: AppIconStyle) -> some View {
        let selected = settings.appIcon == style
        return Button { settings.appIcon = style } label: {
            VStack(spacing: 6) {
                AppIconArtwork(style: style, weight: .medium)
                    .frame(width: 56, height: 56)
                    .padding(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(selected ? Brand.ignicao : Color.clear, lineWidth: 2)
                    )
                Text(style.displayName)
                    .font(Brand.sans(12, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Brand.lua : Brand.poeira)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.iconAccessibility(style.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One icon of the tab bar. The name shows as a tooltip; the dot marks a tab that needs a look.
private struct PreferencesTabButton: View {
    let tab: PreferencesTab
    let selected: Bool
    let needsAttention: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: tab.symbol)
                .font(.system(size: 16))
                .foregroundStyle(selected || hovering ? Brand.lua : Brand.poeira)
                .overlay(alignment: .topTrailing) {
                    if needsAttention {
                        Circle().fill(Brand.ignicao).frame(width: 6, height: 6).offset(x: 4, y: -2)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Brand.orbita : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L10n.preferencesTab(tab))
        .accessibilityLabel(L10n.preferencesTab(tab))
        .accessibilityValue(needsAttention ? L10n.needsAttention : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A dock hover effect to pick, previewed on a small Flyby icon while the pointer is over it.
private struct HoverEffectTile: View {
    let effect: DockHoverEffect
    let selected: Bool
    let iconStyle: AppIconStyle
    let action: () -> Void

    @State private var hovering = false
    private let side: CGFloat = 26

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                AppIconArtwork(style: iconStyle, weight: .heavy)
                    .frame(width: side, height: side)
                    .dockHoverEffect(effect, active: hovering, side: side)
                    .padding(.top, 10)
                Text(effect.displayName)
                    .font(Brand.sans(11, selected ? .medium : .regular))
                    .foregroundStyle(selected ? Brand.lua : Brand.poeira)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Brand.orbita : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Brand.orbita, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(L10n.hoverEffectAccessibility(effect.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SectionsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private final class ScrollMetrics: ObservableObject {
    @Published var offset: CGFloat = 0
}

/// A thin thumb drawn in the panel's margin in place of the system scroller.
private struct ScrollIndicator: View {
    @ObservedObject var metrics: ScrollMetrics
    let contentHeight: CGFloat
    let visibleHeight: CGFloat

    var body: some View {
        if contentHeight > visibleHeight + 1, visibleHeight > 0 {
            let thumb = max(24, visibleHeight * visibleHeight / contentHeight)
            let progress = min(max(metrics.offset / (contentHeight - visibleHeight), 0), 1)
            Capsule()
                .fill(Brand.orbita)
                .frame(width: 3, height: thumb)
                .offset(y: progress * (visibleHeight - thumb))
                .accessibilityHidden(true)
        }
    }
}
