import SwiftUI

/// The panel's mixer: master volume, output device and one row per app that has audio.
struct MixerView: View {
    /// Not read, but observing it redraws the section (its texts) when the language changes.
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var appVolume = AppVolumeService.shared
    @ObservedObject private var output = OutputVolumeService.shared

    private let maxVisibleMixerRows = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                BrandLabel(L10n.mixer)
                Spacer()
                outputDeviceSelector
            }
            .padding(.bottom, 4)

            if output.isAvailable {
                MixerRow(
                    initials: "Σ",
                    name: L10n.mainOutput,
                    volume: Binding(get: { output.volume }, set: { output.setVolume($0) }),
                    range: 0...1,
                    isMuted: output.isMuted,
                    onToggleMute: { output.setMuted(!output.isMuted) },
                    sliderHelp: L10n.scrollToAdjust
                )
            }

            if appVolume.isSupported {
                let rows = appVolume.apps
                if rows.isEmpty {
                    Text(L10n.mixerEmpty)
                        .font(Brand.sans(12))
                        .foregroundStyle(Brand.poeira)
                        .padding(.top, 4)
                } else if rows.count > maxVisibleMixerRows {
                    ScrollView { appRows(rows, scrolling: .horizontalOnly) }
                        .frame(height: CGFloat(maxVisibleMixerRows) * 50)
                } else {
                    appRows(rows, scrolling: .anyDirection)
                }
            } else {
                Text(L10n.mixerUnsupported)
                    .font(Brand.sans(12))
                    .foregroundStyle(Brand.poeira)
                    .padding(.top, 4)
            }

            if let error = appVolume.error {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.appVolumeError(error))
                        .font(Brand.sans(11))
                        .foregroundStyle(Brand.ignicao)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L10n.openSettings) { appVolume.openAudioCaptureSettings() }
                        .buttonStyle(.plain)
                        .font(Brand.sans(12, .medium))
                        .foregroundStyle(Brand.lua)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.orbita, lineWidth: 1))
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private var outputDeviceSelector: some View {
        let title = output.deviceName ?? L10n.audioOutput
        if output.outputDevices.count > 1 {
            Menu {
                ForEach(output.outputDevices) { device in
                    Button {
                        output.selectOutputDevice(device.id)
                    } label: {
                        if device.id == output.currentDeviceID {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(Brand.sans(12))
                        .foregroundStyle(Brand.poeira)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Brand.poeira)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("\(L10n.selectAudioOutput): \(title)")
        } else {
            Text(title)
                .font(Brand.sans(12))
                .foregroundStyle(Brand.poeira)
                .lineLimit(1)
        }
    }

    private func appRows(_ apps: [AudioApp], scrolling: SliderScrolling) -> some View {
        VStack(spacing: 6) {
            ForEach(apps) { app in
                MixerRow(
                    initials: Self.initials(for: app.name),
                    iconPath: app.bundlePath,
                    name: app.name,
                    isPlaying: app.isPlaying,
                    volume: Binding(
                        get: { appVolume.volume(for: app.id) },
                        set: { appVolume.setVolume($0, for: app.id) }
                    ),
                    range: 0...appVolume.activeMaxVolume,
                    isMuted: appVolume.isMuted(app.id),
                    onToggleMute: { appVolume.setMuted(!appVolume.isMuted(app.id), for: app.id) },
                    resetValue: 1,
                    scrolling: scrolling,
                    sliderHelp: scrolling == .horizontalOnly ? L10n.sidewaysScrollOrReset : L10n.scrollOrReset
                )
            }
        }
    }

    /// Stands in for the icon of an app with no known path: the first letter or digit of
    /// its first two words, so "T3 Code (Beta)" is "TC". A name with neither shows its first character.
    nonisolated static func initials(for name: String) -> String {
        let letters = name.split(whereSeparator: \.isWhitespace)
            .compactMap { $0.first { $0.isLetter || $0.isNumber } }
            .prefix(2)
        return letters.isEmpty ? String(name.prefix(1)) : letters.map { $0.uppercased() }.joined()
    }
}

/// One mixer line: app icon (or an initials tile), name + value, slider and a mute button.
struct MixerRow: View {
    let initials: String
    var iconPath: String? = nil
    let name: String
    var isPlaying = false
    @Binding var volume: Double
    let range: ClosedRange<Double>
    let isMuted: Bool
    let onToggleMute: () -> Void
    var resetValue: Double? = nil
    var scrolling: SliderScrolling = .anyDirection
    var sliderHelp = ""

    /// Not read, but observing it redraws the row (its texts) when the language changes.
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        HStack(spacing: 12) {
            icon

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Text(name)
                            .font(Brand.sans(13, .medium))
                            .foregroundStyle(Brand.lua)
                            .lineLimit(1)
                        // Always laid out, so nothing moves when playback starts or stops.
                        Circle()
                            .fill(Brand.ignicao)
                            .frame(width: 6, height: 6)
                            .opacity(showsPlaying ? 1 : 0)
                            .accessibilityElement()
                            .accessibilityLabel(L10n.playingNow)
                            .accessibilityHidden(!showsPlaying)
                    }
                    Spacer()
                    Text(isMuted ? L10n.muted : "\(Int((volume * 100).rounded()))%")
                        .font(Brand.mono(12))
                        .foregroundStyle(Brand.textSoft)
                }
                BrandSlider(
                    value: $volume,
                    range: range,
                    fill: isMuted ? Brand.muted : Brand.ignicao,
                    accessibilityName: L10n.volume(of: name),
                    resetValue: resetValue,
                    scrolling: scrolling
                )
                .help(sliderHelp)
            }

            Button(action: onToggleMute) {
                Image(systemName: isMuted ? "speaker.slash" : "speaker.wave.2")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(isMuted ? Brand.poeira : Brand.lua)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(BrandButtonStyle())
            .padding(.horizontal, -14)
            .accessibilityLabel(isMuted ? L10n.unmute(name) : L10n.mute(name))
        }
        .opacity(isMuted ? 0.6 : 1)
    }

    private var showsPlaying: Bool { isPlaying && !isMuted }

    @ViewBuilder
    private var icon: some View {
        if let iconPath {
            Image(nsImage: IconCache.shared.icon(forFile: iconPath))
                .resizable()
                .interpolation(.high)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
        } else {
            Text(initials)
                .font(Brand.mono(12, .medium))
                .foregroundStyle(Brand.lua)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.orbita))
        }
    }
}

