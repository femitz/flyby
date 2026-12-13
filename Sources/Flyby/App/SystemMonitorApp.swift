import SwiftUI
import AppKit
import Combine

@main
struct FlybyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var panelController: PanelController?
    private var dockController: DockPanelController?
    private var signalSources: [DispatchSourceSignal] = []
    private var cancellables = Set<AnyCancellable>()
    private let service = SystemMonitorService.shared
    private let settings = AppSettings.shared
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        Brand.registerFonts()
        if exportIconsIfRequested() || exportInstallerBackgroundIfRequested() { return }

        NSApp.appearance = NSAppearance(named: .darkAqua)
        terminateCleanlyOnSignals()
        setupStatusBar()
        panelController = PanelController(service: service)
        observeSettings()
        applyAppIcon()
        service.start()
        updateButtonTitle()
        _ = AppVolumeService.shared   // starts itself when "App volume" is enabled
        _ = ScrollReverserService.shared   // installs its event tap when a reverse option is on
        UpdateService.shared.startAutomaticChecks()
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        service.stop()
        AppVolumeService.shared.stop()
        ScrollReverserService.shared.stop()
        // Never leave the user without a Dock once Flyby is gone.
        NativeDock.restore()
    }

    /// `kill`, `pkill` and Ctrl-C skip applicationWillTerminate; route them through
    /// NSApp.terminate so the native Dock is restored.
    private func terminateCleanlyOnSignals() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }
    
    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        if let button = statusItem?.button {
            button.target = self
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            updateButtonTitle()
        }
    }
    
    @objc private func togglePanel() {
        guard let button = statusItem?.button else { return }
        panelController?.toggle(relativeTo: button)
    }

    private func observeSettings() {
        service.didUpdate
            .sink { [weak self] in self?.updateButtonTitle() }
            .store(in: &cancellables)

        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateButtonTitle()
                self?.applyAppIcon()
            }
            .store(in: &cancellables)

        Publishers.MergeMany([
            settings.$monitorCPU.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$monitorRAM.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$monitorDisk.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$monitorThermal.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$monitorBattery.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$monitorNetwork.dropFirst().map { _ in () }.eraseToAnyPublisher(),
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.service.refreshNow()
            self?.updateButtonTitle()
        }
        .store(in: &cancellables)

        // Also emits on subscribe, so a Mac whose language changed since last launch is covered.
        settings.$language
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { _ in DockService.shared.localizeDefaultNames() }
            .store(in: &cancellables)

        // $customDockEnabled emits the current value on subscribe, which also covers launch.
        settings.$customDockEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in self?.setDockEnabled(enabled) }
            .store(in: &cancellables)
    }

    private func setDockEnabled(_ enabled: Bool) {
        // Also runs at launch: hides the native Dock again, or restores it if Flyby
        // crashed with the Flyby Dock on and it has been turned off since.
        if enabled {
            if dockController == nil { dockController = DockPanelController() }
            dockController?.show()
            NativeDock.hide()
        } else {
            dockController?.hide()
            NativeDock.restore()
        }
    }

    /// Applies the chosen icon variation: the app's runtime icon and the menu bar glyph.
    private func applyAppIcon() {
        if let icon = AppIconRenderer.applicationIcon(settings.appIcon) {
            NSApp.applicationIconImage = icon
        }

        guard let button = statusItem?.button else { return }
        if settings.showMenuBarIcon, let glyph = AppIconRenderer.menuBarImage() {
            button.image = glyph
            button.imagePosition = .imageLeft
        } else {
            button.image = nil
        }
    }

    /// `Flyby --export-icons <dir>` writes the Vácuo `.iconset` and quits; see scripts/generate-icns.sh.
    private func exportIconsIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--export-icons"), args.indices.contains(flag + 1) else { return false }
        do {
            try AppIconRenderer.exportIconset(style: .vacuo, to: URL(fileURLWithPath: args[flag + 1]))
        } catch {
            FileHandle.standardError.write(Data("Icon export failed: \(error)\n".utf8))
        }
        NSApp.terminate(nil)
        return true
    }
    
    /// `Flyby --export-dmg-background <dir> <version> <min macOS>` writes the installer
    /// background images and quits; used by scripts/make-dmg.sh.
    private func exportInstallerBackgroundIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--export-dmg-background"), args.indices.contains(flag + 3) else { return false }
        do {
            try InstallerBackground.export(
                to: URL(fileURLWithPath: args[flag + 1]),
                version: args[flag + 2],
                minimumOS: args[flag + 3]
            )
        } catch {
            FileHandle.standardError.write(Data("Installer background export failed: \(error)\n".utf8))
            exit(1)
        }
        NSApp.terminate(nil)
        return true
    }

    private func updateButtonTitle() {
        let title = SystemMonitorService.menuBarTitle(
            monitorCPU: settings.monitorCPU,
            cpuUsage: service.cpuUsage,
            monitorRAM: settings.monitorRAM,
            ramUsage: service.ramUsage,
            monitorDisk: settings.monitorDisk,
            diskFreeBytes: service.diskFreeBytes,
            monitorThermal: settings.monitorThermal,
            thermalState: service.thermalState,
            monitorBattery: settings.monitorBattery,
            battery: service.battery,
            monitorNetwork: settings.monitorNetwork,
            network: service.network,
            showMenuBarIcon: settings.showMenuBarIcon,
            locale: settings.language.locale
        )
        statusItem?.button?.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)]
        )
    }
}
