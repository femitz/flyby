import AppKit
import Testing
@testable import Flyby

@Suite struct SliderScrollTests {
    private func send(
        _ gesture: inout SliderScroll,
        x: CGFloat = 0,
        y: CGFloat = 0,
        phase: NSEvent.Phase = [],
        momentum: NSEvent.Phase = [],
        value: Double = 0.5,
        range: ClosedRange<Double> = 0...1,
        inList: Bool = false,
        over: Bool = true,
        precise: Bool = true,
        natural: Bool = false,
        reversed: Bool = false,
        shift: Bool = false
    ) -> SliderScroll.Outcome {
        gesture.handle(
            SliderScrollInput(
                deltaX: x, deltaY: y, isPrecise: precise, isNaturalScrolling: natural,
                isReversedByFlyby: reversed, isShiftDown: shift, phase: phase, momentumPhase: momentum
            ),
            isOverTrack: over, value: value, range: range, horizontalOnly: inList
        )
    }

    private func notch(
        x: CGFloat = 0, y: CGFloat = 0, value: Double = 0.5, inList: Bool = false,
        natural: Bool = false, reversed: Bool = false, shift: Bool = false
    ) -> SliderScroll.Outcome {
        var gesture = SliderScroll()
        return send(&gesture, x: x, y: y, value: value, inList: inList, precise: false,
                    natural: natural, reversed: reversed, shift: shift)
    }

    @Test(arguments: [false, true], [false, true])
    func physicallyUpIsLouderWhateverTheScrollDirection(natural: Bool, reversed: Bool) {
        // What a wheel rolled up delivers after macOS and Flyby have had their say.
        let delta: CGFloat = natural != reversed ? -1 : 1
        #expect(notch(y: delta, natural: natural, reversed: reversed) == .take(0.55))
        #expect(notch(y: -delta, natural: natural, reversed: reversed) == .take(0.45))
    }

    @Test func physicallyRightIsLouder() {
        #expect(notch(x: -1) == .take(0.55))
        #expect(notch(x: 1, natural: true) == .take(0.55))
        #expect(notch(x: -1, natural: true, reversed: true) == .take(0.55))
    }

    @Test func shiftWheelUpStaysLouder() {
        #expect(notch(x: 1, inList: true, shift: true) == .take(0.55))
    }

    @Test func wheelNotchesStopAtTheEnds() {
        #expect(notch(y: 1, value: 0.98) == .take(1))
        #expect(notch(y: -1, value: 0.02) == .take(0))
    }

    @Test func nothingHappensAwayFromTheTrack() {
        var gesture = SliderScroll()
        #expect(send(&gesture, y: 1, over: false, precise: false) == .pass)
        #expect(send(&gesture, y: 20, phase: .began, over: false) == .pass)
        // The list moved a slider under the pointer in mid-swipe.
        #expect(send(&gesture, x: -20, phase: .changed) == .pass)
    }

    @Test func swipeScalesWithTravel() {
        var gesture = SliderScroll()
        #expect(send(&gesture, y: 20, phase: .began) == .take(0.6))
        #expect(send(&gesture, y: -10, phase: .changed, value: 0.6) == .take(0.55))
    }

    @Test func slowSwipeStillLeavesFullVolume() {
        var gesture = SliderScroll()
        var value = 1.0
        var phase = NSEvent.Phase.began
        for _ in 0..<20 {
            if case .take(let next?) = send(&gesture, y: -1, phase: phase, value: value) {
                value = next
            }
            // The mixer treats anything within 1% of full as full.
            if abs(value - 1) < 0.01 { value = 1 }
            phase = .changed
        }
        #expect(value == 0.9)
    }

    @Test func momentumNeverChangesTheValue() {
        var gesture = SliderScroll()
        _ = send(&gesture, y: 20, phase: .began)
        _ = send(&gesture, phase: .ended)
        #expect(send(&gesture, y: 30, momentum: .began) == .take(nil))
        #expect(send(&gesture, y: 30, momentum: .changed) == .take(nil))
    }

    @Test func verticalScrollOfTheListPassesThrough() {
        var gesture = SliderScroll()
        #expect(send(&gesture, x: 1, phase: .began, inList: true) == .pass)
        #expect(send(&gesture, y: -30, phase: .changed, inList: true) == .pass)
        // A sideways wobble later in the same swipe still belongs to the list.
        #expect(send(&gesture, x: -40, phase: .changed, inList: true) == .pass)
        #expect(send(&gesture, y: -30, momentum: .changed, inList: true) == .pass)
        #expect(notch(y: 1, inList: true) == .pass)
    }

    @Test func sidewaysSwipeInTheListChangesTheValue() {
        var gesture = SliderScroll()
        #expect(send(&gesture, x: -20, y: 5, phase: .began, inList: true) == .take(0.6))
        #expect(send(&gesture, x: -2, y: 9, phase: .changed, value: 0.6, inList: true) == .take(0.61))
    }

    @Test func swipingUpAtTheTopStillReportsTheValue() {
        // A muted app at 100% has nowhere to go, but setting its volume is what unmutes it.
        var gesture = SliderScroll()
        _ = send(&gesture, y: 10, phase: .began, value: 1)
        #expect(send(&gesture, y: 10, phase: .changed, value: 1) == .take(1))
    }
}
