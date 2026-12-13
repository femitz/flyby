import AppKit
import Combine
import SwiftUI

/// Never takes keyboard focus, so clicking the dock leaves the frontmost app's typing alone.
private final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Where the pointer is over the dock, in the dock view's coordinates (top-left origin).
/// Drives the hover labels.
@MainActor
final class DockPointer: ObservableObject {
    @Published var location: CGPoint?
}

/// Dragging an icon of the dock: reorders the active profile, pins an open app dropped among
/// the profile's apps, or removes a profile app dropped well outside the dock.
@MainActor
final class DockDrag: ObservableObject {
    enum Section { case fixed, profile, running }

    /// Where each icon is, in the dock view's coordinates; reported by DockView.
    struct Slot: Equatable {
        let id: String
        let section: Section
        let frame: CGRect
    }

    struct Session {
        let entry: DockEntry
        let origin: Section
        let isVertical: Bool
        /// Start edge of the profile row/column and the extent of one icon along the primary axis,
        /// taken when the drag starts. Icons are all the same size, so slot positions stay valid
        /// while the row/column reflows around the dragged icon.
        let profileStart: CGFloat
        let slotExtent: CGFloat
        /// Profile apps other than the dragged one.
        let otherCount: Int
        var location: CGPoint
        /// The pointer on screen, for the floating icon's window.
        var screenLocation: NSPoint
        /// Where it would land in the profile; nil when it is outside the profile row/column.
        var targetIndex: Int?
        /// A profile app far enough outside the dock: releasing removes it from the profile.
        var removing = false
    }

    /// How far outside the glass a profile app must go before releasing removes it, so a
    /// drag that only slips off the row cancels instead.
    nonisolated private static let removeMargin = CGSize(width: 24, height: 50)

    var slots: [Slot] = []
    @Published var session: Session?

    /// A press on a profile or open app; nil for Finder, Downloads, the Trash or empty space.
    func begin(at point: CGPoint, screen: NSPoint, service: DockService, isVertical: Bool = false) -> Bool {
        guard let slot = slots.first(where: { $0.section != .fixed && $0.frame.contains(point) }),
              let entry = (service.profileApps + service.running).first(where: { $0.id == slot.id })
        else { return false }

        let profileSlots = slots
            .filter { $0.section == .profile }
            .sorted { isVertical ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
        let start = (isVertical ? profileSlots.first?.frame.minY : profileSlots.first?.frame.minX)
            ?? slots.filter { $0.section == .fixed }.map { isVertical ? $0.frame.maxY : $0.frame.maxX }.max().map { $0 + 2 }
            ?? (isVertical ? slot.frame.minY : slot.frame.minX)
        let extent = (isVertical ? slot.frame.height : slot.frame.width) + 2
        session = Session(
            entry: entry,
            origin: slot.section,
            isVertical: isVertical,
            profileStart: start,
            slotExtent: extent,
            otherCount: profileSlots.count - (slot.section == .profile ? 1 : 0),
            location: point,
            screenLocation: screen,
            targetIndex: slot.section == .profile ? profileSlots.firstIndex { $0.id == slot.id } : nil
        )
        return true
    }

    /// Pure drag calculation for landing slot and removal state, supporting both horizontal and vertical docks.
    nonisolated static func evaluateDrag(
        point: CGPoint,
        glass: CGRect,
        origin: Section,
        isVertical: Bool,
        profileStart: CGFloat,
        slotExtent: CGFloat,
        otherCount: Int
    ) -> (targetIndex: Int?, removing: Bool) {
        let margin = isVertical
            ? CGSize(width: removeMargin.height, height: removeMargin.width)
            : removeMargin
        let removing = origin == .profile && !glass.insetBy(dx: -margin.width, dy: -margin.height).contains(point)
        guard slotExtent > 0 else { return (nil, removing) }
        let coord = isVertical ? point.y : point.x
        let position = (coord - profileStart) / slotExtent
        let inTrack = position >= -0.5 && position < CGFloat(otherCount + 1) + 0.5
            && (isVertical ? true : point.y > -60)
        let target = inTrack && !removing ? min(max(Int(position.rounded(.down)), 0), otherCount) : nil
        return (target, removing)
    }

    /// `glass` is the dock's visible body in the view's coordinates (excluding label headroom).
    func move(to point: CGPoint, screen: NSPoint, glass: CGRect) {
        guard var current = session else { return }
        current.location = point
        current.screenLocation = screen
        let wasRemoving = current.removing
        let evaluation = Self.evaluateDrag(
            point: point,
            glass: glass,
            origin: current.origin,
            isVertical: current.isVertical,
            profileStart: current.profileStart,
            slotExtent: current.slotExtent,
            otherCount: current.otherCount
        )
        current.removing = evaluation.removing
        if evaluation.targetIndex != current.targetIndex || current.removing != wasRemoving {
            current.targetIndex = evaluation.targetIndex
            withAnimation(.easeOut(duration: 0.15)) { session = current }
        } else {
            session = current
        }
    }

    func end(service: DockService) {
        if let current = session {
            if current.removing {
                service.removeAppWithPoof(current.entry)
            } else if let index = current.targetIndex {
                service.placeApp(current.entry, at: index, in: service.activeProfileID)
            }
        }
        withAnimation(.easeOut(duration: 0.15)) { session = nil }
    }
}

/// Hosts the dock view: accepts the first click, tracks the pointer, drags icons around and
/// turns scrolling into profile switches.
///
/// Icon drags are handled here in AppKit: SwiftUI drags did not start in this never-active
/// window. A press goes to SwiftUI as usual (so clicks and menus work); once it moves a few
/// points over an app, the button's press is cancelled and the drag takes over.
private final class DockHostingView<Content: View>: NSHostingView<Content> {
    var onProfileStep: ((Int) -> Void)?
    var pointer: DockPointer?
    var drag: DockDrag?
    private var gesture = ProfileScrollGesture()
    private var pointerArea: NSTrackingArea?
    private var mouseDownEvent: NSEvent?

