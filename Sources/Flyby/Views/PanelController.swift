import AppKit
import SwiftUI

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Handles Esc by going one page up; returns false when there is none, so the panel closes.
    var onCancel: (() -> Bool)?

    override func cancelOperation(_ sender: Any?) {
        if onCancel?() == true { return }
        close()
    }
}

/// Shows the Flyby panel under the status item. A borderless panel (instead of NSPopover)
/// lets the SwiftUI view draw its own surface, border, radius and shadow.
@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    private let panel: FloatingPanel
    private let hosting: NSHostingController<PanelView>
    private let state = PanelState()
    private var clickMonitor: Any?

    var isShown: Bool { panel.isVisible }

    init(service: SystemMonitorService) {
        hosting = NSHostingController(rootView: PanelView(service: service, state: state))
        // No automatic sizing: on recent SDKs the hosting view resizing its own window
        // around a SwiftUI ScrollView (Preferences) overflowed the stack inside AppKit's
        // layout engine. PanelView reports its size and the panel is resized here instead.
        hosting.sizingOptions = []

        panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 400),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.contentViewController = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // The panel never activates the app, and by default tooltips only show in active apps.
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self
        panel.onCancel = { [state] in state.goBack() }

        state.onSizeChange = { [weak self] size in
            // Outside the layout pass that reported it.
            DispatchQueue.main.async { self?.resizeKeepingTop(to: size) }
        }
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        isShown ? close() : show(relativeTo: button)
    }

    func close() {
        panel.close()
    }

    private func show(relativeTo button: NSStatusBarButton) {
        guard let buttonWindow = button.window else { return }

        state.page = .main

        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor
        let top = anchor.minY - 6
        state.availableHeight = top - visible.minY - 8
        hosting.view.layoutSubtreeIfNeeded()

        // Not `fittingSize`: with empty sizingOptions the hosting view adds no constraints,
        // and on the macOS 27 SDK that makes fittingSize 0 × 0 (an invisible panel).
        let ideal = hosting.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        let size = CGSize(width: ideal.width.rounded(.up), height: ideal.height.rounded(.up))
        var x = anchor.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)

        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
        panel.makeKeyAndOrderFront(nil)
        state.isVisible = true

        OutputVolumeService.shared.startObserving()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak button] _ in
            DispatchQueue.main.async {
                // Keep the panel open while an export/import modal dialog is active so the
                // status banner stays visible once the dialog closes.
                if NSApp.modalWindow != nil { return }
                // A click on the status item itself is handled by toggle(); closing here too
                // would make the button's action reopen the panel right after.
                if let button, let window = button.window,
                   window.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation) {
                    return
                }
                self?.close()
            }
        }
    }

    private func resizeKeepingTop(to size: CGSize) {
        guard panel.isVisible, size.width > 0, size.height > 0 else { return }
        var frame = panel.frame
        guard abs(frame.height - size.height) > 0.5 || abs(frame.width - size.width) > 0.5 else { return }
        frame.origin.y = frame.maxY - size.height
        frame.size = size
        panel.setFrame(frame, display: true)
    }

    func windowWillClose(_ notification: Notification) {
        state.isVisible = false
        OutputVolumeService.shared.stopObserving()
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
            clickMonitor = nil
        }
    }
}
