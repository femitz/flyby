import AppKit
import CoreText
import SwiftUI

/// Flyby visual identity ("direção Órbita"): vacuum-dark surfaces, thin lines, mono numbers
/// and a single orange accent. See .claude/skills/flyby-brand/SKILL.md.
enum Brand {
    static let vacuo = Color(hex: 0x0B0E14)      // background
    static let casco = Color(hex: 0x151A24)      // surfaces
    static let orbita = Color(hex: 0x2A3142)     // lines, tracks
    static let poeira = Color(hex: 0x8A93A6)     // secondary text
    static let lua = Color(hex: 0xE6E8EE)        // text, mark
    static let ignicao = Color(hex: 0xFF6B2C)    // the one accent
    static let textSoft = Color(hex: 0xA9B0BF)   // tertiary text
    static let muted = Color(hex: 0x4A5266)      // disabled fill (muted tracks)

    private static var registeredFonts = false
    private static var hasGeistSans = false
    private static var hasGeistMono = false

    /// Registers bundled Geist / Geist Mono `.ttf` files for the current process.
    /// Searches the app bundle's `Contents/Resources/Fonts` first, then the repo's
    /// `Resources/Fonts` directory for `swift run` development launches.
    static func registerFonts(from customDirectory: URL? = nil) {
        if customDirectory == nil, registeredFonts { return }
        if customDirectory == nil { registeredFonts = true }

        var candidates: [URL] = []
        if let customDirectory {
            candidates.append(customDirectory)
        } else {
            if let resourceURL = Bundle.main.resourceURL {
                candidates.append(resourceURL.appendingPathComponent("Fonts"))
            }
            let cwdFonts = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/Fonts")
            candidates.append(cwdFonts)
        }

        for dir in candidates {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil
            ) else { continue }
            let ttfs = files.filter { $0.pathExtension.lowercased() == "ttf" }
            guard !ttfs.isEmpty else { continue }
            for file in ttfs {
                CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
            }
            break
        }

        hasGeistSans = NSFont(name: "Geist-Regular", size: 12) != nil
        hasGeistMono = NSFont(name: "GeistMono-Regular", size: 12) != nil
    }

    static func postScriptName(mono: Bool, weight: Font.Weight) -> String {
        let family = mono ? "GeistMono" : "Geist"
        switch weight {
        case .semibold, .bold, .heavy, .black:
            return "\(family)-SemiBold"
        case .medium:
            return "\(family)-Medium"
        default:
            return "\(family)-Regular"
        }
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if hasGeistSans {
            return .custom(postScriptName(mono: false, weight: weight), size: size)
        }
        return .system(size: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if hasGeistMono {
            return .custom(postScriptName(mono: true, weight: weight), size: size)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// Small uppercase mono caption used for section titles (TELEMETRIA, MIXER...).
struct BrandLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(Brand.mono(11))
            .tracking(1.5)
            .foregroundStyle(Brand.poeira)
    }
}

struct BrandDivider: View {
    var body: some View {
        Rectangle().fill(Brand.orbita).frame(height: 1)
    }
}

/// Borderless text button with a 44pt hit target and a subtle hover fill.
struct BrandButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Brand.sans(13, .medium))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Brand.lua)
            .padding(.horizontal, 14)
            .frame(minWidth: 44, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovering || configuration.isPressed ? Brand.orbita : Color.clear)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Circular gauge: thin track, a moon-coloured arc and an accent dot at its tip. With
/// `segments` the circle is cut into that many steps and lit a whole step at a time.
struct TelemetryRing: View {
    let fraction: Double
    let value: String
    let label: String
    let detail: String
    var segments: Int? = nil
    /// Nil for a ring that opens nothing; otherwise whether what it opens is showing.
    var isExpanded: Bool? = nil

    private let radius: CGFloat = 34

    /// One arc of the gauge, in turns clockwise from 12 o'clock.
    struct Arc: Equatable {
        let start: Double
        let end: Double
        let isLit: Bool
    }

