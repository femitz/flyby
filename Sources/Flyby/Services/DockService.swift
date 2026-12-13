import AppKit
import Combine
import os
import SwiftUI

private let dockLog = Logger(subsystem: "com.flyby.menubar", category: "dock")

/// An app pinned to a dock profile. The bundle ID finds the app even after it moves;
/// the path is the fallback for apps without one.
struct DockItem: Codable, Hashable {
    var bundleID: String
    var path: String
}

struct DockProfile: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var items: [DockItem]
}

/// Editing a profile's app list. Pure, so `DockService` only resolves apps and persists.
extension DockProfile {
    /// Appends items in order, skipping the fixed apps and apps already in the profile.
    mutating func append(_ newItems: [DockItem], excluding fixedIDs: Set<String>) {
        for item in newItems where !fixedIDs.contains(item.bundleID) {
            guard !items.contains(where: { $0.bundleID == item.bundleID }) else { continue }
            items.append(item)
        }
    }

    /// Moves an app to the position of another app in the profile.
    mutating func move(_ bundleID: String, to targetBundleID: String) {
        guard let from = items.firstIndex(where: { $0.bundleID == bundleID }),
              let to = items.firstIndex(where: { $0.bundleID == targetBundleID }),
              from != to else { return }
        items.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }

    /// Puts an app at `index`, moving it if it is already in the profile. The index counts the
    /// other apps only and is clamped to the list.
    mutating func place(_ item: DockItem, at index: Int) {
        let item = items.firstIndex { $0.bundleID == item.bundleID }.map { items.remove(at: $0) } ?? item
        items.insert(item, at: min(max(index, 0), items.count))
    }
}

/// A resolved app, ready to draw in the dock.
struct DockEntry: Identifiable {
    let id: String
    let name: String
    let url: URL
    let icon: NSImage
    let isRunning: Bool
}

/// Profiles of the Flyby Dock and the running apps it shows.
@MainActor
final class DockService: ObservableObject {
    static let shared = DockService()

    /// Apps shown in every profile (Finder).
    @Published private(set) var fixed: [DockEntry] = []
    /// The active profile's apps.
    @Published private(set) var profileApps: [DockEntry] = []
    /// Running apps that are not pinned, shown after the divider (like the native Dock).
    @Published private(set) var running: [DockEntry] = []

    @Published private(set) var profiles: [DockProfile]
    @Published private(set) var activeProfileID: UUID
    /// Direction of the last switch, so the swap slides the way the scroll went.
    @Published private(set) var lastSwitch: SwitchDirection = .forward

    enum SwitchDirection { case forward, backward }

    /// True while a profile swap slides; the dock clips its profile row only then, so hover
    /// effects can rise above the row the rest of the time.
    @Published private(set) var isSwitching = false
    /// Briefly holds the newly active profile's name after a switch so the Dock can display a pill.
    @Published private(set) var switchBannerName: String?
    private var switchGeneration = 0
    private var bannerGeneration = 0

