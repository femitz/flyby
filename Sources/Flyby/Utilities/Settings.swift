import Foundation
import os
import ServiceManagement
import SwiftUI

private let settingsLog = Logger(subsystem: "com.flyby.menubar", category: "settings")

/// Abstracts `SMAppService.mainApp` so unit tests can verify login-item sync without
/// touching the user's real Login Items.
struct LaunchAtLoginController {
    var isEnabled: () -> Bool
    var setEnabled: (Bool) throws -> Void

    static let system = LaunchAtLoginController(
        isEnabled: { SMAppService.mainApp.status == .enabled },
        setEnabled: { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        }
    )
}

/// Which edge of the screen the Flyby Dock sits on.
enum DockPosition: String, CaseIterable, Identifiable, Codable {
    case bottom
    case left
    case right

    var id: String { rawValue }

    var isVertical: Bool { self != .bottom }

    var displayName: String { L10n.dockPositionName(self) }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    
    private let defaults: UserDefaults
    private let launchAtLoginController: LaunchAtLoginController
    @Published var monitorCPU: Bool {
        didSet { defaults.set(monitorCPU, forKey: Self.monitorCPUKey) }
    }
    @Published var monitorRAM: Bool {
        didSet { defaults.set(monitorRAM, forKey: Self.monitorRAMKey) }
    }
    @Published var monitorDisk: Bool {
        didSet { defaults.set(monitorDisk, forKey: Self.monitorDiskKey) }
    }
    @Published var monitorThermal: Bool {
        didSet { defaults.set(monitorThermal, forKey: Self.monitorThermalKey) }
    }
    /// Off by default: opt-in telemetry for laptops and power users.
    @Published var monitorBattery: Bool {
        didSet { defaults.set(monitorBattery, forKey: Self.monitorBatteryKey) }
    }
    @Published var monitorNetwork: Bool {
        didSet { defaults.set(monitorNetwork, forKey: Self.monitorNetworkKey) }
    }

    @Published var monitorAppVolume: Bool {
        didSet { defaults.set(monitorAppVolume, forKey: Self.monitorAppVolumeKey) }
    }

    /// Off by default: allows boosting per-app volume up to 200% with soft clipping.
    @Published var appVolumeBoostEnabled: Bool {
        didSet { defaults.set(appVolumeBoostEnabled, forKey: Self.appVolumeBoostEnabledKey) }
    }

