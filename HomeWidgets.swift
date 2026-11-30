import AppKit
import SwiftUI

// The live cards on Home, one per module, plus the pieces Home shares with the Tools and Keep Awake pages. Each card
// wears its module's color: vivid for the ones you reach for, paper for the ones you glance at. Its buttons act in
// place, and the arrow in its header opens the module's page.

// MARK: - Shared

enum ToolsCatalog {
    struct Tool: Identifiable {
        let id: String
        let title: String
        let keys: String
        let symbol: String
        let action: MenuModel.Action
        let hint: String
        let detail: String
    }

    static let all = [
        Tool(id: "grab", title: "Grab Text", keys: "⇧⌘1", symbol: "text.viewfinder", action: .grabText,
             hint: "Copy the text in any part of the screen",
             detail: "Drag over it, or press Space to pick a window. A QR code or barcode is copied as what it says."),
        Tool(id: "color", title: "Pick Color", keys: "⇧⌘2", symbol: "eyedropper", action: .pickColor,
             hint: "Copy a color as hex",
             detail: "Opens the system color loupe. The color you click goes to the clipboard as sRGB hex."),
        Tool(id: "paste", title: "Plain Paste", keys: "⌃⌥⌘V", symbol: "doc.on.clipboard", action: .plainPaste,
             hint: "Paste without formatting",
             detail: "Strips the fonts, colors and links from what's on the clipboard, then pastes it."),
        Tool(id: "focus", title: "Fix Focus", keys: "⌃⌥⌘F", symbol: "scope", action: .fixFocus,
             hint: "Give keystrokes back to the front window",
             detail: "For when the menu bar shows one app but typing goes nowhere, often after switching Spaces."),
    ]

    static let accessibilitySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
}

/// What Keep Awake says about itself, in the widget, the screen and the greeting.
@MainActor
enum KeepAwakeInfo {
    static var last: Int { MenuModel.awakeStops.count - 1 }

    static func value(_ stop: Int) -> String { MenuModel.awakeStops[min(max(stop, 0), last)] }

    /// "until 10:41 AM", for under the dial.
    static func caption(_ model: MenuModel) -> String {
        switch model.awakeStop {
        case 0: "sleeps as usual"
        case last...: "until you stop it"
        default: lowered(model.awakeText)
        }
    }

    static func others(_ model: MenuModel) -> String? {
        guard !model.awakeOthers.isEmpty else { return nil }
        let names = model.awakeOthers.count > 2 ? Array(model.awakeOthers.prefix(2)) + ["\(model.awakeOthers.count - 2) more"] : model.awakeOthers
        return ListFormatter.localizedString(byJoining: names)
    }

    nonisolated static func lowered(_ text: String) -> String { text.prefix(1).lowercased() + text.dropFirst() }
}

struct HomeSpinner: View {
    var tint: Color
    var size: CGFloat = 14
    var line: CGFloat = 2

    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            ZStack {
                Circle().stroke(tint.opacity(0.25), lineWidth: line)
                Circle().trim(from: 0, to: 0.28)
                    .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(turn * 360))
            }
            .frame(width: size - line, height: size - line)
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Keep Awake dial

/// The Keep Awake stops on a gauge, Off at the bottom left and ∞ at the bottom right. With `pick`, the knob drags.
struct KeepAwakeDial: View {
    let stop: Int
    let value: String
    let caption: String
    var onColor = false
    var labels = false
    var pick: ((Int) -> Void)?
    @StateObject private var dragging = Box<Double?>(nil)

    fileprivate static let start = 120.0
    fileprivate static let sweep = 300.0
    private var last: Int { KeepAwakeInfo.last }

    var body: some View {
        GeometryReader { g in
            let size = min(g.size.width, g.size.height)
            dial(size: size)
                .frame(width: size, height: size)
                .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .accessibilityElement()
        .accessibilityLabel("Keep Awake")
        .accessibilityValue("\(value), \(caption)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: pick?(min(stop + 1, last))
            case .decrement: pick?(max(stop - 1, 0))
            @unknown default: break
            }
        }
    }

