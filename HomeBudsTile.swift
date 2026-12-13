import SwiftUI

/// The Pixel Buds across the full width of Home: where they are and their battery, and with them on this Mac,
/// every setting the buds take from a computer.
struct HomeBudsTile: View {
    enum Shape: Equatable {
        case hidden, compact, full
    }

    static func shape(name: String?, place: Buds.Place, ready: Bool) -> Shape {
        guard name != nil else { return .hidden }
        return place == .here && ready ? .full : .compact
    }

    static func height(_ shape: Shape) -> CGFloat {
        switch shape {
        case .hidden: 0
        case .compact: 58
        case .full: 340
        }
    }

    @ObservedObject var buds: Buds

    var body: some View {
        let full = Self.shape(name: buds.name, place: buds.place, ready: buds.settingsReady) == .full
        VStack(alignment: .leading, spacing: 0) {
            BudsHeader(buds: buds).frame(height: 34)
            if full {
                Group {
                    if let noise = buds.noise {
                        NoiseStrip(modes: buds.noiseModes, current: noise, enabled: buds.noiseSettable) { buds.setNoise($0) }
                    } else {
                        Color.clear
                    }
                }
                .frame(height: 26)
                .padding(.top, 10)
                BudsSwitches(buds: buds).frame(height: 114).padding(.top, 12)
                BudsEQ(buds: buds).frame(height: 46).padding(.top, 12)
                HStack(alignment: .top, spacing: 14) {
                    BudsBalance(buds: buds)
                    BudsHold(buds: buds)
                }
                .frame(height: 44)
                .padding(.top, 12)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardSurface(tint: buds.place == .here ? Palette.mint : nil))
    }
}

private struct BudsHeader: View {
    @ObservedObject var buds: Buds

    var body: some View {
        HStack(spacing: 9) {
            IconTile(symbol: "earbuds", tint: buds.place == .here ? Palette.mint : nil, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Pixel Buds").font(.system(size: 13, weight: .semibold))
                Text(buds.note ?? place).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if buds.place == .here, let battery = buds.battery {
                HStack(spacing: 10) {
                    level("L", battery.left)
                    level("R", battery.right)
                    level("Case", battery.case)
                }
            } else if buds.place != .here {
                Button("Bring here") { buds.take(manual: true) }
                    .buttonStyle(CapsuleButton(neutral: true))
                    .disabled({ if case .moving = buds.place { true } else { false } }())
            }
        }
    }

    private var place: String {
        switch buds.place {
        case .unknown: "Not found"
        case .here: buds.phoneCall ? "On this Mac · the phone is on a call" : "On this Mac"
        case .otherMac(let mac): "On \(mac)"
        case .away: "With the phone, or in their case"
        case .moving(let step): step
        }
    }

    private func level(_ name: String, _ level: BudsStream.Level?) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack(spacing: 2) {
                if level?.charging == true { Image(systemName: "bolt.fill").font(.system(size: 8, weight: .bold)) }
                Text(level.map { "\($0.percent)%" } ?? "–").font(.system(size: 13, weight: .semibold)).monospacedDigit()
            }
            Text(name).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
        }
        .foregroundStyle(level.map { $0.percent <= 15 && !$0.charging ? Palette.warn : Color.primary } ?? Color.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(level.map { "\($0.percent) percent\($0.charging ? ", charging" : "")" } ?? "unknown")")
    }
}

private struct NoiseStrip: View {
    let modes: [BudsStream.Noise]
    let current: BudsStream.Noise
    let enabled: Bool
    let choose: (BudsStream.Noise) -> Void

