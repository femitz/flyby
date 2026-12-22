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

    @Test func perceptualGainUsesQuadraticCurveAndOptionalBoost() {
        #expect(AppVolumeService.perceptualGain(for: 0) == 0)
        #expect(abs(AppVolumeService.perceptualGain(for: 0.5) - 0.25) < 0.0001)
        #expect(AppVolumeService.perceptualGain(for: 1.0) == 1.0)
        #expect(AppVolumeService.perceptualGain(for: -0.5) == 0)
        // Standard mode caps at 1.0; boost mode scales up to 3.0x at 200%.
        #expect(AppVolumeService.perceptualGain(for: 1.5, maxVolume: AppVolumeService.standardMaxVolume) == 1.0)
        #expect(abs(AppVolumeService.perceptualGain(for: 1.5, maxVolume: AppVolumeService.boostMaxVolume) - 2.0) < 0.0001)
        #expect(abs(AppVolumeService.perceptualGain(for: 2.0, maxVolume: AppVolumeService.boostMaxVolume) - 3.0) < 0.0001)
    }

    @Test func sampleGainAppliesSoftClippingOnlyAboveUnity() {
        // Attenuation (<= 1.0) stays strictly linear.
        #expect(abs(AppVolumeService.applySampleGain(0.5, gain: 0.5) - 0.25) < 0.0001)
        #expect(abs(AppVolumeService.applySampleGain(0.8, gain: 1.0) - 0.8) < 0.0001)
        // Boost (> 1.0) stays bounded in (-1, 1) via tanh soft-clipping.
        let boostedQuiet = AppVolumeService.applySampleGain(0.2, gain: 2.0)
        #expect(boostedQuiet > 0.2 && boostedQuiet < 1.0)
        let boostedPeak = AppVolumeService.applySampleGain(0.9, gain: 3.0)
        #expect(boostedPeak > 0.9 && boostedPeak < 1.0)
        let boostedNegPeak = AppVolumeService.applySampleGain(-0.9, gain: 3.0)
        #expect(boostedNegPeak < -0.9 && boostedNegPeak > -1.0)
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

    @Test func quietAdjustedAppKeepsItsIcon() {
        var spotify = app("com.spotify.client", name: "Spotify")
        spotify.bundlePath = "/Applications/Spotify.app"
        let plan = AppVolumeService.reconcile(
            discovered: [],
            previousApps: [spotify],
            runningBundleIDs: ["com.spotify.client"],
            activeTapProcessIDs: [:],
            volumes: ["com.spotify.client": 0.4],
            muted: []
        )

        #expect(plan.visibleApps.first?.bundlePath == "/Applications/Spotify.app")
    }

    @Test func initialsComeFromLettersAndDigitsOnly() {
        #expect(MixerView.initials(for: "T3 Code (Beta)") == "TC")
        #expect(MixerView.initials(for: "Google Chrome") == "GC")
        #expect(MixerView.initials(for: "spotify") == "S")
        #expect(MixerView.initials(for: "(Beta) - 1Password") == "B1")
        #expect(MixerView.initials(for: "---") == "")
    }

    @Test func movingTheSliderAboveZeroUnmutes() {
        let state = AppVolumeService.settingVolume(0.4, for: "a", volumes: [:], muted: ["a", "b"])

        #expect(state.muted == ["b"])
        #expect(AppVolumeService.effectiveGain(for: "a", volumes: state.volumes, muted: state.muted)
            == AppVolumeService.perceptualGain(for: 0.4))
    }

    @Test func movingTheSliderToZeroKeepsTheMute() {
        let state = AppVolumeService.settingVolume(0, for: "a", volumes: ["a": 0.5], muted: ["a"])

        #expect(state.muted == ["a"])
        #expect(state.volumes == ["a": 0])
    }

    @Test func fullVolumeClearsTheSavedLevelAndTheMute() {
        let state = AppVolumeService.settingVolume(1, for: "a", volumes: ["a": 0.5], muted: ["a"])

        #expect(state.volumes.isEmpty)
        #expect(state.muted.isEmpty)
    }

    // MARK: - Persistence

    @Test func persistedVolumesAndMutesRoundTripAndSanitize() {
        let suiteName = "flyby-volume-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppVolumeService.savePersisted(
            volumes: ["a": 0.5, "b": -0.2, "c": 1.0, "d": 1.5, "e": 3.5],
            muted: ["b", "z"],
            to: defaults
        )

        let loaded = AppVolumeService.loadPersisted(from: defaults)
        #expect(loaded.volumes == ["a": 0.5, "b": 0.0, "d": 1.5, "e": 2.0])
        #expect(loaded.muted == ["b", "z"])

        AppVolumeService.savePersisted(volumes: [:], muted: [], to: defaults)
        let cleared = AppVolumeService.loadPersisted(from: defaults)
        #expect(cleared.volumes.isEmpty)
        #expect(cleared.muted.isEmpty)
    }
}
