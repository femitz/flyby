import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Flyby Dock: native-looking glass with the app icons. The running-app dot is the one
/// brand accent (Brand.ignicao), marking where something is happening.
struct DockView: View {
    @ObservedObject var service: DockService
    @ObservedObject var pointer: DockPointer
    @ObservedObject var drag: DockDrag
    /// The Downloads icon was clicked; the controller shows the recent files above it.
    let onDownloads: () -> Void

    @State private var dropTargeted = false
    @State private var iconFrames: [DockIconFrame] = []
    /// Redraws the dock when the hover effect changes (it sets the headroom).
    @ObservedObject private var settings = AppSettings.shared

    private let cornerRadius: CGFloat = 18

    static var iconSize: CGFloat { CGFloat(AppSettings.shared.dockIconSize) }

    /// How far the hovered icon stays past its slot with the chosen effect.
    static var hoverRise: CGFloat {
        (AppSettings.shared.activeDockHoverEffect?.rise(for: iconSize) ?? 0).rounded(.up)
    }

    /// Clear space above a bottom dock where hover labels (and a raised icon) appear.
    static var labelHeadroom: CGFloat { 32 + hoverRise }

    /// Clear space beside a left/right dock where hover labels appear inward toward the desktop.
    static var sideLabelHeadroom: CGFloat { 148 + hoverRise }

    private var position: DockPosition { settings.dockPosition }
    private var iconSide: CGFloat { CGFloat(settings.dockIconSize) }

    /// The icon under the pointer, if any. None while an icon is dragged.
    private var hovered: DockIconFrame? {
        guard drag.session == nil, let location = pointer.location else { return nil }
        return iconFrames.last { $0.frame.contains(location) }
    }

