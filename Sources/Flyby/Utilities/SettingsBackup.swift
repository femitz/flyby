import AppKit
import Foundation
import UniformTypeIdentifiers

/// Why a settings export or import failed. Kept as data and worded in `L10n`.
enum FlybyBackupError: Error, Equatable {
    case invalidFormat
    case unsupportedVersion(Int)
    case emptyProfiles
    case ioFailed(String)
}

/// Status feedback shown in Preferences after an export or import attempt.
enum FlybyBackupStatus: Equatable {
    case exported
    case imported
    case failed(FlybyBackupError)
}

/// Portable JSON backup of Flyby preferences, Dock profiles, and per-app audio levels.
struct FlybyBackup: Codable, Equatable {
    static let currentSchemaVersion = 1

    struct SettingsSnapshot: Codable, Equatable {
        var monitorCPU: Bool
        var monitorRAM: Bool
        var monitorDisk: Bool
        var monitorThermal: Bool
        var monitorBattery: Bool?
        var monitorNetwork: Bool?
        var monitorAppVolume: Bool
        var appVolumeBoostEnabled: Bool?
        var refreshInterval: Double
        var appIcon: String
        var showMenuBarIcon: Bool
        var language: String
        var customDockEnabled: Bool
        var dockAutoHide: Bool
        var dockPosition: String
        var dockIconSize: Double
        var dockShowDownloads: Bool
        var dockShowTrash: Bool
        var dockShowRunningFromOtherProfiles: Bool
        var dockHoverEffectsEnabled: Bool
        var dockHoverEffect: String
        var reverseMouseScroll: Bool
        var reverseTrackpadScroll: Bool
    }

    var schemaVersion: Int
    var exportedAt: Date
    var settings: SettingsSnapshot
    var dockProfiles: [DockProfile]
    var activeProfileID: UUID?
    var appVolumes: [String: Double]?
    var appMuted: [String]?

    static func capture(
        settings: AppSettings,
        profiles: [DockProfile],
        activeProfileID: UUID?,
        appVolumes: [String: Double],
        appMuted: Set<String>,
        now: Date = Date()
    ) -> FlybyBackup {
        FlybyBackup(
            schemaVersion: currentSchemaVersion,
            exportedAt: now,
            settings: SettingsSnapshot(
                monitorCPU: settings.monitorCPU,
                monitorRAM: settings.monitorRAM,
                monitorDisk: settings.monitorDisk,
                monitorThermal: settings.monitorThermal,
                monitorBattery: settings.monitorBattery,
                monitorNetwork: settings.monitorNetwork,
                monitorAppVolume: settings.monitorAppVolume,
                appVolumeBoostEnabled: settings.appVolumeBoostEnabled,
                refreshInterval: settings.refreshInterval,
                appIcon: settings.appIcon.rawValue,
                showMenuBarIcon: settings.showMenuBarIcon,
                language: settings.language.rawValue,
                customDockEnabled: settings.customDockEnabled,
                dockAutoHide: settings.dockAutoHide,
                dockPosition: settings.dockPosition.rawValue,
                dockIconSize: settings.dockIconSize,
                dockShowDownloads: settings.dockShowDownloads,
                dockShowTrash: settings.dockShowTrash,
                dockShowRunningFromOtherProfiles: settings.dockShowRunningFromOtherProfiles,
                dockHoverEffectsEnabled: settings.dockHoverEffectsEnabled,
                dockHoverEffect: settings.dockHoverEffect.rawValue,
                reverseMouseScroll: settings.reverseMouseScroll,
                reverseTrackpadScroll: settings.reverseTrackpadScroll
            ),
            dockProfiles: profiles,
            activeProfileID: activeProfileID,
            appVolumes: appVolumes.isEmpty ? nil : appVolumes,
            appMuted: appMuted.isEmpty ? nil : Array(appMuted).sorted()
        )
    }