    /// Shown in every profile.
    private let fixedItems = [DockItem(bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app")]

    private let defaults = UserDefaults.standard
    private var runningObservation: NSKeyValueObservation?
    private var settingsObservation: AnyCancellable?

    private static let profilesKey = "dockProfiles"
    private static let activeProfileKey = "dockActiveProfile"

    private init() {
        let stored = defaults.data(forKey: Self.profilesKey)
            .flatMap { try? JSONDecoder().decode([DockProfile].self, from: $0) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let profiles = stored ?? Self.defaultProfiles()
        self.profiles = profiles

        let storedActive = defaults.string(forKey: Self.activeProfileKey).flatMap(UUID.init(uuidString:))
        activeProfileID = profiles.first { $0.id == storedActive }?.id ?? profiles[0].id

        if stored == nil { save() }

        runningObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        settingsObservation = AppSettings.shared.$dockShowRunningFromOtherProfiles
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    var activeProfile: DockProfile {
        profiles.first { $0.id == activeProfileID } ?? profiles[0]
    }

    var activeProfileIndex: Int {
        profiles.firstIndex { $0.id == activeProfileID } ?? 0
    }

    /// Moves to the next (+1) or previous (-1) profile, wrapping around at the ends.
    func switchProfile(by offset: Int) {
        guard profiles.count > 1, offset != 0 else { return }
        let index = Self.profileIndex(from: activeProfileIndex, by: offset, count: profiles.count)
        lastSwitch = offset > 0 ? .forward : .backward
        switchGeneration += 1
        bannerGeneration += 1
        let generation = switchGeneration
        let currentBannerGen = bannerGeneration
        let nextProfile = profiles[index]
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            isSwitching = true
            activeProfileID = nextProfile.id
            switchBannerName = nextProfile.name
            refresh()
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, self.switchGeneration == generation else { return }
            self.isSwitching = false
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard let self, self.bannerGeneration == currentBannerGen else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self.switchBannerName = nil
            }
        }
        save()
    }

    /// The index `offset` steps away from `current`, wrapping around both ends.
    nonisolated static func profileIndex(from current: Int, by offset: Int, count: Int) -> Int {
        ((current + offset) % count + count) % count
    }

    /// Moves a profile up (-1) or down (+1) in `profiles`, returning true if its position changed.
    @discardableResult
    nonisolated static func moveProfile(_ id: UUID, by offset: Int, in profiles: inout [DockProfile]) -> Bool {
        guard offset != 0,
              let from = profiles.firstIndex(where: { $0.id == id }) else { return false }
        let destination = min(max(from + offset, 0), profiles.count - 1)
        guard destination != from else { return false }
        let profile = profiles.remove(at: from)
        profiles.insert(profile, at: destination)
        return true
    }

    /// Moves a profile to the position of `targetID`, returning true if its position changed.
    @discardableResult
    nonisolated static func moveProfile(_ id: UUID, to targetID: UUID, in profiles: inout [DockProfile]) -> Bool {
        guard let from = profiles.firstIndex(where: { $0.id == id }),
              let to = profiles.firstIndex(where: { $0.id == targetID }),
              from != to else { return false }
        profiles.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        return true
    }

    /// Re-inserts a previously removed profile at `index` (clamped), skipping duplicates.
    @discardableResult
    nonisolated static func restoreProfile(_ profile: DockProfile, at index: Int, into profiles: inout [DockProfile]) -> Bool {
        guard !profiles.contains(where: { $0.id == profile.id }) else { return false }
        profiles.insert(profile, at: min(max(index, 0), profiles.count))
        return true
    }

    // MARK: Editing

    func activateProfile(_ id: UUID) {
        guard let target = profiles.firstIndex(where: { $0.id == id }) else { return }
        switchProfile(by: target - activeProfileIndex)
    }

    func addProfile() {
        profiles.append(DockProfile(id: UUID(), name: L10n.defaultProfileName(profiles.count + 1), items: []))
        commit()
    }

    struct RemovedProfile {
        let profile: DockProfile
        let index: Int
        let wasActive: Bool
    }

    /// The last profile cannot be removed; removing the active one moves to its neighbor.
    @discardableResult
    func removeProfile(_ id: UUID) -> RemovedProfile? {
        guard profiles.count > 1, let index = profiles.firstIndex(where: { $0.id == id }) else { return nil }
        let wasActive = activeProfileID == id
        let removed = profiles.remove(at: index)
        if wasActive {
            activeProfileID = profiles[min(index, profiles.count - 1)].id
        }
        commit()
        return RemovedProfile(profile: removed, index: index, wasActive: wasActive)
    }

    func restoreProfile(_ removed: RemovedProfile) {
        guard Self.restoreProfile(removed.profile, at: removed.index, into: &profiles) else { return }
        if removed.wasActive {
            activeProfileID = removed.profile.id
        }
        commit()
    }

    func moveProfile(_ id: UUID, by offset: Int) {
        guard Self.moveProfile(id, by: offset, in: &profiles) else { return }
        commit()
    }

    func moveProfile(_ id: UUID, to targetID: UUID) {
        guard Self.moveProfile(id, to: targetID, in: &profiles) else { return }
        commit()
    }

    /// Replaces all profiles (e.g. from an imported backup), keeping a valid active profile.
    func replaceProfiles(_ newProfiles: [DockProfile], activeProfileID preferredActive: UUID?) {
        guard !newProfiles.isEmpty else { return }
        profiles = newProfiles
        if let preferredActive, newProfiles.contains(where: { $0.id == preferredActive }) {
            activeProfileID = preferredActive
        } else {
            activeProfileID = newProfiles[0].id
        }
        commit()
    }

    func renameProfile(_ id: UUID, to name: String) {
        update(id) { $0.name = name }
    }

    /// Adds apps at the end of a profile, skipping non-apps, duplicates and the fixed apps.
    func addApps(_ urls: [URL], to id: UUID) {
        let newItems = urls.filter { $0.pathExtension == "app" }.map { url in
            DockItem(bundleID: Bundle(url: url)?.bundleIdentifier ?? url.path, path: url.path)
        }
        let fixedIDs = Set(fixedItems.map(\.bundleID))
        update(id) { $0.append(newItems, excluding: fixedIDs) }
    }

    func removeApp(_ bundleID: String, from id: UUID) {
        update(id) { $0.items.removeAll { $0.bundleID == bundleID } }
    }

    /// Moves an app to the position of another app in the same profile.
    func moveApp(_ bundleID: String, to targetBundleID: String, in id: UUID) {
        update(id) { $0.move(bundleID, to: targetBundleID) }
    }

    /// Puts an app at `index` of a profile: moves it if it is already there, pins it if not
    /// (an open app dragged into the profile). The index counts the other apps only.
    func placeApp(_ entry: DockEntry, at index: Int, in id: UUID) {
        guard !isFixed(entry) else { return }
        update(id) { $0.place(DockItem(bundleID: entry.id, path: entry.url.path), at: index) }
    }

    /// The sound the native Dock plays when an icon is dragged off it.
    private static let poofSound = NSSound(
        contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/poof item off dock.aif",
        byReference: true
    )

    /// Removes an app dragged off the dock from the active profile.
    func removeAppWithPoof(_ entry: DockEntry) {
        guard isInActiveProfile(entry) else { return }
        removeApp(entry.id, from: activeProfileID)
        Self.poofSound?.stop()
        Self.poofSound?.play()
    }

    func isInActiveProfile(_ entry: DockEntry) -> Bool {
        activeProfile.items.contains { $0.bundleID == entry.id }
    }

    func isFixed(_ entry: DockEntry) -> Bool {
        isFixed(bundleID: entry.id)
    }

    func isFixed(bundleID: String) -> Bool {
        fixedItems.contains { $0.bundleID == bundleID }
    }

    /// Icon and name for a profile item, for the editor. Nil when the app is gone.
    func entry(for item: DockItem) -> DockEntry? {
        resolve(item).map { entry(id: item.bundleID, url: $0, isRunning: false) }
    }

    private func update(_ id: UUID, _ change: (inout DockProfile) -> Void) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        change(&profiles[index])
        commit()
    }

    /// Profiles still carrying a default name ("Perfil 2", "Profile 2") follow the language;
    /// a name the user typed is theirs and stays.
    func localizeDefaultNames() {
        var changed = false
        for index in profiles.indices {
            guard let number = L10n.defaultProfileNumber(of: profiles[index].name) else { continue }
            let name = L10n.defaultProfileName(number)
            if profiles[index].name != name {
                profiles[index].name = name
                changed = true
            }
        }
        if changed { commit() }
    }

    private func commit() {
        save()
        refresh()
    }

    // MARK: Apps

    func revealInFinder(_ entry: DockEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
    }

    static let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")

    /// Finder shows its Trash window when asked to open the folder.
    func openTrash() {
        NSWorkspace.shared.open(Self.trashURL)
    }

    /// The sound the native Dock plays when something is dropped on its Trash.
    private static let trashSound = NSSound(
        contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/drag to trash.aif",
        byReference: true
    )

    func moveToTrash(_ urls: [URL]) {
        NSWorkspace.shared.recycle(urls) { trashed, error in
            DispatchQueue.main.async {
                if let error {
                    dockLog.error("Could not move items to Trash: \(error.localizedDescription, privacy: .public)")
                }
                // Only when something really went to the Trash, so the sound means it worked.
                if !trashed.isEmpty {
                    Self.trashSound?.stop()
                    Self.trashSound?.play()
                }
                NotificationCenter.default.post(name: .flybyMovedToTrash, object: nil)
            }
        }
    }

    /// Asks Finder to empty the Trash after a confirmation, like the native Dock. Flyby
    /// cannot touch ~/.Trash itself, so Finder does it (Automation permission, asked once).
    /// Finder's own warning is switched off for the call and put back, so the user is asked
    /// once, here, whatever Finder is set to.
    func emptyTrash() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.emptyTrashConfirm
        alert.informativeText = L10n.emptyTrashConfirmNote
        alert.addButton(withTitle: L10n.emptyTrash).hasDestructiveAction = true
        alert.addButton(withTitle: L10n.cancel)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Self.scriptQueue.async {
            let source = """
            tell application "Finder"
                set previousWarning to warns before emptying of trash
                set warns before emptying of trash to false
                try
                    empty trash
                end try
                set warns before emptying of trash to previousWarning
            end tell
            """
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            guard let error else { return }
            let code = error[NSAppleScript.errorNumber] as? Int
            let message = error[NSAppleScript.errorMessage] as? String
            DispatchQueue.main.async { Self.reportEmptyTrashFailure(code: code, message: message) }
        }
    }

