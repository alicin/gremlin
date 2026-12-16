import AppKit
import SwiftUI

// The look shared by the Gremlin popover and the shelf: neutral cards on glass, and a color per module that a card
// only takes on while its thing is on or needs a look. The link picker and the call prompts keep their own glass
// look in Glass.swift.

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }

    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }

    func mixed(with other: NSColor, _ amount: CGFloat) -> Color {
        let base = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return Color(nsColor: base.blended(withFraction: amount, of: other) ?? base)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

enum Palette {
    static let indigo = Color(hex: 0x1E1446)
    static let indigoDeep = Color(hex: 0x140D33)
    static let indigoLift = Color(hex: 0x2E2266)
    static let holoMint = Color(hex: 0x8EF5D0)
    static let holoLemon = Color(hex: 0xF2E58A)
    static let holoPeach = Color(hex: 0xFFB08A)
    static let holoPink = Color(hex: 0xFF8FC8)
    static let holoSky = Color(hex: 0x8CC8FF)
    static let holoLilac = Color(hex: 0xC49BFF)
    static let holo = LinearGradient(colors: [holoMint, holoLemon, holoPeach, holoPink, holoLilac, holoSky],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
    static let holoAngular = AngularGradient(colors: [holoMint, holoLemon, holoPeach, holoPink, holoLilac, holoSky, holoMint],
                                             center: .center)

    static let accent = Color(hex: 0x6C62E0)
    static let accentTop = Color(hex: 0x8A81EC)
    static let accentGradient = LinearGradient(colors: [accent, accent], startPoint: .top, endPoint: .bottom)

    static let coral = Color(hex: 0xE5604D)
    static let amber = Color(hex: 0xE0900A)
    static let lime = Color(hex: 0x76A32C)
    static let mint = Color(hex: 0x2BA487)
    static let teal = Color(hex: 0x2499AE)
    static let sky = Color(hex: 0x3D8BE8)
    static let iris = Color(hex: 0x6C62E0)
    static let grape = Color(hex: 0x9A5BCF)
    static let pink = Color(hex: 0xDB4F88)
    static let tangerine = Color(hex: 0xE67A30)
    static let ocean = Color(hex: 0x2F6DD3)
    static let emerald = Color(hex: 0x2F9D5C)
    static let slate = Color(hex: 0x737A86)
    static let gold = Color(hex: 0xBE9408)
    static let plum = Color(hex: 0xA8458F)

    static let good = Color(hex: 0x34C759)
    static let busy = Color(hex: 0x3D8BE8)
    static let warn = Color(hex: 0xFF9F0A)
    static let bad = Color(hex: 0xFF453A)

    /// Laid over the blur of what's behind the popover.
    static let window = Color.dynamic(light: NSColor(hex: 0xF4F4F7, alpha: 0.78), dark: NSColor(hex: 0x1E1E24, alpha: 0.78))
    static let card = Color.dynamic(light: NSColor(white: 1, alpha: 0.78), dark: NSColor(white: 1, alpha: 0.09))
    /// A raised piece inside a well or a card.
    static let page = Color.dynamic(light: NSColor(white: 1, alpha: 0.92), dark: NSColor(white: 1, alpha: 0.13))
    static let well = Color.dynamic(light: NSColor(white: 1, alpha: 0.5), dark: NSColor(white: 1, alpha: 0.055))
    static let well2 = Color.dynamic(light: NSColor(white: 0, alpha: 0.07), dark: NSColor(white: 1, alpha: 0.13))
    static let stroke = Color.dynamic(light: NSColor(white: 0, alpha: 0.07), dark: NSColor(white: 1, alpha: 0.1))
    static let shadow = Color.dynamic(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 0, alpha: 0.2))
}

/// Module colors as text: darker in Light Mode so small labels stay readable on white.
enum Ink {
    static let amber = Color.dynamic(light: NSColor(hex: 0x9A5B00), dark: NSColor(hex: 0xFFC24A))
    static let coral = Color.dynamic(light: NSColor(hex: 0xD3352E), dark: NSColor(hex: 0xFF847D))
    static let mint = Color.dynamic(light: NSColor(hex: 0x0B8A63), dark: NSColor(hex: 0x5BE3B5))
    static let iris = Color.dynamic(light: NSColor(hex: 0x5844D8), dark: NSColor(hex: 0xA899FF))
    static let accent = Color.dynamic(light: NSColor(hex: 0x7243E6), dark: NSColor(hex: 0xBFA2FF))
    static let pink = Color.dynamic(light: NSColor(hex: 0xD2337A), dark: NSColor(hex: 0xFF8DBE))
    static let sky = Color.dynamic(light: NSColor(hex: 0x1D74D8), dark: NSColor(hex: 0x7DBDFF))
    static let lime = Color.dynamic(light: NSColor(hex: 0x4A8A0C), dark: NSColor(hex: 0xA2E35A))
    static let teal = Color.dynamic(light: NSColor(hex: 0x0B8792), dark: NSColor(hex: 0x5ADAE3))
    static let grape = Color.dynamic(light: NSColor(hex: 0x8A2FC4), dark: NSColor(hex: 0xD9A2FF))
    static let tangerine = Color.dynamic(light: NSColor(hex: 0xB4501A), dark: NSColor(hex: 0xFFA36E))
    static let ocean = Color.dynamic(light: NSColor(hex: 0x1D4FC4), dark: NSColor(hex: 0x8AB0FF))
    static let emerald = Color.dynamic(light: NSColor(hex: 0x14803F), dark: NSColor(hex: 0x6BE39C))
    static let gold = Color.dynamic(light: NSColor(hex: 0x8A6A00), dark: NSColor(hex: 0xF5CF4A))
    static let plum = Color.dynamic(light: NSColor(hex: 0x8E2E76), dark: NSColor(hex: 0xF09AD8))
}

enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var snappy: Animation { .easeOut(duration: reduced ? 0.1 : 0.18) }
    static var bouncy: Animation { snappy }
    static var zoom: Animation { .easeOut(duration: reduced ? 0.12 : 0.24) }
}

