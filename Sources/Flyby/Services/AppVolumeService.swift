import AppKit
import AudioToolbox
import Combine
import CoreAudio
import Darwin
import Foundation

/// An application that currently has audio sessions open.
struct AudioApp: Identifiable, Equatable {
    let id: String          // bundle identifier of the owning app
    let name: String
    let processObjectIDs: [AudioObjectID]
    let isPlaying: Bool
    /// Where the app lives on disk, for its icon.
    var bundlePath: String? = nil
}

/// Why a tap could not be created. Kept as data, not text, so the message follows the
/// language when it changes (worded by `L10n`).
enum AppVolumeError: Equatable {
    case controlFailed(app: String, detail: String)
}

/// Pure reconciliation result for `AppVolumeService.refresh()`: which apps stay visible
/// and which taps must be torn down or created/rebuilt.
struct AppVolumeReconciliation: Equatable {
    struct TapTarget: Equatable {
        let app: AudioApp
        let gain: Float
    }

    let visibleApps: [AudioApp]
    let tapsToRemove: [String]
    let tapsToCreate: [TapTarget]
}

/// Per-app volume control built on Core Audio process taps (macOS 14.2+).
///
/// For an app whose volume is not 100%, a private tap mutes the app's own output and
/// feeds its audio to an aggregate device, whose IOProc plays it on the default output
/// device scaled by the chosen gain. At 100% the tap is removed, so audio is untouched.
@MainActor
final class AppVolumeService: ObservableObject {
    static let shared = AppVolumeService()

    nonisolated static let standardMaxVolume = 1.0
    nonisolated static let boostMaxVolume = 2.0
    nonisolated static let maxVolume = boostMaxVolume
    nonisolated private static let volumesKey = "appVolumes"
    nonisolated private static let mutedKey = "appMuted"

    var activeMaxVolume: Double {
        AppSettings.shared.appVolumeBoostEnabled ? Self.boostMaxVolume : Self.standardMaxVolume
    }

    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var volumes: [String: Double] = [:]
    @Published private(set) var muted: Set<String> = []
    @Published private(set) var error: AppVolumeError?
    @Published private(set) var hasVerifiedAudioCapture = false

    var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    private let defaults: UserDefaults
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var taps: [String: Any] = [:]   // AppTap (macOS 14.2+), type-erased
    private var failedTapAppIDs: Set<String> = []
    private var outputListener: AudioObjectPropertyListenerBlock?

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let persisted = Self.loadPersisted(from: defaults)
        self.volumes = persisted.volumes
        self.muted = persisted.muted

