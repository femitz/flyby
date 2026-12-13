import CoreAudio
import Foundation
import Testing
@testable import Flyby

@Suite struct AppVolumeServiceTests {
    private func app(
        _ id: String,
        name: String? = nil,
        pids: [AudioObjectID] = [10],
        playing: Bool = true
    ) -> AudioApp {
        AudioApp(id: id, name: name ?? id, processObjectIDs: pids, isPlaying: playing)
    }

    // MARK: - Reconciliation

    @Test func quitAppsAreRemovedAndTheirTapsAreTornDown() {
        let spotify = app("com.spotify.client", name: "Spotify", pids: [42], playing: true)
        let plan = AppVolumeService.reconcile(
            discovered: [],
            previousApps: [spotify],
            runningBundleIDs: [],
            activeTapProcessIDs: ["com.spotify.client": [42]],
            volumes: ["com.spotify.client": 0.5],
            muted: []
        )

        #expect(plan.visibleApps.isEmpty)
        #expect(plan.tapsToRemove == ["com.spotify.client"])
        #expect(plan.tapsToCreate.isEmpty)
    }

    @Test func quietRunningAdjustedAppStaysVisibleWithoutStaleTap() {
        let spotify = app("com.spotify.client", name: "Spotify", pids: [42], playing: true)
        let plan = AppVolumeService.reconcile(
            discovered: [],
            previousApps: [spotify],
            runningBundleIDs: ["com.spotify.client"],
            activeTapProcessIDs: ["com.spotify.client": [42]],
            volumes: ["com.spotify.client": 0.4],
            muted: []
        )

        #expect(plan.visibleApps == [
            AudioApp(id: "com.spotify.client", name: "Spotify", processObjectIDs: [], isPlaying: false)
        ])
        #expect(plan.tapsToRemove == ["com.spotify.client"])
        #expect(plan.tapsToCreate.isEmpty)
    }

    @Test func persistedVolumeAutoCreatesTapWhenAppReappears() {
        let spotify = app("com.spotify.client", name: "Spotify", pids: [99], playing: true)
        let plan = AppVolumeService.reconcile(
            discovered: [spotify],
            previousApps: [],
            runningBundleIDs: ["com.spotify.client"],
            activeTapProcessIDs: [:],
            volumes: ["com.spotify.client": 0.5],
            muted: []
        )

        #expect(plan.visibleApps == [spotify])
        #expect(plan.tapsToRemove.isEmpty)
        #expect(plan.tapsToCreate == [.init(app: spotify, gain: 0.25)])
    }

    @Test func perceptualGainUsesQuadraticCurve() {
        #expect(AppVolumeService.perceptualGain(for: 0) == 0)
        #expect(abs(AppVolumeService.perceptualGain(for: 0.5) - 0.25) < 0.0001)
        #expect(AppVolumeService.perceptualGain(for: 1.0) == 1.0)
        #expect(AppVolumeService.perceptualGain(for: -0.5) == 0)
    }

    @Test func failedAppsSkipRetryingWhileKeepingVisibility() {
        let spotify = app("com.spotify.client", name: "Spotify", pids: [99], playing: true)
        let plan = AppVolumeService.reconcile(
            discovered: [spotify],
            previousApps: [],
            runningBundleIDs: ["com.spotify.client"],
            activeTapProcessIDs: [:],
            volumes: ["com.spotify.client": 0.5],
            muted: [],
            failedTapAppIDs: ["com.spotify.client"]
        )

        #expect(plan.visibleApps == [spotify])
        #expect(plan.tapsToRemove.isEmpty)
        #expect(plan.tapsToCreate.isEmpty)
    }

    @Test func tapIsRebuiltWhenHelperProcessesChange() {
        let chrome = app("com.google.Chrome", name: "Google Chrome", pids: [10, 11], playing: true)
        let plan = AppVolumeService.reconcile(
            discovered: [chrome],
            previousApps: [chrome],
            runningBundleIDs: ["com.google.Chrome"],
            activeTapProcessIDs: ["com.google.Chrome": [10]],
            volumes: [:],
            muted: ["com.google.Chrome"]
        )

        #expect(plan.tapsToRemove == ["com.google.Chrome"])
        #expect(plan.tapsToCreate == [.init(app: chrome, gain: 0)])
    }

    @Test func tapIsRemovedWhenGainReturnsToFull() {
        let music = app("com.apple.Music", name: "Music", pids: [7], playing: true)
        let plan = AppVolumeService.reconcile(
            discovered: [music],
            previousApps: [music],
            runningBundleIDs: ["com.apple.Music"],
            activeTapProcessIDs: ["com.apple.Music": [7]],
            volumes: [:],
            muted: []
        )

        #expect(plan.tapsToRemove == ["com.apple.Music"])
        #expect(plan.tapsToCreate.isEmpty)
    }

    @Test func activeTapWithUnchangedProcessesIsKept() {
        let music = app("com.apple.Music", name: "Music", pids: [7, 8], playing: true)
        let plan = AppVolumeService.reconcile(
            discovered: [music],
            previousApps: [music],
            runningBundleIDs: ["com.apple.Music"],
            activeTapProcessIDs: ["com.apple.Music": [8, 7]],
            volumes: ["com.apple.Music": 0.6],
            muted: []
        )

        #expect(plan.tapsToRemove.isEmpty)
        #expect(plan.tapsToCreate.isEmpty)
    }

    // MARK: - Persistence

    @Test func persistedVolumesAndMutesRoundTripAndSanitize() {
        let suiteName = "flyby-volume-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppVolumeService.savePersisted(
            volumes: ["a": 0.5, "b": -0.2, "c": 1.0, "d": 1.5],
            muted: ["b", "z"],
            to: defaults
        )

        let loaded = AppVolumeService.loadPersisted(from: defaults)
        #expect(loaded.volumes == ["a": 0.5, "b": 0.0])
        #expect(loaded.muted == ["b", "z"])

        AppVolumeService.savePersisted(volumes: [:], muted: [], to: defaults)
        let cleared = AppVolumeService.loadPersisted(from: defaults)
        #expect(cleared.volumes.isEmpty)
        #expect(cleared.muted.isEmpty)
    }
}