    private func dial(size: CGFloat) -> some View {
        let line = max(8, size * 0.07)
        let radius = size / 2 - line / 2 - (labels ? 2 : 0)
        let fraction = dragging.value ?? Double(stop) / Double(last)
        let fill: AnyShapeStyle = onColor ? AnyShapeStyle(Color.white)
            : AnyShapeStyle(LinearGradient(colors: Module.keepAwake.fill, startPoint: .top, endPoint: .bottom))
        return ZStack {
            DialArc(fraction: 1, radius: radius)
                .stroke(onColor ? Color.white.opacity(0.24) : Palette.amber.opacity(0.17), style: StrokeStyle(lineWidth: line, lineCap: .round))
            DialArc(fraction: fraction, radius: radius)
                .stroke(fill, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .opacity(fraction > 0.001 ? 1 : 0)
            ForEach(0...last, id: \.self) { index in
                let reached = Double(index) / Double(last) <= fraction + 0.001
                Circle()
                    .fill(reached ? (onColor ? Palette.amber.opacity(0.7) : Color.white.opacity(0.8)) : (onColor ? Color.white.opacity(0.55) : Color.primary.opacity(0.22)))
                    .frame(width: line * 0.32, height: line * 0.32)
                    .offset(Self.point(Double(index) / Double(last), radius))
            }
            Circle()
                .fill(.white)
                .frame(width: line * 1.75, height: line * 1.75)
                .overlay { Circle().strokeBorder(onColor ? Color.clear : Palette.amber, lineWidth: max(2, line * 0.18)) }
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .offset(Self.point(fraction, radius))
            VStack(spacing: size * 0.005) {
                Text(value)
                    .font(.system(size: size * 0.25, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text(caption)
                    .font(.system(size: max(11, size * 0.07), weight: .semibold))
                    .foregroundStyle(onColor ? AnyShapeStyle(Color.white.opacity(0.88)) : AnyShapeStyle(.secondary))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: size * 0.62)
            }
            if labels { stopLabels(radius: radius - line - size * 0.075, font: min(14, max(11, size * 0.05))) }
            if pick != nil {
                RingShape(radius: radius, width: line * 2.6)
                    .fill(Color.white.opacity(0.001))
                    .gesture(drag(size: size))
            }
        }
        .animation(Motion.bouncy, value: stop)
    }

    private func stopLabels(radius: CGFloat, font: CGFloat) -> some View {
        ForEach(0...last, id: \.self) { index in
            Button { pick?(index) } label: {
                Text(KeepAwakeInfo.value(index))
                    .font(.system(size: font, weight: index == stop ? .bold : .semibold, design: .rounded))
                    .foregroundStyle(index == stop ? AnyShapeStyle(Ink.amber) : AnyShapeStyle(.secondary))
                    .fixedSize()
                    .frame(width: 44, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .offset(Self.point(Double(index) / Double(last), radius))
        }
    }

    private func drag(size: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                let dx = drag.location.x - size / 2, dy = drag.location.y - size / 2
                var angle = atan2(dy, dx) * 180 / .pi - Self.start
                while angle < 0 { angle += 360 }
                // The gap at the bottom snaps to whichever end is nearer.
                if angle > Self.sweep { angle = angle > Self.sweep + (360 - Self.sweep) / 2 ? 0 : Self.sweep }
                dragging.value = angle / Self.sweep
            }
            .onEnded { _ in
                guard let fraction = dragging.value else { return }
                let picked = Int((fraction * Double(last)).rounded())
                withAnimation(Motion.bouncy) {
                    dragging.value = nil
                    pick?(picked)
                }
            }
    }

    fileprivate static func point(_ fraction: Double, _ radius: CGFloat) -> CGSize {
        let angle = (start + sweep * fraction) * .pi / 180
        return CGSize(width: radius * cos(angle), height: radius * sin(angle))
    }
}

private struct DialArc: Shape {
    var fraction: Double
    let radius: CGFloat

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: radius, startAngle: .degrees(KeepAwakeDial.start),
                    endAngle: .degrees(KeepAwakeDial.start + KeepAwakeDial.sweep * max(0.0005, fraction)), clockwise: false)
        return path
    }
}

/// The band along the dial's track, so a drag starts only on the ring and the stop labels inside stay clickable.
private struct RingShape: Shape {
    let radius: CGFloat
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: radius, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
        return path.strokedPath(StrokeStyle(lineWidth: width))
    }
}

// MARK: - Tile

private enum Tile {
    static let padding: CGFloat = 11
    static let header: CGFloat = 20
    static let radius: CGFloat = 20
    /// A row in a card's list. Three of them fill a one-row card.
    static let line: CGFloat = 20
}

struct HomeTile<Trailing: View, Content: View>: View {
    let module: Module
    var title: String?
    var vivid: Bool
    let trailing: Trailing
    let content: Content

    init(_ module: Module, title: String? = nil, vivid: Bool = false, @ViewBuilder trailing: () -> Trailing,
         @ViewBuilder content: () -> Content) {
        self.module = module
        self.title = title
        self.vivid = vivid
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HomeTileHeader(module: module, title: title ?? module.title, vivid: vivid) { trailing }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(Tile.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(vivid ? Color.white : Color.primary)
        .background {
            if vivid {
                VividSurface(colors: module.fill, symbol: module.symbol, radius: Tile.radius)
            } else {
                PaperSurface(tint: module.tint, radius: Tile.radius)
            }
        }
    }
}

extension HomeTile where Trailing == EmptyView {
    init(_ module: Module, title: String? = nil, vivid: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(module, title: title, vivid: vivid, trailing: { EmptyView() }, content: content)
    }
}

private struct HomeTileHeader<Trailing: View>: View {
    let module: Module
    let title: String
    let vivid: Bool
    @ViewBuilder var trailing: Trailing
    @EnvironmentObject private var navigator: Navigator
    @StateObject private var hovering = Box(false)

    var body: some View {
        HStack(spacing: 5) {
            Button { navigator.go(module) } label: {
                HStack(spacing: 6) {
                    symbol
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            Spacer(minLength: 2)
            trailing
            Button { navigator.go(module) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(vivid ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
                    .frame(width: Tile.header, height: Tile.header)
                    .background(Circle().fill(vivid ? Color.white.opacity(hovering.value ? 0.36 : 0.22)
                                                    : Color.primary.opacity(hovering.value ? 0.14 : 0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .onHover { hovering.value = $0 }
            .help("Open \(module.title)")
            .accessibilityLabel("Open \(module.title)")
        }
        .frame(height: Tile.header)
    }

    @ViewBuilder private var symbol: some View {
        if vivid {
            Image(systemName: module.symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: Tile.header, height: Tile.header)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.24)))
        } else {
            IconTile(symbol: module.symbol, tint: module.tint, size: Tile.header)
        }
    }
}

private struct TileNote: View {
    let text: String
    var dot: Color?

    var body: some View {
        HStack(spacing: 4) {
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            Text(text).lineLimit(1)
        }
        .fixedSize()
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
    }
}

/// A row in a card's list: what it is on the left, its control on the right.
private struct TileRow<Lead: View, Trailing: View>: View {
    let title: String
    var dim = false
    @ViewBuilder var lead: Lead
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            lead.frame(width: 12)
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(dim ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 3)
            trailing
        }
        .frame(height: Tile.line)
    }
}

private struct StatusDot: View {
    let color: Color
    var glows = false

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7).shadow(color: glows ? color.opacity(0.6) : .clear, radius: 3)
    }
}

/// The last row of a list that doesn't fit, which opens the module's page.
private struct MoreRow: View {
    let count: Int
    let module: Module
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        Button { navigator.go(module) } label: {
            Text("\(count) more")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(module.ink)
                .frame(maxWidth: .infinity, minHeight: Tile.line, alignment: .leading)
                .padding(.leading, 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct StateChip: View {
    let text: String
    var symbol: String?
    var tint: Color
    var ink: Color
    var spinning = false
    var progress: Double?

    var body: some View {
        HStack(spacing: 4) {
            if let progress {
                ProgressRing(progress: progress, tint: ink, size: 11, line: 2)
            } else if spinning {
                HomeSpinner(tint: ink, size: 11, line: 2)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .bold))
            }
            Text(text).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Capsule().fill(tint.opacity(0.15)))
    }
}

private struct MiniChipStyle: ButtonStyle {
    let tint: Color
    let ink: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(ink)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.24 : 0.14)))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

