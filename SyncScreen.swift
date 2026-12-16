import AppKit
import SwiftUI

private typealias Row = DevicesParts.Row

// The Sync page: the other Macs and the folders Syncthing keeps in step on the left, the repos Gremlin pulls on the right.
struct SyncScreen: View {
    @EnvironmentObject private var sync: Sync

    var body: some View {
        ScreenCard(module: .sync) {
            HeaderNote(text: SyncText.headline(sync), symbol: sync.trouble ? "exclamationmark.triangle.fill" : Module.sync.symbol)
        } content: {
            VStack(spacing: 14) {
                if let problem = sync.problem { SyncProblemLine(text: problem.text) { sync.dismissProblem() } }
                switch sync.phase {
                case .unconfigured: SyncSetup()
                case .notInstalled, .installing: SyncInstall()
                case .starting, .running:
                    HStack(alignment: .top, spacing: 18) {
                        SyncFilesWell().frame(maxWidth: .infinity, maxHeight: .infinity)
                        SyncReposWell().frame(width: 330).frame(maxHeight: .infinity)
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                sync.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

enum SyncText {
    @MainActor static func headline(_ sync: Sync) -> String {
        switch sync.phase {
        case .unconfigured: return "Not set up"
        case .notInstalled: return "Needs Syncthing"
        case .installing: return "Installing Syncthing…"
        case .starting: return "Starting…"
        case .running: break
        }
        if !sync.snapshot.running { return "Syncthing isn't running" }
        if sync.paused { return "Paused" }
        if !sync.held.isEmpty { return sync.held.count == 1 ? "1 repo held back" : "\(sync.held.count) repos held back" }
        if sync.conflictCount > 0 { return sync.conflictCount == 1 ? "1 conflict" : "\(sync.conflictCount) conflicts" }
        let online = sync.peersOnline
        if sync.snapshot.peers.isEmpty { return "No other Mac in sync.json" }
        if online.isEmpty { return sync.snapshot.peers.count == 1 ? "\(sync.snapshot.peers[0].name) is away" : "No Mac in reach" }
        if sync.syncingFiles { return "Syncing…" }
        return online.count == 1 ? "In step with \(online[0].name)" : "In step with \(online.count) Macs"
    }

    static func ago(_ date: Date?) -> String {
        guard let date else { return "not yet" }
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) h ago" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func folder(_ folder: SyncFolder) -> String {
        if let skipped = folder.skipped { return skipped }
        if folder.errors > 0 { return folder.errors == 1 ? "1 file won't sync" : "\(folder.errors) files won't sync" }
        let size = ByteCountFormatter.string(fromByteCount: folder.bytes, countStyle: .file)
        let files = "\(folder.files.formatted()) \(folder.files == 1 ? "file" : "files") · \(size)"
        switch folder.state {
        case "": return files
        case "idle":
            if let peer = folder.peerCompletion, peer < 99.95 { return "\(files) · the other Mac is \(Int(peer))% there" }
            return "Up to date · \(files)"
        case "scanning", "scan-waiting": return "Looking for changes · \(files)"
        case "syncing", "sync-waiting", "sync-preparing": return folder.needFiles > 0 ? "Fetching \(folder.needFiles.formatted()) files" : "Syncing…"
        case "error": return "Stopped with an error"
        default: return folder.state.capitalized
        }
    }

    static func peer(_ peer: SyncPeer) -> String {
        if peer.paused { return "Paused" }
        guard peer.connected else { return "Not connected" }
        var parts = ["Connected" + (peer.place.map { " " + $0 } ?? "")]
        if let completion = peer.completion, completion < 99.95 { parts.append("\(Int(completion))% in step") }
        return parts.joined(separator: " · ")
    }
}

private struct SyncProblemLine: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Ink.coral)
            Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Ink.coral).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            Button("OK", action: dismiss).buttonStyle(CapsuleButton(neutral: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.coral.opacity(0.12)))
    }
}

private struct SyncSetup: View {
    @EnvironmentObject private var sync: Sync

