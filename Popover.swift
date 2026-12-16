import AppKit
import Carbon.HIToolbox
import SwiftUI

// Gremlin's popover: a panel under the paw in the menu bar. It opens on Home, a grid with a tile for everything
// Gremlin does, and a tile swaps the grid for that module's wider page.

@MainActor
final class Navigator: ObservableObject {
    /// nil is Home.
    @Published var selection: Module?
    /// The room under the menu bar on the screen the popover opened on.
    @Published var maxHeight = PopoverMetrics.height
    /// Where the paw is across the popover's window, which Home stays centered under.
    @Published var anchor = PopoverMetrics.width / 2

    func go(_ module: Module?) {
        selection = module
    }

    /// For a popover that's closed. A page change animated in a hidden window can leave the old page drawn under the new one.
    func jump(_ module: Module?) {
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { selection = module }
    }
}

enum PopoverMetrics {
    /// A page's width, and the window's.
    static let width: CGFloat = 760
    static let home: CGFloat = 440
    static let height: CGFloat = 664
    static let radius: CGFloat = 26
}

@MainActor
final class GremlinPopover: NSObject, NSWindowDelegate {
    let navigator = Navigator()
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    private(set) var isOpen = false
    private let model: MenuModel
    private let recordings: Recordings
    private let button: () -> NSStatusBarButton?
    private var window: GlassWindow?
    private var monitors: [Any] = []
    private var activation: NSObjectProtocol?
    private var closedAt = Date.distantPast
    private var clickedAway = Date.distantPast
    private var stale = false

    // A click elsewhere closes the popover, often just to copy something for the page that's open. Reopened within
    // this long it's still on that page, with anything half typed.
    private static let keeps: TimeInterval = 120