    /// NSAppleScript is not thread-safe; one serial queue keeps the Finder calls off the main thread.
    private static let scriptQueue = DispatchQueue(label: "Flyby.emptyTrash")

    private static func reportEmptyTrashFailure(code: Int?, message: String?) {
        // -128: the user cancelled. -1743: Flyby is not allowed to control Finder.
        guard code != -128 else { return }
        let needsPermission = code == -1743
        dockLog.error("Could not empty the Trash (\(code ?? 0, privacy: .public)): \(message ?? "", privacy: .public)")
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.emptyTrashFailed
        alert.informativeText = needsPermission ? L10n.emptyTrashNeedsPermission : (message ?? "")
        if needsPermission {
            alert.addButton(withTitle: L10n.openSettings)
            alert.addButton(withTitle: L10n.cancel)
        }
        if alert.runModal() == .alertFirstButtonReturn, needsPermission,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    func quit(_ entry: DockEntry) {
        NSRunningApplication.runningApplications(withBundleIdentifier: entry.id).forEach { $0.terminate() }
    }

    func forceQuit(_ entry: DockEntry) {
        NSRunningApplication.runningApplications(withBundleIdentifier: entry.id).forEach { $0.forceTerminate() }
    }

    func isHidden(_ entry: DockEntry) -> Bool {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: entry.id)
        return !apps.isEmpty && apps.allSatisfy(\.isHidden)
    }

