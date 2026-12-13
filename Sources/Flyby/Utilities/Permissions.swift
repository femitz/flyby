import AppKit
import ApplicationServices
import Carbon

/// Observed status of a macOS privacy permission, determined without triggering TCC prompts.
enum PermissionState: Equatable, Sendable {
    case granted
    case denied
    case onDemand
}

enum FlybyPermission: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case audioCapture
    case downloads
    case automationFinder

    var id: String { rawValue }

    var settingsURL: URL {
        let pane: String = switch self {
        case .accessibility:
            "Privacy_Accessibility"
        case .audioCapture:
            if #available(macOS 14.2, *) { "Privacy_AudioCapture" } else { "Privacy_ScreenCapture" }
        case .downloads:
            "Privacy_FilesAndFolders"
        case .automationFinder:
            "Privacy_Automation"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }
}

struct PermissionSnapshot: Identifiable, Equatable, Sendable {
    let permission: FlybyPermission
    let state: PermissionState
    /// True when the feature relying on this permission is enabled and currently blocked.
    let needsAttention: Bool

    var id: FlybyPermission { permission }
}

enum PermissionsDiagnostics {
    /// Collects current status for every macOS permission Flyby can use, without prompting the user.
    @MainActor
    static func snapshot(
        settings: AppSettings = .shared,
        appVolume: AppVolumeService? = nil
    ) -> [PermissionSnapshot] {
        let appVolume = appVolume ?? .shared
        let accessibilityGranted = AXIsProcessTrusted()
        let scrollActive = settings.reverseMouseScroll || settings.reverseTrackpadScroll
        let accessibilityState: PermissionState = accessibilityGranted ? .granted : (scrollActive ? .denied : .onDemand)

        let audioState: PermissionState
        if appVolume.error != nil {
            audioState = .denied
        } else if appVolume.hasVerifiedAudioCapture {
            audioState = .granted
        } else {
            audioState = .onDemand
        }

        let downloadsState: PermissionState = switch DownloadsStack.lastAccessGranted {
        case true: .granted
        case false: .denied
        case nil: .onDemand
        }

        let automationState = finderAutomationState()

        return [
            PermissionSnapshot(
                permission: .accessibility,
                state: accessibilityState,
                needsAttention: scrollActive && !accessibilityGranted
            ),
            PermissionSnapshot(
                permission: .audioCapture,
                state: audioState,
                needsAttention: settings.monitorAppVolume && audioState == .denied
            ),
            PermissionSnapshot(
                permission: .downloads,
                state: downloadsState,
                needsAttention: settings.customDockEnabled && settings.dockShowDownloads && downloadsState == .denied
            ),
            PermissionSnapshot(
                permission: .automationFinder,
                state: automationState,
                needsAttention: settings.customDockEnabled && settings.dockShowTrash && automationState == .denied
            )
        ]
    }

    @MainActor
    static func openSettings(for permission: FlybyPermission) {
        NSWorkspace.shared.open(permission.settingsURL)
    }

    /// Maps the `OSStatus` returned by `AEDeterminePermissionToAutomateTarget(..., askUserIfNeeded: false)`.
    nonisolated static func mapAutomationStatus(_ status: OSStatus) -> PermissionState {
        switch Int(status) {
        case Int(noErr):
            return .granted
        case -1743: // errAEEventNotPermitted
            return .denied
        default:    // -1744 errAEEventWouldRequireUserConsent, -600 procNotFound, etc.
            return .onDemand
        }
    }

    nonisolated private static func finderAutomationState() -> PermissionState {
        let bundleID = "com.apple.finder"
        guard let data = bundleID.data(using: .utf8) else { return .onDemand }
        var target = AEAddressDesc()
        let createStatus = data.withUnsafeBytes { ptr in
            AECreateDesc(DescType(typeApplicationBundleID), ptr.baseAddress, data.count, &target)
        }
        guard createStatus == noErr else { return .onDemand }
        defer { AEDisposeDesc(&target) }

        let status = AEDeterminePermissionToAutomateTarget(
            &target,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            false
        )
        return mapAutomationStatus(status)
    }
}