    /// The arcs of a segmented gauge: `count` equal steps with a gap between neighbours.
    nonisolated static func arcs(segments count: Int, fraction: Double) -> [Arc] {
        let gap = 0.05   // wide enough to stay open between two round caps
        let lit = Int((min(max(fraction, 0), 1) * Double(count)).rounded())
        return (0..<count).map { index in
            Arc(
                start: Double(index) / Double(count) + gap / 2,
                end: Double(index + 1) / Double(count) - gap / 2,
                isLit: index < lit
            )
        }
    }

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        let arcs = segments.map { Self.arcs(segments: $0, fraction: clamped) }
        let tip = arcs.map { $0.last(where: \.isLit)?.end ?? 0 } ?? clamped
        VStack(spacing: 8) {
            ZStack {
                if let arcs {
                    ForEach(arcs.indices, id: \.self) { index in
                        stroke(from: arcs[index].start, to: arcs[index].end,
                               color: arcs[index].isLit ? Brand.lua : Brand.orbita)
                    }
                } else {
                    Circle()
                        .stroke(Brand.orbita, lineWidth: 5)
                        .frame(width: radius * 2, height: radius * 2)

                    stroke(from: 0, to: clamped, color: Brand.lua)
                }

                Circle()
                    .fill(Brand.ignicao)
                    .frame(width: 10, height: 10)
                    .offset(
                        x: radius * CGFloat(cos(-Double.pi / 2 + tip * 2 * .pi)),
                        y: radius * CGFloat(sin(-Double.pi / 2 + tip * 2 * .pi))
                    )

                Text(value)
                    .font(Brand.mono(17, .medium))
                    .minimumScaleFactor(0.6)   // "Crítico" and "Critical" need it
                    .lineLimit(1)
                    .frame(width: 50)
            }
            .frame(width: 88, height: 88)

            VStack(spacing: 2) {
                Text(label)
                    .font(Brand.sans(13, .medium))
                    // An overlay, so the label stays centred like the ones without it.
                    .overlay(alignment: .trailing) {
                        if let isExpanded {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Brand.poeira)
                                .offset(x: 12)
                        }
                    }
                Text(detail)
                    .font(Brand.mono(11))
                    .foregroundStyle(Brand.poeira)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(Brand.lua)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(value), \(detail)")
    }

    private func stroke(from start: Double, to end: Double, color: Color) -> some View {
        Circle()
            .trim(from: start, to: end)
            .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
            .frame(width: radius * 2, height: radius * 2)
            .rotationEffect(.degrees(-90))
    }
}

/// 4pt track with an accent fill and a 14pt moon-coloured thumb.
struct BrandSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var fill: Color = Brand.ignicao
    var accessibilityName: String = ""
    var accessibilityValueText: String? = nil
    /// Where a double click puts the value; nil leaves double click alone.
    var resetValue: Double? = nil
    /// Which scroll gestures over the track change the value; nil takes none.
    var scrolling: SliderScrolling? = nil

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let span = range.upperBound - range.lowerBound
            let fraction = min(max((value - range.lowerBound) / span, 0), 1)

            ZStack(alignment: .leading) {
                Capsule().fill(Brand.orbita).frame(height: 4)
                Capsule().fill(fill).frame(width: width * fraction, height: 4)
                Circle()
                    .fill(Brand.lua)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(Brand.casco).frame(width: 20, height: 20))
                    .offset(x: width * fraction - 7)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let ratio = min(max(drag.location.x / width, 0), 1)
                    value = range.lowerBound + ratio * span
                }
            )
            // Runs after the drag above has taken the second click's position. SwiftUI counts two
            // quick clicks anywhere on the track; AppKit's count also wants them in one place,
            // so choosing two levels in a row never jumps to the reset value.
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    if let resetValue, NSApp.currentEvent?.clickCount == 2 { value = resetValue }
                }
            )
        }
        .frame(height: 20)
        .background {
            if let scrolling {
                SliderScrollMonitor(value: $value, range: range, scrolling: scrolling)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(accessibilityValueText ?? "\(Int((value * 100).rounded())) %")
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment: value = min(value + step, range.upperBound)
            case .decrement: value = max(value - step, range.lowerBound)
            @unknown default: break
            }
        }
    }
}
