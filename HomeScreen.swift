import AppKit
import SwiftUI

// Home: a greeting that says what's going on, anything that needs a look, and a board with a live card for every
// module. The board is as tall as its rows, and the popover grows to fit it; on a short screen it scrolls.
struct HomeScreen: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    private static let inset: CGFloat = 12
    private static let gap: CGFloat = 10
    private static let greeting: CGFloat = 40
    private static let banner: CGFloat = 48
    private static let row: CGFloat = 110
    private static let rows: CGFloat = 5

    static func height(banners: Int) -> CGFloat {
        inset * 2 + greeting + gap + CGFloat(banners) * (banner + gap) + row * rows + gap * (rows - 1)
    }

    static func banners(_ model: MenuModel) -> [MenuModel.Banner] {
        // The transcript or compression under way already shows in Record and Meetings.
        model.banners.filter { $0.kind != .working }
    }

    var body: some View {
        let shown = Self.banners(model)
        if Self.height(banners: shown.count) <= navigator.maxHeight {
            board(shown)
        } else {
            ScrollView(.vertical) { board(shown) }.scrollIndicators(.never)
        }
    }

    private func board(_ shown: [MenuModel.Banner]) -> some View {
        let gap = Self.gap
        let column = (PopoverMetrics.width - Self.inset * 2 - gap * 3) / 4
        let wide = column * 2 + gap
        return VStack(alignment: .leading, spacing: gap) {
            HomeGreeting().frame(height: Self.greeting)
            ForEach(shown) { banner in
                HomeBanner(banner: banner, perform: model.perform)
                    .frame(height: Self.banner)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            HStack(spacing: gap) {
                HomeRecordWidget().frame(width: wide)
                HomeAwakeWidget().frame(width: column)
                VStack(spacing: gap) {
                    HomeDisplaysWidget()
                    HomeDrivesWidget()
                }
            }
            .frame(height: Self.row * 2 + gap)
            HStack(spacing: gap) {
                HomeToolsWidget().frame(width: wide)
                HomeUniversalControlWidget().frame(width: column)
                HomeVPNWidget()
            }
            .frame(height: Self.row)
            HStack(spacing: gap) {
                HomeMeetingsWidget().frame(width: wide)
                HomeLinksWidget().frame(width: column)
                HomeCablesWidget()
            }
            .frame(height: Self.row)
            // Sidecar isn't on every Mac, and without it the other three share the row.
            HStack(spacing: gap) {
                if let ipad = model.ipad { HomeIPadWidget(ipad: ipad) }
                HomeScrollingWidget()
                HomeRestartWidget()
                HomeFixesWidget()
            }
            .frame(height: Self.row)
        }
        .padding(Self.inset)
        .frame(width: PopoverMetrics.width, alignment: .topLeading)
        .animation(Motion.snappy, value: shown.map(\.id))
    }
}

private struct HomeGreeting: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator
    @EnvironmentObject private var cables: Cables
    @StateObject private var spun = Box(false)

    private static let name: String = {
        let first = UserDefaults.standard.string(forKey: "greetingName") ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.prefix(1).uppercased() + first.dropFirst()
    }()

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HoloPaw(size: 24, sticker: true)
                .rotationEffect(.degrees(spun.value ? 346 : -14))
                .scaleEffect(spun.value ? 1.12 : 1)
                .onTapGesture { withAnimation(Motion.bouncy) { spun.value.toggle() } }
                .help("Hi from Gremlin")
                .frame(width: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.name.isEmpty ? "Hey there" : "Hey, \(Self.name)")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .contentTransition(.opacity)
                    .animation(Motion.snappy, value: summary)
            }
            Spacer(minLength: 12)
            corner("gearshape.fill", help: "Settings  ⌘,") { navigator.go(.settings) }
            corner("power", help: "Quit Gremlin  ⌘Q") { model.perform(.quit) }
        }
        .padding(.horizontal, 2)
    }

    private func corner(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Palette.card))
                .overlay(Circle().strokeBorder(Palette.stroke, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private var summary: String {
        var parts: [String] = []
        let problems = model.banners.filter { $0.kind == .problem }.count
        if problems > 0 { parts.append(problems == 1 ? "one thing needs a look" : "\(problems) things need a look") }
        if model.recording != nil {
            parts.append("a recording is running")
        } else if model.starting {
            parts.append("a recording is starting")
        }
        if let progress = model.notesProgress { parts.append(Self.clause(progress.title)) }
        if model.awakeStop > 0 { parts.append("the Mac is staying awake \(KeepAwakeInfo.caption(model))") }
        if CablesScreen.stories(cables).contains(where: { $0.insights.contains { $0.tone == .warn } }) {
            parts.append("a cable is holding something back")
        }
        guard !parts.isEmpty else { return "Everything's running smoothly." }
        let sentence = ListFormatter.localizedString(byJoining: parts)
        return sentence.prefix(1).uppercased() + sentence.dropFirst() + "."
    }

    /// "Compressing Square sync" becomes "Square sync is being compressed".
    private static func clause(_ title: String) -> String {
        let words = title.split(separator: " ", maxSplits: 1).map(String.init)
        guard words.count == 2 else { return "Gremlin is \(KeepAwakeInfo.lowered(title))" }
        switch words[0] {
        case "Transcribing": return "\(words[1]) is being transcribed"
        case "Summarizing": return "\(words[1]) is being summarized"
        case "Compressing": return "\(words[1]) is being compressed"
        case "Downloading": return "\(words[1]) is downloading"
        default: return "Gremlin is \(KeepAwakeInfo.lowered(title))"
        }
    }
}

/// A problem or a finished job.
private struct HomeBanner: View {
    let banner: MenuModel.Banner
    let perform: (MenuModel.Action) -> Void

    private var tint: Color { banner.kind == .problem ? Palette.warn : Palette.good }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: banner.kind == .done ? "checkmark" : banner.symbol)
                .font(.system(size: 11.5, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(tint.gradient))
                .shadow(color: tint.opacity(0.35), radius: 4, y: 2)
            VStack(alignment: .leading, spacing: 0) {
                Text(banner.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(banner.detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(banner.detail)
            Spacer(minLength: 8)
            if let title = banner.button, let action = banner.action {
                Button(title) { perform(action) }
                    .buttonStyle(CapsuleButton(tint: tint, neutral: banner.kind == .problem && banner.dismiss == nil))
            }
            if let dismiss = banner.dismiss {
                Button { perform(dismiss) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Palette.well2))
                        .contentShape(Circle())
                }
                .buttonStyle(PressStyle())
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaperSurface(tint: tint, radius: 16))
    }
}
