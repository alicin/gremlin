import SwiftUI

/// The Pixel Buds across the full width of Home: where they are, their battery, noise control and the settings
/// reached for most. The rest are on the Phone page.
struct HomeBudsTile: View {
    enum Shape: Equatable {
        case hidden, compact, away, full
    }

    static func shape(name: String?, place: Buds.Place, ready: Bool, battery: Bool) -> Shape {
        guard name != nil else { return .hidden }
        if place == .here { return ready ? .full : .compact }
        return battery ? .away : .compact
    }

    static func height(_ shape: Shape) -> CGFloat {
        switch shape {
        case .hidden: 0
        case .compact: 54
        case .away: 92
        case .full: 222
        }
    }

    @ObservedObject var buds: Buds
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        let shape = Self.shape(name: buds.name, place: buds.place, ready: buds.settingsReady, battery: buds.battery != nil)
        let full = shape == .full
        let follow = model.switches[AppSwitch.budsFollow] ?? false
        VStack(spacing: 10) {
            header
            if shape == .away, let battery = buds.battery {
                HStack(spacing: 8) {
                    BatteryLevels(battery: battery)
                    Spacer(minLength: 0)
                    if let at = buds.batteryAt {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(BudsText.age(at, now: context.date)).font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                }
                .frame(height: 30)
            }
            if full {
                NoiseModes(modes: buds.noiseModes.isEmpty ? BudsStream.Noise.allCases : buds.noiseModes, current: buds.noise,
                           enabled: buds.noise != nil && buds.noiseSettable) { buds.setNoise($0) }
                    .frame(height: 64)
                HStack(spacing: 8) {
                    PillToggle(symbol: "person.wave.2.fill", title: "Conversation", on: buds.switches[.conversationDetection]) {
                        buds.set(.conversationDetection, $0)
                    }
                    .help("Pauses audio and lets sound in when you start talking")
                    PillToggle(symbol: "arrow.left.arrow.right", title: "Follow the Mac", on: follow) { _ in
                        model.perform(.setSwitch(AppSwitch.budsFollow, !follow))
                    }
                    .help("When audio starts on a Mac, the buds move there")
                }
                .frame(height: 40)
                BalanceSlider(buds: buds).frame(height: 30)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(CardSurface(tint: buds.place == .here ? Palette.mint : nil))
    }

    private var header: some View {
        HStack(spacing: 9) {
            IconTile(symbol: "earbuds", tint: buds.place == .here ? Palette.mint : nil, size: 30)
            Button { navigator.go(.phone) } label: {
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Pixel Buds").font(.system(size: 13, weight: .semibold))
                        if buds.place != .here || buds.note != nil {
                            Text(buds.note ?? BudsText.place(buds)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("All Pixel Buds settings")
            Spacer(minLength: 6)
            if buds.place == .here, let battery = buds.battery {
                BatteryLevels(battery: battery)
            } else if buds.place != .here {
                Button("Bring here") { buds.take(manual: true) }
                    .buttonStyle(CapsuleButton(neutral: true))
                    .disabled({ if case .moving = buds.place { true } else { false } }())
            }
        }
        .frame(height: 30)
    }
}

@MainActor
enum BudsText {
    static func age(_ at: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(at) / 60)
        if minutes < 1 { return "Now" }
        if minutes < 60 { return "\(minutes) min ago" }
        return at.formatted(date: .omitted, time: .shortened)
    }

    static func place(_ buds: Buds) -> String {
        switch buds.place {
        case .unknown: "Not found"
        case .here: buds.phoneCall ? "On this Mac · the phone is on a call" : "On this Mac"
        case .otherMac(let mac): "On \(mac)"
        case .away: "With the phone, or in their case"
        case .moving(let step): step
        }
    }
}

struct BatteryLevels: View {
    let battery: (left: BudsStream.Level?, right: BudsStream.Level?, case: BudsStream.Level?)

    var body: some View {
        HStack(spacing: 9) {
            level("L", battery.left)
            level("R", battery.right)
            level("Case", battery.case)
        }
    }

    private func level(_ name: String, _ level: BudsStream.Level?) -> some View {
        HStack(spacing: 4) {
            Text(name).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).fixedSize()
            BudsBatteryGlyph(level: level)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(level.map { "\($0.percent) percent\($0.charging ? ", charging" : "")" } ?? "unknown")")
    }
}

/// A battery filled to its level, with the percentage written across it.
struct BudsBatteryGlyph: View {
    let level: BudsStream.Level?

    var body: some View {
        let fraction = Double(level?.percent ?? 0) / 100
        let low = level.map { $0.percent <= 15 && !$0.charging } ?? false
        let fill = level?.charging == true ? Palette.mint.opacity(0.6) : low ? Palette.warn.opacity(0.7) : Color.primary.opacity(0.2)
        HStack(spacing: 1.5) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5.5, style: .continuous).strokeBorder(Color.primary.opacity(0.3), lineWidth: 1)
                RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(fill)
                    .frame(width: max(level == nil ? 0 : 4, 34 * fraction))
                    .padding(2)
                HStack(spacing: 1) {
                    if level?.charging == true { Image(systemName: "bolt.fill").font(.system(size: 7.5, weight: .heavy)) }
                    Text(level.map { "\($0.percent)" } ?? "–").font(.system(size: 10.5, weight: .bold)).monospacedDigit()
                }
                .frame(maxWidth: .infinity)
            }
            .frame(width: 38, height: 18)
            RoundedRectangle(cornerRadius: 1, style: .continuous).fill(Color.primary.opacity(0.3)).frame(width: 2, height: 6)
        }
    }
}

/// The modes as Control Center style buttons: an icon that fills with color for the mode in use, and its name.
struct NoiseModes: View {
    let modes: [BudsStream.Noise]
    let current: BudsStream.Noise?
    let enabled: Bool
    let choose: (BudsStream.Noise) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach([BudsStream.Noise.cancelling, .adaptive, .transparency, .off].filter(modes.contains), id: \.self) { mode in
                let on = mode == current
                Button { if !on { choose(mode) } } label: {
                    VStack(spacing: 5) {
                        Image(systemName: Self.symbol(mode))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(on ? Palette.mint : Palette.well2))
                            .shadow(color: on ? Palette.mint.opacity(0.45) : .clear, radius: 4, y: 1)
                        Text(mode == .cancelling ? "ANC" : NoiseStrip.name(mode))
                            .font(.system(size: 11, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? Color.primary : Color.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.well2.opacity(on ? 1 : 0.55)))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .help(NoiseStrip.name(mode))
                .accessibilityLabel(NoiseStrip.name(mode))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .help(enabled ? "" : "Noise control changes with both buds in")
        .animation(Motion.snappy, value: current)
    }

    static func symbol(_ mode: BudsStream.Noise) -> String {
        switch mode {
        case .cancelling: "waveform.slash"
        case .adaptive: "sparkles"
        case .transparency: "ear.fill"
        case .off: "circle.slash"
        }
    }
}

/// The modes as segments, like Keep Awake's stops.
struct NoiseStrip: View {
    let modes: [BudsStream.Noise]
    let current: BudsStream.Noise
    let enabled: Bool
    var short = false
    let choose: (BudsStream.Noise) -> Void