    private var headroomPadding: EdgeInsets {
        switch position {
        case .bottom: return EdgeInsets(top: Self.labelHeadroom, leading: 0, bottom: 0, trailing: 0)
        case .left: return EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: Self.sideLabelHeadroom)
        case .right: return EdgeInsets(top: 0, leading: Self.sideLabelHeadroom, bottom: 0, trailing: 0)
        }
    }

    var body: some View {
        let hovered = hovered
        return dock
            .padding(headroomPadding)
            .environment(\.dockHoveredID, hovered?.id)
            .coordinateSpace(name: DockSlots.space)
            .onPreferenceChange(DockSlots.self) { drag.slots = $0 }
            .onPreferenceChange(DockIconFrames.self) { iconFrames = $0 }
            // Drawn here rather than on each icon, so the clipped profile row cannot cut it off.
            .overlay {
                if let banner = service.switchBannerName {
                    profileBannerOverlay(name: banner)
                        .transition(.opacity)
                } else if let hovered {
                    hoverLabelOverlay(for: hovered)
                }
            }
    }

    @ViewBuilder
    private func profileBannerOverlay(name: String) -> some View {
        switch position {
        case .bottom:
            GeometryReader { geo in
                ProfileSwitchPill(name: name)
                    .position(x: geo.size.width / 2, y: Self.labelHeadroom / 2)
            }
            .allowsHitTesting(false)
        case .left:
            GeometryReader { geo in
                let x = geo.size.width - Self.sideLabelHeadroom + 10
                let maxWidth = max(40, geo.size.width - x - 4)
                ProfileSwitchPill(name: name)
                    .frame(maxWidth: maxWidth, alignment: .leading)
                    .position(x: x + maxWidth / 2, y: geo.size.height / 2)
            }
            .allowsHitTesting(false)
        case .right:
            GeometryReader { geo in
                let maxWidth = max(40, Self.sideLabelHeadroom - 14)
                ProfileSwitchPill(name: name)
                    .frame(maxWidth: maxWidth, alignment: .trailing)
                    .position(x: Self.sideLabelHeadroom - 10 - maxWidth / 2, y: geo.size.height / 2)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func hoverLabelOverlay(for hovered: DockIconFrame) -> some View {
        let gap: CGFloat = 10 + Self.hoverRise
        switch position {
        case .bottom:
            HoverLabel(text: hovered.name)
                .position(x: hovered.frame.midX, y: hovered.frame.minY - 18 - Self.hoverRise)
        case .left:
            GeometryReader { geo in
                let x = hovered.frame.maxX + gap
                let maxWidth = max(40, geo.size.width - x - 4)
                HoverLabel(text: hovered.name)
                    .frame(maxWidth: maxWidth, alignment: .leading)
                    .position(x: x + maxWidth / 2, y: hovered.frame.midY)
            }
            .allowsHitTesting(false)
        case .right:
            GeometryReader { _ in
                let maxWidth = max(40, hovered.frame.minX - gap - 4)
                HoverLabel(text: hovered.name)
                    .frame(maxWidth: maxWidth, alignment: .trailing)
                    .position(x: hovered.frame.minX - gap - maxWidth / 2, y: hovered.frame.midY)
            }
            .allowsHitTesting(false)
        }
    }

    /// The rows as drawn: while an icon is dragged over the profile row it already sits at
    /// its landing spot (invisible, leaving a gap) and leaves the row it came from; about to
    /// be removed, its gap closes. The icon itself follows the pointer in DragGhost.
    private var rows: (profile: [DockEntry], running: [DockEntry]) {
        var profile = service.profileApps
        var running = service.running
        if let session = drag.session {
            if session.removing {
                profile.removeAll { $0.id == session.entry.id }
            } else if let target = session.targetIndex {
                profile.removeAll { $0.id == session.entry.id }
                running.removeAll { $0.id == session.entry.id }
                profile.insert(session.entry, at: min(target, profile.count))
            }
        }
        return (profile, running)
    }

    private var dock: some View {
        let rows = rows
        return dockStack {
            ForEach(service.fixed) { entry in
                DockIcon(entry: entry, service: service, section: .fixed, isDragged: false, iconSize: iconSide, position: position)
            }
            profileSection(rows.profile)
            if !rows.running.isEmpty {
                divider
                ForEach(rows.running) { entry in
                    DockIcon(entry: entry, service: service, section: .running, isDragged: entry.id == drag.session?.entry.id, iconSize: iconSide, position: position)
                }
            }
            if settings.dockShowDownloads || settings.dockShowTrash {
                divider
                if settings.dockShowDownloads {
                    DownloadsIcon(iconSize: iconSide, position: position, action: onDownloads)
                }
                if settings.dockShowTrash {
                    TrashIcon(service: service, iconSize: iconSide, position: position)
                }
            }
            if service.profiles.count > 1 {
                ProfileDots(
                    profiles: service.profiles,
                    activeID: service.activeProfileID,
                    vertical: !position.isVertical,
                    onSelect: { service.activateProfile($0) }
                )
                .padding(position.isVertical ? .top : .leading, 4)
                .padding(position.isVertical ? .bottom : .trailing, 2)
            }
        }
        .padding(.horizontal, position.isVertical ? 4 : 6)
        .padding(.top, 6)
        .padding(.bottom, position.isVertical ? 6 : 3)
        .background(DockGlass(cornerRadius: cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
        // While an app from Finder hovers over the dock, the border marks where it will land.
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Brand.ignicao, lineWidth: 1.5)
                .opacity(dropTargeted ? 1 : 0)
        )
        .fixedSize()
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            let profileID = service.activeProfileID
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.pathExtension == "app" else { return }
                    Task { @MainActor in DockService.shared.addApps([url], to: profileID) }
                }
            }
            return true
        }
    }

    @ViewBuilder
    private func dockStack<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if position.isVertical {
            VStack(spacing: 2) { content() }
        } else {
            HStack(spacing: 2) { content() }
        }
    }

    private var divider: some View {
        let length = max(28, (iconSide * 0.9).rounded())
        return Group {
            if position.isVertical {
                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: length, height: 1)
                    .padding(.vertical, 6)
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 1, height: length)
                    .padding(.horizontal, 6)
            }
        }
    }

    /// The active profile's apps. A new identity per profile makes SwiftUI swap the whole
    /// row/column, sliding in from the side the scroll went towards.
    private func profileSection(_ apps: [DockEntry]) -> some View {
        let forward = service.lastSwitch == .forward
        let insertionEdge: Edge
        let removalEdge: Edge
        if position.isVertical {
            insertionEdge = forward ? .trailing : .leading
            removalEdge = forward ? .leading : .trailing
        } else {
            insertionEdge = forward ? .bottom : .top
            removalEdge = forward ? .top : .bottom
        }
        let overflow: OverflowClip = switch position {
        case .bottom: OverflowClip(top: Self.labelHeadroom, sides: 24, bottom: 6)
        case .left: OverflowClip(top: 24, leading: 6, bottom: 24, trailing: Self.sideLabelHeadroom)
        case .right: OverflowClip(top: 24, leading: Self.sideLabelHeadroom, bottom: 24, trailing: 6)
        }
        // The ZStack holds the outgoing and incoming rows during the swap and clips both
        // to the dock's thickness.
        return ZStack {
            dockStack {
                ForEach(apps) { entry in
                    DockIcon(entry: entry, service: service, section: .profile, isDragged: entry.id == drag.session?.entry.id, iconSize: iconSide, position: position)
                }
            }
            .id(service.activeProfileID)
            .transition(.asymmetric(
                insertion: .move(edge: insertionEdge).combined(with: .opacity),
                removal: .move(edge: removalEdge).combined(with: .opacity)
            ))
        }
        // Clipped only while the rows slide; otherwise a hovered icon may grow past its slot.
        .clipShape(service.isSwitching ? OverflowClip.none : overflow)
    }
}