/// View state that lives as long as the view. `@State` is a macro in this SDK, which the Command Line Tools can't expand.
@MainActor final class Box<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

// MARK: - Surfaces

/// The card everything sits on: neutral, or washed in a color while its thing is on or needs a look.
struct CardSurface: View {
    var tint: Color?
    var radius: CGFloat = 18
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(Palette.card)
            .overlay { if let tint { shape.fill(tint.opacity(scheme == .dark ? 0.26 : 0.16)) } }
            .overlay { shape.strokeBorder(Palette.stroke, lineWidth: 0.5) }
    }
}

/// A quiet inset area inside a page.
struct Well<Content: View>: View {
    var title: String?
    var trailing: String?
    var padding: CGFloat
    var fill: Bool
    let content: Content

    init(_ title: String? = nil, trailing: String? = nil, padding: CGFloat = 16, fill: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.padding = padding
        self.fill = fill
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
            }
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(Palette.well).overlay { shape.strokeBorder(Palette.stroke, lineWidth: 0.5) }
        }
    }
}

// MARK: - Pieces

/// A symbol in a circle: white on a module's color, or plain on gray without one.
struct IconTile: View {
    let symbol: String
    var tint: Color?
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(tint == nil ? Color.primary : Color.white)
            .frame(width: size, height: size)
            .background(Circle().fill(tint ?? Palette.well2))
    }
}

/// Gremlin's paw in its holographic colors. `sticker` adds the white die-cut edge of the app icon.
struct HoloPaw: View {
    var size: CGFloat = 28
    var sticker = false

    var body: some View {
        ZStack {
            if sticker {
                Image(systemName: "pawprint.fill").font(.system(size: size)).foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .scaleEffect(1.18)
            }
            Image(systemName: "pawprint.fill").font(.system(size: size)).foregroundStyle(Palette.holo)
        }
    }
}

struct AppIconView: View {
    var size: CGFloat = 42

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: size, height: size)
    }
}

struct Keycap: View {
    let text: String
    var small = false
    /// On a vivid fill the caps go translucent white instead of paper.
    var onColor = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: small ? 5 : 7, style: .continuous)
        Text(text)
            .font(.system(size: small ? 11 : 13.5, weight: .medium))
            .foregroundStyle(onColor ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(minWidth: small ? 20 : 28, minHeight: small ? 20 : 28)
            .padding(.horizontal, small ? 4 : 6)
            .background {
                if onColor {
                    shape.fill(.white.opacity(0.22))
                } else {
                    shape.fill(Color.dynamic(light: .white, dark: NSColor(hex: 0x3A3A40)))
                        .shadow(color: .black.opacity(0.22), radius: 0, y: small ? 1 : 1.5)
                        .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                }
            }
            .overlay { shape.strokeBorder(onColor ? .white.opacity(0.3) : .primary.opacity(0.1), lineWidth: 0.5) }
    }
}

