<p align="center">
  <img src="docs/logo.png" alt="Flyby logo" width="128" height="128">
</p>

<h1 align="center">Flyby</h1>

A macOS menu bar app for Apple Silicon that shows what your Mac is doing and gives you a few small controls the system lacks: a per-app volume mixer, a profile-based Dock and independent scroll direction for mouse and trackpad.

The interface is available in English and Brazilian Portuguese. It follows the system language (Portuguese if macOS prefers it, English otherwise) and can be changed any time in `Preferences > General`; the change applies immediately. Item names below are the English ones; in Portuguese they are Preferências, Perfis, Atualizações do app and so on.

<p align="center">
  <video src="docs/flyby-demo-en.mp4" controls muted width="480">
    <a href="docs/flyby-demo-en.mp4">Watch the demo video</a>
  </video>
  <br>
  <sub>Demo, 23 s. <a href="docs/flyby-demo-pt.mp4">Versão em português</a></sub>
</p>

## Features

### Monitoring
- **CPU %**: processor usage via Mach APIs
- **RAM %**: memory usage via `vm_statistics64`
- **Disk**: storage usage and free space on the startup volume
- **Thermal state**: the system's official thermal state (Nominal, Fair, Serious, Critical)
- **Menu bar readout**: the values you pick sit next to the menu bar icon, and the thermal indicator appears only when the Mac runs warm
- **Configurable refresh**: 1, 2, 5, 10 or 30 seconds

### Volume mixer
- **Master volume and mute** of the default output device
- **Per-app volume**: any app that is playing audio shows up in the panel with its own perceptual slider and mute button, up to 100%, with per-app levels saved across launches
- Each row shows the app's icon, and a dot marks the apps that are playing right now
- Scroll over a slider to change it: up or right is louder. When the app list is long enough to scroll, use a sideways scroll on its sliders
- Double-click an app's slider to reset it to 100%. Moving the slider of a muted app unmutes it
- Apps are controlled with Core Audio process taps, so this part needs **macOS 14.2 or later**. On older versions the mixer still controls the master volume
- macOS asks for audio capture permission the first time you change an app's volume

### Flyby Dock
An optional replacement for the macOS Dock, with the same glass look and profiles of apps.

- **Profiles**: each profile is its own set of pinned apps, such as one for browsing and music and another for development, with reordering, inline delete confirmation and one-click undo
- **Switch by scrolling** while the pointer is over the Dock. A trackpad swipe switches once per gesture, and each mouse wheel notch switches one profile. A column (or row) of dots shows which profile is active
- **Drag and drop**: drag an app from Finder onto the Dock to pin it to the active profile, reorder icons by dragging, or drag a pinned app well outside the Dock to remove it
- **Running apps** appear after the divider like on the native Dock. You can also show apps that are pinned to other profiles
- **Customization**: pick the screen edge (Bottom, Left or Right), icon size (32–72 pt), preferred display when auto-hide is off, and whether to show Downloads and Trash
- **Downloads** icon: click it to see your latest files beside/above the Dock and drag them to Finder, to other apps or to the Trash
- **Trash** icon: opens the Trash, empties it from the context menu (with confirmation), and moves dropped files to the Trash. It always shows the empty icon, because macOS does not let apps see whether the Trash is full
- **Auto-hide** on by default, ignoring shared edges between side-by-side displays
- **Hover effects**: pick how an icon reacts under the pointer (Magnify, Lift, Bounce, Wiggle or Spin) in `Preferences > Dock`, or turn them off
- Finder is fixed and shows in every profile
- It is off by default. While it is on, the native Dock is hidden. Turning it off or quitting Flyby restores your original Dock settings, and if Flyby crashes it restores them on the next launch

Enable it in `Preferences > Dock`; its options appear while it is on, starting with `Profiles`, where you edit them.

### Scroll direction
macOS has a single "natural scrolling" switch for every device. Flyby lets you reverse the mouse and the trackpad **independently**, so you can have the wheel work like on Windows while the trackpad stays natural.

- Both options are off by default
- It needs **Accessibility** permission. Flyby asks for it when you turn an option on, and shows a shortcut to the settings if it is still missing