    static func encode(_ backup: FlybyBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    static func decode(from data: Data) throws -> FlybyBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // Check schemaVersion first so a newer backup reports a clear version error
        // even if its settings fields changed.
        struct VersionProbe: Decodable { let schemaVersion: Int }
        if let probe = try? decoder.decode(VersionProbe.self, from: data),
           probe.schemaVersion != currentSchemaVersion {
            throw FlybyBackupError.unsupportedVersion(probe.schemaVersion)
        }

        let backup: FlybyBackup
        do {
            backup = try decoder.decode(FlybyBackup.self, from: data)
        } catch {
            throw FlybyBackupError.invalidFormat
        }

        guard backup.schemaVersion == currentSchemaVersion else {
            throw FlybyBackupError.unsupportedVersion(backup.schemaVersion)
        }
        guard !backup.dockProfiles.isEmpty else {
            throw FlybyBackupError.emptyProfiles
        }
        return backup
    }

    /// Applies portable settings from this backup onto `target`. Unknown enum values fall back
    /// to Flyby's defaults, and numeric fields are sanitized by `AppSettings`.
    func applySettings(to target: AppSettings) {
        target.monitorCPU = settings.monitorCPU
        target.monitorRAM = settings.monitorRAM
        target.monitorDisk = settings.monitorDisk
        target.monitorThermal = settings.monitorThermal
        target.monitorBattery = settings.monitorBattery ?? false
        target.monitorNetwork = settings.monitorNetwork ?? false
        target.monitorAppVolume = settings.monitorAppVolume
        target.appVolumeBoostEnabled = settings.appVolumeBoostEnabled ?? false
        target.refreshInterval = settings.refreshInterval
        target.appIcon = AppIconStyle(rawValue: settings.appIcon) ?? .vacuo
        target.showMenuBarIcon = settings.showMenuBarIcon
        target.language = Language(rawValue: settings.language) ?? .system
        target.customDockEnabled = settings.customDockEnabled
        target.dockAutoHide = settings.dockAutoHide
        target.dockPosition = DockPosition(rawValue: settings.dockPosition) ?? .bottom
        target.dockIconSize = settings.dockIconSize
        target.dockShowDownloads = settings.dockShowDownloads
        target.dockShowTrash = settings.dockShowTrash
        target.dockShowRunningFromOtherProfiles = settings.dockShowRunningFromOtherProfiles
        target.dockHoverEffectsEnabled = settings.dockHoverEffectsEnabled
        target.dockHoverEffect = DockHoverEffect(rawValue: settings.dockHoverEffect) ?? .magnify
        target.reverseMouseScroll = settings.reverseMouseScroll
        target.reverseTrackpadScroll = settings.reverseTrackpadScroll
    }

    @MainActor
    static func exportInteractive() -> FlybyBackupStatus? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.title = L10n.exportPanelTitle
        panel.nameFieldStringValue = "flyby-settings.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let dock = DockService.shared
        let volume = AppVolumeService.shared
        let backup = capture(
            settings: .shared,
            profiles: dock.profiles,
            activeProfileID: dock.activeProfileID,
            appVolumes: volume.volumes,
            appMuted: volume.muted
        )
        do {
            let data = try encode(backup)
            try data.write(to: url, options: .atomic)
            return .exported
        } catch {
            return .failed(.ioFailed(error.localizedDescription))
        }
    }

    @MainActor
    static func importInteractive() -> FlybyBackupStatus? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = L10n.importPanelTitle
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        do {
            let data = try Data(contentsOf: url)
            let backup = try decode(from: data)
            backup.applySettings(to: .shared)
            DockService.shared.replaceProfiles(backup.dockProfiles, activeProfileID: backup.activeProfileID)
            if backup.appVolumes != nil || backup.appMuted != nil {
                AppVolumeService.shared.replacePersisted(
                    volumes: backup.appVolumes ?? [:],
                    muted: Set(backup.appMuted ?? [])
                )
            }
            return .imported
        } catch let error as FlybyBackupError {
            return .failed(error)
        } catch {
            return .failed(.ioFailed(error.localizedDescription))
        }
    }
}