/// A capsule across the card, for its one action.
private struct TileButtonStyle: ButtonStyle {
    var tint: Color
    /// Set for a tinted fill with text in this color, instead of a filled one.
    var ink: Color?
    var white = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .foregroundStyle(white ? tint : ink ?? .white)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background {
                if white { Capsule().fill(.white) }
                else if ink != nil { Capsule().fill(tint.opacity(0.16)) }
                else { Capsule().fill(tint.gradient) }
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

// MARK: - Record

struct HomeRecordWidget: View {
    @EnvironmentObject private var model: MenuModel

    var body: some View {
        HomeTile(.meetings, title: "Record", vivid: true) {
            note
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                headline
                RecordWave(recording: model.recording != nil, hearing: model.recording?.hearing ?? false)
                    .frame(height: 26)
                    .padding(.top, 6)
                Spacer(minLength: 6)
                controls
                footer
            }
        }
        .animation(Motion.bouncy, value: model.recording != nil)
        .animation(Motion.snappy, value: model.starting)
    }

    @ViewBuilder private var note: some View {
        if model.recording != nil {
            HStack(spacing: 2) {
                LiveDot(color: .white, size: 6)
                Text("Recording").font(.system(size: 11, weight: .semibold))
            }
        } else {
            let offers = model.switches[AppSwitch.offerToRecordCalls] ?? false
            Button { model.perform(.setSwitch(AppSwitch.offerToRecordCalls, !offers)) } label: {
                HStack(spacing: 5) {
                    Circle().fill(.white.opacity(offers ? 0.95 : 0.4)).frame(width: 6, height: 6)
                    Text(offers ? "Offers on calls" : "Call offers off").lineLimit(1)
                }
                .fixedSize()
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .frame(height: Tile.header)
                .background(Capsule().fill(.white.opacity(0.18)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .help(offers ? "Gremlin offers to record when a call starts. Click to turn that off." : "Click to have Gremlin offer to record when a call starts.")
            .accessibilityLabel("Offer to record calls")
            .accessibilityValue(offers ? "On" : "Off")
        }
    }

    @ViewBuilder private var headline: some View {
        if let recording = model.recording {
            VStack(alignment: .leading, spacing: -2) {
                TimelineView(.periodic(from: recording.started, by: 1)) { _ in
                    Text(Meetings.elapsed(since: recording.started))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                HStack(spacing: 0) {
                    RecordingScreenMenu(model: model, fallback: recording.audioOnly ? "Audio only" : "Screen and audio")
                    Text(recording.hearing ? " · hearing sound" : " · no sound yet").lineLimit(1)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
        } else {
            Text("Ready when\nthe call is")
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .lineSpacing(-2)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
        }
    }

    @ViewBuilder private var controls: some View {
        if model.recording != nil {
            Button { model.perform(.stopRecording) } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Palette.coral).frame(width: 11, height: 11)
                    Text("Stop recording").font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    Spacer(minLength: 4)
                    RecordKeys(keys: "⌃⌥⌘R", solid: true)
                }
                .foregroundStyle(Palette.coral)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.white))
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            }
            .buttonStyle(PressStyle())
            .help("Stop recording  ⌃⌥⌘R")
            .transition(.scale(scale: 0.94).combined(with: .opacity))
        } else if model.starting {
            HStack(spacing: 9) {
                HomeSpinner(tint: .white, size: 16, line: 2.5)
                Text("Starting…").font(.system(size: 13.5, weight: .semibold, design: .rounded))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.white.opacity(0.2)))
        } else {
            HStack(spacing: 8) {
                RecordButton(title: "Screen", symbol: "record.circle.fill", keys: "⌃⌥⌘R", solid: true) {
                    model.perform(.record(audioOnly: false))
                }
                .help("Record the screen under the pointer, all sound and your mic")
                RecordButton(title: "Audio", symbol: "waveform", keys: "⌃⌥⌘A", solid: false) {
                    model.perform(.record(audioOnly: true))
                }
                .help("Record just the two sides of the call")
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if let progress = model.notesProgress {
            divider
            NotesProgressRow(progress: progress) { model.perform(.open(progress.folder)) }
        } else if model.recording == nil {
            divider
            Text("Screen takes the screen under the pointer, all sound and your mic. Audio keeps just the call.")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.22)).frame(height: 1).padding(.vertical, 8)
    }
}

private struct RecordButton: View {
    let title: String
    let symbol: String
    let keys: String
    let solid: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .bold))
                Text(title).font(.system(size: 13.5, weight: .semibold, design: .rounded)).lineLimit(1)
                Spacer(minLength: 2)
                RecordKeys(keys: keys, solid: solid)
            }
            .foregroundStyle(solid ? Palette.coral : .white)
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(solid ? Color.white : Color.white.opacity(0.2)))
            .shadow(color: .black.opacity(solid ? 0.12 : 0), radius: 4, y: 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct RecordKeys: View {
    let keys: String
    let solid: Bool

    var body: some View {
        Text(keys)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(height: 19)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(solid ? Palette.coral.opacity(0.13) : .white.opacity(0.2)))
    }
}

