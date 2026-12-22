# Changelog

All notable changes to Flyby are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.9.0] - 2026-12-22

### Added
- The panel footer names the most serious problem among the enabled monitors (heat, memory pressure, low battery, a nearly full disk or sustained high CPU) and, for memory and CPU, the app behind it. It used to say "Signal steady" no matter what (#14).
- Scroll over a mixer slider to change it, and double-click an app's slider to reset it to 100% (#14).
- A dot marks the apps that are playing audio right now (#14).
- Each permission in `Preferences > Permissions` says what it is for (#14).
- A tooltip explains mission time (#14).

### Changed
- The mixer shows each app's icon instead of two initials (#14).
- The CPU and Memory rings show that they open the process list, with a chevron, a tooltip and a hover highlight (#14).
- The thermal ring has four segments, one per state, and says what the state means for the Mac's speed (#14).
- `Esc` goes one page up instead of closing the panel from any page (#14).
- `Preferences > Dock` shows its options only while the Flyby Dock is on, starting with Profiles (#14).

### Fixed
- Moving the slider of a muted app unmutes it (#14).
- The process list no longer runs `ps` in the background after the panel closes (#14).

## [1.8.0] - 2026-12-22

### Changed
- Preferences are split into tabs (General, Monitors, Dock, Scrolling, Permissions and App updates), picked from a row of icon buttons with tooltips, instead of one long list. A dot marks the tab with a pending update or a blocked permission (#13).

## [1.7.0] - 2026-12-13

### Added
- Flyby Dock profile switch feedback pill, clickable profile indicator dots, and richer icon context menus (*Hide/Show*, *Force Quit* with `Option`, and *Switch profile* submenu) (#12).
- Clickable audio output device picker in the Mixer header and an opt-in per-app volume boost up to 200% with `tanh` soft-clipping in `Preferences > Monitors` (#12).
- Direct System Settings shortcut below per-app audio capture errors and a silent **Permissions** status diagnostic panel in `Preferences` (#12).
- On-demand top processes drawer when clicking the CPU or Memory rings (with a shortcut to Activity Monitor), plus opt-in **Battery** and **Network** telemetry monitors included in JSON backups (#12).
- Bundled official `Geist` and `Geist Mono` brand typefaces (`Regular`, `Medium`, `SemiBold`) (#12).

### Changed
- Per-app volume uses a quadratic perceptual gain curve, and `OutputVolumeService` uses reactive Core Audio property listeners instead of 1-second polling (#12).
- RAM telemetry now matches Activity Monitor's Memory Used calculation (`App + Wired + Compressed`) (#12).
- `ScrollReverserService` runs its `CGEventTap` on a dedicated thread so UI activity cannot stall scrolling (#12).
- Shared bounded `IconCache` across Dock, profile picker, and Downloads views, and standardized logging on `os.Logger` (#12).
- Local packaged builds (`./scripts/package-app.sh`) stamp the latest git tag version into the built bundle (#12).

### Fixed
- Preserved saved per-app volume and mute levels across transient audio tap failures (#12).
- Kept the Preferences panel open while modal JSON export/import file dialogs are active (#12).
- Ignored shared borders between side-by-side displays when revealing an auto-hidden lateral Dock (#12).

## [1.6.0] - 2026-12-13

### Added
- Dock profile safety: inline delete confirmation, one-click undo banner, and profile reordering in `Preferences > Dock > Profiles` (#11).
- Dock customization: configurable icon size (32–72 pt), screen edge position (Bottom, Left, Right), toggles to show or hide Downloads and Trash, and display selection when auto-hide is off (#11).
- JSON export and import for Flyby settings, Dock profiles, and per-app audio levels in `Preferences > System` (#11).
- Release notes preview and link to GitHub inside `Preferences > App updates` when an update is available (#10).
- Per-app volume and mute persistence across launches (#10).
- GitHub issue forms, PR template, `CHANGELOG.md`, expanded Dock/telemetry unit tests, and release packaging checks in CI (#11).

### Changed
- Menu bar title now updates reactively from `SystemMonitorService` at the configured refresh interval instead of a separate 2-second timer (#10).
- Telemetry collection runs off the main thread with unified `AppSettings.refreshInterval` state (#10).
- Dock auto-hide uses pointer event monitors while hidden instead of continuous 15 Hz polling (#10).
- Launch at login state stays synced directly with `SMAppService.mainApp.status` (#10).
- Auto-updater requires `SHA256SUMS`, validates HTTP 200 responses, and verifies that certificate-signed updates match the installed app's signing certificate (#10).

### Fixed
- Quit apps are now removed from the per-app volume mixer and their Core Audio taps are torn down cleanly (#10).

## [1.5.0] - 2026-12-13

### Added
- Disk storage telemetry ring and free-space readout in the menu bar and panel (#9).
- Unit test suite (`swift test`) running automatically on every PR and push to `main` (#8).
- Remotion project for the Flyby demo video (#7).

## [1.4.0] - 2026-11-10

### Added
- Dock icon hover effects (Magnify, Lift, Bounce, Wiggle, Spin) with live hover preview in Preferences (#6).

### Fixed
- Menu bar panel sizing on the macOS 27 SDK (#6).

## [1.3.0] - 2026-11-10

### Added
- Empty Trash action (with confirmation) in the Flyby Dock Trash context menu (#5).

## [1.2.0] - 2026-11-07

### Added
- Switch Dock profiles by scrolling over the Dock without holding Ctrl (#4).

## [1.1.1] - 2026-11-07

### Changed
- Sign release builds with a stable certificate so macOS permissions survive updates (#3).

## [1.1.0] - 2026-11-07

### Added
- In-app language setting with Brazilian Portuguese and English support (#2).

## [1.0.0] - 2026-11-07

### Added
- Initial release of Flyby for Apple Silicon macOS: CPU, RAM, and thermal state monitoring, Core Audio per-app volume mixer, profile-based Flyby Dock, independent mouse/trackpad scroll direction reverser, and GitHub Releases updater.

[Unreleased]: https://github.com/femitz/flyby/compare/v1.9.0...HEAD
[1.9.0]: https://github.com/femitz/flyby/compare/v1.8.0...v1.9.0
[1.8.0]: https://github.com/femitz/flyby/compare/v1.7.0...v1.8.0
[1.7.0]: https://github.com/femitz/flyby/compare/v1.6.0...v1.7.0
[1.6.0]: https://github.com/femitz/flyby/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/femitz/flyby/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/femitz/flyby/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/femitz/flyby/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/femitz/flyby/compare/v1.1.1...v1.2.0
[1.1.1]: https://github.com/femitz/flyby/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/femitz/flyby/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/femitz/flyby/releases/tag/v1.0.0
