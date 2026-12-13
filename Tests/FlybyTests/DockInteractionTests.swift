import AppKit
import Foundation
import Testing
@testable import Flyby

@Suite struct DockInteractionTests {

    // MARK: - ProfileScrollGesture

    @Test func trackpadGestureSwitchesOncePerSwipeAndIgnoresMomentum() {
        var gesture = ProfileScrollGesture()
        let t0 = Date(timeIntervalSince1970: 1_000)

        // Sub-threshold deltas accumulate without firing.
        #expect(gesture.step(deltaY: -10, phase: .began, momentumPhase: [], now: t0) == nil)
        #expect(gesture.step(deltaY: -10, phase: .changed, momentumPhase: [], now: t0) == nil)
        // Crossing -24 fires forward (+1) once.
        #expect(gesture.step(deltaY: -6, phase: .changed, momentumPhase: [], now: t0) == 1)
        // Further deltas in the same gesture do not re-fire.
        #expect(gesture.step(deltaY: -50, phase: .changed, momentumPhase: [], now: t0) == nil)
        // Ending resets the gesture; momentum events never fire.
        #expect(gesture.step(deltaY: 0, phase: .ended, momentumPhase: [], now: t0) == nil)
        #expect(gesture.step(deltaY: -80, phase: [], momentumPhase: .changed, now: t0) == nil)

        // Next gesture scrolling up switches backward (-1).
        #expect(gesture.step(deltaY: 30, phase: .began, momentumPhase: [], now: t0) == -1)
    }

    @Test func mouseWheelSwitchesPerNotchWithCooldown() {
        var gesture = ProfileScrollGesture()
        let t0 = Date(timeIntervalSince1970: 2_000)

        #expect(gesture.step(deltaY: 0, phase: [], momentumPhase: [], now: t0) == nil)
        #expect(gesture.step(deltaY: -1, phase: [], momentumPhase: [], now: t0) == 1)
        // Within 0.18 s cooldown: ignored.
        #expect(gesture.step(deltaY: -1, phase: [], momentumPhase: [], now: t0.addingTimeInterval(0.05)) == nil)
        // Past cooldown: fires again.
        #expect(gesture.step(deltaY: 1, phase: [], momentumPhase: [], now: t0.addingTimeInterval(0.25)) == -1)
    }

    // MARK: - DockDrag evaluation

    @Test func horizontalDragComputesTargetIndexAndRemoval() {
        let glass = CGRect(x: 0, y: 40, width: 300, height: 60)

        // Inside profile row: slot 0 spans [60, 110), slot 1 spans [110, 160), slot 2 spans [160, 210).
        let midSlot1 = DockDrag.evaluateDrag(
            point: CGPoint(x: 130, y: 70),
            glass: glass,
            origin: .profile,
            isVertical: false,
            profileStart: 60,
            slotExtent: 50,
            otherCount: 2
        )
        #expect(midSlot1.targetIndex == 1)
        #expect(!midSlot1.removing)

        // Pulled far above the glass: triggers removal for profile items.
        let pulledAway = DockDrag.evaluateDrag(
            point: CGPoint(x: 130, y: -30),
            glass: glass,
            origin: .profile,
            isVertical: false,
            profileStart: 60,
            slotExtent: 50,
            otherCount: 2
        )
        #expect(pulledAway.targetIndex == nil)
        #expect(pulledAway.removing)

        // Running apps dragged away never show removal.
        let runningPulledAway = DockDrag.evaluateDrag(
            point: CGPoint(x: 130, y: -30),
            glass: glass,
            origin: .running,
            isVertical: false,
            profileStart: 60,
            slotExtent: 50,
            otherCount: 2
        )
        #expect(!runningPulledAway.removing)
    }

    @Test func verticalDragComputesTargetIndexAlongYAxis() {
        let glass = CGRect(x: 0, y: 0, width: 60, height: 300)

        let slot2 = DockDrag.evaluateDrag(
            point: CGPoint(x: 30, y: 175),
            glass: glass,
            origin: .profile,
            isVertical: true,
            profileStart: 60,
            slotExtent: 50,
            otherCount: 3
        )
        #expect(slot2.targetIndex == 2)
        #expect(!slot2.removing)

        // Pulled far horizontally away from a vertical dock: triggers removal.
        let pulledSideways = DockDrag.evaluateDrag(
            point: CGPoint(x: 150, y: 175),
            glass: glass,
            origin: .profile,
            isVertical: true,
            profileStart: 60,
            slotExtent: 50,
            otherCount: 3
        )
        #expect(pulledSideways.targetIndex == nil)
        #expect(pulledSideways.removing)
    }

    // MARK: - Dock layout & edge detection