    init(model: MenuModel, recordings: Recordings, button: @escaping () -> NSStatusBarButton?) {
        self.model = model
        self.recordings = recordings
        self.button = button
        super.init()
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stale = true }
        }
    }

    func toggle() {
        // The menu bar is the system's window, so a click on the paw comes in as a click elsewhere first and has
        // closed the popover by the time the paw's own action arrives.
        if !isOpen, Date().timeIntervalSince(clickedAway) < 0.4 { return }
        isOpen ? close() : show()
    }

    func show(_ module: Module? = nil, page: Bool = false) {
        let rested = !isOpen && Date().timeIntervalSince(closedAt) > Self.keeps
        if page {
            isOpen ? navigator.go(module) : navigator.jump(module)
        } else if rested {
            navigator.jump(nil)
        }
        if !isOpen, rested || stale { retire() }
        onOpen?()
        let window = self.window ?? makeWindow()
        self.window = window
        place(window)
        watch(true)
        guard !isOpen else { return window.makeKeyAndOrderFront(nil) }
        isOpen = true
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; window.animator().alphaValue = 1 }
        window.reshadow()
        button()?.highlight(true)
        installMonitors()
    }

    func close() {
        guard isOpen, let window else { return }
        isOpen = false
        closedAt = Date()
        removeMonitors()
        watch(false)
        button()?.highlight(false)
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; window.animator().alphaValue = 0 }) { [weak self] in
            // It may have been opened again while it faded.
            MainActor.assumeIsolated { if self?.isOpen != true { window.orderOut(nil) } }
        }
        onClose?()
    }

    /// A window made before a wake that brought the displays back was ordered front without ever appearing, so one
    /// that has sat closed, or seen the displays change, is replaced instead of reused.
    private func retire() {
        stale = false
        guard let window else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        self.window = nil
    }

    private func makeWindow() -> GlassWindow {
        let root = PopoverRoot(model: model, navigator: navigator, recordings: recordings) { [weak self] in self?.window?.reshadow() }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let window = GlassWindow(level: .popUpMenu, keyable: true)
        window.contentView = host
        window.delegate = self
        window.onCancel = { [weak self] in self?.escape() }
        window.setAccessibilityLabel("Gremlin")
        return window
    }

    private func place(_ window: NSWindow) {
        let anchor = Self.frame(of: button())
        let screen = anchor.flatMap { anchor in NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) } }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        // Centered under the paw, but kept on screen when the paw is near an edge.
        let center = anchor?.midX ?? visible.maxX - 8 - PopoverMetrics.width / 2
        let x = min(max(visible.minX + 8, center - PopoverMetrics.width / 2), visible.maxX - 8 - PopoverMetrics.width)
        // An auto-hiding menu bar isn't left out of the visible frame, so go by the paw when it's lower.
        let top = min(visible.maxY, anchor?.minY ?? visible.maxY) - 6
        // It may reach down over the Dock, which it floats above.
        navigator.maxHeight = top - screen.frame.minY - 8
        navigator.anchor = center - x
        // The window is as wide and tall as the popover can get and never resizes, so the popover stays pinned under
        // the paw and grows or shrinks in place. Clicks on the clear part around it go through.
        window.setFrame(NSRect(x: x, y: top - navigator.maxHeight, width: PopoverMetrics.width, height: navigator.maxHeight), display: true)
    }

    /// The paw's place on screen, or nil when the system doesn't say where it is.
    private static func frame(of button: NSStatusBarButton?) -> NSRect? {
        guard let button, let window = button.window else { return nil }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return NSScreen.screens.contains { $0.frame.intersects(frame) } ? frame : nil
    }

    /// A hidden page stays alive, so the two that poll while they show are told when the popover comes and goes.
    private func watch(_ shown: Bool) {
        model.cables.watching = shown && navigator.selection == .cables
        model.scrolling.watching = shown && navigator.selection == .scrolling
    }

    private func escape() {
        if navigator.selection != nil { navigator.go(nil) } else { close() }
    }

    func windowDidResignKey(_ notification: Notification) {
        // A popover opened from a page takes key and mustn't close what it came from.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen, let window = self.window, !window.isKeyWindow else { return }
            if NSApp.windows.contains(where: { $0.isKeyWindow && $0.parent === window }) { return }
            self.close()
        }
    }

    private func installMonitors() {
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clickedAway = Date()
                self?.close()
            }
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let key = event
            let handled = MainActor.assumeIsolated { self?.handle(key) ?? false }
            return handled ? nil : event
        } as Any)
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                                                       queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.window === window else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command) else { return false }
        // Gremlin has no main menu, and without one nothing sends these to a text field.
        let edit: Selector? = switch (Int(event.keyCode), flags) {
        case (kVK_ANSI_X, .command): #selector(NSText.cut(_:))
        case (kVK_ANSI_C, .command): #selector(NSText.copy(_:))
        case (kVK_ANSI_V, .command): #selector(NSText.paste(_:))
        case (kVK_ANSI_A, .command): #selector(NSText.selectAll(_:))
        case (kVK_ANSI_Z, .command): Selector(("undo:"))
        case (kVK_ANSI_Z, [.command, .shift]): Selector(("redo:"))
        default: nil
        }
        if let edit { return NSApp.sendAction(edit, to: nil, from: nil) }
        guard flags == .command else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "[": navigator.go(nil)
        case ",": navigator.go(.settings)
        case "w": close()
        case "q": model.perform(.quit)
        default: return false
        }
        return true
    }
}

// MARK: - Root

struct PopoverRoot: View {
    @ObservedObject var model: MenuModel
    @ObservedObject var navigator: Navigator
    @ObservedObject var recordings: Recordings
    var resized: () -> Void = {}

