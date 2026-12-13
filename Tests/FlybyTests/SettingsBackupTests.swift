import Foundation
import Testing
@testable import Flyby

@Suite struct SettingsBackupTests {
    private func makeSuite() -> (String, UserDefaults) {
        let name = "flyby-backup-tests-\(UUID().uuidString)"
        return (name, UserDefaults(suiteName: name)!)
    }

    @Test func backupRoundTripsSettingsProfilesAndVolumes() throws {
        let (srcName, srcDefaults) = makeSuite()
        let (dstName, dstDefaults) = makeSuite()
        defer {
            srcDefaults.removePersistentDomain(forName: srcName)
            dstDefaults.removePersistentDomain(forName: dstName)
        }

        let source = AppSettings(defaults: srcDefaults)
        source.monitorCPU = false
        source.monitorDisk = false
        source.monitorBattery = true
        source.monitorNetwork = true
        source.appVolumeBoostEnabled = true
        source.refreshInterval = 10
        source.appIcon = .ignicao
        source.showMenuBarIcon = false
        source.language = .en
        source.customDockEnabled = true
        source.dockAutoHide = false
        source.dockPosition = .right
        source.dockIconSize = 64
        source.dockShowDownloads = false
        source.dockShowTrash = false
        source.dockShowRunningFromOtherProfiles = true
        source.dockHoverEffectsEnabled = false
        source.dockHoverEffect = .wiggle
        source.reverseMouseScroll = true
        source.reverseTrackpadScroll = false

        let p1 = DockProfile(id: UUID(), name: "Work", items: [DockItem(bundleID: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app")])
        let p2 = DockProfile(id: UUID(), name: "Media", items: [])

        let backup = FlybyBackup.capture(
            settings: source,
            profiles: [p1, p2],
            activeProfileID: p2.id,
            appVolumes: ["com.spotify.client": 0.4],
            appMuted: ["com.google.Chrome"],
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let data = try FlybyBackup.encode(backup)
        let decoded = try FlybyBackup.decode(from: data)
        #expect(decoded == backup)

        let destination = AppSettings(defaults: dstDefaults)
        decoded.applySettings(to: destination)

        #expect(!destination.monitorCPU)
        #expect(destination.monitorRAM)
        #expect(!destination.monitorDisk)
        #expect(destination.monitorBattery)
        #expect(destination.monitorNetwork)
        #expect(destination.appVolumeBoostEnabled)
        #expect(destination.refreshInterval == 10)
        #expect(destination.appIcon == .ignicao)
        #expect(!destination.showMenuBarIcon)
        #expect(destination.language == .en)
        #expect(destination.customDockEnabled)
        #expect(!destination.dockAutoHide)
        #expect(destination.dockPosition == .right)
        #expect(destination.dockIconSize == 64)
        #expect(!destination.dockShowDownloads)
        #expect(!destination.dockShowTrash)
        #expect(destination.dockShowRunningFromOtherProfiles)
        #expect(!destination.dockHoverEffectsEnabled)
        #expect(destination.dockHoverEffect == .wiggle)
        #expect(destination.reverseMouseScroll)
        #expect(!destination.reverseTrackpadScroll)
    }

    @Test func decodeRejectsInvalidPayloadUnsupportedVersionAndEmptyProfiles() throws {
        #expect(throws: FlybyBackupError.invalidFormat) {
            _ = try FlybyBackup.decode(from: Data("not json".utf8))
        }

        let futureJSON = Data(#"{"schemaVersion": 99}"#.utf8)
        #expect(throws: FlybyBackupError.unsupportedVersion(99)) {
            _ = try FlybyBackup.decode(from: futureJSON)
        }

        let (name, defaults) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }
        let emptyProfiles = FlybyBackup.capture(
            settings: AppSettings(defaults: defaults),
            profiles: [],
            activeProfileID: nil,
            appVolumes: [:],
            appMuted: []
        )
        let data = try FlybyBackup.encode(emptyProfiles)
        #expect(throws: FlybyBackupError.emptyProfiles) {
            _ = try FlybyBackup.decode(from: data)
        }
    }

    @Test func unknownValuesInBackupFallBackAndClampSafely() {
        let (name, defaults) = makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let target = AppSettings(defaults: defaults)
        let backup = FlybyBackup(
            schemaVersion: FlybyBackup.currentSchemaVersion,
            exportedAt: Date(),
            settings: .init(
                monitorCPU: true, monitorRAM: true, monitorDisk: true, monitorThermal: true,
                monitorBattery: nil, monitorNetwork: nil,
                monitorAppVolume: true,
                appVolumeBoostEnabled: nil,
                refreshInterval: -5,
                appIcon: "unknown",
                showMenuBarIcon: true,
                language: "es",
                customDockEnabled: false,
                dockAutoHide: true,
                dockPosition: "top",
                dockIconSize: 500,
                dockShowDownloads: true,
                dockShowTrash: true,
                dockShowRunningFromOtherProfiles: false,
                dockHoverEffectsEnabled: true,
                dockHoverEffect: "explode",
                reverseMouseScroll: false,
                reverseTrackpadScroll: false
            ),
            dockProfiles: [DockProfile(id: UUID(), name: "Default", items: [])],
            activeProfileID: nil,
            appVolumes: nil,
            appMuted: nil
        )

        backup.applySettings(to: target)
        #expect(target.refreshInterval == 5.0)
        #expect(target.appIcon == .vacuo)
        #expect(target.language == Language.system)
        #expect(target.dockPosition == .bottom)
        #expect(target.dockIconSize == AppSettings.dockIconSizeRange.upperBound)
        #expect(target.dockHoverEffect == .magnify)
    }

    @Test func backupStatusMessagesAreLocalized() {
        Language.$override.withValue(.en) {
            #expect(L10n.backupStatus(.exported) == "Settings exported.")
            #expect(L10n.backupStatus(.imported) == "Settings imported.")
            #expect(L10n.backupStatus(.failed(.unsupportedVersion(2))) == "Unsupported backup version (2).")
            #expect(L10n.backupStatus(.failed(.emptyProfiles)) == "Backup contains no Dock profiles.")
        }
        Language.$override.withValue(.ptBR) {
            #expect(L10n.backupStatus(.exported) == "Configurações exportadas.")
            #expect(L10n.backupStatus(.imported) == "Configurações importadas.")
            #expect(L10n.backupStatus(.failed(.invalidFormat)) == "Arquivo de backup inválido.")
        }
    }
}