    @Test func dockFrameCentersAlongChosenEdge() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)

        let bottom = DockPanelController.dockFrame(size: NSSize(width: 400, height: 100), position: .bottom, screenFrame: screen, visibleFrame: visible)
        #expect(bottom == NSRect(x: 520, y: 4, width: 400, height: 100))

        let left = DockPanelController.dockFrame(size: NSSize(width: 210, height: 400), position: .left, screenFrame: screen, visibleFrame: visible)
        #expect(left == NSRect(x: 4, y: 238, width: 210, height: 400))

        let right = DockPanelController.dockFrame(size: NSSize(width: 210, height: 400), position: .right, screenFrame: screen, visibleFrame: visible)
        #expect(right == NSRect(x: 1226, y: 238, width: 210, height: 400))
    }

    @Test func edgeDetectionMatchesDockPosition() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)

        #expect(DockPanelController.isPointerAtEdge(NSPoint(x: 500, y: 0), screenFrame: screen, position: .bottom))
        #expect(!DockPanelController.isPointerAtEdge(NSPoint(x: 500, y: 10), screenFrame: screen, position: .bottom))

        #expect(DockPanelController.isPointerAtEdge(NSPoint(x: 1, y: 450), screenFrame: screen, position: .left))
        #expect(!DockPanelController.isPointerAtEdge(NSPoint(x: 20, y: 450), screenFrame: screen, position: .left))

        #expect(DockPanelController.isPointerAtEdge(NSPoint(x: 1439, y: 450), screenFrame: screen, position: .right))
        #expect(!DockPanelController.isPointerAtEdge(NSPoint(x: 1400, y: 450), screenFrame: screen, position: .right))
    }

    @Test func outerEdgeDetectionIgnoresSharedEdgesBetweenMonitors() {
        let leftScreen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rightScreen = NSRect(x: 1440, y: 0, width: 1920, height: 1080)

        // Crossing from leftScreen's right edge into rightScreen should not reveal a right dock.
        #expect(!DockPanelController.isPointerAtOuterEdge(
            NSPoint(x: 1439, y: 450),
            screenFrame: leftScreen,
            otherScreenFrames: [rightScreen],
            position: .right
        ))
        // Rightmost outer edge of rightScreen still reveals it.
        #expect(DockPanelController.isPointerAtOuterEdge(
            NSPoint(x: 3359, y: 450),
            screenFrame: rightScreen,
            otherScreenFrames: [leftScreen],
            position: .right
        ))
        // Shared left edge of rightScreen at y=450 is blocked, but the exposed segment above leftScreen (y=1000) still reveals.
        #expect(!DockPanelController.isPointerAtOuterEdge(
            NSPoint(x: 1440, y: 450),
            screenFrame: rightScreen,
            otherScreenFrames: [leftScreen],
            position: .left
        ))
        #expect(DockPanelController.isPointerAtOuterEdge(
            NSPoint(x: 1440, y: 1000),
            screenFrame: rightScreen,
            otherScreenFrames: [leftScreen],
            position: .left
        ))
    }

    @Test func selectScreenIndexPrefersChosenDisplayAndFallsBackToPrimary() {
        #expect(DockPanelController.selectScreenIndex(displayIDs: [], preferredDisplayID: 0) == nil)
        #expect(DockPanelController.selectScreenIndex(displayIDs: [10, 20], preferredDisplayID: 0) == 0)
        #expect(DockPanelController.selectScreenIndex(displayIDs: [10, 20], preferredDisplayID: 20) == 1)
        #expect(DockPanelController.selectScreenIndex(displayIDs: [10, 20], preferredDisplayID: 99) == 0)
    }

    @Test func keepOpenZoneExcludesSideLabelHeadroomOnVerticalDocks() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let leftPanel = NSRect(x: 4, y: 200, width: 210, height: 400)
        let leftZone = DockPanelController.keepOpenZone(
            panelFrame: leftPanel, screenFrame: screen, position: .left, labelHeadroom: 32, sideLabelHeadroom: 148
        )
        // Glass width is 210 - 148 = 62; zone extends from x=0 to 4 + 62 + 10 = 76.
        #expect(leftZone.minX == 0)
        #expect(leftZone.maxX == 76)

        let rightPanel = NSRect(x: 1226, y: 200, width: 210, height: 400)
        let rightZone = DockPanelController.keepOpenZone(
            panelFrame: rightPanel, screenFrame: screen, position: .right, labelHeadroom: 32, sideLabelHeadroom: 148
        )
        // Glass spans [1436 - 62, 1436] = [1374, 1436]; zone starts at 1364 and reaches screen maxX 1440.
        #expect(rightZone.minX == 1364)
        #expect(rightZone.maxX == 1440)
    }

    // MARK: - DockHoverEffect

    @Test func hoverEffectRiseScalesWithIconSize() {
        #expect(abs(DockHoverEffect.magnify.rise(for: 48) - 14.4) < 0.001)
        #expect(abs(DockHoverEffect.magnify.rise(for: 60) - 18.0) < 0.001)
        #expect(abs(DockHoverEffect.lift.rise(for: 50) - 11.0) < 0.001)
        #expect(DockHoverEffect.bounce.rise(for: 48) == 0)
        #expect(DockHoverEffect.wiggle.rise(for: 48) == 0)
        #expect(DockHoverEffect.spin.rise(for: 48) == 0)
    }
}