    private static let order: [BudsStream.Noise] = [.cancelling, .adaptive, .transparency, .off]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.order.filter(modes.contains), id: \.self) { mode in
                let on = mode == current
                Button { if !on { choose(mode) } } label: {
                    Text(Self.name(mode))
                        .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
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

    static func name(_ mode: BudsStream.Noise) -> String {
        switch mode {
        case .cancelling: "Noise cancelling"
        case .adaptive: "Adaptive"
        case .transparency: "Transparency"
        case .off: "Off"
        }
    }
}

private struct BudsSwitches: View {
    @ObservedObject var buds: Buds
    @EnvironmentObject private var model: MenuModel

    private static let items: [(Maestro.Switch, String, String)] = [
        (.conversationDetection, "Conversation detection", "Pauses audio and lets sound in when you start talking"),
        (.inEarDetection, "In-ear detection", "Pauses when a bud comes out"),
        (.touchControls, "Touch controls", "Taps and swipes on the buds"),
        (.multipoint, "Multipoint", "Two hosts at once; moving between the Macs needs it"),
        (.volumeEQ, "Volume EQ", "Keeps bass and treble full at low volume"),
        (.mono, "Mono audio", "The same sound in both buds"),
        (.loudSoundAlerts, "Loud sound alerts", "Warns when listening stays loud for long"),
    ]

    var body: some View {
        let follow = model.switches[AppSwitch.budsFollow] ?? false
        Grid(horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(0..<4, id: \.self) { row in
                GridRow {
                    ForEach(0..<2, id: \.self) { column in
                        let index = row * 2 + column
                        if index < Self.items.count {
                            let (which, title, detail) = Self.items[index]
                            item(title, detail: detail, on: buds.switches[which]) { buds.set(which, $0) }
                        } else {
                            item("Follow the Mac in use", detail: "When audio starts on a Mac, the buds move there", on: follow) { _ in
                                model.perform(.setSwitch(AppSwitch.budsFollow, !follow))
                            }
                        }
                    }
                }
                .frame(height: 24)
            }
        }
    }

    private func item(_ title: String, detail: String, on: Bool?, set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            if let on {
                ToggleSwitch(isOn: on, tint: Palette.mint, small: true, label: title) { set(!on) }
            } else {
                Text("–").foregroundStyle(.secondary).help("The buds didn't report this setting")
            }
        }
        .help(detail)
    }
}

private struct BudsEQ: View {
    @ObservedObject var buds: Buds
    @State private var draft: [Double]?

    private static let bands = ["Low bass", "Bass", "Mid", "Treble", "High treble"]

    var body: some View {
        let bands = draft ?? buds.eq ?? Array(repeating: 0, count: 5)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Equalizer").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("Flat") { buds.setEQ(Array(repeating: 0, count: 5)) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .disabled(buds.eq == nil || buds.eq?.allSatisfy { $0 == 0 } == true)
            }
            HStack(spacing: 8) {
                ForEach(0..<5, id: \.self) { band in
                    VStack(spacing: 0) {
                        Slider(value: Binding(get: { bands[band] }, set: { value in
                            var next = bands
                            next[band] = (value * 2).rounded() / 2
                            draft = next
                        }), in: -6...6) { editing in
                            if !editing, let draft {
                                buds.setEQ(draft)
                                self.draft = nil
                            }
                        }
                        .controlSize(.mini)
                        Text(Self.bands[band]).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .help("\(Self.bands[band]) \(bands[band] > 0 ? "+" : "")\(bands[band].formatted(.number.precision(.fractionLength(0...1)))) dB")
                }
            }
            .disabled(buds.eq == nil)
        }
    }
}

private struct BudsBalance: View {
    @ObservedObject var buds: Buds
    @State private var draft: Double?

    var body: some View {
        let value = draft ?? Double(buds.balance ?? 0)
        VStack(alignment: .leading, spacing: 4) {
            Text("Balance").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Text("L").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                Slider(value: Binding(get: { value }, set: { draft = $0.rounded() }), in: -100...100) { editing in
                    if !editing, let draft {
                        buds.setBalance(abs(draft) < 4 ? 0 : Int(draft))
                        self.draft = nil
                    }
                }
                .controlSize(.mini)
                Text("R").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            }
            .disabled(buds.balance == nil)
        }
        .frame(maxWidth: .infinity)
        .help("Near the middle snaps to centered")
    }
}

private struct BudsHold: View {
    @ObservedObject var buds: Buds

    private static let actions: [(Maestro.HoldAction, String)] = [(.noiseControl, "Noise control"), (.assistant, "Assistant")]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Touch and hold").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                side("L", buds.hold?.left) { action in
                    if let hold = buds.hold { buds.setHold(left: action, right: hold.right) }
                }
                side("R", buds.hold?.right) { action in
                    if let hold = buds.hold { buds.setHold(left: hold.left, right: action) }
                }
            }
            .disabled(buds.hold == nil)
        }
        .frame(maxWidth: .infinity)
    }

    private func side(_ name: String, _ current: Maestro.HoldAction?, choose: @escaping (Maestro.HoldAction) -> Void) -> some View {
        Menu {
            ForEach(Self.actions, id: \.0) { action, title in
                Button { choose(action) } label: {
                    if action == current { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            Text("\(name) · \(Self.actions.first { $0.0 == current }?.1 ?? "–")")
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(CapsuleButton(neutral: true))
        .fixedSize()
    }
}