    @Published var appIcon: AppIconStyle {
        didSet { defaults.set(appIcon.rawValue, forKey: Self.appIconKey) }
    }
    @Published var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: Self.showMenuBarIconKey) }
    }

    /// Off by default, unlike the monitors: the dock changes the desktop, so it is opt-in.
    @Published var customDockEnabled: Bool {
        didSet { defaults.set(customDockEnabled, forKey: Self.customDockEnabledKey) }
    }

    @Published var dockAutoHide: Bool {
        didSet { defaults.set(dockAutoHide, forKey: Self.dockAutoHideKey) }
    }

    @Published var dockPosition: DockPosition {
        didSet { defaults.set(dockPosition.rawValue, forKey: Self.dockPositionKey) }
    }

    static let dockIconSizeRange: ClosedRange<Double> = 32...72
    static let defaultDockIconSize: Double = 48

    @Published var dockIconSize: Double {
        didSet {
            let clamped = Self.clampDockIconSize(dockIconSize)
            if dockIconSize != clamped {
                dockIconSize = clamped
                return
            }
            defaults.set(clamped, forKey: Self.dockIconSizeKey)
        }
    }

    @Published var dockShowDownloads: Bool {
        didSet { defaults.set(dockShowDownloads, forKey: Self.dockShowDownloadsKey) }
    }

    @Published var dockShowTrash: Bool {
        didSet { defaults.set(dockShowTrash, forKey: Self.dockShowTrashKey) }
    }

    /// Preferred display (`CGDirectDisplayID`) when auto-hide is off. `0` means primary screen.
    @Published var dockDisplayID: UInt32 {
        didSet { defaults.set(Int(dockDisplayID), forKey: Self.dockDisplayIDKey) }
    }

    /// The dock icons react to the pointer (on by default); `dockHoverEffect` is how.
    @Published var dockHoverEffectsEnabled: Bool {
        didSet { defaults.set(dockHoverEffectsEnabled, forKey: Self.dockHoverEffectsEnabledKey) }
    }
    @Published var dockHoverEffect: DockHoverEffect {
        didSet { defaults.set(dockHoverEffect.rawValue, forKey: Self.dockHoverEffectKey) }
    }

    /// The effect the dock draws right now, or nil when the user turned effects off.
    var activeDockHoverEffect: DockHoverEffect? {
        dockHoverEffectsEnabled ? dockHoverEffect : nil
    }

    /// The interface language. Follows the system until the user picks one in Preferences.
    @Published var language: Language {
        didSet { defaults.set(language.rawValue, forKey: Self.languageKey) }
    }

    private static let languageKey = "language"
    private static let appIconKey = "appIcon"
    /// Off by default: an open app pinned to another profile shows only in that profile.
    @Published var dockShowRunningFromOtherProfiles: Bool {
        didSet { defaults.set(dockShowRunningFromOtherProfiles, forKey: Self.dockShowRunningFromOtherProfilesKey) }
    }

    /// Both off by default: the reverser needs Accessibility access, so it is opt-in.
    @Published var reverseMouseScroll: Bool {
        didSet { defaults.set(reverseMouseScroll, forKey: Self.reverseMouseScrollKey) }
    }
    @Published var reverseTrackpadScroll: Bool {
        didSet { defaults.set(reverseTrackpadScroll, forKey: Self.reverseTrackpadScrollKey) }
    }

    @Published var refreshInterval: Double {
        didSet {
            let clamped = refreshInterval > 0 ? refreshInterval : 5.0
            if refreshInterval != clamped {
                refreshInterval = clamped
                return
            }
            defaults.set(clamped, forKey: Self.refreshIntervalKey)
        }
    }

    /// Mirrors `SMAppService.mainApp.status == .enabled` rather than a separate UserDefaults
    /// flag, so changes made in System Settings → Login Items stay in sync.
    @Published private(set) var launchAtLogin: Bool

    private static let refreshIntervalKey = "refreshInterval"

    private static let reverseMouseScrollKey = "reverseMouseScroll"
    private static let reverseTrackpadScrollKey = "reverseTrackpadScroll"
    private static let customDockEnabledKey = "customDockEnabled"
    private static let dockShowRunningFromOtherProfilesKey = "dockShowRunningFromOtherProfiles"
    private static let dockAutoHideKey = "dockAutoHide"
    private static let dockPositionKey = "dockPosition"
    private static let dockIconSizeKey = "dockIconSize"
    private static let dockShowDownloadsKey = "dockShowDownloads"
    private static let dockShowTrashKey = "dockShowTrash"
    private static let dockDisplayIDKey = "dockDisplayID"
    private static let dockHoverEffectsEnabledKey = "dockHoverEffectsEnabled"
    private static let dockHoverEffectKey = "dockHoverEffect"
    private static let showMenuBarIconKey = "showMenuBarIcon"
    private static let monitorAppVolumeKey = "monitorAppVolume"
    private static let appVolumeBoostEnabledKey = "appVolumeBoostEnabled"
    private static let monitorCPUKey = "monitorCPU"
    private static let monitorRAMKey = "monitorRAM"
    private static let monitorDiskKey = "monitorDisk"
    private static let monitorThermalKey = "monitorThermal"
    private static let monitorBatteryKey = "monitorBattery"
    private static let monitorNetworkKey = "monitorNetwork"

    private static func storedBool(_ key: String, in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }

    static func clampDockIconSize(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return defaultDockIconSize }
        return min(max(value.rounded(), dockIconSizeRange.lowerBound), dockIconSizeRange.upperBound)
    }
    
    /// `defaults` is `.standard` in the app; the tests pass a throwaway suite.
    init(
        defaults: UserDefaults = .standard,
        launchAtLoginController: LaunchAtLoginController = .system
    ) {
        self.defaults = defaults
        self.launchAtLoginController = launchAtLoginController
        monitorCPU = Self.storedBool(Self.monitorCPUKey, in: defaults)
        monitorRAM = Self.storedBool(Self.monitorRAMKey, in: defaults)
        monitorDisk = Self.storedBool(Self.monitorDiskKey, in: defaults)
        monitorThermal = Self.storedBool(Self.monitorThermalKey, in: defaults)
        monitorBattery = defaults.bool(forKey: Self.monitorBatteryKey)
        monitorNetwork = defaults.bool(forKey: Self.monitorNetworkKey)
        monitorAppVolume = Self.storedBool(Self.monitorAppVolumeKey, in: defaults)
        appVolumeBoostEnabled = defaults.bool(forKey: Self.appVolumeBoostEnabledKey)
        showMenuBarIcon = Self.storedBool(Self.showMenuBarIconKey, in: defaults)
        customDockEnabled = defaults.bool(forKey: Self.customDockEnabledKey)
        dockAutoHide = Self.storedBool(Self.dockAutoHideKey, in: defaults)
        dockPosition = defaults.string(forKey: Self.dockPositionKey).flatMap(DockPosition.init(rawValue:)) ?? .bottom
        let storedIconSize = defaults.double(forKey: Self.dockIconSizeKey)
        dockIconSize = storedIconSize > 0 ? Self.clampDockIconSize(storedIconSize) : Self.defaultDockIconSize
        dockShowDownloads = Self.storedBool(Self.dockShowDownloadsKey, in: defaults)
        dockShowTrash = Self.storedBool(Self.dockShowTrashKey, in: defaults)
        let storedDisplay = defaults.integer(forKey: Self.dockDisplayIDKey)
        dockDisplayID = storedDisplay > 0 ? UInt32(storedDisplay) : 0
        dockHoverEffectsEnabled = Self.storedBool(Self.dockHoverEffectsEnabledKey, in: defaults)
        dockHoverEffect = defaults.string(forKey: Self.dockHoverEffectKey).flatMap(DockHoverEffect.init(rawValue:)) ?? .magnify
        dockShowRunningFromOtherProfiles = defaults.bool(forKey: Self.dockShowRunningFromOtherProfilesKey)
        reverseMouseScroll = defaults.bool(forKey: Self.reverseMouseScrollKey)
        reverseTrackpadScroll = defaults.bool(forKey: Self.reverseTrackpadScrollKey)
        language = defaults.string(forKey: Self.languageKey).flatMap(Language.init(rawValue:)) ?? .system
        appIcon = defaults.string(forKey: Self.appIconKey).flatMap(AppIconStyle.init(rawValue:)) ?? .vacuo
        let storedInterval = defaults.double(forKey: Self.refreshIntervalKey)
        refreshInterval = storedInterval > 0 ? storedInterval : 5.0
        launchAtLogin = launchAtLoginController.isEnabled()
    }

    /// Re-reads the real Login Items state from macOS (e.g. when Preferences opens).
    func refreshLaunchAtLogin() {
        let actual = launchAtLoginController.isEnabled()
        if launchAtLogin != actual {
            launchAtLogin = actual
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try launchAtLoginController.setEnabled(enabled)
        } catch {
            settingsLog.error("Failed to update launch at login (\(enabled, privacy: .public)): \(error.localizedDescription, privacy: .public)")
        }
        // Always reflect the real system status so the toggle never lies after a failure.
        launchAtLogin = launchAtLoginController.isEnabled()
    }
}
