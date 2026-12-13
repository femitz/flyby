import AudioToolbox
import CoreAudio
import Foundation

/// A physical or virtual audio output device available on the Mac.
struct AudioOutputDevice: Identifiable, Equatable {
    let id: AudioObjectID
    let name: String
}

/// Master volume / mute of the default output device (the mixer's "Saída geral" row)
/// plus reactive output-device discovery and switching via Core Audio property listeners.
@MainActor
final class OutputVolumeService: ObservableObject {
    static let shared = OutputVolumeService()

    /// nil until a device is read, or when it has no name; the panel then shows a generic one.
    @Published private(set) var deviceName: String?
    @Published private(set) var currentDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    @Published private(set) var outputDevices: [AudioOutputDevice] = []
    @Published private(set) var volume: Double = 0
    @Published private(set) var isMuted = false
    @Published private(set) var isAvailable = false

    private var volumeBeforeMute: Double?
    private var isObserving = false
    private var systemListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var observedDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    private init() {}

    /// Attaches Core Audio listeners while the panel is visible so the slider reacts
    /// immediately to keyboard volume keys and output-device changes with zero polling.
    func startObserving() {
        refresh()
        guard !isObserving else { return }
        isObserving = true

        let system = AudioObjectID(kAudioObjectSystemObject)
        let systemSelectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDevices
        ]
        for selector in systemSelectors {
            var addr = Self.address(selector, scope: kAudioObjectPropertyScopeGlobal)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            if AudioObjectAddPropertyListenerBlock(system, &addr, DispatchQueue.main, block) == noErr {
                systemListeners.append((addr, block))
            }
        }
        syncDeviceListeners(for: currentDeviceID)
    }

    func stopObserving() {
        guard isObserving else { return }
        isObserving = false
        removeDeviceListeners()
        let system = AudioObjectID(kAudioObjectSystemObject)
        for (addr, block) in systemListeners {
            var mutableAddr = addr
            AudioObjectRemovePropertyListenerBlock(system, &mutableAddr, DispatchQueue.main, block)
        }
        systemListeners.removeAll()
    }

    func refresh() {
        outputDevices = Self.discoverOutputDevices()

        guard let device = Self.defaultOutputDevice() else {
            currentDeviceID = AudioObjectID(kAudioObjectUnknown)
            deviceName = nil
            isAvailable = false
            if isObserving { syncDeviceListeners(for: currentDeviceID) }
            return
        }

        if device != currentDeviceID {
            volumeBeforeMute = nil
        }
        currentDeviceID = device
        deviceName = Self.name(of: device)
        if isObserving { syncDeviceListeners(for: device) }

        guard let current = Self.readVolume(device) else {
            isAvailable = false
            return
        }
        isAvailable = true
        volume = Double(current)
        isMuted = Self.hasMute(device) ? Self.readMute(device) : volumeBeforeMute != nil
    }

    func selectOutputDevice(_ deviceID: AudioObjectID) {
        guard deviceID != kAudioObjectUnknown, deviceID != currentDeviceID else { return }
        var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var target = deviceID
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &target
        )
        if status == noErr {
            refresh()
        }
    }

    func setVolume(_ value: Double) {
        guard let device = Self.defaultOutputDevice() else { return }
        let clamped = min(max(value, 0), 1)
        Self.writeVolume(device, Float32(clamped))
        volume = clamped
        if clamped > 0, isMuted { setMuted(false) }
    }

    func setMuted(_ muted: Bool) {
        guard let device = Self.defaultOutputDevice() else { return }
        if Self.hasMute(device) {
            Self.writeMute(device, muted)
        } else if muted {
            // Device without a mute switch: emulate it with volume 0.
            volumeBeforeMute = volume
            Self.writeVolume(device, 0)
            volume = 0
        } else if let previous = volumeBeforeMute {
            volumeBeforeMute = nil
            Self.writeVolume(device, Float32(previous))
            volume = previous
        }
        isMuted = muted
    }

    // MARK: - Device listeners

    private func syncDeviceListeners(for device: AudioObjectID) {
        guard device != observedDeviceID else { return }
        removeDeviceListeners()
        guard device != kAudioObjectUnknown else { return }

        observedDeviceID = device
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            kAudioDevicePropertyMute
        ]
        for selector in selectors {
            var addr = Self.address(selector)
            guard AudioObjectHasProperty(device, &addr) else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            if AudioObjectAddPropertyListenerBlock(device, &addr, DispatchQueue.main, block) == noErr {
                deviceListeners.append((addr, block))
            }
        }
    }

    private func removeDeviceListeners() {
        guard observedDeviceID != kAudioObjectUnknown else { return }
        for (addr, block) in deviceListeners {
            var mutableAddr = addr
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &mutableAddr, DispatchQueue.main, block)
        }
        deviceListeners.removeAll()
        observedDeviceID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: - Core Audio

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func discoverOutputDevices() -> [AudioOutputDevice] {
        var addr = address(kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var deviceIDs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &deviceIDs) == noErr else { return [] }

        return deviceIDs.compactMap { id -> AudioOutputDevice? in
            guard hasOutputChannels(id), let deviceName = name(of: id), !deviceName.isEmpty else { return nil }
            return AudioOutputDevice(id: id, name: deviceName)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func hasOutputChannels(_ device: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    private static func defaultOutputDevice() -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func name(of device: AudioObjectID) -> String? {
        var address = address(kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func readVolume(_ device: AudioObjectID) -> Float32? {
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func writeVolume(_ device: AudioObjectID, _ value: Float32) {
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var value = value
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    private static func hasMute(_ device: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyMute)
        return AudioObjectHasProperty(device, &address)
    }

    private static func readMute(_ device: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyMute)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    private static func writeMute(_ device: AudioObjectID, _ muted: Bool) {
        var address = address(kAudioDevicePropertyMute)
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}