/// Sound bars across the Record card: a still wave while idle, live while a recording hears something.
private struct RecordWave: View {
    let recording: Bool
    let hearing: Bool

    var body: some View {
        GeometryReader { g in
            let count = max(12, Int(g.size.width / 9))
            if recording {
                TimelineView(.animation(minimumInterval: 1 / 24, paused: !hearing)) { context in
                    bars(count: count, height: g.size.height, time: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                bars(count: count, height: g.size.height, time: nil)
            }
        }
    }

    private func bars(count: Int, height: CGFloat, time: Double?) -> some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                let i = Double(index)
                let level: Double = if let time {
                    hearing ? 0.18 + 0.82 * abs(sin(time * 3.1 + i * 0.52) * cos(time * 1.7 + i * 0.23)) : 0.12
                } else {
                    0.22 + 0.6 * abs(sin(i * 0.52 + 0.8) * cos(i * 0.23 + 0.3))
                }
                Capsule()
                    .fill(.white.opacity(time == nil ? 0.72 : 1))
                    .frame(maxWidth: .infinity)
                    .frame(height: max(4, height * level))
            }
        }
        .frame(maxHeight: .infinity)
        .animation(.easeOut(duration: 0.3), value: hearing)
    }
}

/// The transcript or compression that's under way, with its percentage when it has one.
private struct NotesProgressRow: View {
    let progress: MeetingNotes.Progress
    let open: () -> Void

    private var percent: Int? { Recordings.percent(in: progress.detail) }

    private var symbol: String {
        switch progress.title.split(separator: " ").first.map(String.init) ?? "" {
        case "Compressing": "arrow.down.right.and.arrow.up.left"
        case "Transcribing": "text.bubble.fill"
        case "Summarizing": "sparkles"
        case "Downloading": "arrow.down.circle.fill"
        default: "gearshape.fill"
        }
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 10, weight: .bold)).frame(width: 14)
                    Text(progress.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let percent {
                        Text("\(percent)%").font(.system(size: 11.5, weight: .bold, design: .rounded)).monospacedDigit()
                    } else {
                        HomeSpinner(tint: .white, size: 12, line: 2)
                    }
                }
                if let percent {
                    ProgressBar(progress: Double(percent) / 100, tint: .white, track: .white.opacity(0.22), height: 4)
                } else {
                    Text(progress.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show in Finder")
    }
}

// MARK: - Keep Awake

struct HomeAwakeWidget: View {
    @EnvironmentObject private var model: MenuModel

    var body: some View {
        HomeTile(.keepAwake, vivid: true) {
            VStack(spacing: 0) {
                KeepAwakeDial(stop: model.awakeStop, value: KeepAwakeInfo.value(model.awakeStop), caption: KeepAwakeInfo.caption(model),
                              onColor: true) { model.perform(.keepAwake($0)) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                stops.padding(.top, 5)
                Text(footnote)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.9)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
            }
        }
    }

    private var footnote: String {
        if let others = KeepAwakeInfo.others(model) { return "\(others) \(model.awakeOthers.count == 1 ? "is" : "are") keeping it awake too" }
        return model.awakeStop == 0 ? "Pick how long to stay awake" : "The display stays on too"
    }

    private var stops: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
            ForEach(MenuModel.awakeStops.indices, id: \.self) { index in
                let on = index == model.awakeStop
                Button { withAnimation(Motion.bouncy) { model.perform(.keepAwake(index)) } } label: {
                    Text(MenuModel.awakeStops[index])
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundStyle(on ? Color(hex: 0xD9660A) : .white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                        .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.2)))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(index == 0 ? "Off" : index == KeepAwakeInfo.last ? "Until you stop it" : MenuModel.awakeStops[index])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

// MARK: - Displays

struct HomeDisplaysWidget: View {
    @EnvironmentObject private var displays: Displays

    private var fitting: [DisplayLayout] { displays.config.layouts.filter(displays.fits) }

    private var status: (label: String, name: String, tone: Color?) {
        if let layout = displays.layout(displays.applying) { return ("Arranging as", layout.title, nil) }
        if let layout = fitting.first(where: { displays.notes[$0.id] != nil }) { return ("Didn't fully apply", layout.title, Palette.warn) }
        if let current = displays.current { return ("Arranged as", current.title, nil) }
        let count = displays.live.filter { $0.mirrors == nil }.count
        return (count == 1 ? "1 display" : "\(count) displays", "Not saved", nil)
    }

    var body: some View {
        HomeTile(.displays) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    if displays.applying != nil {
                        HomeSpinner(tint: Ink.iris, size: 10, line: 1.5)
                    } else if let tone = status.tone {
                        Circle().fill(tone).frame(width: 6, height: 6)
                    }
                    Text(status.label).lineLimit(1)
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                Text(status.name)
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                HStack(alignment: .bottom, spacing: 4) {
                    actions.layoutPriority(1)
                    Spacer(minLength: 0)
                    DisplayMiniMap(screens: displays.live).frame(width: 36, height: 24)
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        let others = fitting.filter { $0.id != displays.current?.id }
        if !others.isEmpty {
            HStack(spacing: 5) {
                ForEach(others.prefix(2)) { layout in
                    Button { displays.apply(layout) } label: {
                        Text(layout.title).lineLimit(1)
                    }
                    .buttonStyle(MiniChipStyle(tint: Palette.iris, ink: Ink.iris))
                    .disabled(displays.applying != nil)
                    .help("Arrange your displays as \(layout.title)")
                }
            }
        } else if displays.current == nil {
            Button { displays.saveCurrent() } label: {
                Label("Save this layout", systemImage: "plus").lineLimit(1)
            }
            .buttonStyle(MiniChipStyle(tint: Palette.iris, ink: Ink.iris))
            .help("Remember how your displays are arranged now")
        } else {
            Text(displays.current?.automatic == true ? "Comes back on its own" : "A saved layout")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(height: 22)
        }
    }
}

/// The connected displays, laid out as macOS arranges them, with the menu bar on the main one.
private struct DisplayMiniMap: View {
    let screens: [LiveDisplay]