    private static let order: [BudsStream.Noise] = [.cancelling, .adaptive, .transparency, .off]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.order.filter(modes.contains), id: \.self) { mode in
                let on = mode == current
                Button { if !on { choose(mode) } } label: {
                    Text(short ? Self.shortName(mode) : Self.name(mode))
                        .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if on {
                                Capsule().fill(Color.dynamic(light: .white, dark: NSColor(white: 1, alpha: 0.28)))
                                    .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Palette.well2))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .help(enabled ? "Noise control" : "Noise control changes with both buds in")
        .animation(Motion.snappy, value: current)
    }

    static func shortName(_ mode: BudsStream.Noise) -> String {
        switch mode {
        case .cancelling: "ANC"
        case .transparency: "Aware"
        default: name(mode)
        }
    }

    static func name(_ mode: BudsStream.Noise) -> String {
        switch mode {
        case .cancelling: "Noise cancelling"
        case .adaptive: "Adaptive"
        case .transparency: "Transparency"
        case .off: "Off"
        }
    }
}

/// A Control Center style toggle: a round icon that fills with color when on, and its name.
struct PillToggle: View {
    let symbol: String
    let title: String
    let on: Bool?
    let set: (Bool) -> Void

    var body: some View {
        Button { if let on { set(!on) } } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(on == true ? Color.white : Color.primary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(on == true ? Palette.mint : Palette.well2))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(on.map { $0 ? "On" : "Off" } ?? "–").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.well2))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(on == nil)
        .accessibilityLabel(title)
        .accessibilityValue(on.map { $0 ? "On" : "Off" } ?? "Unknown")
        .animation(Motion.snappy, value: on)
    }
}

/// A Control Center style slider: a thick capsule that fills up to the finger, with no knob. A centered one marks
/// its middle.
struct FillSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    var centered = false
    var vertical = false
    var step: Double = 1
    let commit: (Double) -> Void
    @State private var draft: Double?

    var body: some View {
        GeometryReader { g in
            let length = vertical ? g.size.height : g.size.width
            let shown = draft ?? value
            let fraction = (shown - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: vertical ? .bottom : .leading) {
                Capsule().fill(Palette.well2)
                Rectangle()
                    .fill(Color.dynamic(light: .white, dark: NSColor(white: 1, alpha: 0.85)))
                    .frame(width: vertical ? nil : length * fraction, height: vertical ? length * fraction : nil)
                if centered {
                    Circle().fill(Color.primary.opacity(0.3)).frame(width: 4, height: 4)
                        .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
                        .offset(x: vertical ? 0 : length / 2 - 2, y: vertical ? -length / 2 + 2 : 0)
                }
            }
            .clipShape(Capsule())
            .shadow(color: .black.opacity(draft == nil ? 0 : 0.12), radius: 3, y: 1)
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let position = vertical ? 1 - drag.location.y / length : drag.location.x / length
                let raw = range.lowerBound + min(1, max(0, position)) * (range.upperBound - range.lowerBound)
                draft = (raw / step).rounded() * step
            }.onEnded { _ in
                if let draft, draft != value { commit(draft) }
                draft = nil
            })
            .animation(draft == nil ? Motion.snappy : nil, value: shown)
        }
    }
}