    private static let example = """
    {
      "devices": {
        "studio": { "id": "SYNCTHING-ID", "addresses": ["tcp://studio.local:22000"] },
        "laptop": { "id": "SYNCTHING-ID", "addresses": ["tcp://laptop.local:22000"] }
      },
      "allowedNetworks": ["192.168.1.0/24"],
      "folders": [
        { "id": "notes", "path": "~/Notes", "ignore": ["(?d).DS_Store"], "keepDays": 30 }
      ],
      "pull": { "repos": ["~/src/*"], "everyMinutes": 15 }
    }
    """

    var body: some View {
        Well(padding: 22, fill: true) {
            HStack(alignment: .top, spacing: 16) {
                IconTile(symbol: Module.sync.symbol, tint: Module.sync.tint, size: 46)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Keep your Macs in step").font(.system(size: 18, weight: .bold))
                    Text("Gremlin runs Syncthing for folders that should only ever go Mac to Mac, and fast-forwards your git repos so what you push on one Mac is waiting on the other. Each Mac finds itself in the file by its local host name, \(sync.thisMac).")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Put the same sync.json in ~/.config/gremlin on every Mac:")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).padding(.top, 4)
                    Text(Self.example)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.well2))
                    HStack {
                        Spacer()
                        Button("Read sync.json Again") { sync.load() }.buttonStyle(CapsuleButton(tint: Module.sync.tint))
                    }
                }
            }
        }
    }
}

private struct SyncInstall: View {
    @EnvironmentObject private var sync: Sync

    var body: some View {
        Well(padding: 22, fill: true) {
            HStack(spacing: 16) {
                IconTile(symbol: "shippingbox.fill", tint: Module.sync.tint, size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Syncthing isn't installed").font(.system(size: 18, weight: .bold))
                    Text("Gremlin installs it from Homebrew and runs it as a login service, talking only to the Macs in sync.json.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if sync.phase == .installing {
                    DevicesParts.Spinner(tint: Module.sync.tint, size: 22, line: 2.5)
                } else {
                    Button("Install Syncthing") { sync.install() }.buttonStyle(CapsuleButton(tint: Module.sync.tint))
                }
            }
        }
    }
}

private struct SyncFilesWell: View {
    @EnvironmentObject private var sync: Sync