        AppSettings.shared.$monitorAppVolume
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                enabled ? self?.start() : self?.stop()
            }
            .store(in: &cancellables)

        AppSettings.shared.$appVolumeBoostEnabled
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.timer != nil else { return }
                self.reapplyAllGains()
            }
            .store(in: &cancellables)
    }

    func openAudioCaptureSettings() {
        let urlString = if #available(macOS 14.2, *) {
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
        } else {
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Persistence

    nonisolated static func loadPersisted(from defaults: UserDefaults) -> (volumes: [String: Double], muted: Set<String>) {
        let rawVolumes = defaults.dictionary(forKey: volumesKey) as? [String: Double] ?? [:]
        var cleanVolumes: [String: Double] = [:]
        for (id, value) in rawVolumes where value.isFinite {
            let clamped = min(max(value, 0), maxVolume)
            if abs(clamped - 1.0) >= 0.01 {
                cleanVolumes[id] = clamped
            }
        }
        let rawMuted = defaults.stringArray(forKey: mutedKey) ?? []
        return (cleanVolumes, Set(rawMuted))
    }

    nonisolated static func savePersisted(volumes: [String: Double], muted: Set<String>, to defaults: UserDefaults) {
        if volumes.isEmpty {
            defaults.removeObject(forKey: volumesKey)
        } else {
            defaults.set(volumes, forKey: volumesKey)
        }
        if muted.isEmpty {
            defaults.removeObject(forKey: mutedKey)
        } else {
            defaults.set(Array(muted).sorted(), forKey: mutedKey)
        }
    }

    private func persist() {
        Self.savePersisted(volumes: volumes, muted: muted, to: defaults)
    }

    // MARK: - Lifecycle

    private func start() {
        guard isSupported, timer == nil else { return }
        refresh()
        let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.2
        self.timer = timer
        listenForOutputDeviceChanges()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        removeAllTaps()
        failedTapAppIDs.removeAll()
        apps = []
        error = nil
        stopListeningForOutputDeviceChanges()
    }

    // MARK: - Public API

    func volume(for appID: String) -> Double {
        min(volumes[appID] ?? 1.0, activeMaxVolume)
    }

    func isMuted(_ appID: String) -> Bool {
        muted.contains(appID)
    }

    func setVolume(_ value: Double, for appID: String) {
        guard isSupported else { return }
        (volumes, muted) = Self.settingVolume(
            value, for: appID, volumes: volumes, muted: muted, maxVolume: activeMaxVolume
        )
        failedTapAppIDs.remove(appID)
        persist()
        applyGain(for: appID)
    }

    func setMuted(_ isMuted: Bool, for appID: String) {
        guard isSupported else { return }
        if isMuted { muted.insert(appID) } else { muted.remove(appID) }
        failedTapAppIDs.remove(appID)
        persist()
        applyGain(for: appID)
    }

    /// The saved state after the user moves an app's slider. Anything above zero unmutes,
    /// as for the main output, and 100% needs no saved level.
    nonisolated static func settingVolume(
        _ value: Double,
        for appID: String,
        volumes: [String: Double],
        muted: Set<String>,
        maxVolume: Double = standardMaxVolume
    ) -> (volumes: [String: Double], muted: Set<String>) {
        var volumes = volumes
        var muted = muted
        let clamped = min(max(value, 0), maxVolume)
        volumes[appID] = abs(clamped - 1.0) < 0.01 ? nil : clamped
        if clamped > 0 { muted.remove(appID) }
        return (volumes, muted)
    }

    /// Replaces saved per-app volumes and mutes (e.g. from an imported backup) and reconciles taps.
    func replacePersisted(volumes newVolumes: [String: Double], muted newMuted: Set<String>) {
        var clean: [String: Double] = [:]
        for (id, value) in newVolumes where value.isFinite {
            let clamped = min(max(value, 0), Self.maxVolume)
            if abs(clamped - 1.0) >= 0.01 {
                clean[id] = clamped
            }
        }
        volumes = clean
        muted = newMuted
        failedTapAppIDs.removeAll()
        persist()
        if timer != nil {
            refresh()
        }
    }

    /// Converts a UI slider level to a perceptual amplitude multiplier:
    /// - 0...1 uses a quadratic curve so 50% sounds roughly half as loud.
    /// - 1...2 (when boost is enabled) scales up to 3.0x (~+9.5 dB), paired with soft-clipping in `applySampleGain`.
    nonisolated static func perceptualGain(for volume: Double, maxVolume: Double = standardMaxVolume) -> Float {
        let clamped = min(max(volume, 0), maxVolume)
        if clamped <= 1.0 {
            return Float(clamped * clamped)
        }
        return Float(1.0 + (clamped - 1.0) * 2.0)
    }

    /// Applies `gain` to an audio sample. Below or at unity gain (<= 1.0) it is pure linear
    /// attenuation; above unity gain it applies smooth `tanh` soft-clipping to prevent harsh digital clipping.
    nonisolated static func applySampleGain(_ sample: Float, gain: Float) -> Float {
        let scaled = sample * gain
        return gain > 1.0 ? tanhf(scaled) : scaled
    }

    /// Effective amplitude gain: 0 when muted, otherwise the perceptual gain for the chosen volume (1.0 = untouched).
    nonisolated static func effectiveGain(
        for appID: String,
        volumes: [String: Double],
        muted: Set<String>,
        maxVolume: Double = standardMaxVolume
    ) -> Float {
        if muted.contains(appID) { return 0 }
        return perceptualGain(for: volumes[appID] ?? 1.0, maxVolume: maxVolume)
    }

    private func effectiveGain(for appID: String) -> Float {
        Self.effectiveGain(for: appID, volumes: volumes, muted: muted, maxVolume: activeMaxVolume)
    }

    private func reapplyAllGains() {
        for app in apps {
            applyGain(for: app.id)
        }
        refresh()
    }

    private func applyGain(for appID: String) {
        guard #available(macOS 14.2, *) else { return }
        let gain = effectiveGain(for: appID)

        if abs(gain - 1.0) < 0.01 {
            // Back to 100%: remove the tap so the app plays normally again.
            (taps[appID] as? AppTap)?.stop()
            taps[appID] = nil
        } else if let tap = taps[appID] as? AppTap {
            tap.gain = gain
        } else if let app = apps.first(where: { $0.id == appID }), !app.processObjectIDs.isEmpty {
            createTap(for: app, gain: gain)
        }
    }

    // MARK: - Tap management

    @available(macOS 14.2, *)
    private func createTap(for app: AudioApp, gain: Float) {
        do {
            taps[app.id] = try AppTap(processObjectIDs: app.processObjectIDs, gain: gain)
            failedTapAppIDs.remove(app.id)
            hasVerifiedAudioCapture = true
            error = nil
        } catch {
            // Preserve the user's saved volume/mute across transient failures (e.g. output
            // device switching or missing permission), while pausing retries until the user
            // adjusts the app again or the output device changes.
            failedTapAppIDs.insert(app.id)
            self.error = .controlFailed(app: app.name, detail: error.localizedDescription)
        }
    }

    private func removeAllTaps() {
        if #available(macOS 14.2, *) {
            for case let tap as AppTap in taps.values { tap.stop() }
        }
        taps.removeAll()
    }

    /// Rebuilds every active tap, e.g. after the default output device changed.
    private func rebuildTaps() {
        guard #available(macOS 14.2, *) else { return }
        failedTapAppIDs.removeAll()
        removeAllTaps()
        refresh()
    }

    // MARK: - Discovery & reconciliation

    /// Decides which apps stay visible and which taps to tear down or create/rebuild.
    ///
    /// - Adjusted apps that went quiet stay visible while their app is still running, with
    ///   stale taps torn down until they open an audio session again.
    /// - Quit apps leave the list and lose their taps; their saved volume stays in `volumes`/`muted`
    ///   so relaunching them restores the chosen level.
    /// - Discovered apps with a saved adjustment automatically get a tap (or get rebuilt when
    ///   helper processes like browser tabs appear or disappear).
    nonisolated static func reconcile(
        discovered: [AudioApp],
        previousApps: [AudioApp],
        runningBundleIDs: Set<String>,
        activeTapProcessIDs: [String: [AudioObjectID]],
        volumes: [String: Double],
        muted: Set<String>,
        failedTapAppIDs: Set<String> = [],
        maxVolume: Double = standardMaxVolume
    ) -> AppVolumeReconciliation {
        let discoveredByID = Dictionary(uniqueKeysWithValues: discovered.map { ($0.id, $0) })

        var merged = discovered
        for app in previousApps where discoveredByID[app.id] == nil {
            let isAdjusted = volumes[app.id] != nil || muted.contains(app.id)
            guard isAdjusted, runningBundleIDs.contains(app.id) else { continue }
            merged.append(AudioApp(id: app.id, name: app.name, processObjectIDs: [], isPlaying: false, bundlePath: app.bundlePath))
        }
        let visibleApps = merged.sorted {
            ($0.isPlaying ? 0 : 1, $0.name.lowercased()) < ($1.isPlaying ? 0 : 1, $1.name.lowercased())
        }

        var tapsToRemove: [String] = []
        var tapsToCreate: [AppVolumeReconciliation.TapTarget] = []

        for (id, existingPIDs) in activeTapProcessIDs {
            guard let live = discoveredByID[id], !live.processObjectIDs.isEmpty else {
                tapsToRemove.append(id)
                continue
            }
            let gain = effectiveGain(for: id, volumes: volumes, muted: muted, maxVolume: maxVolume)
            if abs(gain - 1.0) < 0.01 || Set(existingPIDs) != Set(live.processObjectIDs) {
                tapsToRemove.append(id)
            }
        }

        let removedSet = Set(tapsToRemove)
        for app in discovered where !app.processObjectIDs.isEmpty {
            guard !failedTapAppIDs.contains(app.id) else { continue }
            let gain = effectiveGain(for: app.id, volumes: volumes, muted: muted, maxVolume: maxVolume)
            guard abs(gain - 1.0) >= 0.01 else { continue }
            let hasValidTap = activeTapProcessIDs[app.id] != nil && !removedSet.contains(app.id)
            if !hasValidTap {
                tapsToCreate.append(.init(app: app, gain: gain))
            }
        }

        return AppVolumeReconciliation(
            visibleApps: visibleApps,
            tapsToRemove: tapsToRemove.sorted(),
            tapsToCreate: tapsToCreate
        )
    }

    private func refresh() {
        let discovered = Self.discoverApps()
        let runningBundleIDs = Set(
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .compactMap(\.bundleIdentifier)
        )

        var activeTapProcessIDs: [String: [AudioObjectID]] = [:]
        if #available(macOS 14.2, *) {
            for (id, raw) in taps {
                if let tap = raw as? AppTap {
                    activeTapProcessIDs[id] = tap.processObjectIDs
                }
            }
        }

        let plan = Self.reconcile(
            discovered: discovered,
            previousApps: apps,
            runningBundleIDs: runningBundleIDs,
            activeTapProcessIDs: activeTapProcessIDs,
            volumes: volumes,
            muted: muted,
            failedTapAppIDs: failedTapAppIDs,
            maxVolume: activeMaxVolume
        )

        apps = plan.visibleApps

        if #available(macOS 14.2, *) {
            for id in plan.tapsToRemove {
                (taps[id] as? AppTap)?.stop()
                taps[id] = nil
            }
            for target in plan.tapsToCreate {
                createTap(for: target.app, gain: target.gain)
            }
        }
    }

    private static func discoverApps() -> [AudioApp] {
        var grouped: [String: (app: NSRunningApplication, objects: [AudioObjectID], playing: Bool)] = [:]

        for object in processObjects() {
            guard let pid = pid(of: object),
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let owner = owningApp(of: pid),
                  let bundleID = owner.bundleIdentifier else { continue }

            var entry = grouped[bundleID] ?? (owner, [], false)
            entry.objects.append(object)
            entry.playing = entry.playing || isRunningOutput(object)
            grouped[bundleID] = entry
        }

        return grouped.map { bundleID, entry in
            AudioApp(
                id: bundleID,
                name: entry.app.localizedName ?? bundleID,
                processObjectIDs: entry.objects,
                isPlaying: entry.playing,
                // Safari's /Applications entry is a symlink, whose icon has an alias badge.
                bundlePath: entry.app.bundleURL?.resolvingSymlinksInPath().path
            )
        }
    }

    /// Walks up the process tree (browser helpers → browser) to the regular GUI app.
    private static func owningApp(of pid: pid_t) -> NSRunningApplication? {
        var current = pid
        for _ in 0..<8 {
            if let app = NSRunningApplication(processIdentifier: current), app.activationPolicy == .regular {
                return app
            }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            let parent = pid_t(info.pbi_ppid)
            if parent <= 1 || parent == current { return nil }
            current = parent
        }
        return nil
    }

    private static func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private static func pid(of object: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func isRunningOutput(_ object: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    // MARK: - Output device changes

    private func listenForOutputDeviceChanges() {
        guard outputListener == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.rebuildTaps() }
        }
        outputListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
    }

    private func stopListeningForOutputDeviceChanges() {
        guard let listener = outputListener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
        outputListener = nil
    }
}