    var body: some View {
        GeometryReader { g in
            let list = screens.filter { $0.mirrors == nil }
            let bounds = list.reduce(CGRect.null) { $0.union($1.frame) }
            if !list.isEmpty, bounds.width > 0, bounds.height > 0 {
                let gap: CGFloat = 2
                let scale = min(g.size.width / bounds.width, g.size.height / bounds.height)
                let ox = (g.size.width - bounds.width * scale) / 2, oy = (g.size.height - bounds.height * scale) / 2
                ZStack(alignment: .topLeading) {
                    ForEach(Array(list.enumerated()), id: \.offset) { _, screen in
                        let rect = CGRect(x: ox + (screen.frame.minX - bounds.minX) * scale, y: oy + (screen.frame.minY - bounds.minY) * scale,
                                          width: screen.frame.width * scale, height: screen.frame.height * scale).insetBy(dx: gap / 2, dy: gap / 2)
                        ScreenTile(main: screen.frame.origin == .zero, builtIn: screen.display.builtIn, size: rect.size)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ScreenTile: View {
    let main: Bool
    let builtIn: Bool
    let size: CGSize

    var body: some View {
        let r = max(2.5, min(size.width, size.height) * 0.08)
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)
        ZStack(alignment: .top) {
            shape.fill(LinearGradient(colors: main ? [Palette.iris.mixed(with: .white, 0.25), Palette.iris]
                                                   : [Palette.iris.opacity(0.42), Palette.iris.opacity(0.28)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            if main { Rectangle().fill(.white.opacity(0.55)).frame(height: max(2, size.height * 0.08)) }
            if builtIn {
                Capsule().fill(Color.black.opacity(0.5)).frame(width: size.width * 0.16, height: max(1.5, size.height * 0.06))
                    .padding(.top, main ? max(2, size.height * 0.08) : 0)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(main ? 0.45 : 0.25), lineWidth: 0.75) }
        .shadow(color: Palette.iris.opacity(main ? 0.35 : 0), radius: 4, y: 2)
    }
}

// MARK: - Drives

struct HomeDrivesWidget: View {
    @EnvironmentObject private var drives: Drives
    @EnvironmentObject private var navigator: Navigator

    private var all: [Drive] { drives.config.drives }

    var body: some View {
        HomeTile(.drives) {
            if !all.isEmpty {
                let mounted = all.filter { drives.status(of: $0).phase == .mounted }.count
                TileNote(text: "\(mounted) of \(all.count)")
            }
        } content: {
            if all.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Mount a server's folder in Finder, over SSH")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { navigator.go(.drives) } label: { Label("Add a drive", systemImage: "plus") }
                        .buttonStyle(MiniChipStyle(tint: Palette.lime, ink: Ink.lime))
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(all.prefix(all.count > 3 ? 2 : 3)) { DriveRow(drive: $0) }
                    if all.count > 3 { MoreRow(count: all.count - 2, module: .drives) }
                }
            }
        }
    }
}

private struct DriveRow: View {
    let drive: Drive
    @EnvironmentObject private var drives: Drives

    var body: some View {
        let status = drives.status(of: drive)
        let mounted = status.phase == .mounted
        let busy = status.phase == .connecting || status.phase == .ejecting
        let trouble = status.problem != nil || status.offline
        TileRow(title: drive.title) {
            if busy {
                HomeSpinner(tint: Ink.lime, size: 11, line: 1.75)
            } else {
                StatusDot(color: trouble ? Palette.warn : mounted ? Palette.good : Color.secondary.opacity(0.5), glows: mounted || trouble)
            }
        } trailing: {
            if mounted {
                iconButton("folder.fill", help: "Open in Finder") { drives.reveal(drive) }
                iconButton("eject.fill", help: "Eject") { drives.eject(drive) }
            } else if !busy {
                Button(trouble ? "Retry" : "Mount") { drives.mount(drive, reveal: true) }
                    .buttonStyle(MiniChipStyle(tint: trouble ? Palette.warn : Palette.lime, ink: trouble ? Ink.amber : Ink.lime))
                    .scaleEffect(0.9, anchor: .trailing)
                    .help(status.problem ?? "Mount \(drive.place) and open it in Finder")
            }
        }
        .help(status.problem ?? "")
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(Ink.lime)
                .frame(width: Tile.line, height: Tile.line)
                .background(Circle().fill(Palette.lime.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .help(help)
        .accessibilityLabel("\(help) \(drive.title)")
    }
}

// MARK: - Tools

struct HomeToolsWidget: View {
    @EnvironmentObject private var model: MenuModel
    @StateObject private var lit = Box<String?>(nil)

    var body: some View {
        HomeTile(.tools, vivid: true) {
            TileNote(text: "Shortcuts work anywhere")
        } content: {
            HStack(spacing: 6) {
                ForEach(ToolsCatalog.all) { tool in
                    button(tool)
                }
            }
        }
    }

    private func button(_ tool: ToolsCatalog.Tool) -> some View {
        let on = lit.value == tool.id
        return Button {
            model.perform(tool.action)
            withAnimation(Motion.bouncy) { lit.value = tool.id }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if lit.value == tool.id { withAnimation(Motion.snappy) { lit.value = nil } }
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: on ? "checkmark" : tool.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(height: 18)
                    .contentTransition(.symbolEffect(.replace))
                Spacer(minLength: 0)
                Text(tool.title).font(.system(size: 11.5, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.8)
                Text(tool.keys).font(.system(size: 9.5, weight: .semibold, design: .rounded)).opacity(0.78).lineLimit(1)
            }
            .foregroundStyle(on ? Palette.sky : .white)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? Color.white : Color.white.opacity(0.2)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("\(tool.hint)  \(tool.keys)")
    }
}

// MARK: - Universal Control

struct HomeUniversalControlWidget: View {
    @EnvironmentObject private var model: MenuModel

    private var paired: Bool {
        if case .paired = model.pairing { return true }
        return false
    }

    var body: some View {
        let watcher = model.watcher
        HomeTile(.universalControl) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    StatusDot(color: watcher.isOn ? watcher.tone.color : Color.secondary.opacity(0.5))
                    Text(watcher.isOn ? watcher.status : "Watcher is off")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 3)
                    ToggleSwitch(isOn: watcher.isOn, tint: Palette.grape, small: true, label: "Universal Control Watcher") {
                        model.perform(.setSwitch(AppSwitch.universalControlWatcher, !watcher.isOn))
                    }
                }
                .frame(height: Tile.line)
                .help(watcher.isOn ? watcher.detail : "Turn the watcher on to reset Universal Control by itself when a device gives up")
                if !watcher.lastReset.isEmpty {
                    Text(watcher.lastReset)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(watcher.lastReset)
                }
                Spacer(minLength: 4)
                Button(paired ? "Reset here" : "Reset now") { model.perform(.resetUniversalControl(.local)) }
                    .buttonStyle(TileButtonStyle(tint: Palette.grape, ink: Ink.grape))
                    .help(paired ? "Resets Universal Control on this Mac. Its page can reset the other Mac too." : "Turns Universal Control off and on")
            }
        }
    }
}

// MARK: - VPN

struct HomeVPNWidget: View {
    @EnvironmentObject private var vpn: VPN

    var body: some View {
        let on = vpn.others.filter { $0.state == .on }.count + (vpn.tailscaleOn ? 1 : 0)
        let all = vpn.tunnels
        HomeTile(.vpn) {
            if !all.isEmpty { TileNote(text: on == 0 ? "All off" : "\(on) on", dot: on == 0 ? nil : Palette.good) }
        } content: {
            if all.isEmpty {
                Text("Tailscale and WireGuard tunnels show up here once they're set up")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(all.prefix(all.count > 3 ? 2 : 3)) { HomeTunnelRow(tunnel: $0) }
                    if all.count > 3 { MoreRow(count: all.count - 2, module: .vpn) }
                }
            }
        }
    }
}

private struct HomeTunnelRow: View {
    let tunnel: VPNTunnel
    @EnvironmentObject private var vpn: VPN

    var body: some View {
        let tailscale = tunnel.app == .tailscale
        let on = tailscale ? vpn.tailscaleOn : tunnel.state == .on
        let busy = tailscale ? vpn.tailscaleBusy : tunnel.busy
        TileRow(title: tunnel.name) {
            if busy {
                HomeSpinner(tint: Ink.ocean, size: 11, line: 1.75)
            } else {
                StatusDot(color: on ? Palette.good : Color.secondary.opacity(0.5), glows: on)
            }
        } trailing: {
            ToggleSwitch(isOn: on, tint: Palette.ocean, small: true, label: tunnel.name) { vpn.toggle(tunnel) }
                .disabled(busy)
        }
        .help(tailscale ? "Tailscale" : tunnel.text)
    }
}

// MARK: - Meetings

struct HomeMeetingsWidget: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var recordings: Recordings

    /// The newest two, keeping the one being worked on in view.
    private var shown: [Recordings.Item] {
        var items = Array(recordings.items.prefix(2))
        if let folder = model.notesProgress?.folder.path, !items.contains(where: { $0.folder.path == folder }),
           let busy = recordings.items.first(where: { $0.folder.path == folder }) {
            items = Array(items.prefix(1)) + [busy]
        }
        return items
    }

    var body: some View {
        HomeTile(.meetings) {
            Button { model.perform(.showRecordings) } label: {
                Image(systemName: "folder")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Tile.header, height: Tile.header)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .help("Show the recordings in Finder")
            .accessibilityLabel("Show the recordings in Finder")
        } content: {
            if shown.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("No meetings yet").font(.system(size: 13.5, weight: .bold, design: .rounded))
                    Text("Record a call and its transcript and summary land here.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 4) {
                    ForEach(shown) { item in
                        MeetingRow(item: item, progress: model.notesProgress?.folder.path == item.folder.path ? model.notesProgress : nil)
                    }
                }
            }
        }
    }
}

private struct MeetingRow: View {
    let item: Recordings.Item
    let progress: MeetingNotes.Progress?
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        Button { navigator.go(.meetings) } label: {
            HStack(spacing: 8) {
                IconTile(symbol: item.audioOnly ? "waveform" : "video.fill", tint: Palette.coral, size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(meta).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                chip.fixedSize().layoutPriority(1)
            }
            .frame(height: 29)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private var meta: String {
        var parts = [Self.when(item.date)]
        if let minutes = item.minutes { parts.append(minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min") }
        if !item.people.isEmpty { parts.append(item.people.count == 1 ? "1 person" : "\(item.people.count) people") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private var chip: some View {
        if let progress {
            let verb = progress.title.split(separator: " ").first.map(String.init) ?? "Working"
            let percent = Recordings.percent(in: progress.detail)
            StateChip(text: percent.map { "\(verb) \($0)%" } ?? verb, tint: Palette.coral, ink: Ink.coral,
                      spinning: percent == nil, progress: percent.map { Double($0) / 100 })
        } else if item.actionItems > 0 {
            StateChip(text: item.actionItems == 1 ? "1 action item" : "\(item.actionItems) action items", symbol: "checkmark.circle.fill",
                      tint: Palette.mint, ink: Ink.mint)
        } else if item.transcribed {
            StateChip(text: "Transcript", symbol: "text.alignleft", tint: Palette.mint, ink: Ink.mint)
        } else {
            StateChip(text: "No transcript", symbol: "minus.circle", tint: Color.secondary, ink: .secondary)
        }
    }

    static func when(_ date: Date?) -> String {
        guard let date else { return "" }
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today, \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday, \(time)" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day ?? 99
        if days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)) + ", " + time }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

// MARK: - Links

struct HomeLinksWidget: View {
    @EnvironmentObject private var links: Links
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        HomeTile(.links, vivid: true) {
            if links.isDefault { counts } else { setup }
        }
    }

    private var counts: some View {
        let today = links.recent.filter { Calendar.current.isDateInToday($0.date) }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(today)")
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .contentTransition(.numericText())
                Text(today == 1 ? "link today" : "links today")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
            }
            .padding(.top, -5)
            Spacer(minLength: 0)
            switcher
        }
    }

    /// The default target in one click.
    private var switcher: some View {
        let targets = links.shownTargets.filter { links.icon(of: $0) != nil }.prefix(4)
        return HStack(spacing: 2) {
            Text("Opens in").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).padding(.trailing, 2)
            ForEach(Array(targets)) { target in
                let current = target == links.primary
                Button { links.config.primary = target } label: {
                    if let icon = links.icon(of: target) {
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18)
                            .padding(2)
                            .background(Circle().fill(.white.opacity(current ? 0.95 : 0)))
                            .opacity(current ? 1 : 0.85)
                    }
                }
                .buttonStyle(PressStyle())
                .help("Open links in \(links.title(of: target))")
                .accessibilityLabel("Open links in \(links.title(of: target))")
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Every link in the right browser, profile or app")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Set up Links") { navigator.go(.links) }
                .buttonStyle(TileButtonStyle(tint: Color(hex: 0xD6336F), white: true))
        }
    }
}

// MARK: - Cables

struct HomeCablesWidget: View {
    @EnvironmentObject private var cables: Cables
    @EnvironmentObject private var navigator: Navigator

    private var watts: String? {
        guard let port = cables.chargingPort else { return nil }
        return cables.charging.inputMilliwatts.map(Units.watts) ?? port.contract?.winning.map { Units.watts($0.milliwatts) }
    }

    var body: some View {
        let stories = CablesScreen.stories(cables)
        let plugged = stories.filter { $0.connected && $0.charges } + stories.filter { $0.connected && !$0.charges }
        HomeTile(.cables) {
            if let watts {
                HStack(spacing: 2) {
                    Image(systemName: "bolt.fill").font(.system(size: 9, weight: .bold))
                    Text(watts).font(.system(size: 11, weight: .bold, design: .rounded)).contentTransition(.numericText())
                }
                .foregroundStyle(Ink.emerald)
                .fixedSize()
                .help("Charging at \(watts)")
            }
        } content: {
            if plugged.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nothing plugged in").font(.system(size: 13.5, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.85)
                    Text(stories.isEmpty ? "No ports to read on this Mac" : "Plug something in to see what its cable can do")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                let roomy = plugged.count <= 2
                VStack(alignment: .leading, spacing: roomy ? 4 : 1) {
                    ForEach(plugged.prefix(3), id: \.port.id) { row($0, roomy: roomy) }
                }
            }
        }
    }

    private func row(_ story: PortStory, roomy: Bool) -> some View {
        let held = story.insights.first { $0.tone == .warn }
        return Button {
            cables.selected = story.port.id
            navigator.go(.cables)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: story.symbol)
                    .font(.system(size: roomy ? 11 : 10.5, weight: .semibold))
                    .foregroundStyle(Ink.emerald)
                    .frame(width: roomy ? 24 : 12, height: roomy ? 24 : 12)
                    .background { if roomy { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.emerald.opacity(0.14)) } }
                VStack(alignment: .leading, spacing: 0) {
                    Text(story.name).font(.system(size: 12, weight: .semibold, design: .rounded)).lineLimit(1)
                    if roomy {
                        Text(story.lines.first ?? story.role).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                if held != nil {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundStyle(Palette.warn)
                }
            }
            .frame(height: roomy ? 29 : Tile.line)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(held?.title ?? "Everything about \(story.name)")
    }
}

// MARK: - iPad

struct HomeIPadWidget: View {
    let ipad: MenuModel.IPad
    @EnvironmentObject private var model: MenuModel