    var body: some View {
        let snapshot = sync.snapshot
        Well(fill: true) {
            DevicesParts.Heading(title: "Macs") {
                if let id = snapshot.myID {
                    Button { copy(id) } label: {
                        Text("This Mac: \(sync.thisMac) · \(id.prefix(7))").font(.system(size: 11.5)).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Copy this Mac's Syncthing ID")
                }
            }
            if !snapshot.running, sync.phase == .running {
                Row(symbol: "bolt.horizontal.circle", tint: Palette.warn, title: "Syncthing isn't running", detail: "Nothing syncs until it's back.") {
                    Button("Start") { sync.apply() }.buttonStyle(CapsuleButton(tint: Module.sync.tint))
                }
            }
            ForEach(snapshot.peers) { peer in
                Row(symbol: "laptopcomputer", tint: peer.connected && !peer.paused ? Module.sync.tint : Palette.slate, title: peer.name,
                    detail: SyncText.peer(peer)) {
                    ToggleSwitch(isOn: !peer.paused, tint: Module.sync.tint, label: "Sync with \(peer.name)") { sync.setPaused(!peer.paused) }
                        .help(peer.paused ? "Sync with \(peer.name) again" : "Pause syncing with \(peer.name)")
                }
            }
            DevicesParts.Heading(title: "Folders") {
                HStack(spacing: 12) {
                    link("Rescan") { sync.rescan() }.help("Look for changes in every folder now")
                    link("Syncthing", arrow: true) { NSWorkspace.shared.open(Syncthing.gui) }.help("Open Syncthing's own page")
                }
            }
            .padding(.top, 6)
            ScrollView(.vertical) {
                VStack(spacing: 12) {
                    if snapshot.folders.isEmpty {
                        Text("No folders in sync.json.").font(.system(size: 12.5)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(snapshot.folders) { SyncFolderRow(folder: $0) }
                }
            }
            .scrollIndicators(.automatic)
        }
    }

    private func link(_ title: String, arrow: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                if arrow { Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold)) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Module.sync.ink)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct SyncFolderRow: View {
    let folder: SyncFolder

    var body: some View {
        let warn = folder.errors > 0 || !folder.conflicts.isEmpty || folder.state == "error"
        let tint = folder.skipped != nil ? Palette.slate : warn ? Palette.warn : Module.sync.tint
        Row(symbol: folder.skipped != nil ? "folder.badge.minus" : folder.syncing ? "arrow.triangle.2.circlepath" : "folder.fill", tint: tint,
            title: folder.id, detail: SyncText.folder(folder)) {
            HStack(spacing: 8) {
                if !folder.conflicts.isEmpty {
                    Button(folder.conflicts.count == 1 ? "1 conflict" : "\(folder.conflicts.count) conflicts") {
                        NSWorkspace.shared.activateFileViewerSelecting(folder.conflicts)
                    }
                    .buttonStyle(CapsuleButton(tint: Palette.warn, soft: true))
                    .help("Both Macs changed these files. Syncthing kept the other version next to each, named .sync-conflict-…")
                }
                if folder.skipped == nil {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) } label: {
                        Image(systemName: "folder").font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(CapsuleButton(neutral: true))
                    .help("Show \((folder.url.path as NSString).abbreviatingWithTildeInPath) in Finder")
                }
            }
        }
    }
}

private struct SyncReposWell: View {
    @EnvironmentObject private var sync: Sync

    var body: some View {
        Well(fill: true) {
            DevicesParts.Heading(title: "Repos") {
                if sync.pulling {
                    DevicesParts.Spinner(tint: Module.sync.tint, size: 16)
                } else {
                    Button("Pull Now") { sync.pullNow() }.buttonStyle(CapsuleButton(tint: Module.sync.tint))
                        .help("Fast-forward every repo now")
                }
            }
            Row(symbol: "arrow.down.circle.fill", tint: sync.autoPull ? Module.sync.tint : Palette.slate, title: "Pull on their own",
                detail: "\(sync.repoCount) repos, every \(Int(sync.pullEvery / 60)) min") {
                ToggleSwitch(isOn: sync.autoPull, tint: Module.sync.tint, label: "Pull on their own") { sync.autoPull.toggle() }
            }
            .help("Only ever a fast-forward: Gremlin never merges, commits or pushes, and leaves a repo alone while your edits are in the way")
            if !sync.held.isEmpty {
                DevicesParts.Heading(title: "Held back") { EmptyView() }.padding(.top, 4)
                ForEach(sync.held) { repo in
                    Row(symbol: "exclamationmark.triangle.fill", tint: Palette.warn, title: repo.name, detail: repo.message) {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.path)]) } label: {
                            Image(systemName: "folder").font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(CapsuleButton(neutral: true))
                        .help("Show \((repo.path as NSString).abbreviatingWithTildeInPath) in Finder")
                    }
                }
            }
            DevicesParts.Heading(title: "Lately") {
                Text("Last pull \(SyncText.ago(sync.lastPull))").font(.system(size: 11.5)).foregroundStyle(.tertiary)
            }
            .padding(.top, 4)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 7) {
                    if sync.events.isEmpty {
                        Text("Nothing pulled yet.").font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    ForEach(sync.events) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(event.repo).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                            Text(event.text)
                                .font(.system(size: 11.5, design: event.problem ? .default : .monospaced))
                                .foregroundStyle(event.problem ? AnyShapeStyle(Ink.amber) : AnyShapeStyle(.secondary))
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text(SyncText.ago(event.date)).font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize()
                        }
                        .help(event.text)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
        }
    }
}
