import SwiftUI

// Everything Gremlin does, as Home and the shelf list it. A new utility is a new case here, plus its card on
// Home, its page in the popover and its card on the shelf.
enum Module: String, CaseIterable, Identifiable {
    case meetings, tools, keepAwake, displays, restart, fixes, ipad, universalControl, phone, scrolling, cables, links, drives, sync, vpn, settings

    enum Group: String, CaseIterable {
        case capture = "Capture"
        case mac = "This Mac"
        case devices = "Devices"
        case network = "Network"
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .meetings: "Meetings"
        case .tools: "Tools"
        case .keepAwake: "Keep Awake"
        case .displays: "Displays"
        case .restart: "Restart"
        case .fixes: "Fixes"
        case .ipad: "iPad"
        case .universalControl: "Universal Control"
        case .phone: "Phone"
        case .scrolling: "Scrolling"
        case .cables: "Cables"
        case .links: "Links"
        case .drives: "Drives"
        case .sync: "Sync"
        case .vpn: "VPN"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .meetings: "waveform"
        case .tools: "wand.and.stars"
        case .keepAwake: "cup.and.saucer.fill"
        case .displays: "display.2"
        case .restart: "arrow.clockwise"
        case .fixes: "bandage.fill"
        case .ipad: "ipad.landscape"
        case .universalControl: "macbook.and.ipad"
        case .phone: "smartphone"
        case .scrolling: "computermouse.fill"
        case .cables: "cable.connector"
        case .links: "link"
        case .drives: "externaldrive.fill.badge.wifi"
        case .sync: "arrow.triangle.2.circlepath"
        case .vpn: "lock.shield.fill"
        case .settings: "gearshape.fill"
        }
    }

    var tint: Color {
        switch self {
        case .meetings: Palette.coral
        case .tools: Palette.sky
        case .keepAwake: Palette.amber
        case .displays: Palette.iris
        case .restart: Palette.slate
        case .fixes: Palette.mint
        case .ipad: Palette.teal
        case .universalControl: Palette.grape
        case .phone: Palette.gold
        case .scrolling: Palette.tangerine
        case .cables: Palette.emerald
        case .links: Palette.pink
        case .drives: Palette.lime
        case .sync: Palette.plum
        case .vpn: Palette.ocean
        case .settings: Palette.slate
        }
    }

    /// The module's color as text, readable on white in Light Mode.
    var ink: Color {
        switch self {
        case .meetings: Ink.coral
        case .tools: Ink.sky
        case .keepAwake: Ink.amber
        case .displays: Ink.iris
        case .fixes: Ink.mint
        case .ipad: Ink.teal
        case .universalControl: Ink.grape
        case .phone: Ink.gold
        case .scrolling: Ink.tangerine
        case .cables: Ink.emerald
        case .links: Ink.pink
        case .drives: Ink.lime
        case .sync: Ink.plum
        case .vpn: Ink.ocean
        case .restart, .settings: .secondary
        }
    }

    var group: Group {
        switch self {
        case .meetings, .tools: .capture
        case .keepAwake, .displays, .restart, .fixes, .settings: .mac
        case .ipad, .universalControl, .phone, .scrolling, .cables: .devices
        case .links, .drives, .sync, .vpn: .network
        }
    }

    var blurb: String {
        switch self {
        case .meetings: "Record calls with a transcript and summary"
        case .tools: "Grab text, pick colors, paste plain, fix focus"
        case .keepAwake: "Keep the Mac and display awake"
        case .displays: "Save display layouts and put them back"
        case .restart: "Restart a stuck part of macOS"
        case .fixes: "Watch for macOS bugs and fix them"
        case .ipad: "Use the iPad as a display"
        case .universalControl: "Reset it when a device gives up"
        case .phone: "An Android phone, through the KDE Connect app"
        case .scrolling: "Pick the scroll direction for each mouse and trackpad"
        case .cables: "What each cable, charger and port can do"
        case .links: "Send every link to the right browser"
        case .drives: "Mount SSH servers in Finder"
        case .sync: "Keep folders and repos the same on your Macs"
        case .vpn: "Tailscale and WireGuard, without their menu bar icons"
        case .settings: "Login, transcripts and shortcuts"
        }
    }
}
