import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import os

private let log = Logger(subsystem: "com.flyby.menubar", category: "scroll")

/// Thread-safe state shared between the main actor and the dedicated event-tap thread.
private final class ScrollTapState: @unchecked Sendable {
    private let lock = NSLock()
    private var _reverseMouse = false
    private var _reverseTrackpad = false
    private var _tap: CFMachPort?
    private var _runLoop: CFRunLoop?
    private var _stopped = false

    var flags: (mouse: Bool, trackpad: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (_reverseMouse, _reverseTrackpad)
    }

    func updateFlags(mouse: Bool, trackpad: Bool) {
        lock.lock()
        _reverseMouse = mouse
        _reverseTrackpad = trackpad
        lock.unlock()
    }

    var currentTap: CFMachPort? {
        lock.lock()
        defer { lock.unlock() }
        return _tap
    }

    func begin(tap: CFMachPort) {
        lock.lock()
        _stopped = false
        _tap = tap
        _runLoop = nil
        lock.unlock()
    }

    /// Registers the tap thread's run loop; returns false if `stop()` already ran before the thread started.
    func attach(runLoop: CFRunLoop) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !_stopped else { return false }
        _runLoop = runLoop
        return true
    }

    func stop() {
        lock.lock()
        _stopped = true
        let runLoop = _runLoop
        let tap = _tap
        lock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoop {
            CFRunLoopStop(runLoop)
        }
    }

    func finish() {
        lock.lock()
        _tap = nil
        _runLoop = nil
        lock.unlock()
    }

    func reenableTap() {
        lock.lock()
        let tap = _stopped ? nil : _tap
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }
}

/// Reverses the scroll direction of the mouse, the trackpad, or both, independently.
///
/// macOS has a single "natural scrolling" switch for every device. This service sits
/// in front of it with a session event tap on a dedicated thread so UI work on the main
/// thread can never stall system scrolling or trigger tap timeouts.
@MainActor
final class ScrollReverserService: ObservableObject {
    static let shared = ScrollReverserService()

    /// False while a reverse option is on but the user has not granted Accessibility yet.
    @Published private(set) var hasPermission = AXIsProcessTrusted()

    private let tapState = ScrollTapState()
    private var tapThread: Thread?
    private var permissionTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var promptedForPermission = false

    private var reverseMouse = false
    private var reverseTrackpad = false

    private init() {
        let settings = AppSettings.shared
        settings.$reverseMouseScroll
            .combineLatest(settings.$reverseTrackpadScroll)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mouse, trackpad in
                self?.apply(mouse: mouse, trackpad: trackpad)
            }
            .store(in: &cancellables)
    }

    func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    func stop() {
        removeTap()
        stopWaitingForPermission()
    }

    // MARK: - Lifecycle

    private func apply(mouse: Bool, trackpad: Bool) {
        reverseMouse = mouse
        reverseTrackpad = trackpad
        tapState.updateFlags(mouse: mouse, trackpad: trackpad)

        guard mouse || trackpad else {
            stop()
            hasPermission = AXIsProcessTrusted()
            return
        }
        if tapThread == nil { installTap() }
    }

    private func installTap() {
        log.notice("installTap trusted=\(AXIsProcessTrusted(), privacy: .public) mouse=\(self.reverseMouse, privacy: .public) trackpad=\(self.reverseTrackpad, privacy: .public)")
        guard AXIsProcessTrusted() else {
            hasPermission = false
            requestPermission()
            return
        }
        hasPermission = true
        stopWaitingForPermission()

        let state = tapState
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        let retainedState = Unmanaged.passRetained(state)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: scrollTapCallback,
            userInfo: retainedState.toOpaque()
        ) else {
            retainedState.release()
            log.error("event tap creation failed although trusted")
            // Trusted but the tap still failed (e.g. stale grant after an update): wait and retry.
            hasPermission = false
            waitForPermission()
            return
        }

        state.begin(tap: tap)
        let thread = Thread {
            guard let tap = state.currentTap else {
                retainedState.release()
                return
            }
            let runLoop = CFRunLoopGetCurrent()!
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            if state.attach(runLoop: runLoop) {
                CFRunLoopAddSource(runLoop, source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                CFRunLoopRun()
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
            }
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            state.finish()
            retainedState.release()
        }
        thread.name = "com.flyby.scroll-reverser"
        thread.qualityOfService = .userInteractive
        thread.start()
        tapThread = thread
        log.notice("event tap installed on dedicated thread")
    }

    private func removeTap() {
        tapState.stop()
        tapThread = nil
    }

    // MARK: - Accessibility permission

    private func requestPermission() {
        if !promptedForPermission {
            promptedForPermission = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        waitForPermission()
    }

    /// There is no notification for an Accessibility grant, so poll while waiting for one.
    private func waitForPermission() {
        guard permissionTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted() else { return }
                self.stopWaitingForPermission()
                if self.tapThread == nil, self.reverseMouse || self.reverseTrackpad { self.installTap() }
            }
        }
        timer.tolerance = 0.2
        permissionTimer = timer
    }

    private func stopWaitingForPermission() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    // MARK: - Event handling

    /// Trackpad (and Magic Mouse) scrolls always carry a gesture or momentum phase;
    /// mouse wheels never do, even the "smooth" continuous ones.
    nonisolated fileprivate static func isTrackpad(_ event: CGEvent) -> Bool {
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        return continuous && (phase != 0 || momentum != 0)
    }

    nonisolated fileprivate static func reverse(_ event: CGEvent) {
        // Read everything first: setting one delta field makes CoreGraphics recompute the others.
        let delta1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let delta2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let fixed1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let fixed2 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let point1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let point2 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)

        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -delta1)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: -delta2)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed1)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -fixed2)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -point1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -point2)
    }
}

private func scrollTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let state = Unmanaged<ScrollTapState>.fromOpaque(userInfo).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        log.notice("event tap disabled by system (\(type.rawValue, privacy: .public)), re-enabling")
        state.reenableTap()
    case .scrollWheel:
        let flags = state.flags
        let trackpad = ScrollReverserService.isTrackpad(event)
        if trackpad ? flags.trackpad : flags.mouse {
            ScrollReverserService.reverse(event)
        }
    default:
        break
    }
    return Unmanaged.passUnretained(event)
}