### App
- **Launch at login**
- **Settings backup**: export and import Flyby settings, Dock profiles and per-app audio levels as JSON in `Preferences > General`
- **Menu bar icon** that can be hidden, and a choice of app icons
- **Self-updating**: checks GitHub Releases at launch and every 5 hours, previews release notes, and installs only on click in `Preferences > App updates`; downloads are verified with `SHA256SUMS`, `codesign`, and signing certificate match before replacing the app

## Requirements

- macOS 13.0 (Ventura) or later
- Apple Silicon (M1, M2, M3, M4, M5)
- macOS 14.2 or later for the per-app volume
- Xcode 15.3+ only if you build from source

## Download

If you just want to use Flyby, you do not need to build it:

1. Download `Flyby-macos-arm64.dmg` from the [Releases page](https://github.com/femitz/flyby/releases).
2. Open the DMG and drag `Flyby` onto the `Applications` shortcut.
3. Releases are signed with a stable self-signed certificate (not Apple Developer ID / notarized), so Gatekeeper blocks the first launch. On macOS 15 (Sequoia) and later, try opening `Flyby.app`, then allow it in `System Settings > Privacy & Security` (`Open Anyway`), or remove the quarantine flag once:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Flyby.app
   ```
   (On macOS 13–14, right-clicking `Flyby.app` and choosing `Open` also works.)

A `Flyby-macos-arm64.zip` with the bare app and a `SHA256SUMS` file to verify the downloads (`shasum -a 256 -c SHA256SUMS`) are published alongside the DMG.

## Permissions

Flyby asks for each permission only when you use the feature that needs it:

| Permission | Used for | When it is asked |
|------------|----------|------------------|
| Audio capture | Per-app volume | The first time you change an app's volume |
| Accessibility | Reversing the scroll direction | When you turn on `Reverse on mouse` or `Reverse on trackpad` |
| Downloads folder | Listing your latest files in the Dock | The first time you click the Downloads icon |
| Automation (Finder) | Emptying the Trash from the Dock | The first time you choose `Empty Trash…` in the Trash menu |

If you update the app and a feature stops working, check that Flyby is still enabled in `System Settings > Privacy & Security`.

## Installation

To build from source instead:

### 1. Install Command Line Tools (if needed)
```bash
xcode-select --install
```

### 2. Package the app bundle
```bash
./scripts/package-app.sh
```

This creates `dist/Flyby.app`.

### 3. Install to Applications
```bash
./scripts/install-app.sh
```

By default the installer copies `Flyby.app` to `/Applications`. If that folder is not writable, it falls back to `~/Applications`.

### 4. Run without Terminal
- Open `Flyby` from Finder
- Search for `Flyby` in Spotlight
- Search for `Flyby` in Raycast

If macOS warns that the app is from an unidentified developer, right-click `Flyby.app` in Finder and choose `Open` once.

### 5. Add to Login Items (optional)
- Open Flyby once from `/Applications/Flyby.app`
- Enable `Open at login` in `Preferences > General`

Running `swift run Flyby` also works for development, but it is not an `.app` bundle: the in-app updater will not install and permission prompts behave differently.

Run the unit tests with `swift test`.

## How It Works

### Menu bar
The title shows the monitors you enabled and updates at your configured refresh interval (5 seconds by default):
```
CPU 12% · RAM 47% · Disk 63 GB
```
With a single monitor the label is dropped (`12%`). Click it to open the panel.

### Panel
- **Telemetry**: rings for CPU, memory, disk and thermal state. Click CPU or Memory to see what uses the most
- **Signal**: the footer reads "Signal steady" while all is well. Otherwise it names the most serious problem among the enabled monitors, such as memory pressure and the app using the most memory
- **Mixer**: master volume and the apps that are playing audio
- **Preferences**: opens inside the panel and is split into icon tabs (hover one to see its name): `General` (language, app icon, login, backup), `Monitors` (with the refresh rate), `Dock`, `Scrolling`, `Permissions` (what each one is for and its current status) and `App updates`. `Esc` goes one page up, and closes the panel from the main page

### Thermal state
| State | Description |
|-------|------------|
| Nominal | Normal temperature |
| Fair | Running warm |
| Serious | Hot, may throttle |
| Critical | Reduce load immediately |

Apple does not provide a public API for actual temperature readings. Thermal state is the official API available.

## Project Structure

```
Flyby/
├── Sources/Flyby/
│   ├── App/SystemMonitorApp.swift         # App delegate, menu bar item
│   ├── Design/
│   │   ├── Brand.swift                    # Palette, fonts, shared components
│   │   └── SliderScroll.swift             # Scrolling over a slider
│   ├── Services/
│   │   ├── SystemMonitorService.swift     # CPU, RAM, disk, thermal
│   │   ├── SystemSignal.swift             # What the panel footer says about the Mac
│   │   ├── AppVolumeService.swift         # Per-app volume (Core Audio taps)
│   │   ├── OutputVolumeService.swift      # Master volume and mute
│   │   ├── DockService.swift              # Dock profiles and running apps
│   │   ├── NativeDock.swift               # Hides and restores the macOS Dock
│   │   ├── DownloadsStack.swift           # Latest downloads
│   │   ├── InstalledApps.swift            # App list for the profile editor
│   │   ├── ScrollReverserService.swift    # Scroll direction (event tap)
│   │   └── UpdateService.swift            # GitHub Releases updater
│   ├── Views/
│   │   ├── PanelController.swift          # Menu bar panel
│   │   ├── PanelView.swift                # Pages, telemetry and footer
│   │   ├── MixerView.swift                # Volume mixer
│   │   ├── PreferencesView.swift
│   │   ├── DockPanelController.swift      # Dock window, drag and scroll
│   │   ├── DockView.swift
│   │   ├── DockHoverEffect.swift          # Dock icon hover effects
│   │   ├── DockProfilesView.swift         # Profile editor
│   │   ├── DownloadsPopover.swift
│   │   └── DragGhost.swift
│   └── Utilities/
│       ├── Settings.swift                 # UserDefaults-backed settings
│       ├── SettingsBackup.swift           # JSON export and import of settings, profiles and levels
│       ├── Localization.swift             # Language and L10n: every UI string, pt-BR and English
│       ├── AppIcon.swift                  # App icons drawn in code
│       └── InstallerBackground.swift      # DMG background drawn in code
├── Resources/App/                         # Info.plist and Flyby.icns
├── Tests/FlybyTests/                      # Unit tests (swift test)
├── scripts/                               # Packaging, install and DMG scripts
└── Package.swift
```

## Troubleshooting

### "App cannot be opened because it is from an unidentified developer"
- On macOS 15 (Sequoia)+: try opening `Flyby.app`, then go to `System Settings > Privacy & Security` and click `Open Anyway` (or run `xattr -dr com.apple.quarantine /Applications/Flyby.app`).
- On macOS 13–14: right-click the app in Finder, choose `Open`, and confirm in the dialog.

### Flyby does not appear in Spotlight or Raycast yet
- Confirm the app is installed as `Flyby.app` in `/Applications` or `~/Applications`
- Wait a few seconds for macOS indexing to catch up
- Run `mdimport /Applications/Flyby.app` if you want to force a metadata refresh

### CPU/RAM showing 0%
The app needs a second refresh cycle to calculate CPU usage. Wait 10 seconds for accurate readings.

### Thermal shows "Nominal" always
This is expected: Apple Silicon Macs rarely reach elevated thermal states under normal use.

### An app is not in the mixer
Only apps that are currently playing audio appear. Start playback and it shows up. Per-app volume needs macOS 14.2 or later and the audio capture permission.

### Scroll direction does not change
Flyby needs Accessibility access. Open `System Settings > Privacy & Security > Accessibility`, enable Flyby and wait a couple of seconds. After an update the old grant can go stale: remove Flyby from the list, add it again and toggle the option off and on.

### The macOS Dock is still hidden after Flyby closed
Open Flyby again: with `Flyby Dock` off it puts your original Dock settings back, and it also does that every time it quits normally. If you cannot open it, set auto-hide and its delay back in `System Settings > Desktop & Dock`.

## License

Flyby is source-available under the [PolyForm Noncommercial License 1.0.0](LICENSE): you can download, use, modify and share it for any noncommercial purpose, and contributions are welcome (see [CONTRIBUTING.md](CONTRIBUTING.md)). Selling it or using it commercially requires the author's permission.