    private var height: CGFloat {
        let wanted = navigator.selection == nil ? HomeScreen.height(model) : PopoverMetrics.height
        return min(wanted, navigator.maxHeight)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PopoverMetrics.radius, style: .continuous)
        let width = navigator.selection == nil ? PopoverMetrics.home : PopoverMetrics.width
        ScreenHost()
            .frame(width: width, height: height, alignment: .topLeading)
            .background(PopoverBackdrop())
            .clipShape(shape)
            .overlay { shape.strokeBorder(Palette.stroke, lineWidth: 1) }
            .padding(.leading, min(max(0, navigator.anchor - width / 2), PopoverMetrics.width - width))
            .onChange(of: height) { _, _ in resized() }
            .onChange(of: width) { _, _ in resized() }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .tint(Palette.accent)
            .environmentObject(model)
            .environmentObject(navigator)
            .environmentObject(recordings)
            .environmentObject(model.links)
            .environmentObject(model.drives)
            .environmentObject(model.displays)
            .environmentObject(model.scrolling)
            .environmentObject(model.vpn)
            .environmentObject(model.macSync)
            .environmentObject(model.cables)
    }
}

/// A heavy blur of what's behind the popover, under its own gray.
private struct PopoverBackdrop: View {
    var body: some View {
        ZStack {
            Blur()
            Palette.window
        }
    }

    private struct Blur: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .popover
            view.blendingMode = .behindWindow
            view.state = .active
            // A layer's corner radius doesn't clip a behind-window blur, a mask image does.
            view.maskImage = .roundedMask(radius: PopoverMetrics.radius)
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

private struct ScreenHost: View {
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        // Only the new content fades in. The popover takes its new size at once, like the blur behind it.
        ZStack(alignment: .top) {
            screen
                .frame(width: navigator.selection == nil ? PopoverMetrics.home : PopoverMetrics.width)
                .frame(maxHeight: .infinity, alignment: .top)
                .id(navigator.selection)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .animation(.easeOut(duration: Motion.reduced ? 0 : 0.12), value: navigator.selection)
    }

    @ViewBuilder private var screen: some View {
        switch navigator.selection {
        case nil: HomeScreen()
        case .meetings: MeetingsScreen()
        case .tools: ToolsScreen()
        case .keepAwake: KeepAwakeScreen()
        case .displays: DisplaysScreen()
        case .restart: RestartScreen()
        case .fixes: FixesScreen()
        case .ipad: IPadScreen()
        case .universalControl: UniversalControlScreen()
        case .phone: PhoneScreen()
        case .scrolling: ScrollingScreen()
        case .cables: CablesScreen()
        case .links: LinksScreen()
        case .drives: DrivesScreen()
        case .vpn: VPNScreen()
        case .sync: SyncScreen()
        case .settings: SettingsScreen()
        }
    }
}

// MARK: - Page frame

/// A module's page: one row holding the way back, its title and main actions, and the content below. Content that
/// fits stays put so columns can reach the bottom; taller content scrolls.
struct ScreenCard<Trailing: View, Content: View>: View {
    let module: Module
    var scrolls = true
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    private static var inset: CGFloat { 14 }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(module: module) { trailing }
            Group {
                if scrolls {
                    ViewThatFits(in: .vertical) {
                        padded.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        ScrollView(.vertical) { padded }.scrollIndicators(.automatic)
                    }
                } else {
                    padded.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
    }

    private var padded: some View {
        content.padding([.horizontal, .bottom], Self.inset).padding(.top, 2)
    }
}

struct ScreenHeader<Trailing: View>: View {
    let module: Module
    @ViewBuilder var trailing: Trailing
    @EnvironmentObject private var navigator: Navigator

    var body: some View {
        HStack(spacing: 10) {
            Button { navigator.go(nil) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Palette.well2))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .help("Back to Home  ⌘[")
            .accessibilityLabel("Back to Home")
            VStack(alignment: .leading, spacing: 0) {
                Text(module.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(module.blurb).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 14)
        .frame(height: 56)
    }
}

/// A note for a page's header, like the time Keep Awake ends.
struct HeaderNote: View {
    let text: String
    var symbol = "clock.fill"

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 11).frame(height: 26)
            .background(Capsule().fill(Palette.well2))
    }
}