    /// Flyby is a background app, so its windows are always inactive; without this the first
    /// click on an icon would only "activate" the window instead of opening the app.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// `.activeAlways`: hover must work although Flyby is never the active app.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointer?.location = convert(event.locationInWindow, from: nil)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointer?.location = nil
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return super.mouseDragged(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        let screen = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        pointer?.location = point
        let position = AppSettings.shared.dockPosition
        let glass: CGRect = switch position {
        case .bottom: bounds.divided(atDistance: DockView.labelHeadroom, from: .minYEdge).remainder
        case .left: bounds.divided(atDistance: DockView.sideLabelHeadroom, from: .maxXEdge).remainder
        case .right: bounds.divided(atDistance: DockView.sideLabelHeadroom, from: .minXEdge).remainder
        }

        if drag.session != nil {
            drag.move(to: point, screen: screen, glass: glass)
            return
        }
        if let down = mouseDownEvent {
            let start = convert(down.locationInWindow, from: nil)
            if hypot(point.x - start.x, point.y - start.y) > 4,
               drag.begin(at: start, screen: screen, service: .shared, isVertical: position.isVertical) {
                mouseDownEvent = nil
                cancelButtonPress(event)
                drag.move(to: point, screen: screen, glass: glass)
                return
            }
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        if let drag, drag.session != nil {
            drag.end(service: .shared)
            return
        }
        super.mouseUp(with: event)
    }

    /// A release far outside every button ends SwiftUI's press without firing its action.
    private func cancelButtonPress(_ event: NSEvent) {
        guard let window,
              let release = NSEvent.mouseEvent(
                with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000),
                modifierFlags: [], timestamp: event.timestamp, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 0
              )
        else { return }
        super.mouseUp(with: release)
    }