/// A shortcut like "⌃⌥⌘R" as one compact cap, the way menus show it.
struct ShortcutCap: View {
    let keys: String
    var onColor = false

    var body: some View {
        Text(keys)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(onColor ? AnyShapeStyle(.white.opacity(0.92)) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(onColor ? .white.opacity(0.2) : Color.primary.opacity(0.07)))
    }
}

struct Chip: View {
    let text: String
    var color: Color
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .bold)) }
            Text(text).font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundStyle(color.mixed(with: .black, 0.1))
        .padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill(color.opacity(0.15)))
    }
}

/// A capsule button: filled in a color, `soft` for a tinted fill, `neutral` for a quiet one.
struct CapsuleButton: ButtonStyle {
    var tint: Color = Palette.accent
    var soft = false
    var neutral = false
    var big = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: big ? 13.5 : 12.5, weight: .semibold))
            .foregroundStyle(neutral ? Color.primary : soft ? tint.mixed(with: .black, 0.08) : .white)
            .padding(.horizontal, big ? 16 : 12)
            .frame(height: big ? 32 : 26)
            .background(Capsule().fill(neutral ? Palette.well2 : soft ? tint.opacity(0.16) : tint))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A switch that doesn't go gray when the window isn't key, unlike the system one.
struct ToggleSwitch: View {
    let isOn: Bool
    var tint: Color = Palette.good
    var small = false
    var label = ""
    let action: () -> Void

    var body: some View {
        let w: CGFloat = small ? 28 : 36, h: CGFloat = small ? 17 : 21
        Button(action: action) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? tint : Color.primary.opacity(0.14))
                Circle().fill(.white).padding(2).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
            }
            .frame(width: w, height: h)
            .contentShape(Capsule())
            .animation(Motion.snappy, value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct ProgressRing: View {
    let progress: Double
    var tint: Color
    var size: CGFloat = 16
    var line: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.22), lineWidth: line)
            Circle().trim(from: 0, to: max(0.02, min(1, progress)))
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size - line, height: size - line)
        .frame(width: size, height: size)
        .animation(Motion.snappy, value: progress)
    }
}

/// A thin capsule progress bar.
struct ProgressBar: View {
    let progress: Double
    var tint: Color
    var track: Color = Color.primary.opacity(0.1)
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(tint).frame(width: max(height, g.size.width * min(1, max(0, progress))))
            }
        }
        .frame(height: height)
        .animation(Motion.snappy, value: progress)
    }
}

/// Bars that move while sound is coming in and lie flat through silence.
struct SoundBars: View {
    var live: Bool
    var color: Color = .white
    var count = 10
    var width: CGFloat = 4
    var height: CGFloat = 26

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 12, paused: !live)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: width * 0.6) {
                ForEach(0..<count, id: \.self) { i in
                    let level = live ? 0.25 + 0.75 * abs(sin(t * (2.1 + Double(i % 4) * 0.7) + Double(i) * 1.3)) : 0.12
                    Capsule().fill(color).frame(width: width, height: max(width, height * level))
                }
            }
            .frame(height: height)
        }
    }
}

struct LiveDot: View {
    var color: Color = Palette.coral
    var size: CGFloat = 7

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let phase = (sin(context.date.timeIntervalSinceReferenceDate * 3) + 1) / 2
            ZStack {
                Circle().fill(color.opacity(0.35)).frame(width: size * (1.4 + phase), height: size * (1.4 + phase)).opacity(1 - phase * 0.6)
                Circle().fill(color).frame(width: size, height: size)
            }
            .frame(width: size * 2.4, height: size * 2.4)
        }
    }
}

extension View {
    /// A slight change under the pointer.
    func hoverLift() -> some View { modifier(HoverLift()) }
}

private struct HoverLift: ViewModifier {
    @StateObject private var hovering = Box(false)
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .brightness(hovering.value ? (scheme == .dark ? 0.05 : -0.03) : 0)
            .onHover { hovering.value = $0 }
    }
}

/// A person's initial in a color picked from their name, so the same person keeps their color everywhere.
struct Avatar: View {
    let name: String
    var size: CGFloat = 24

    static func color(for name: String) -> Color {
        let colors = [Palette.iris, Palette.teal, Palette.amber, Palette.pink, Palette.mint, Palette.sky, Palette.grape, Palette.coral, Palette.lime]
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return colors[sum % colors.count]
    }

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Self.color(for: name)))
            .overlay(Circle().strokeBorder(Palette.page, lineWidth: 1.5))
    }
}
