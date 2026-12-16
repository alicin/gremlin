import AppKit
import SwiftUI

// The tiles on Home, one per module, plus the pieces Home shares with the Tools and Keep Awake pages. A tile says
// what its module is doing in one line. Its circle acts in place, as a button or as a menu when the module has more
// than one switch, and the rest of the tile opens the module's page.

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
        return ZStack {
            DialArc(fraction: 1, radius: radius)
                .stroke(Palette.amber.opacity(0.17), style: StrokeStyle(lineWidth: line, lineCap: .round))
            DialArc(fraction: fraction, radius: radius)
                .stroke(Palette.amber, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .opacity(fraction > 0.001 ? 1 : 0)
            ForEach(0...last, id: \.self) { index in
                let reached = Double(index) / Double(last) <= fraction + 0.001
                Circle()
                    .fill(reached ? Color.white.opacity(0.8) : Color.primary.opacity(0.22))
                    .frame(width: line * 0.32, height: line * 0.32)
                    .offset(Self.point(Double(index) / Double(last), radius))
            }
            Circle()
                .fill(.white)
                .frame(width: line * 1.75, height: line * 1.75)
                .overlay { Circle().strokeBorder(Palette.amber, lineWidth: max(2, line * 0.18)) }
                .shadow(color: .black.opacity(0.2), radius: 1.5, y: 0.5)
                .offset(Self.point(fraction, radius))
            VStack(spacing: size * 0.005) {
                Text(value)
                    .font(.system(size: size * 0.25, weight: .bold))
                    .contentTransition(.numericText())
                Text(caption)
                    .font(.system(size: max(11, size * 0.07), weight: .semibold))
                    .foregroundStyle(.secondary)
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
                    .font(.system(size: font, weight: index == stop ? .bold : .medium))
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

/// The circle on a tile: white on a color while its thing is on or needs a look, plain on gray otherwise.
private struct TileCircle: View {
    let symbol: String
    var tint: Color?
    var busy = false
    var size: CGFloat = 30

    var body: some View {
        if busy {
            HomeSpinner(tint: tint == nil ? Color.secondary : Color.white, size: 14, line: 2)
                .frame(width: size, height: size)
                .background(Circle().fill(tint ?? Palette.well2))
        } else {
            IconTile(symbol: symbol, tint: tint, size: size)
        }
    }
}

/// A tile's circle as a button.
private struct TileButton: View {
    let module: Module
    var on = false
    var warn = false
    var busy = false
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TileCircle(symbol: module.symbol, tint: warn ? Palette.warn : on ? module.tint : nil, busy: busy)
        }
        .buttonStyle(PressStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A tile's circle as a menu, for a module with more than one switch.
private struct TileMenu<Items: View>: View {
    let module: Module
    var on = false
    var warn = false
    var busy = false
    let label: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu { items } label: {
            TileCircle(symbol: module.symbol, tint: warn ? Palette.warn : on ? module.tint : nil, busy: busy)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(label)
        .accessibilityLabel(label)
    }
}

struct HomeTile<Lead: View, Trail: View>: View {
    let module: Module
    let value: String
    var live = false
    var warn = false
    var help = ""
    @ViewBuilder var lead: Lead
    @ViewBuilder var trail: Trail
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        HStack(spacing: 9) {
            lead
            Button { navigator.go(module) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(module.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.9)
                    Text(value)
                        .font(.system(size: 11))
                        .foregroundStyle(warn ? AnyShapeStyle(Ink.amber) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help.isEmpty ? "Open \(module.title)" : help)
            .accessibilityLabel("\(module.title), \(value)")
            trail
        }
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardSurface(tint: warn ? Palette.warn : live ? module.tint : nil))
    }
}

extension HomeTile where Trail == EmptyView {
    init(module: Module, value: String, live: Bool = false, warn: Bool = false, help: String = "", @ViewBuilder lead: () -> Lead) {
        self.init(module: module, value: value, live: live, warn: warn, help: help, lead: lead, trail: { EmptyView() })
    }
}

// MARK: - Record

struct HomeRecordTile: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) { top }.frame(height: 34)
            bottom.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardSurface(tint: model.recording == nil ? nil : Palette.coral))
    }

    @ViewBuilder private var top: some View {
        if let recording = model.recording {
            LiveDot(color: Palette.coral, size: 7)
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.periodic(from: recording.started, by: 1)) { _ in
                    Text(Meetings.elapsed(since: recording.started)).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                }
                HStack(spacing: 0) {
                    RecordingScreenMenu(model: model, fallback: recording.audioOnly ? "Audio only" : "Screen and audio")
                    Text(recording.hearing ? " · hearing sound" : " · no sound yet").lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            RecordPill(title: "Stop", keys: "⌃⌥⌘R", symbol: "stop.fill", filled: true) { model.perform(.stopRecording) }
                .help("Stop recording  ⌃⌥⌘R")
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Button { navigator.go(.meetings) } label: {
                    Text("Record").font(.system(size: 13, weight: .semibold)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open Meetings")
                offers
            }
            Spacer(minLength: 6)
            if model.starting {
                HomeSpinner(tint: .secondary, size: 14, line: 2)
                Text("Starting…").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            } else {
                RecordPill(title: "Screen", keys: "⌃⌥⌘R", symbol: "circle.fill", symbolTint: Palette.bad) {
                    model.perform(.record(audioOnly: false))
                }
                .help("Record the screen under the pointer, all sound and your mic")
                RecordPill(title: "Audio", keys: "⌃⌥⌘A", symbol: "waveform") { model.perform(.record(audioOnly: true)) }
                    .help("Record just the two sides of the call")
            }
        }
    }

    private var offers: some View {
        let on = model.switches[AppSwitch.offerToRecordCalls] ?? false
        return Button { model.perform(.setSwitch(AppSwitch.offerToRecordCalls, !on)) } label: {
            HStack(spacing: 4) {
                Circle().fill(on ? Palette.good : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
                Text(on ? "Offers on calls" : "Call offers off").lineLimit(1)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? "Gremlin offers to record when a call starts. Click to turn that off." : "Click to have Gremlin offer to record when a call starts.")
        .accessibilityLabel("Offer to record calls")
        .accessibilityValue(on ? "On" : "Off")
    }

    @ViewBuilder private var bottom: some View {
        if let progress = model.notesProgress {
            NotesProgressRow(progress: progress) { model.perform(.open(progress.folder)) }
        } else if let recording = model.recording {
            RecordWave(hearing: recording.hearing).frame(height: 24)
        } else {
            Text("Screen records the display under the pointer, all sound and your mic. Audio keeps just the call.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct RecordPill: View {
    let title: String
    let keys: String
    let symbol: String
    var symbolTint: Color?
    var filled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .bold)).foregroundStyle(symbolTint ?? (filled ? .white : .primary))
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(keys).font(.system(size: 11)).opacity(0.65).lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(filled ? Color.white : Color.primary)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(Capsule().fill(filled ? Palette.coral : Palette.well2))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// Sound bars along the Record tile: moving while the recording hears something, flat through silence.
private struct RecordWave: View {
    let hearing: Bool

    var body: some View {
        GeometryReader { g in
            let count = max(12, Int(g.size.width / 7))
            TimelineView(.animation(minimumInterval: 1 / 24, paused: !hearing)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                HStack(alignment: .center, spacing: 3) {
                    ForEach(0..<count, id: \.self) { index in
                        let i = Double(index)
                        let level = hearing ? 0.18 + 0.82 * abs(sin(time * 3.1 + i * 0.52) * cos(time * 1.7 + i * 0.23)) : 0.12
                        Capsule().fill(Palette.coral).frame(maxWidth: .infinity).frame(height: max(3, g.size.height * level))
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }
}

/// The transcript or compression that's under way, with its percentage when it has one.
private struct NotesProgressRow: View {
    let progress: MeetingNotes.Progress
    let open: () -> Void

    private var percent: Int? { Recordings.percent(in: progress.detail) }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(progress.title).lineLimit(1)
                    Spacer(minLength: 4)
                    if let percent {
                        Text("\(percent)%").monospacedDigit()
                    } else {
                        HomeSpinner(tint: .secondary, size: 12, line: 2)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                if let percent {
                    ProgressBar(progress: Double(percent) / 100, tint: Palette.coral, height: 4)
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

struct HomeAwakeTile: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        let on = model.awakeStop > 0
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                TileButton(module: .keepAwake, on: on, label: on ? "Let the Mac sleep as usual" : "Keep the Mac awake until you stop it") {
                    model.perform(.keepAwake(on ? 0 : KeepAwakeInfo.last))
                }
                Button { navigator.go(.keepAwake) } label: {
                    Text(Module.keepAwake.title)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open Keep Awake")
            }
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(KeepAwakeInfo.value(model.awakeStop)).font(.system(size: 26, weight: .bold)).contentTransition(.numericText())
                Text(KeepAwakeInfo.caption(model)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            if let others = KeepAwakeInfo.others(model) {
                Text("\(others) \(model.awakeOthers.count == 1 ? "is" : "are") keeping it awake too")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 6)
            stops
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardSurface(tint: on ? Palette.amber : nil))
    }

    private var stops: some View {
        HStack(spacing: 0) {
            ForEach(MenuModel.awakeStops.indices, id: \.self) { index in
                let on = index == model.awakeStop
                Button { model.perform(.keepAwake(index)) } label: {
                    Text(MenuModel.awakeStops[index])
                        .font(.system(size: 11, weight: on ? .semibold : .regular))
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
                .accessibilityLabel(index == 0 ? "Off" : index == KeepAwakeInfo.last ? "Until you stop it" : MenuModel.awakeStops[index])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Palette.well2))
    }
}

// MARK: - VPN

struct HomeVPNTile: View {
    @EnvironmentObject private var vpn: VPN
    @EnvironmentObject private var navigator: Navigator

    private func isOn(_ tunnel: VPNTunnel) -> Bool { tunnel.app == .tailscale ? vpn.tailscaleOn : tunnel.state == .on }
    private func isBusy(_ tunnel: VPNTunnel) -> Bool { tunnel.app == .tailscale ? vpn.tailscaleBusy : tunnel.busy }

    var body: some View {
        let all = vpn.tunnels
        let on = all.filter(isOn)
        let busy = all.contains(where: isBusy)
        let value = all.isEmpty ? "No tunnels yet" : on.isEmpty ? "All off" : on.count == 1 ? on[0].name : "\(on.count) on"
        HomeTile(module: .vpn, value: value, live: !on.isEmpty) {
            if all.isEmpty {
                TileButton(module: .vpn, label: "Open VPN") { navigator.go(.vpn) }
            } else {
                TileMenu(module: .vpn, on: !on.isEmpty, busy: busy, label: "Switch a tunnel on or off") {
                    ForEach(all) { tunnel in
                        Toggle(tunnel.name, isOn: Binding(get: { isOn(tunnel) }, set: { _ in vpn.toggle(tunnel) }))
                            .disabled(isBusy(tunnel))
                    }
                }
            }
        } trail: {
            VStack(alignment: .trailing, spacing: 5) {
                if vpn.tailscaleInstalled || vpn.tailscaleTunnel != nil {
                    switchLine("Tailscale", on: vpn.tailscaleOn, busy: vpn.tailscaleBusy) { vpn.setTailscale(!vpn.tailscaleOn) }
                }
                if !vpn.others.isEmpty {
                    switchLine("VPN", on: vpn.tunnelsOn, busy: vpn.others.contains(where: \.busy)) { vpn.setTunnels(!vpn.tunnelsOn) }
                }
            }
        }
    }

    private func switchLine(_ title: String, on: Bool, busy: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).fixedSize()
            ToggleSwitch(isOn: on, tint: Module.vpn.tint, small: true, label: title) { if !busy { action() } }
                .opacity(busy ? 0.5 : 1)
        }
        .help(title == "VPN" ? "Turn the WireGuard tunnel last used on, or every tunnel off" : "Turn Tailscale on or off")
    }
}

// MARK: - Sync

struct HomeSyncTile: View {
    @EnvironmentObject private var sync: Sync

    var body: some View {
        let live = !sync.peersOnline.isEmpty && !sync.paused && sync.snapshot.running
        HomeTile(module: .sync, value: SyncText.headline(sync), live: live, warn: sync.trouble, help: sync.problem?.text ?? "") {
            TileButton(module: .sync, on: live, warn: sync.trouble, busy: sync.pulling, label: "Pull every repo now") {
                if !sync.pulling { sync.pullNow() }
            }
        } trail: {
            EmptyView()
        }
    }
}

// MARK: - Universal Control

struct HomeUniversalControlTile: View {
    @EnvironmentObject private var model: MenuModel

    private var paired: Bool {
        if case .paired = model.pairing { return true }
        return false
    }

    var body: some View {
        let watcher = model.watcher
        let trouble = watcher.isOn && (watcher.tone == .warning || watcher.tone == .danger)
        HomeTile(module: .universalControl, value: watcher.isOn ? watcher.status : "Watcher is off", live: watcher.isOn, warn: trouble,
                 help: watcher.isOn ? watcher.detail : "") {
            TileMenu(module: .universalControl, on: watcher.isOn, warn: trouble, label: "Reset Universal Control, or switch its watcher") {
                Button(paired ? "Reset Here" : "Reset Now") { model.perform(.resetUniversalControl(.local)) }
                Divider()
                Toggle("Reset by Itself When a Device Gives Up", isOn: Binding(get: { watcher.isOn }, set: {
                    model.perform(.setSwitch(AppSwitch.universalControlWatcher, $0))
                }))
            }
        }
    }
}

// MARK: - Tools

struct HomeToolsRow: View {
    let gap: CGFloat
    @EnvironmentObject private var model: MenuModel
    @StateObject private var lit = Box<String?>(nil)

    var body: some View {
        HStack(spacing: gap) {
            ForEach(ToolsCatalog.all) { button($0) }
        }
    }

    private func button(_ tool: ToolsCatalog.Tool) -> some View {
        let on = lit.value == tool.id
        return Button {
            model.perform(tool.action)
            lit.value = tool.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if lit.value == tool.id { lit.value = nil }
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                TileCircle(symbol: on ? "checkmark" : tool.symbol, tint: on ? Palette.sky : nil, size: 28)
                Spacer(minLength: 0)
                Text(tool.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                Text(tool.keys).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(CardSurface())
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("\(tool.hint)  \(tool.keys)")
    }
}

// MARK: - Cables

struct HomeCablesTile: View {
    @EnvironmentObject private var cables: Cables
    @EnvironmentObject private var navigator: Navigator

    private var watts: String? {
        guard let port = cables.chargingPort else { return nil }
        return cables.charging.inputMilliwatts.map(Units.watts) ?? port.contract?.winning.map { Units.watts($0.milliwatts) }
    }

    var body: some View {
        let stories = CablesScreen.stories(cables)
        let plugged = stories.filter(\.connected)
        let held = plugged.filter { $0.insights.contains { $0.tone == .warn } }
        HomeTile(module: .cables, value: value(plugged: plugged, held: held), warn: !held.isEmpty,
                 help: held.first?.insights.first { $0.tone == .warn }?.title ?? "") {
            TileButton(module: .cables, warn: !held.isEmpty, label: held.first.map { "Everything about \($0.name)" } ?? "Open Cables") {
                if let first = held.first { cables.selected = first.port.id }
                navigator.go(.cables)
            }
        }
    }

    private func value(plugged: [PortStory], held: [PortStory]) -> String {
        guard !plugged.isEmpty else { return "Nothing plugged in" }
        if !held.isEmpty { return held.count == 1 ? "\(held[0].name) is held back" : "\(held.count) are held back" }
        return [watts, plugged.map(\.name).joined(separator: ", ")].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Meetings

struct HomeMeetingsTile: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var recordings: Recordings

    private var value: String {
        guard let latest = recordings.items.first else { return "No meetings yet" }
        if latest.actionItems > 0 {
            return "\(latest.title) · \(latest.actionItems == 1 ? "1 action item" : "\(latest.actionItems) action items")"
        }
        return latest.title
    }

    var body: some View {
        HomeTile(module: .meetings, value: value) {
            TileButton(module: .meetings, busy: model.notesProgress != nil, label: "Show the recordings in Finder") {
                model.perform(.showRecordings)
            }
        }
    }
}

// MARK: - Fixes

struct HomeFixesTile: View {
    @EnvironmentObject private var model: MenuModel

    private static let fixes: [(key: String, title: String)] = [
        (AppSwitch.autoFixFocus, "Hand Lost Focus Back"),
        (AppSwitch.notificationCenterWatchdog, "Restart Frozen Notifications"),
        (AppSwitch.universalControlWatcher, "Reset Universal Control"),
    ]

    var body: some View {
        let on = Self.fixes.filter { model.switches[$0.key] ?? false }.count
        let blocked = (model.switches[AppSwitch.autoFixFocus] ?? false) && !model.accessibility
        HomeTile(module: .fixes, value: blocked ? "Needs Accessibility" : "\(on) of \(Self.fixes.count) on", live: on > 0, warn: blocked,
                 help: blocked ? "Lost focus needs Accessibility permission. Its page has the button to allow it." : "") {
            TileMenu(module: .fixes, on: on > 0, warn: blocked, label: "Switch a fix on or off") {
                ForEach(Self.fixes, id: \.key) { fix in
                    Toggle(fix.title, isOn: Binding(get: { model.switches[fix.key] ?? false }, set: { model.perform(.setSwitch(fix.key, $0)) }))
                }
            }
        }
    }
}

// MARK: - iPad

struct HomeIPadTile: View {
    let ipad: MenuModel.IPad
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    private var status: String {
        switch ipad.state {
        case .nearby: "Nearby"
        case .connecting: "Connecting…"
        case .disconnecting: "Disconnecting…"
        case .connected: "A display now"
        case .away: ipad.seen.map { "Seen \($0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))" } ?? "Not nearby"
        }
    }

    var body: some View {
        let busy = ipad.state == .connecting || ipad.state == .disconnecting
        HomeTile(module: .ipad, value: "\(ipad.name) · \(status)", live: ipad.state == .connected) {
            switch ipad.state {
            case .away:
                TileButton(module: .ipad, label: "Open iPad") { navigator.go(.ipad) }
            default:
                TileButton(module: .ipad, on: ipad.state == .connected, busy: busy,
                           label: ipad.state == .connected ? "Disconnect \(ipad.name)  ⌃⌥⌘S" : "Use \(ipad.name) as a display  ⌃⌥⌘S") {
                    if !busy { model.perform(.toggleSidecar) }
                }
            }
        }
    }
}

struct HomePhoneTile: View {
    @ObservedObject var phones: KDEConnect
    @EnvironmentObject private var navigator: Navigator

    private var phone: KDEConnect.Device? {
        let paired = phones.devices.filter(\.paired)
        return paired.first(where: \.online) ?? paired.first
    }

    private var status: String {
        if phones.devices.contains(where: { $0.pairing != .none }) { return "Pairing…" }
        if phones.problem != nil { return "Needs a look" }
        guard let phone else { return phones.devices.isEmpty ? "Not set up" : "Ready to pair" }
        if phone.online { return phone.overTailnet ? "\(phone.name) · over Tailscale" : "\(phone.name) · nearby" }
        return phone.seen.map { "Seen \($0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))" } ?? "\(phone.name) · away"
    }

    var body: some View {
        let online = phone?.online == true
        HomeTile(module: .phone, value: status, live: online, warn: phones.problem != nil, help: phones.problem ?? "") {
            if let phone, online {
                TileButton(module: .phone, on: true, label: "Ping \(phone.name)") { phones.ping(phone.id) }
            } else {
                TileButton(module: .phone, label: "Open Phone") { navigator.go(.phone) }
            }
        }
    }
}

// MARK: - Drives

struct HomeDrivesTile: View {
    @EnvironmentObject private var drives: Drives
    @EnvironmentObject private var navigator: Navigator

    private func mounted(_ drive: Drive) -> Bool { drives.status(of: drive).phase == .mounted }

    private func busy(_ drive: Drive) -> Bool {
        let phase = drives.status(of: drive).phase
        return phase == .connecting || phase == .ejecting
    }

    private func trouble(_ drive: Drive) -> Bool {
        let status = drives.status(of: drive)
        return status.problem != nil || status.offline
    }

    var body: some View {
        let all = drives.config.drives
        let up = all.filter(mounted)
        let down = all.first(where: trouble)
        let working = all.contains(where: busy)
        HomeTile(module: .drives, value: value(all, up: up, down: down), live: !up.isEmpty, warn: down != nil,
                 help: down.flatMap { drives.status(of: $0).problem } ?? "") {
            if all.isEmpty {
                TileButton(module: .drives, label: "Add a drive") { navigator.go(.drives) }
            } else if all.count == 1 {
                TileButton(module: .drives, on: !up.isEmpty, warn: down != nil, busy: working,
                           label: up.isEmpty ? "Mount \(all[0].title) and open it in Finder" : "Eject \(all[0].title)") {
                    if !working { toggle(all[0]) }
                }
            } else {
                TileMenu(module: .drives, on: !up.isEmpty, warn: down != nil, busy: working, label: "Mount or eject a drive") {
                    ForEach(all) { drive in
                        if mounted(drive) {
                            Button("Open \(drive.title) in Finder") { drives.reveal(drive) }
                            Button("Eject \(drive.title)") { drives.eject(drive) }
                        } else {
                            Button(trouble(drive) ? "Retry \(drive.title)" : "Mount \(drive.title)") { drives.mount(drive, reveal: true) }
                                .disabled(busy(drive))
                        }
                    }
                }
            }
        }
    }

    private func toggle(_ drive: Drive) {
        mounted(drive) ? drives.eject(drive) : drives.mount(drive, reveal: true)
    }

    private func value(_ all: [Drive], up: [Drive], down: Drive?) -> String {
        if all.isEmpty { return "Mount a server's folder over SSH" }
        if let down { return "\(down.title) didn't mount" }
        if up.isEmpty { return all.count == 1 ? "\(all[0].title) · not mounted" : "None mounted" }
        return all.count == 1 ? "\(all[0].title) · mounted" : "\(up.count) of \(all.count) mounted"
    }
}

// MARK: - Displays

struct HomeDisplaysTile: View {
    @EnvironmentObject private var displays: Displays
    @EnvironmentObject private var navigator: Navigator

    private var fitting: [DisplayLayout] { displays.config.layouts.filter(displays.fits) }

    private var failed: DisplayLayout? { fitting.first { displays.notes[$0.id] != nil } }

    private var value: String {
        if let layout = displays.layout(displays.applying) { return "Arranging as \(layout.title)" }
        if let failed { return "\(failed.title) didn't fully apply" }
        if let current = displays.current { return current.title }
        let count = displays.live.filter { $0.mirrors == nil }.count
        return count == 1 ? "1 display · not saved" : "\(count) displays · not saved"
    }

    var body: some View {
        let others = fitting.filter { $0.id != displays.current?.id }
        let busy = displays.applying != nil
        HomeTile(module: .displays, value: value, warn: failed != nil && !busy) {
            if others.isEmpty, displays.current != nil {
                TileButton(module: .displays, busy: busy, label: "Open Displays") { navigator.go(.displays) }
            } else {
                TileMenu(module: .displays, warn: failed != nil && !busy, busy: busy, label: "Arrange your displays") {
                    ForEach(others) { layout in
                        Button("Arrange as \(layout.title)") { displays.apply(layout) }.disabled(busy)
                    }
                    if displays.current == nil { Button("Save This Layout") { displays.saveCurrent() } }
                }
            }
        }
    }
}

// MARK: - Scrolling

struct HomeScrollingTile: View {
    @EnvironmentObject private var scrolling: ScrollDirection
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    /// The ones in use first.
    private var devices: [ScrollDevice] {
        scrolling.devices.filter { scrolling.connected.contains($0.key) } + scrolling.devices.filter { !scrolling.connected.contains($0.key) }
    }

    var body: some View {
        let list = devices
        let flipped = list.filter(scrolling.flips).count
        let value = scrolling.needsAccess ? "Needs Accessibility" : list.isEmpty ? "No mouse or trackpad yet"
            : flipped == 0 ? "Same as macOS" : "\(flipped) flipped"
        HomeTile(module: .scrolling, value: value, live: flipped > 0, warn: scrolling.needsAccess,
                 help: scrolling.needsAccess ? "Flipping a device's scrolling needs Accessibility permission" : "") {
            if list.isEmpty {
                TileButton(module: .scrolling, label: "Open Scrolling") { navigator.go(.scrolling) }
            } else {
                TileMenu(module: .scrolling, on: flipped > 0, warn: scrolling.needsAccess, label: "Pick which devices scroll naturally") {
                    if scrolling.needsAccess {
                        Button("Allow Accessibility…") { model.perform(.open(ToolsCatalog.accessibilitySettings)) }
                        Divider()
                    }
                    Section("Natural scrolling") {
                        ForEach(list) { device in
                            Toggle(device.title, isOn: Binding(get: { scrolling.isNatural(device) }, set: { scrolling.setNatural($0, for: device) }))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Links

struct HomeLinksTile: View {
    @EnvironmentObject private var links: Links
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        if links.isDefault {
            let today = links.recent.filter { Calendar.current.isDateInToday($0.date) }.count
            HomeTile(module: .links, value: "\(links.title(of: links.primary)) · \(today) today") {
                TileMenu(module: .links, label: "Pick where links open") {
                    Section("Open links in") {
                        ForEach(links.shownTargets) { target in
                            Toggle(links.title(of: target), isOn: Binding(get: { target == links.primary }, set: { _ in links.config.primary = target }))
                        }
                    }
                }
            }
        } else {
            HomeTile(module: .links, value: "Not set up") {
                TileButton(module: .links, label: "Set up Links") { navigator.go(.links) }
            }
        }
    }
}

// MARK: - Restart

struct HomeRestartTile: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        HStack(spacing: 6) {
            TileButton(module: .restart, label: "Open Restart") { navigator.go(.restart) }
            Button { navigator.go(.restart) } label: {
                Text(Module.restart.title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.leading, 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open Restart")
            ForEach(0..<3, id: \.self) { item($0) }
        }
        .padding(.leading, 11)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardSurface())
    }

    private func item(_ index: Int) -> some View {
        let item = Restart.items[index]
        let done = model.restarted.contains(index)
        return Button { model.perform(.restart(index)) } label: {
            HStack(spacing: 4) {
                if done { Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Ink.mint) }
                Text(item.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .fixedSize()
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(Palette.well2))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .help("Restart \(item.title): \(item.hint)")
        .accessibilityLabel("Restart \(item.title)")
        .accessibilityValue(done ? "Restarted" : "")
    }
}
