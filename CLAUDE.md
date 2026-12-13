# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Flyby is a macOS menu bar app (Swift Package, no Xcode project, Apple Silicon, macOS 13+) showing CPU, RAM, disk, thermal state and a per-app volume mixer. The UI is available in Brazilian Portuguese and English (switchable in Preferences); code and docs are in English.

## Commands

- `swift build` / `swift build -c release`: compile.
- `swift test`: unit tests in `Tests/FlybyTests` (Swift Testing, `@testable import Flyby` straight from the executable target). `.github/workflows/test.yml` runs them on every PR and push to `main`.
- `swift run Flyby`: run from the package. This is not an `.app` bundle, so the in-app updater refuses to install (it needs `Bundle.main.bundleURL` to end in `.app`) and audio-capture permission prompts behave differently.
- `./scripts/package-app.sh`: builds release and assembles `dist/Flyby.app` (copies `Resources/App/Info.plist` and `Flyby.icns`, stamps the latest git tag version on local builds, and signs with `Flyby Local` if present or ad-hoc otherwise).
- `./scripts/install-app.sh`: packages, copies to `/Applications` (or `~/Applications`) and opens it.
- `./scripts/make-dmg.sh`: builds `dist/Flyby-macos-arm64.dmg` from `dist/Flyby.app`. Needs `dmgbuild` (pip) for the styled window, otherwise it falls back to a plain DMG.
- The binary has hidden CLI modes used by the scripts: `Flyby --export-icons <dir>` (see `generate-icns.sh`) and `Flyby --export-dmg-background <dir> <version> <minOS>`. They render with the same Swift code as the app and quit.

## Architecture

- **App shell** (`App/SystemMonitorApp.swift`): SwiftUI `@main` with an empty `Settings` scene; everything real happens in `AppDelegate` (`LSUIElement`, so no Dock icon). It owns the `NSStatusItem`, updates its title reactively from `SystemMonitorService.didUpdate`, and re-applies title/icon whenever `AppSettings` publishes a change.
- **Panel** (`Views/PanelController.swift`, `PanelView.swift`): the UI is a borderless `NSPanel` hosting SwiftUI, not an `NSPopover`, so the view draws its own surface. Preferences replace the panel content (`PanelState.showingPreferences`) rather than opening a window. The panel closes through a global mouse-down monitor; clicks on the status item itself or while a modal sheet/panel (`NSSavePanel`/`NSOpenPanel`) is active are ignored by that monitor.
- **Services** are `ObservableObject` singletons (`.shared`) observed directly by views:
  - `SystemMonitorService`: timer-driven CPU (Mach), RAM (`vm_statistics64`), disk capacity (`URLResourceValues`), thermal state (collected off the main thread).
  - `AppVolumeService`: per-app volume using Core Audio **process taps** (macOS 14.2+, guarded by `#available`, taps are type-erased in a dictionary) with a quadratic perceptual gain curve and persisted per-app levels. Tapped apps are muted at the source and replayed through an aggregate device at the chosen gain; at 100% the tap is removed. Needs `NSAudioCaptureUsageDescription` in `Info.plist`.
  - `OutputVolumeService`: master volume/mute of the default output.
  - `ScrollReverserService`: independent mouse/trackpad scroll direction reverser using a `CGEventTap` on a dedicated thread.
  - `UpdateService`: checks GitHub Releases (`femitz/flyby`) at launch and every 5 h (10-minute timer compared against a stored timestamp), previews release notes, and installs only on user click: downloads `Flyby-macos-arm64.zip`, verifies `SHA256SUMS`, `codesign`, and signing certificate match, then a detached bash helper waits for the app to exit, swaps the bundle (restoring the old one on failure) and relaunches. Release asset names are part of this contract.
- **Settings & Backup** (`Utilities/Settings.swift`, `SettingsBackup.swift`): `AppSettings.shared` wraps `UserDefaults` (booleans default to `true` when unset, except opt-in features); `FlybyBackup` handles JSON export/import.
- **Localization** (`Utilities/Localization.swift`): `Language` (pt-BR / en, stored in `AppSettings.language`, defaulting to the system language) and `L10n`, where every user-visible string lives with both translations side by side. Never hardcode UI text in a view or service. A view that shows `L10n` text must observe `AppSettings.shared` (child views are skipped on redraw otherwise), and text that outlives a view (errors, updater states) is stored as data (`UpdateService.Failure`, `AppVolumeError`) and worded in `L10n` at draw time. Plain Swift tables, not `.strings`/String Catalogs, because the `.app` is assembled by hand and the switch is in-app, not per system locale.
- **Design** (`Design/Brand.swift`): palette, fonts and shared components (`BrandLabel`, `BrandDivider`, `BrandButtonStyle`, `TelemetryRing`, `BrandSlider`). Use these instead of ad-hoc colors. App icons and the DMG background are drawn in code (`Utilities/AppIcon.swift`, `InstallerBackground.swift`), not stored as images.

## Tests

Tests cover logic only, never UI, Core Audio or other system services. Keep testable logic in pure, `nonisolated` static functions or value-type methods (for example `UpdateService.isNewer`, `DockProfile.move`) instead of reaching into the `.shared` singletons. `AppSettings(defaults:)` takes a throwaway `UserDefaults` suite, and `Language.$override.withValue(_:)` pins the language for `L10n` without touching the stored setting.

## Brand rules

For any UI or copy change, follow `.claude/skills/flyby-brand/SKILL.md` ("direção Órbita"): dark vacuum surfaces, mono numbers, and a single orange accent (`Brand.ignicao`) used only to mark where something happens, never as a large fill.

## Release flow

`.github/workflows/build.yml` runs on `v*` tags: stamps the tag into `CFBundleShortVersionString`, imports the stable self-signed certificate (falling back to ad-hoc if secrets are absent), packages, builds the DMG and ZIP, writes `SHA256SUMS`, and creates the GitHub Release. The installed app's version comes from that stamp, and `UpdateService` compares it to the latest release tag, so tags must be `vX.Y.Z`. Releases are not Developer ID notarized.

## Notes

- Commits and PRs use short imperative subjects with prefixes (`feat:`, `fix:`, `docs:`, `build:`). The project is licensed PolyForm Noncommercial 1.0.0.
