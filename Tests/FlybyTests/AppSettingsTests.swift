import Foundation
import Testing
@testable import Flyby

/// Each test gets its own UserDefaults suite, so nothing touches the real preferences.
@Suite struct AppSettingsTests {
    let suiteName = "flyby-tests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
    }

    // Swift Testing has no tearDown; a fresh random suite per test keeps runs independent,
    // and this drops it from disk.
    private func cleanUp() { defaults.removePersistentDomain(forName: suiteName) }

    @Test func freshInstallDefaults() {
        defer { cleanUp() }
        let settings = AppSettings(defaults: defaults)

        // Monitors are on until the user turns them off.
        #expect(settings.monitorCPU)
        #expect(settings.monitorRAM)
        #expect(settings.monitorDisk)
        #expect(settings.monitorThermal)
        #expect(settings.monitorAppVolume)
        #expect(settings.showMenuBarIcon)
        #expect(settings.dockAutoHide)
        #expect(settings.dockPosition == .bottom)
        #expect(settings.dockIconSize == 48)
        #expect(settings.dockShowDownloads)
        #expect(settings.dockShowTrash)
        #expect(settings.dockDisplayID == 0)
        #expect(settings.dockHoverEffectsEnabled)

        // Anything that changes the desktop or needs Accessibility is opt-in.
        #expect(!settings.monitorBattery)
        #expect(!settings.monitorNetwork)
        #expect(!settings.appVolumeBoostEnabled)
        #expect(!settings.customDockEnabled)
        #expect(!settings.dockShowRunningFromOtherProfiles)
        #expect(!settings.reverseMouseScroll)
        #expect(!settings.reverseTrackpadScroll)

        #expect(settings.dockHoverEffect == .magnify)
        #expect(settings.appIcon == .vacuo)
        #expect(settings.language == Language.system)
        #expect(settings.refreshInterval == 5.0)
    }

    @Test func changesSurviveARelaunch() {
        defer { cleanUp() }
        let settings = AppSettings(defaults: defaults)
        settings.monitorCPU = false
        settings.monitorDisk = false
        settings.customDockEnabled = true
        settings.dockHoverEffect = .spin
        settings.dockPosition = .left
        settings.dockIconSize = 60
        settings.dockShowDownloads = false
        settings.dockShowTrash = false
        settings.dockDisplayID = 42
        settings.language = .en
        settings.refreshInterval = 2

        let relaunched = AppSettings(defaults: defaults)
        #expect(!relaunched.monitorCPU)
        #expect(!relaunched.monitorDisk)
        #expect(relaunched.customDockEnabled)
        #expect(relaunched.dockHoverEffect == .spin)
        #expect(relaunched.dockPosition == .left)
        #expect(relaunched.dockIconSize == 60)
        #expect(!relaunched.dockShowDownloads)
        #expect(!relaunched.dockShowTrash)
        #expect(relaunched.dockDisplayID == 42)
        #expect(relaunched.language == .en)
        #expect(relaunched.refreshInterval == 2)
    }

    @Test func unknownStoredValuesFallBack() {
        defer { cleanUp() }
        // A value written by a newer or older build that this one does not know.
        defaults.set("zoom", forKey: "dockHoverEffect")
        defaults.set("top", forKey: "dockPosition")
        defaults.set(999.0, forKey: "dockIconSize")
        defaults.set("fr", forKey: "language")
        defaults.set("neon", forKey: "appIcon")
        defaults.set(0, forKey: "refreshInterval")

        let settings = AppSettings(defaults: defaults)
        #expect(settings.dockHoverEffect == .magnify)
        #expect(settings.dockPosition == .bottom)
        #expect(settings.dockIconSize == AppSettings.dockIconSizeRange.upperBound)
        #expect(settings.language == Language.system)
        #expect(settings.appIcon == .vacuo)
        #expect(settings.refreshInterval == 5.0)
    }

    @Test func dockIconSizeClampsToSupportedRange() {
        defer { cleanUp() }
        let settings = AppSettings(defaults: defaults)
        settings.dockIconSize = 10
        #expect(settings.dockIconSize == AppSettings.dockIconSizeRange.lowerBound)
        settings.dockIconSize = 120
        #expect(settings.dockIconSize == AppSettings.dockIconSizeRange.upperBound)
        settings.dockIconSize = 0
        #expect(settings.dockIconSize == AppSettings.defaultDockIconSize)
    }

    @Test func hoverEffectSwitchTurnsTheEffectOff() {
        defer { cleanUp() }
        let settings = AppSettings(defaults: defaults)
        settings.dockHoverEffect = .bounce
        #expect(settings.activeDockHoverEffect == .bounce)
        settings.dockHoverEffectsEnabled = false
        #expect(settings.activeDockHoverEffect == nil)
    }

    @Test func refreshIntervalRejectsNonPositiveValues() {
        defer { cleanUp() }
        let settings = AppSettings(defaults: defaults)
        settings.refreshInterval = 10
        #expect(settings.refreshInterval == 10)
        settings.refreshInterval = 0
        #expect(settings.refreshInterval == 5.0)
        settings.refreshInterval = -3
        #expect(settings.refreshInterval == 5.0)
    }

    @Test func launchAtLoginReflectsSystemStatusAndHandlesFailures() {
        defer { cleanUp() }
        struct StubError: Error {}
        var systemEnabled = false
        var shouldThrow = false

        let controller = LaunchAtLoginController(
            isEnabled: { systemEnabled },
            setEnabled: { enabled in
                if shouldThrow { throw StubError() }
                systemEnabled = enabled
            }
        )
        let settings = AppSettings(defaults: defaults, launchAtLoginController: controller)
        #expect(!settings.launchAtLogin)

        settings.setLaunchAtLogin(true)
        #expect(settings.launchAtLogin)

        // External change in System Settings → Login Items is picked up on refresh.
        systemEnabled = false
        settings.refreshLaunchAtLogin()
        #expect(!settings.launchAtLogin)

        // If registration fails, the toggle stays synced with the real system state.
        shouldThrow = true
        settings.setLaunchAtLogin(true)
        #expect(!settings.launchAtLogin)
    }
}