    override func scrollWheel(with event: NSEvent) {
        if let step = gesture.step(for: event) {
            onProfileStep?(step)
        }
    }
}

/// Turns scroll events into at most one profile step per gesture.
///
/// A trackpad swipe sends dozens of events plus momentum; it switches once, when the swipe
/// passes `threshold`, and ignores the rest until the fingers lift. A mouse wheel has no
/// phases, so each notch switches, with a short cooldown so a fast spin does not skip profiles.
struct ProfileScrollGesture {
    private var accumulated: CGFloat = 0
    private var firedThisGesture = false
    private var lastWheelStep = Date.distantPast

    private let threshold: CGFloat = 24
    private let wheelCooldown: TimeInterval = 0.18

    mutating func step(for event: NSEvent, now: Date = Date()) -> Int? {
        step(deltaY: event.scrollingDeltaY, phase: event.phase, momentumPhase: event.momentumPhase, now: now)
    }

    /// Pure scroll-gesture reducer so trackpad phases, momentum, and mouse wheel cooldown are testable.
    mutating func step(
        deltaY: CGFloat,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        now: Date = Date()
    ) -> Int? {
        // Momentum after the fingers lift never switches.
        if !momentumPhase.isEmpty { return nil }

        if phase.isEmpty {
            // Mouse wheel.
            guard deltaY != 0, now.timeIntervalSince(lastWheelStep) > wheelCooldown else { return nil }
            lastWheelStep = now
            return direction(deltaY)
        }

        if phase.contains(.began) || phase.contains(.mayBegin) {
            accumulated = 0
            firedThisGesture = false
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            firedThisGesture = false
            return nil
        }
        guard !firedThisGesture else { return nil }
        accumulated += deltaY
        guard abs(accumulated) >= threshold else { return nil }
        firedThisGesture = true
        return direction(accumulated)
    }

    /// Scrolling down (content moving up) goes to the next profile. `scrollingDeltaY` already
    /// follows the user's natural-scrolling setting, so this matches how lists move for them.
    private func direction(_ delta: CGFloat) -> Int { delta < 0 ? 1 : -1 }
}

/// Places the Flyby Dock at the bottom of a screen, above other windows.
///
/// With auto-hide on, it stays hidden until the pointer touches the bottom edge of any
/// screen, appears on that screen (like the native Dock with several monitors), and hides
/// again shortly after the pointer leaves it. Edge detection uses mouse monitors while
/// idle (zero polling when the pointer is still) and runs a short-lived timer only while
/// the dock is visible or a mouse button is held (e.g. dragging a file from Finder). The
/// timer runs in the default run-loop mode only, so the dock never hides while one of its
/// context menus is open.
@MainActor
final class DockPanelController {
    private let panel: DockPanel
    private let hostingView: DockHostingView<DockView>
    private var observers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()
    private lazy var ghost = DragGhost(level: panel.level)
    private let drag = DockDrag()
    private lazy var downloads = DownloadsPopover(level: panel.level)

    private var isShown = false
    private var autoHide = AppSettings.shared.dockAutoHide
    private var position = AppSettings.shared.dockPosition
    private var revealed = false
    private var dockScreen: NSScreen?
    private var pointerLastInside = Date()
    private var poll: Timer?
    private var mouseMonitors: [Any] = []

    private let hideDelay: TimeInterval = 0.6
    private let slide: CGFloat = 12

    init() {
        panel = DockPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 70),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        // No .fullScreenAuxiliary: like the native Dock, it stays out of full-screen spaces.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false

        let pointer = DockPointer()
        // The view needs the action before `self` exists; the closure is filled in below.
        var showDownloads: () -> Void = {}
        // The hosting view resizes the panel to fit the icons; every resize re-centers it.
        hostingView = DockHostingView(rootView: DockView(service: .shared, pointer: pointer, drag: drag, onDownloads: { showDownloads() }))
        hostingView.pointer = pointer
        hostingView.drag = drag
        hostingView.onProfileStep = { DockService.shared.switchProfile(by: $0) }
        panel.contentView = hostingView