    private var status: (color: Color, text: String) {
        switch ipad.state {
        case .nearby: (Palette.good, "Nearby")
        case .connecting: (Palette.busy, "Connecting…")
        case .disconnecting: (Palette.busy, "Disconnecting…")
        case .connected: (Palette.busy, "A display now")
        case .away: (Color.secondary.opacity(0.6),
                     ipad.seen.map { "Seen \($0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))" } ?? "Not nearby")
        }
    }

    var body: some View {
        HomeTile(.ipad) {
            ShortcutCap(keys: "⌃⌥⌘S").fixedSize()
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: ipad.state == .connected ? "ipad.landscape.badge.play" : "ipad.landscape")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(LinearGradient(colors: Module.ipad.fill, startPoint: .top, endPoint: .bottom))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(ipad.name).font(.system(size: 13.5, weight: .bold, design: .rounded)).lineLimit(1)
                        HStack(spacing: 4) {
                            Circle().fill(status.color).frame(width: 6, height: 6)
                            Text(status.text).lineLimit(1)
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                button
            }
        }
    }

    @ViewBuilder private var button: some View {
        switch ipad.state {
        case .nearby:
            Button("Connect") { model.perform(.toggleSidecar) }.buttonStyle(TileButtonStyle(tint: Palette.teal))
        case .connected:
            Button("Disconnect") { model.perform(.toggleSidecar) }.buttonStyle(TileButtonStyle(tint: Palette.teal, ink: Ink.teal))
        case .connecting, .disconnecting:
            HStack(spacing: 6) {
                HomeSpinner(tint: Ink.teal, size: 12, line: 2)
                Text(ipad.state == .connecting ? "Connecting" : "Disconnecting")
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(Ink.teal)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(Capsule().fill(Palette.teal.opacity(0.16)))
        case .away:
            Text("Not nearby")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background(Capsule().fill(Palette.well2))
        }
    }
}

// MARK: - Scrolling

struct HomeScrollingWidget: View {
    @EnvironmentObject private var scrolling: ScrollDirection
    @EnvironmentObject private var model: MenuModel