/// One clickable dot per profile, stacked vertically on a horizontal dock and horizontally on a vertical dock.
private struct ProfileDots: View {
    let profiles: [DockProfile]
    let activeID: UUID
    let vertical: Bool
    let onSelect: (UUID) -> Void

    /// Not read, but observing it redraws the view (its texts) when the language changes.
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Group {
            if vertical {
                VStack(spacing: 1) { dots }
            } else {
                HStack(spacing: 1) { dots }
            }
        }
    }

    private var dots: some View {
        ForEach(Array(profiles.enumerated()), id: \.element.id) { index, profile in
            let isActive = profile.id == activeID
            Button {
                onSelect(profile.id)
            } label: {
                Circle()
                    .fill(isActive ? Brand.lua : Brand.poeira.opacity(0.45))
                    .frame(width: 5, height: 5)
                    .frame(width: 11, height: 11)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(profile.name)
            .accessibilityLabel("\(profile.name), \(L10n.profilePosition(index + 1, of: profiles.count))")
            .accessibilityAddTraits(isActive ? .isSelected : [])
        }
    }
}

/// Brief Orbit-styled pill shown when switching Dock profiles.
private struct ProfileSwitchPill: View {
    let name: String

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Brand.ignicao)
                .frame(width: 5, height: 5)
            Text(name)
                .font(Brand.sans(12, .medium))
                .foregroundStyle(Brand.lua)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(Brand.casco.opacity(0.94)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        .fixedSize()
    }
}

/// Places the running-indicator dot along the screen edge of an icon, matching the native Dock.
private struct DockIconShell<Icon: View>: View {
    let position: DockPosition
    let showIndicator: Bool
    @ViewBuilder let icon: () -> Icon

    private var indicator: some View {
        Circle()
            .fill(Brand.ignicao)
            .frame(width: 4, height: 4)
            .opacity(showIndicator ? 1 : 0)
    }

