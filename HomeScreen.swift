import AppKit
import SwiftUI

// Home: a grid with a tile for every module. A tile is gray until its thing is on or needs a look, and then takes
// the module's color. The circle on a tile acts in place and the rest of it opens the module's page. The grid is as
// tall as its rows, and the popover grows to fit it; on a short screen it scrolls.
struct HomeScreen: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    private static let inset: CGFloat = 14
    private static let gap: CGFloat = 10
    private static let header: CGFloat = 30
    private static let banner: CGFloat = 52
    private static let record: CGFloat = 92
    private static let awake: CGFloat = 138
    private static let tools: CGFloat = 86
    private static let tile: CGFloat = 52

    static func height(_ model: MenuModel) -> CGFloat {
        let banners = CGFloat(banners(model).count)
        let rows = CGFloat((tiles(model).count + 1) / 2)
        let buds = HomeBudsTile.height(HomeBudsTile.shape(name: model.buds.name, place: model.buds.place, ready: model.buds.settingsReady, battery: model.buds.battery != nil))
        return inset * 2 + header + gap + banners * (banner + gap) + record + gap + awake + gap + (buds > 0 ? buds + gap : 0)
            + tools + gap + rows * (tile + gap) + tile
    }

    static func banners(_ model: MenuModel) -> [MenuModel.Banner] {
        // The transcript or compression under way already shows on the Record tile.
        model.banners.filter { $0.kind != .working }
    }

    /// The two-to-a-row tiles, in order. Sidecar isn't on every Mac, and Sync only shows once it's set up.
    private static func tiles(_ model: MenuModel) -> [Module] {
        [.cables, .meetings, .fixes] + (model.ipad == nil ? [] : [.ipad]) + [.phone, .drives, .displays, .scrolling, .links] + (model.macSync.configured ? [.sync] : [])
    }

    var body: some View {
        if Self.height(model) <= navigator.maxHeight {
            grid
        } else {
            ScrollView(.vertical) { grid }.scrollIndicators(.never)
        }
    }

    private var grid: some View {
        let shown = Self.banners(model)
        let tiles = Self.tiles(model)
        let half = (PopoverMetrics.home - Self.inset * 2 - Self.gap) / 2
        return VStack(alignment: .leading, spacing: Self.gap) {
            HomeHeader().frame(height: Self.header)
            ForEach(shown) { banner in
                HomeBanner(banner: banner, perform: model.perform).frame(height: Self.banner)
            }
            HomeRecordTile().frame(height: Self.record)
            HStack(spacing: Self.gap) {
                HomeAwakeTile().frame(width: half)
                VStack(spacing: Self.gap) {
                    HomeVPNTile()
                    HomeUniversalControlTile()
                }
            }
            .frame(height: Self.awake)
            let buds = HomeBudsTile.height(HomeBudsTile.shape(name: model.buds.name, place: model.buds.place, ready: model.buds.settingsReady, battery: model.buds.battery != nil))
            if buds > 0 {
                HomeBudsTile(buds: model.buds).frame(height: buds)
            }
            HomeToolsRow(gap: Self.gap).frame(height: Self.tools)
            ForEach(0..<(tiles.count + 1) / 2, id: \.self) { row in
                HStack(spacing: Self.gap) {
                    tile(tiles[row * 2])
                    if row * 2 + 1 < tiles.count { tile(tiles[row * 2 + 1]) }
                }
                .frame(height: Self.tile)
            }
            HomeRestartTile().frame(height: Self.tile)
        }
        .padding(Self.inset)
        .frame(width: PopoverMetrics.home, alignment: .topLeading)
    }

    @ViewBuilder private func tile(_ module: Module) -> some View {
        switch module {
        case .cables: HomeCablesTile()
        case .meetings: HomeMeetingsTile()
        case .fixes: HomeFixesTile()
        case .ipad: if let ipad = model.ipad { HomeIPadTile(ipad: ipad) }
        case .phone: HomePhoneTile(phones: model.phones)
        case .drives: HomeDrivesTile()
        case .displays: HomeDisplaysTile()
        case .scrolling: HomeScrollingTile()
        case .sync: HomeSyncTile()
        default: HomeLinksTile()
        }
    }
}

private struct HomeHeader: View {
    @EnvironmentObject private var model: MenuModel
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        HStack(spacing: 8) {
            Text("Gremlin").font(.system(size: 17, weight: .bold))
            Spacer(minLength: 12)
            corner("gearshape.fill", help: "Settings  ⌘,") { navigator.go(.settings) }
            corner("power", help: "Quit Gremlin  ⌘Q") { model.perform(.quit) }
        }
        .padding(.leading, 6)
        .padding(.trailing, 2)
    }

    private func corner(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { IconTile(symbol: symbol, size: 28) }
            .buttonStyle(PressStyle())
            .help(help)
            .accessibilityLabel(help)
    }
}

/// A problem or a finished job.
private struct HomeBanner: View {
    let banner: MenuModel.Banner
    let perform: (MenuModel.Action) -> Void

    private var tint: Color { banner.kind == .problem ? Palette.warn : Palette.good }

    var body: some View {
        HStack(spacing: 9) {
            IconTile(symbol: banner.kind == .done ? "checkmark" : banner.symbol, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(banner.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(banner.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(banner.detail)
            Spacer(minLength: 6)
            if let title = banner.button, let action = banner.action {
                Button(title) { perform(action) }.buttonStyle(CapsuleButton(neutral: true))
            }
            if let dismiss = banner.dismiss {
                Button { perform(dismiss) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                }
                .buttonStyle(PressStyle())
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardSurface(tint: tint))
    }
}