// MARK: - Tap

@available(macOS 14.2, *)
private final class AppTap {
    struct TapError: LocalizedError {
        let operation: String
        let status: OSStatus
        var errorDescription: String? { "\(operation) failed (error \(status))." }
    }

    let processObjectIDs: [AudioObjectID]

    /// Linear gain applied by the IOProc. Written from the main thread and read from the
    /// audio thread; an aligned Float load/store is sufficient here.
    var gain: Float {
        get { gainStorage.pointee }
        set { gainStorage.pointee = newValue }
    }

    private let gainStorage = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    init(processObjectIDs: [AudioObjectID], gain: Float) throws {
        self.processObjectIDs = processObjectIDs
        gainStorage.initialize(to: gain)

        do {
            try setUp()
        } catch {
            stop()
            throw error
        }
    }

    private func setUp() throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.uuid = UUID()
        description.muteBehavior = .mutedWhenTapped   // silence the original output
        description.isPrivate = true

        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw TapError(operation: "Creating the audio tap", status: status) }

        let outputUID = try Self.defaultOutputDeviceUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Flyby App Volume",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString
            ]]
        ]

        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { throw TapError(operation: "Creating the aggregate device", status: status) }

        let gainPointer = gainStorage
        status = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, inputData, _, outputData, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            let output = UnsafeMutableAudioBufferListPointer(outputData)
            let gain = gainPointer.pointee

            for index in 0..<output.count {
                guard let destination = output[index].mData else { continue }
                guard index < input.count,
                      let source = input[index].mData,
                      input[index].mDataByteSize == output[index].mDataByteSize else {
                    memset(destination, 0, Int(output[index].mDataByteSize))
                    continue
                }
                let samples = Int(output[index].mDataByteSize) / MemoryLayout<Float>.size
                let src = source.assumingMemoryBound(to: Float.self)
                let dst = destination.assumingMemoryBound(to: Float.self)
                for i in 0..<samples {
                    dst[i] = AppVolumeService.applySampleGain(src[i], gain: gain)
                }
            }
        }
        guard status == noErr else { throw TapError(operation: "Creating the audio callback", status: status) }

        status = AudioDeviceStart(aggregateID, ioProcID)
        guard status == noErr else { throw TapError(operation: "Starting audio", status: status) }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit {
        stop()
        gainStorage.deallocate()
    }

    private static func defaultOutputDeviceUID() throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr else { throw TapError(operation: "Finding the output device", status: status) }

        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid)
        guard status == noErr, let uid else { throw TapError(operation: "Reading the output device", status: status) }
        return uid.takeRetainedValue() as String
    }
}