    var body: some View {
        Group {
            switch position {
            case .bottom:
                VStack(spacing: 3) {
                    icon()
                    indicator
                }
                .padding(.horizontal, 2)
            case .left:
                HStack(spacing: 3) {
                    indicator
                    icon()
                }
                .padding(.vertical, 2)
            case .right:
                HStack(spacing: 3) {
                    icon()
                    indicator
                }
                .padding(.vertical, 2)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct DockIcon: View {
    let entry: DockEntry
    let service: DockService
    let section: DockDrag.Section
    /// The slot of the icon being dragged: kept for the layout, drawn by the floating copy.
    let isDragged: Bool
    let iconSize: CGFloat
    let position: DockPosition

    /// Not read, but observing it redraws the view (its texts) when the language changes.
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Button { service.open(entry) } label: {
            DockIconShell(position: position, showIndicator: entry.isRunning) {
                Image(nsImage: entry.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: iconSize, height: iconSize)
                    .dockHover(entry.id, iconSize: iconSize, position: position)
            }
        }
        .buttonStyle(DockIconButtonStyle())
        .opacity(isDragged ? 0 : 1)
        .contextMenu { menu }
        .background(GeometryReader { proxy in
            Color.clear.preference(
                key: DockSlots.self,
                value: [DockDrag.Slot(id: entry.id, section: section, frame: proxy.frame(in: .named(DockSlots.space)))]
            )
        })
        .dockLabel(id: entry.id, name: entry.name)
        .accessibilityLabel(entry.name)
        .accessibilityValue(entry.isRunning ? L10n.running : "")
    }
}

extension DockIcon {
    @ViewBuilder
    fileprivate var menu: some View {
        let profile = service.activeProfile
        if service.isInActiveProfile(entry) {
            Button(L10n.removeFrom(profile.name)) { service.removeApp(entry.id, from: profile.id) }
        } else if !service.isFixed(entry) {
            Button(L10n.keepIn(profile.name)) { service.addApps([entry.url], to: profile.id) }
        }
        Button(L10n.showInFinder) { service.revealInFinder(entry) }
        if service.profiles.count > 1 {
            Menu(L10n.switchProfile) {
                ForEach(service.profiles) { candidate in
                    Button {
                        service.activateProfile(candidate.id)
                    } label: {
                        if candidate.id == service.activeProfileID {
                            Label(candidate.name, systemImage: "checkmark")
                        } else {
                            Text(candidate.name)
                        }
                    }
                }
            }
        }
        if entry.isRunning && !service.isFixed(entry) {
            Divider()
            Button(service.isHidden(entry) ? L10n.showApp : L10n.hideApp) {
                service.toggleHidden(entry)
            }
            if NSEvent.modifierFlags.contains(.option) {
                Button(L10n.forceQuit) { service.forceQuit(entry) }
            } else {
                Button(L10n.quit) { service.quit(entry) }
            }
        }
    }
}

/// Opens the Trash; files dropped on it go to the Trash, like on the native Dock.
/// Always the empty icon: macOS keeps ~/.Trash private, so Flyby cannot see if it is full.
private struct TrashIcon: View {
    static let hoverID = "flyby.trash"
    let service: DockService
    let iconSize: CGFloat
    let position: DockPosition
    @State private var targeted = false
    /// Not read, but observing it redraws the view (its texts) when the language changes.
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Button { service.openTrash() } label: {
            DockIconShell(position: position, showIndicator: false) {
                Image(nsImage: NSImage(named: NSImage.trashEmptyName) ?? NSImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: iconSize, height: iconSize)
                    .brightness(targeted ? 0.15 : 0)
                    .dockHover(Self.hoverID, iconSize: iconSize, position: position)
            }
        }
        .buttonStyle(DockIconButtonStyle())
        .contextMenu {
            Button(L10n.openInFinder) { service.openTrash() }
            Divider()
            // After the menu closes, so the confirmation is not run from inside its tracking.
            Button(L10n.emptyTrash + "…") { DispatchQueue.main.async { service.emptyTrash() } }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in DockService.shared.moveToTrash([url]) }
                }
            }
            return true
        }
        .dockLabel(id: Self.hoverID, name: L10n.trash)
        .accessibilityLabel(L10n.trash)
    }
}