    /// The ones in use first.
    private var devices: [ScrollDevice] {
        scrolling.devices.filter { scrolling.connected.contains($0.key) } + scrolling.devices.filter { !scrolling.connected.contains($0.key) }
    }

    var body: some View {
        let list = devices
        let room = scrolling.needsAccess ? 2 : 3
        HomeTile(.scrolling) {
            if !list.isEmpty { TileNote(text: "Natural") }
        } content: {
            if list.isEmpty {
                Text("Plug in a mouse or trackpad to give it its own scroll direction")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    if scrolling.needsAccess { access }
                    ForEach(list.prefix(list.count > room ? room - 1 : room)) { row($0) }
                    if list.count > room { MoreRow(count: list.count - room + 1, module: .scrolling) }
                }
            }
        }
    }

    private func row(_ device: ScrollDevice) -> some View {
        let natural = scrolling.isNatural(device)
        let connected = scrolling.connected.contains(device.key)
        return TileRow(title: device.title, dim: !connected) {
            Image(systemName: device.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(connected ? AnyShapeStyle(Ink.tangerine) : AnyShapeStyle(.tertiary))
        } trailing: {
            ToggleSwitch(isOn: natural, tint: Palette.tangerine, small: true, label: "Natural scrolling on \(device.title)") {
                scrolling.setNatural(!natural, for: device)
            }
        }
        .help(natural ? "\(device.title): the content follows your fingers" : "\(device.title): rolling down moves down the page")
    }

    private var access: some View {
        TileRow(title: "Needs Accessibility") {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Palette.warn)
        } trailing: {
            Button("Allow") { model.perform(.open(ToolsCatalog.accessibilitySettings)) }
                .buttonStyle(MiniChipStyle(tint: Palette.warn, ink: Ink.amber))
                .scaleEffect(0.9, anchor: .trailing)
        }
        .help("Flipping a device's scrolling needs Accessibility permission")
    }
}

// MARK: - Restart

struct HomeRestartWidget: View {
    @EnvironmentObject private var model: MenuModel

