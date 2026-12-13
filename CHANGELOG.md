# Changelog

All notable changes to Flyby are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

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

[Unreleased]: https://github.com/femitz/flyby/compare/v1.6.0...HEAD
[1.6.0]: https://github.com/femitz/flyby/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/femitz/flyby/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/femitz/flyby/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/femitz/flyby/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/femitz/flyby/compare/v1.1.1...v1.2.0
[1.1.1]: https://github.com/femitz/flyby/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/femitz/flyby/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/femitz/flyby/releases/tag/v1.0.0