/// The Downloads folder: a click shows the latest files beside/above it (see DownloadsPopover).
private struct DownloadsIcon: View {
    static let hoverID = "flyby.downloads"
    let iconSize: CGFloat
    let position: DockPosition
    let action: () -> Void
    private let folder = DownloadsStack.folder

    var body: some View {
        Button(action: action) {
            DockIconShell(position: position, showIndicator: false) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: iconSize, height: iconSize)
                    .dockHover(Self.hoverID, iconSize: iconSize, position: position)
            }
        }
        .buttonStyle(DockIconButtonStyle())
        .dockLabel(id: Self.hoverID, name: FileManager.default.displayName(atPath: folder.path))
        .accessibilityLabel(FileManager.default.displayName(atPath: folder.path))
    }
}

/// The name bubble next to a hovered icon, like the native Dock's.
private struct HoverLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Brand.sans(12, .medium))
            .foregroundStyle(Brand.lua)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Brand.casco.opacity(0.94)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .fixedSize()
            .allowsHitTesting(false)
    }
}

/// Where each icon is, in the dock view's coordinates, to find the one under the pointer
/// (for its label and hover effect).
private struct DockIconFrame: Equatable {
    let id: String
    let name: String
    let frame: CGRect
}

/// Icon positions for dragging, in the dock view's coordinates (which match the hosting
/// view's, where the mouse events arrive).
private struct DockSlots: PreferenceKey {
    static let space = "dock"
    static let defaultValue: [DockDrag.Slot] = []
    static func reduce(value: inout [DockDrag.Slot], nextValue: () -> [DockDrag.Slot]) {
        value.append(contentsOf: nextValue())
    }
}

private struct DockIconFrames: PreferenceKey {
    static let defaultValue: [DockIconFrame] = []
    static func reduce(value: inout [DockIconFrame], nextValue: () -> [DockIconFrame]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    func dockLabel(id: String, name: String) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(
                key: DockIconFrames.self,
                value: [DockIconFrame(id: id, name: name, frame: proxy.frame(in: .named(DockSlots.space)))]
            )
        })
    }

    /// The chosen hover effect, played while the pointer is over the icon with this id.
    func dockHover(_ id: String, iconSize: CGFloat, position: DockPosition) -> some View {
        modifier(DockIconHover(id: id, iconSize: iconSize, position: position))
    }
}

private struct DockHoveredIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private extension EnvironmentValues {
    /// The id of the icon under the pointer, set by DockView.
    var dockHoveredID: String? {
        get { self[DockHoveredIDKey.self] }
        set { self[DockHoveredIDKey.self] = newValue }
    }
}

private struct DockIconHover: ViewModifier {
    let id: String
    let iconSize: CGFloat
    let position: DockPosition
    @Environment(\.dockHoveredID) private var hoveredID
    @ObservedObject private var settings = AppSettings.shared

    func body(content: Content) -> some View {
        content.dockHoverEffect(
            settings.activeDockHoverEffect,
            active: hoveredID == id,
            side: iconSize,
            position: position
        )
    }
}

/// The view's own rectangle grown by the given margins, so content may overflow it that far.
private struct OverflowClip: Shape {
    var top: CGFloat = 0
    var leading: CGFloat = 0
    var bottom: CGFloat = 0
    var trailing: CGFloat = 0

    init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    init(top: CGFloat = 0, sides: CGFloat = 0, bottom: CGFloat = 0) {
        self.top = top
        self.leading = sides
        self.bottom = bottom
        self.trailing = sides
    }

    static let none = OverflowClip()

    func path(in rect: CGRect) -> Path {
        Path(CGRect(
            x: rect.minX - leading,
            y: rect.minY - top,
            width: rect.width + leading + trailing,
            height: rect.height + top + bottom
        ))
    }
}

private struct DockIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? -0.3 : 0)
    }
}

/// Behind-window blur like the native Dock. The rounded shape comes from a mask image,
/// which clips the blur itself (a SwiftUI clipShape would not).
struct DockGlass: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active   // the dock's window is never key, keep the glass on anyway
        view.maskImage = Self.mask(radius: cornerRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