private struct BalanceSlider: View {
    @ObservedObject var buds: Buds

    var body: some View {
        HStack(spacing: 9) {
            Text("L")
            FillSlider(value: Double(buds.balance ?? 0), range: -100...100, centered: true, step: 5) {
                buds.setBalance(Int($0))
            }
            Text("R")
        }
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(.secondary)
        .disabled(buds.balance == nil)
        .help("Balance between the buds")
        .accessibilityElement()
        .accessibilityLabel("Balance")
        .accessibilityValue((buds.balance ?? 0) == 0 ? "Centered" : "\(abs(buds.balance ?? 0)) toward \((buds.balance ?? 0) < 0 ? "left" : "right")")
    }
}

/// Everything else the buds take, for the Phone page.
struct BudsSettings: View {
    @ObservedObject var buds: Buds

    private static let switches: [(Maestro.Switch, String, String, String)] = [
        (.conversationDetection, "person.wave.2.fill", "Conversation detection", "Pauses audio and lets sound in when you talk"),
        (.inEarDetection, "ear", "In-ear detection", "Pauses when a bud comes out"),
        (.touchControls, "hand.tap.fill", "Touch controls", "Taps and swipes on the buds"),
        (.multipoint, "point.3.connected.trianglepath.dotted", "Multipoint", "Phone and Mac at once; moving between Macs needs it"),
        (.volumeEQ, "speaker.wave.2.fill", "Volume EQ", "Keeps bass and treble full at low volume"),
        (.mono, "circle.lefthalf.filled", "Mono audio", "The same sound in both buds"),
        (.loudSoundAlerts, "exclamationmark.triangle.fill", "Loud sound alerts", "Warns when listening stays loud for long"),
    ]

    private static let bands = ["Low bass", "Bass", "Mid", "Treble", "High"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 10) {
                ForEach(Self.switches, id: \.0) { which, symbol, title, detail in
                    DevicesParts.Row(symbol: symbol, tint: buds.switches[which] == true ? Palette.mint : Palette.slate,
                                     title: title, detail: detail) {
                        if let on = buds.switches[which] {
                            ToggleSwitch(isOn: on, tint: Palette.mint, label: title) { buds.set(which, !on) }
                        }
                    }
                }
            }
            section("Equalizer") {
                Button("Flat") { buds.setEQ(Array(repeating: 0, count: 5)) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .disabled(buds.eq?.allSatisfy { $0 == 0 } ?? true)
            } content: {
                let eq = buds.eq ?? Array(repeating: 0, count: 5)
                HStack(spacing: 10) {
                    ForEach(0..<5, id: \.self) { band in
                        VStack(spacing: 5) {
                            FillSlider(value: eq[band], range: -6...6, centered: true, vertical: true, step: 0.5) { value in
                                var next = eq
                                next[band] = value
                                buds.setEQ(next)
                            }
                            .accessibilityElement()
                            .accessibilityLabel(Self.bands[band])
                            .accessibilityValue("\(eq[band].formatted(.number.precision(.fractionLength(0...1)))) decibels")
                            Text(Self.bands[band]).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .help("\(Self.bands[band]) \(eq[band] > 0 ? "+" : "")\(eq[band].formatted(.number.precision(.fractionLength(0...1)))) dB")
                    }
                }
                .frame(height: 120)
                .disabled(buds.eq == nil)
            }
            section("Touch and hold") {
                EmptyView()
            } content: {
                HStack(spacing: 8) {
                    hold("Left", buds.hold?.left) { action in
                        if let hold = buds.hold { buds.setHold(left: action, right: hold.right) }
                    }
                    hold("Right", buds.hold?.right) { action in
                        if let hold = buds.hold { buds.setHold(left: hold.left, right: action) }
                    }
                }
                .disabled(buds.hold == nil)
            }
        }
    }

    private func section<Trailing: View, Content: View>(_ title: String, @ViewBuilder trailing: () -> Trailing,
                                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                trailing()
            }
            content()
        }
    }

    private static let actions: [(Maestro.HoldAction, String, String)] = [
        (.noiseControl, "Noise control", "waveform"), (.assistant, "Assistant", "sparkle"),
    ]

    private func hold(_ side: String, _ current: Maestro.HoldAction?, choose: @escaping (Maestro.HoldAction) -> Void) -> some View {
        Menu {
            ForEach(Self.actions, id: \.0) { action, title, _ in
                Button { choose(action) } label: {
                    if action == current { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(side).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Text(Self.actions.first { $0.0 == current }?.1 ?? "–").font(.system(size: 12, weight: .semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.well2))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}
