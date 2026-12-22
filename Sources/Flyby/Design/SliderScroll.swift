import AppKit
import SwiftUI

/// The parts of a scroll event that matter to a slider.
struct SliderScrollInput {
    /// As `NSEvent.scrollingDeltaX` / `Y` deliver them.
    var deltaX: CGFloat = 0
    var deltaY: CGFloat = 0
    var isPrecise = true
    /// `NSEvent.isDirectionInvertedFromDevice`: macOS natural scrolling.
    var isNaturalScrolling = false
    /// Flyby's own scroll reverser also negated the deltas, which the flag above does not say.
    var isReversedByFlyby = false
    var isShiftDown = false
    var phase: NSEvent.Phase = []
    var momentumPhase: NSEvent.Phase = []
}

/// Turns scroll events into slider values: physically up or to the right is louder.
///
/// A trackpad swipe belongs to the slider it started on, keeps to one axis until the fingers
/// lift, and its momentum never changes the value. A slider inside a scrolling list takes
/// only mainly horizontal gestures, so scrolling the list cannot change volumes.
struct SliderScroll {
    enum Outcome: Equatable {
        /// Not for the slider: let the event through.
        case pass
        /// Consume the event, and set the value if there is one.
        case take(Double?)
    }

    /// 200 points of finger travel cross a 0...1 range.
    private static let valuePerPoint = 0.005
    private static let valuePerNotch = 0.05
    /// Travel needed before a swipe's axis is judged; the first events are mostly jitter.
    private static let axisThreshold: CGFloat = 4

    private var tracking = false
    private var horizontal: Bool?
    private var claimed = false
    private var travel = CGSize.zero
    /// The unrounded value of the swipe, so slow scrolling is not lost to rounding or to the
    /// snap at 100%.
    private var position: Double?

    mutating func handle(
        _ input: SliderScrollInput,
        isOverTrack: Bool,
        value: Double,
        range: ClosedRange<Double>,
        horizontalOnly: Bool
    ) -> Outcome {
        if !input.momentumPhase.isEmpty {
            return claimed && isOverTrack ? .take(nil) : .pass
        }

        // Mouse wheel: no phases, every event stands alone.
        if input.phase.isEmpty {
            tracking = false
            claimed = false
            guard isOverTrack else { return .pass }
            let isHorizontal = Self.isHorizontal(CGSize(width: input.deltaX, height: input.deltaY), strictly: horizontalOnly)
            if horizontalOnly && !isHorizontal { return .pass }
            let delta = Self.louder(input, horizontal: isHorizontal)
            guard delta != 0 else { return .take(nil) }
            let step = input.isPrecise
                ? max(abs(Double(delta)) * Self.valuePerPoint, 0.01)
                : Self.valuePerNotch
            return .take(Self.rounded(value + (delta > 0 ? step : -step), in: range))
        }

        if input.phase.contains(.began) || input.phase.contains(.mayBegin) {
            tracking = isOverTrack
            claimed = false
            horizontal = nil
            travel = .zero
            position = nil
        }
        if input.phase.contains(.ended) || input.phase.contains(.cancelled) {
            tracking = false
            return .pass
        }
        guard tracking, isOverTrack else { return .pass }

        var delta: CGFloat = 0
        if let horizontal {
            delta = Self.louder(input, horizontal: horizontal)
        } else {
            travel.width += input.deltaX
            travel.height += input.deltaY
            guard abs(travel.width) + abs(travel.height) >= Self.axisThreshold else {
                return horizontalOnly ? .pass : .take(nil)
            }
            let isHorizontal = Self.isHorizontal(travel, strictly: horizontalOnly)
            horizontal = isHorizontal
            var total = input
            total.deltaX = travel.width
            total.deltaY = travel.height
            delta = Self.louder(total, horizontal: isHorizontal)
        }
        if horizontalOnly && horizontal == false { return .pass }

        claimed = true
        let next = min(max((position ?? value) + Double(delta) * Self.valuePerPoint, range.lowerBound), range.upperBound)
        position = next
        // Sent even when unchanged: setting a muted app's volume is what unmutes it.
        return .take(Self.rounded(next, in: range))
    }

    /// `strictly` asks for a clearly sideways movement, for sliders inside a scrolling list.
    private static func isHorizontal(_ travel: CGSize, strictly: Bool) -> Bool {
        abs(travel.width) > abs(travel.height) * (strictly ? 1.5 : 1)
    }

    /// The delta on one axis, signed so that positive means louder.
    private static func louder(_ input: SliderScrollInput, horizontal: Bool) -> CGFloat {
        // Undo both inversions to get back what the fingers or the wheel did.
        let device: CGFloat = input.isNaturalScrolling ? -1 : 1
        let sign = input.isReversedByFlyby ? -device : device
        guard horizontal else { return input.deltaY * sign }
        // macOS turns Shift + wheel into a horizontal scroll; up must stay louder.
        if input.isShiftDown && input.phase.isEmpty { return input.deltaX * sign }
        // A positive horizontal delta means leftwards on the device.
        return -input.deltaX * sign
    }

    private static func rounded(_ value: Double, in range: ClosedRange<Double>) -> Double {
        min(max((value * 100).rounded() / 100, range.lowerBound), range.upperBound)
    }
}

/// Which scroll gestures a `BrandSlider` takes.
enum SliderScrolling {
    case anyDirection
    /// For a slider inside a vertical `ScrollView`.
    case horizontalOnly
}

/// Watches the scroll wheel over the view it backs. SwiftUI on macOS 13 has no scroll API, and
/// a local monitor sees the events without sitting in the way of clicks, drags or VoiceOver.
struct SliderScrollMonitor: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let scrolling: SliderScrolling

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.owner = self
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.owner = self
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var owner: SliderScrollMonitor?
        private var gesture = SliderScroll()
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let consumed = MainActor.assumeIsolated { self?.handle(event) == true }
                return consumed ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// True when the slider consumed the event.
        private func handle(_ event: NSEvent) -> Bool {
            guard let owner, let window, event.window === window else { return false }
            // Both: a row scrolled out of the list must not answer, and since macOS 14
            // `visibleRect` alone can reach past the view's own bounds.
            let isOverTrack = visibleRect.intersection(bounds).contains(convert(event.locationInWindow, from: nil))
            let outcome = gesture.handle(
                Self.input(from: event),
                isOverTrack: isOverTrack,
                value: owner.value,
                range: owner.range,
                horizontalOnly: owner.scrolling == .horizontalOnly
            )
            guard case .take(let next) = outcome else { return false }
            if let next { owner.value = next }
            return true
        }

        private static func input(from event: NSEvent) -> SliderScrollInput {
            let settings = AppSettings.shared
            // Phases mean a trackpad, as in `ScrollReverserService.isTrackpad`.
            let isTrackpad = event.hasPreciseScrollingDeltas
                && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
            let wantsReverse = isTrackpad ? settings.reverseTrackpadScroll : settings.reverseMouseScroll
            return SliderScrollInput(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                isPrecise: event.hasPreciseScrollingDeltas,
                isNaturalScrolling: event.isDirectionInvertedFromDevice,
                // With a reverse option on, permission means the event tap is running.
                isReversedByFlyby: wantsReverse && ScrollReverserService.shared.hasPermission,
                isShiftDown: event.modifierFlags.contains(.shift),
                phase: event.phase,
                momentumPhase: event.momentumPhase
            )
        }
    }
}