        let center = NotificationCenter.default
        for (name, object) in [
            (NSWindow.didResizeNotification, panel as AnyObject?),
            (NSApplication.didChangeScreenParametersNotification, nil),
        ] {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reposition() }
            })
        }

        showDownloads = { [weak self] in self?.toggleDownloads() }

        // Re-center once a drag ends; during it the dock keeps its anchor edge (see reposition).
        drag.$session
            .map { $0 == nil }
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reposition(animated: true) }
            .store(in: &cancellables)

        drag.$session
            .sink { [weak self] session in
                guard let self else { return }
                if let session { self.ghost.show(session) } else { self.ghost.hide() }
            }
            .store(in: &cancellables)

        let settings = AppSettings.shared
        settings.$dockAutoHide
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.setAutoHide($0) }
            .store(in: &cancellables)

        settings.$dockPosition
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newPosition in
                guard let self else { return }
                self.downloads.close()
                self.position = newPosition
                DispatchQueue.main.async { self.reposition() }
            }
            .store(in: &cancellables)

        Publishers.Merge4(
            settings.$dockIconSize.dropFirst().map { _ in () },
            settings.$dockShowDownloads.dropFirst().map { _ in () },
            settings.$dockShowTrash.dropFirst().map { _ in () },
            settings.$dockDisplayID.dropFirst().map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self else { return }
            self.downloads.close()
            DispatchQueue.main.async { self.reposition() }
        }
        .store(in: &cancellables)
    }

    func show() {
        isShown = true
        if autoHide {
            startAutoHideMonitoring()
            checkEdgeReveal()
        } else {
            reveal(animated: false)
        }
    }

    /// Above (or beside, on vertical docks) the clicked Downloads icon.
    private func toggleDownloads() {
        let mouse = NSEvent.mouseLocation
        let anchor: NSPoint = switch position {
        case .bottom:
            NSPoint(x: mouse.x, y: panel.frame.maxY - DockView.labelHeadroom + 8)
        case .left:
            NSPoint(x: panel.frame.maxX - DockView.sideLabelHeadroom + 8, y: mouse.y)
        case .right:
            NSPoint(x: panel.frame.minX + DockView.sideLabelHeadroom - 8, y: mouse.y)
        }
        downloads.toggle(anchor: anchor, position: position, on: panel.screen)
    }

    func hide() {
        downloads.close()
        isShown = false
        stopAutoHideMonitoring()
        stopPolling()
        revealed = false
        panel.orderOut(nil)
    }

    private func setAutoHide(_ enabled: Bool) {
        autoHide = enabled
        guard isShown else { return }
        if enabled {
            startAutoHideMonitoring()
            if revealed {
                pointerLastInside = Date()   // hides once the pointer is away from it
                startPolling()
            }
        } else {
            stopAutoHideMonitoring()
            stopPolling()
            dockScreen = nil
            reveal(animated: !revealed)
        }
    }

    // MARK: Auto-hide

    /// Listens for pointer motion without Accessibility permission (only keyboard events need it).
    /// While idle, zero timers fire. During a mouse press (e.g. dragging a file from Finder),
    /// a temporary timer covers CoreDrag sessions where global drag events may not be delivered.
    private func startAutoHideMonitoring() {
        guard mouseMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .leftMouseUp,
        ]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            DispatchQueue.main.async { self?.handleMouseEvent(type) }
        }) {
            mouseMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handleMouseEvent(event.type)
            return event
        }) {
            mouseMonitors.append(local)
        }
    }

    private func stopAutoHideMonitoring() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors.removeAll()
    }

    private func handleMouseEvent(_ type: NSEvent.EventType) {
        guard isShown, autoHide else { return }
        switch type {
        case .leftMouseDown:
            if !revealed { startPolling() }
        case .leftMouseUp:
            if !revealed { stopPolling() }
        default:
            if !revealed { checkEdgeReveal() }
        }
    }

    nonisolated static func isPointerAtEdge(_ point: NSPoint, screenFrame: NSRect, position: DockPosition) -> Bool {
        switch position {
        case .bottom: return point.y <= screenFrame.minY + 1
        case .left: return point.x <= screenFrame.minX + 1
        case .right: return point.x >= screenFrame.maxX - 1
        }
    }

    /// True when `point` touches the dock's edge on `screenFrame` and that spot does not
    /// border another monitor (preventing accidental reveals when crossing between displays).
    nonisolated static func isPointerAtOuterEdge(
        _ point: NSPoint,
        screenFrame: NSRect,
        otherScreenFrames: [NSRect],
        position: DockPosition
    ) -> Bool {
        guard isPointerAtEdge(point, screenFrame: screenFrame, position: position) else { return false }
        let probe: NSPoint = switch position {
        case .bottom: NSPoint(x: point.x, y: screenFrame.minY - 2)
        case .left: NSPoint(x: screenFrame.minX - 2, y: point.y)
        case .right: NSPoint(x: screenFrame.maxX + 2, y: point.y)
        }
        return !otherScreenFrames.contains { NSMouseInRect(probe, $0, false) }
    }

    private func checkEdgeReveal() {
        guard isShown, autoHide, !revealed else { return }
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return }
        let otherFrames = screens.filter { $0 !== screen }.map(\.frame)
        guard Self.isPointerAtOuterEdge(mouse, screenFrame: screen.frame, otherScreenFrames: otherFrames, position: position) else { return }
        dockScreen = screen
        pointerLastInside = Date()
        reveal(animated: true)
        startPolling()
    }

    private func startPolling() {
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .default)
        poll = timer
    }

    private func stopPolling() {
        poll?.invalidate()
        poll = nil
    }

    private func tick() {
        if !revealed {
            checkEdgeReveal()
            if !revealed && NSEvent.pressedMouseButtons == 0 {
                stopPolling()
            }
            return
        }

        let mouse = NSEvent.mouseLocation
        let screenFrame = (dockScreen ?? panel.screen)?.frame
        let zone = Self.keepOpenZone(
            panelFrame: panel.frame,
            screenFrame: screenFrame,
            position: position,
            labelHeadroom: DockView.labelHeadroom,
            sideLabelHeadroom: DockView.sideLabelHeadroom
        )
        // The Downloads panel and icon drags keep the dock up: files must reach the Trash, and
        // an icon may wander past the dock while it is being placed.
        if NSMouseInRect(mouse, zone, false) || downloads.isShown || drag.session != nil {
            pointerLastInside = Date()
        } else if Date().timeIntervalSince(pointerLastInside) > hideDelay {
            conceal()
        }
    }

    /// The screen rectangle that keeps an auto-hidden dock open: the glass plus the thin gap
    /// to the screen edge, excluding the wide transparent label headroom on vertical docks.
    nonisolated static func keepOpenZone(
        panelFrame: NSRect,
        screenFrame: NSRect?,
        position: DockPosition,
        labelHeadroom: CGFloat,
        sideLabelHeadroom: CGFloat
    ) -> NSRect {
        switch position {
        case .bottom:
            var zone = panelFrame.insetBy(dx: -10, dy: 0)
            let bottom = screenFrame?.minY ?? zone.minY
            zone.size.height = zone.maxY - bottom
            zone.origin.y = bottom
            return zone
        case .left:
            let glassWidth = max(40, panelFrame.width - sideLabelHeadroom)
            let left = screenFrame?.minX ?? panelFrame.minX
            return NSRect(
                x: left,
                y: panelFrame.minY - 10,
                width: (panelFrame.minX + glassWidth + 10) - left,
                height: panelFrame.height + 20
            )
        case .right:
            let glassWidth = max(40, panelFrame.width - sideLabelHeadroom)
            let glassMinX = panelFrame.maxX - glassWidth - 10
            let right = screenFrame?.maxX ?? panelFrame.maxX
            return NSRect(
                x: glassMinX,
                y: panelFrame.minY - 10,
                width: right - glassMinX,
                height: panelFrame.height + 20
            )
        }
    }

    nonisolated static func slideOffset(for position: DockPosition, distance: CGFloat) -> CGSize {
        switch position {
        case .bottom: return CGSize(width: 0, height: -distance)
        case .left: return CGSize(width: -distance, height: 0)
        case .right: return CGSize(width: distance, height: 0)
        }
    }

    private func reveal(animated: Bool) {
        guard let target = targetFrame() else { return }
        revealed = true
        guard animated else {
            panel.alphaValue = 1
            panel.setFrame(target, display: true)
            panel.orderFrontRegardless()
            panel.invalidateShadow()
            return
        }
        let offset = Self.slideOffset(for: position, distance: slide)
        panel.alphaValue = 0
        panel.setFrame(target.offsetBy(dx: offset.width, dy: offset.height), display: false)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.panel.invalidateShadow() }
        }
    }

    private func conceal() {
        revealed = false
        if NSEvent.pressedMouseButtons == 0 {
            stopPolling()
        }
        let offset = Self.slideOffset(for: position, distance: slide)
        let frame = panel.frame.offsetBy(dx: offset.width, dy: offset.height)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.revealed else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    // MARK: Layout

    /// Picks the screen matching `preferredDisplayID` (when non-zero), falling back to the first screen.
    nonisolated static func selectScreenIndex(displayIDs: [UInt32], preferredDisplayID: UInt32) -> Int? {
        guard !displayIDs.isEmpty else { return nil }
        if preferredDisplayID != 0, let match = displayIDs.firstIndex(of: preferredDisplayID) {
            return match
        }
        return 0
    }

    /// Places a dock of `size` centered along the chosen screen edge inside `visibleFrame`.
    nonisolated static func dockFrame(
        size: NSSize,
        position: DockPosition,
        screenFrame: NSRect,
        visibleFrame: NSRect
    ) -> NSRect {
        let origin: NSPoint
        switch position {
        case .bottom:
            origin = NSPoint(
                x: (screenFrame.midX - size.width / 2).rounded(),
                y: visibleFrame.minY + 4
            )
        case .left:
            origin = NSPoint(
                x: visibleFrame.minX + 4,
                y: (visibleFrame.midY - size.height / 2).rounded()
            )
        case .right:
            origin = NSPoint(
                x: visibleFrame.maxX - size.width - 4,
                y: (visibleFrame.midY - size.height / 2).rounded()
            )
        }
        return NSRect(origin: origin, size: size)
    }

    private func preferredScreen() -> NSScreen? {
        if let dockScreen { return dockScreen }
        let screens = NSScreen.screens
        let ids = screens.map(\.flybyDisplayID)
        guard let index = Self.selectScreenIndex(displayIDs: ids, preferredDisplayID: AppSettings.shared.dockDisplayID) else {
            return nil
        }
        return screens[index]
    }

    /// Centered on the dock's screen (auto-hide picks whichever edge the pointer touched;
    /// otherwise the user's chosen display), inside `visibleFrame`.
    private func targetFrame() -> NSRect? {
        guard let screen = preferredScreen() else { return nil }
        let size = hostingView.fittingSize
        guard size.width > 0, size.height > 0 else { return nil }
        return Self.dockFrame(size: size, position: position, screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
    }

    private func reposition(animated: Bool = false) {
        guard revealed, var target = targetFrame() else { return }
        // While an icon is dragged the dock's length can change; re-centering would slide the
        // dock under the pointer and move the landing spot, so its start edge stays put.
        if drag.session != nil {
            if position.isVertical {
                target.origin.y = panel.frame.maxY - target.height
            } else {
                target.origin.x = panel.frame.origin.x
            }
        }
        guard panel.frame != target else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.panel.invalidateShadow() }
            }
        } else {
            panel.setFrame(target, display: true)
            panel.invalidateShadow()
        }
    }
}

extension NSScreen {
    var flybyDisplayID: UInt32 {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