    var body: some View {
        HomeTile(.restart) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(0..<3, id: \.self) { row($0) }
            }
        }
    }

    private func row(_ index: Int) -> some View {
        let item = Restart.items[index]
        let done = model.restarted.contains(index)
        return Button { model.perform(.restart(index)) } label: {
            TileRow(title: item.title) {
                Image(systemName: item.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            } trailing: {
                Image(systemName: done ? "checkmark" : "arrow.clockwise")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(done ? AnyShapeStyle(Ink.mint) : AnyShapeStyle(.secondary))
                    .frame(width: Tile.line, height: Tile.line)
                    .background(Circle().fill(done ? Palette.mint.opacity(0.18) : Palette.well2))
                    .contentTransition(.symbolEffect(.replace))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("\(item.title): \(item.hint)")
        .accessibilityLabel("Restart \(item.title)")
        .accessibilityValue(done ? "Restarted" : "")
        .animation(Motion.bouncy, value: done)
    }
}

// MARK: - Fixes

struct HomeFixesWidget: View {
    @EnvironmentObject private var model: MenuModel

    private struct Fix: Identifiable {
        let key: String
        let symbol: String
        let title: String
        let does: String
        var id: String { key }
    }

    private static let fixes = [
        Fix(key: AppSwitch.autoFixFocus, symbol: "scope", title: "Lost focus",
            does: "Hands keystrokes back to the front window when it loses them"),
        Fix(key: AppSwitch.notificationCenterWatchdog, symbol: "bell.badge.fill", title: "Notifications",
            does: "Restarts Notification Center when a frozen banner keeps it spinning"),
        Fix(key: AppSwitch.universalControlWatcher, symbol: "macbook.and.ipad", title: "Universal Control",
            does: "Resets Universal Control when a device gives up"),
    ]

    var body: some View {
        let on = Self.fixes.filter { model.switches[$0.key] ?? false }.count
        HomeTile(.fixes) {
            TileNote(text: "\(on) of \(Self.fixes.count) on")
        } content: {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Self.fixes) { row($0) }
            }
        }
    }

    private func row(_ fix: Fix) -> some View {
        let on = model.switches[fix.key] ?? false
        let blocked = fix.key == AppSwitch.autoFixFocus && on && !model.accessibility
        return TileRow(title: fix.title) {
            Image(systemName: blocked ? "exclamationmark.triangle.fill" : fix.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(blocked ? AnyShapeStyle(Palette.warn) : on ? AnyShapeStyle(Ink.mint) : AnyShapeStyle(.tertiary))
        } trailing: {
            ToggleSwitch(isOn: on, tint: Palette.mint, small: true, label: fix.title) { model.perform(.setSwitch(fix.key, !on)) }
        }
        .help(blocked ? "Needs Accessibility permission. Its page has the button to allow it." : fix.does)
    }
}