    func toggleHidden(_ entry: DockEntry) {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: entry.id)
        if isHidden(entry) {
            apps.forEach {
                $0.unhide()
                $0.activate(options: .activateIgnoringOtherApps)
            }
        } else {
            apps.forEach { $0.hide() }
        }
    }

    /// Opens the app, or brings it forward if it is running. Like the native Dock, a running
    /// app with no windows gets a reopen event and usually shows a new window.
    func open(_ entry: DockEntry) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: entry.url, configuration: configuration) { _, error in
            if let error {
                dockLog.error("Could not open \(entry.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func refresh() {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let runningIDs = Set(apps.compactMap(\.bundleIdentifier))

        var seen = Set<String>()
        let resolveAll = { (items: [DockItem]) -> [DockEntry] in
            items.compactMap { item in
                guard seen.insert(item.bundleID).inserted, let url = self.resolve(item) else { return nil }
                return self.entry(id: item.bundleID, url: url, isRunning: runningIDs.contains(item.bundleID))
            }
        }
        fixed = resolveAll(fixedItems)
        profileApps = resolveAll(activeProfile.items)

        // An open app pinned to another profile belongs to that profile, unless the user
        // asked to see every open app.
        if !AppSettings.shared.dockShowRunningFromOtherProfiles {
            for profile in profiles {
                seen.formUnion(profile.items.map(\.bundleID))
            }
        }

        running = apps.compactMap { app in
            guard let url = app.bundleURL else { return nil }
            let id = app.bundleIdentifier ?? url.path
            guard seen.insert(id).inserted else { return nil }
            return entry(id: id, url: url, isRunning: true)
        }
    }

    private func resolve(_ item: DockItem) -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) { return url }
        return FileManager.default.fileExists(atPath: item.path) ? URL(fileURLWithPath: item.path) : nil
    }

    private func entry(id: String, url: URL, isRunning: Bool) -> DockEntry {
        let icon = IconCache.shared.icon(forFile: url.path)
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        return DockEntry(id: id, name: name, url: url, icon: icon, isRunning: isRunning)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Self.profilesKey)
        }
        defaults.set(activeProfileID.uuidString, forKey: Self.activeProfileKey)
    }

    /// First-run profiles, made of common apps that are installed on this Mac:
    /// one for browsing and media, one for work.
    private static func defaultProfiles() -> [DockProfile] {
        func profile(_ name: String, _ candidates: [String]) -> DockProfile {
            let items = candidates.compactMap { id -> DockItem? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
                return DockItem(bundleID: id, path: url.path)
            }
            return DockProfile(id: UUID(), name: name, items: items)
        }
        return [
            profile(L10n.defaultProfileName(1), ["com.apple.Safari", "com.google.Chrome", "com.spotify.client", "com.apple.systempreferences"]),
            profile(L10n.defaultProfileName(2), ["com.microsoft.VSCode", "com.anthropic.claudefordesktop", "com.apple.Terminal"]),
        ]
    }
}
