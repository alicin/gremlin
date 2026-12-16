import AppKit
import SystemConfiguration

/// What ~/.config/gremlin/sync.json asks for: the Macs, the folders Syncthing keeps the same on each, and the git repos
/// Gremlin fast-forwards. The file is the same on every Mac, and each Mac finds itself in it by its local host name.
struct SyncConfig: Decodable, Equatable {
    struct Device: Decodable, Equatable {
        var id: String
        var addresses: [String]
    }

    struct Folder: Decodable, Equatable {
        var id: String
        var path: String
        /// Set up only once this exists, such as a repo that isn't cloned here yet.
        var needs: String?
        /// Octal, like "700".
        var mode: String?
        var ignore: [String] = []
        /// Keep replaced and deleted files this long in the folder's .stversions.
        var keepDays: Int?
        var maxConflicts: Int?
        var watch: Bool?
        var rescanSeconds: Int?

        var url: URL { SyncConfig.expand(path) }
        var name: String { url.lastPathComponent }
    }

    struct Pull: Decodable, Equatable {
        /// Repos, or globs of repos like ~/src/*.
        var repos: [String]
        var everyMinutes: Int?
    }

    var devices: [String: Device]
    var allowedNetworks: [String]?
    var folders: [Folder] = []
    var pull: Pull?

    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/gremlin/sync.json")

    static func expand(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    static func load() -> Result<SyncConfig, SyncProblem>? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return .success(try JSONDecoder().decode(SyncConfig.self, from: data))
        } catch {
            return .failure(SyncProblem("sync.json doesn't read: \(Self.describe(error))"))
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        switch error {
        case .keyNotFound(let key, let context): return "\(Self.at(context.codingPath + [key])) is missing"
        case .typeMismatch(_, let context), .valueNotFound(_, let context): return "\(Self.at(context.codingPath)) is the wrong type"
        case .dataCorrupted(let context): return context.debugDescription
        @unknown default: return error.localizedDescription
        }
    }

    private static func at(_ path: [CodingKey]) -> String {
        path.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
    }
}

struct SyncProblem: Error, Equatable {
    var text: String
    init(_ text: String) { self.text = text }
}

struct SyncPeer: Equatable, Identifiable {
    var id: String
    var name: String
    var connected = false
    var address: String?
    var paused = false
    /// How much of what this Mac has the peer has too, in percent.
    var completion: Double?

    var place: String? {
        guard let address else { return nil }
        if address.contains("100.") || address.contains("fd7a:115c") { return "over Tailscale" }
        if address.contains("fe80:") || address.contains("192.168.") || address.contains(".local") { return "on the local network" }
        return nil
    }
}

struct SyncFolder: Equatable, Identifiable {
    var id: String
    var url: URL
    /// Why it isn't set up on this Mac.
    var skipped: String?
    var state = ""
    var files = 0
    var bytes: Int64 = 0
    var needFiles = 0
    var errors = 0
    var peerCompletion: Double?
    var conflicts: [URL] = []

    var syncing: Bool { state.hasPrefix("sync") || needFiles > 0 }
}

struct SyncSnapshot: Equatable {
    var running = false
    var myID: String?
    var peers: [SyncPeer] = []
    var folders: [SyncFolder] = []
}

struct PullEvent: Codable, Equatable, Identifiable {
    var id = UUID()
    var date: Date
    var repo: String
    var text: String
    var problem = false
}

struct HeldRepo: Codable, Equatable, Identifiable {
    var path: String
    var message: String

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

// Syncthing's REST API on this Mac. Its key is in its own config file, readable only by this user.
enum Syncthing {
    static let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Syncthing")
    static let configFile = home.appendingPathComponent("config.xml")
    static let gui = URL(string: "http://127.0.0.1:8384")!
    static let brews = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    static var brew: String? { brews.first { FileManager.default.isExecutableFile(atPath: $0) } }

    static var binary: String? {
        brews.map { ($0 as NSString).deletingLastPathComponent + "/syncthing" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func key() -> String? {
        guard let text = try? String(contentsOf: configFile, encoding: .utf8),
              let range = text.range(of: "<apikey>[^<]+</apikey>", options: .regularExpression) else { return nil }
        return String(text[range].dropFirst(8).dropLast(9))
    }

    struct Failure: Error {
        var status: Int
        var text: String
    }

    @discardableResult
    static func call(_ method: String, _ path: String, _ body: Any? = nil, timeout: TimeInterval = 10) async throws -> Any? {
        guard let key = key() else { throw Failure(status: 0, text: "Syncthing has no config yet") }
        var request = URLRequest(url: gui.appendingPathComponent("rest/" + path.split(separator: "?", maxSplits: 1)[0]), timeoutInterval: timeout)
        if let query = path.split(separator: "?", maxSplits: 1).dropFirst().first, var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false) {
            parts.percentEncodedQuery = String(query)
            request.url = parts.url
        }
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "X-API-Key")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure(status: status, text: String(decoding: data, as: UTF8.self)) }
        return data.isEmpty ? nil : try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func object(_ path: String) async throws -> [String: Any] {
        try await call("GET", path) as? [String: Any] ?? [:]
    }

    static func alive() async -> Bool {
        (try? await call("GET", "system/ping", timeout: 2)) != nil
    }

    /// Never announced, relayed or reported anywhere: it only ever talks to the listed Macs.
    static let lockdown: [String: Any] = [
        "listenAddresses": ["tcp://0.0.0.0:22000", "quic://0.0.0.0:22000"],
        "globalAnnounceEnabled": false,
        "localAnnounceEnabled": false,
        "relaysEnabled": false,
        "natEnabled": false,
        "startBrowser": false,
        "urAccepted": -1,
        "autoUpgradeIntervalH": 0,
        "crashReportingEnabled": false,
    ]

    /// Before the first start, so it never announces itself or reaches for a relay even once.
    static func lockDownConfigFile() throws {
        var text = try String(contentsOf: configFile, encoding: .utf8)
        let listen = (lockdown["listenAddresses"] as! [String]).map { "<listenAddress>\($0)</listenAddress>" }.joined()
        text = text.replacingOccurrences(of: "<listenAddress>default</listenAddress>", with: listen)
        for (key, value) in lockdown where key != "listenAddresses" {
            let v = (value as? Bool).map { $0 ? "true" : "false" } ?? "\(value)"
            text = text.replacingOccurrences(of: "<\(key)>[^<]*</\(key)>", with: "<\(key)>\(v)</\(key)>", options: .regularExpression)
        }
        try text.write(to: configFile, atomically: true, encoding: .utf8)
    }
}

// Keeps this Mac in step with the others listed in sync.json: Syncthing for folders that must never go through GitHub,
// and a fast-forward of every listed git repo now and then, so work committed and pushed on one Mac is waiting on the next.
@MainActor
final class Sync: ObservableObject {
    enum Phase: Equatable {
        /// No sync.json on this Mac.
        case unconfigured
        case notInstalled
        case installing
        case starting
        case running
    }

    @Published private(set) var config: SyncConfig?
    @Published private(set) var phase = Phase.unconfigured
    @Published private(set) var snapshot = SyncSnapshot()
    @Published private(set) var problem: SyncProblem?
    @Published private(set) var held: [HeldRepo] = []
    @Published private(set) var events: [PullEvent] = []
    @Published private(set) var lastPull: Date?
    @Published private(set) var pulling = false
    @Published private(set) var repoCount = 0
    @Published var autoPull: Bool { didSet { UserDefaults.standard.set(autoPull, forKey: Self.autoPullKey) } }

    static let autoPullKey = "syncAutoPull"
    let thisMac = SCDynamicStoreCopyLocalHostName(nil) as String? ?? "This Mac"

    private let stateFile: URL
    private var timer: Timer?
    private var applying = false
    private var refreshing = false
    private var conflictsCheckedAt = Date.distantPast
    private var configDate: Date?
    private var conflicts: [String: [URL]] = [:]

    init(folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Gremlin")) {
        stateFile = folder.appendingPathComponent("sync-state.json")
        UserDefaults.standard.register(defaults: [Self.autoPullKey: true])
        autoPull = UserDefaults.standard.bool(forKey: Self.autoPullKey)
        if let data = try? Data(contentsOf: stateFile), let state = try? JSONDecoder().decode(Saved.self, from: data) {
            held = state.held
            events = state.events
            lastPull = state.lastPull
        }
    }

    var configured: Bool { config != nil }
    var me: SyncConfig.Device? { config?.devices[thisMac] }
    var pullEvery: TimeInterval { TimeInterval(max(1, config?.pull?.everyMinutes ?? 15) * 60) }
    var peersOnline: [SyncPeer] { snapshot.peers.filter(\.connected) }
    var conflictCount: Int { snapshot.folders.reduce(0) { $0 + $1.conflicts.count } }
    var folderErrors: Int { snapshot.folders.reduce(0) { $0 + $1.errors } }
    var paused: Bool { !snapshot.peers.isEmpty && snapshot.peers.allSatisfy(\.paused) }
    var syncingFiles: Bool { snapshot.folders.contains(where: \.syncing) }

    /// Something here needs a look.
    var trouble: Bool {
        guard configured else { return false }
        return problem != nil || phase == .notInstalled || (phase == .running && !snapshot.running) || !held.isEmpty || conflictCount > 0 || folderErrors > 0
    }

    func start() {
        load()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pullSoon(after: 30) }
        }
        pullSoon(after: 20)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Reads sync.json again and sets Syncthing up to match it.
    func load() {
        configDate = Self.modified()
        switch SyncConfig.load() {
        case nil:
            config = nil
            phase = .unconfigured
            problem = nil
        case .failure(let failure):
            config = nil
            phase = .unconfigured
            problem = failure
        case .success(let loaded):
            config = loaded
            problem = nil
            schedule()
            apply()
        }
    }

    private static func modified() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: SyncConfig.url.resolvingSymlinksInPath().path))?[.modificationDate] as? Date
    }

    func refresh() {
        if Self.modified() != configDate { load() }
        guard let config, phase != .installing, !refreshing else { return }
        refreshing = true
        let me = thisMac
        let scanConflicts = Date().timeIntervalSince(conflictsCheckedAt) > 60
        Task {
            var snapshot = await Self.read(config, me: me)
            if scanConflicts {
                conflictsCheckedAt = Date()
                let folders = snapshot.folders.filter { $0.skipped == nil }.map(\.url)
                conflicts = await Task.detached(priority: .utility) { Self.findConflicts(in: folders) }.value
            }
            for index in snapshot.folders.indices {
                snapshot.folders[index].conflicts = conflicts[snapshot.folders[index].url.path] ?? []
            }
            if self.snapshot != snapshot { self.snapshot = snapshot }
            if phase == .starting, snapshot.running { phase = .running }
            refreshing = false
            repoCount = Self.repos(config).count
        }
    }

    func apply() {
        guard let config, !applying else { return }
        guard Syncthing.binary != nil else {
            phase = .notInstalled
            return
        }
        applying = true
        if phase != .running { phase = .starting }
        let me = thisMac
        Task {
            let result = await Self.apply(config, me: me)
            applying = false
            switch result {
            case .success:
                phase = .running
                problem = nil
            case .failure(let failure):
                problem = failure
                if !(await Syncthing.alive()) { phase = .starting }
            }
            refresh()
        }
    }

    func install() {
        guard let brew = Syncthing.brew else {
            problem = SyncProblem("Homebrew isn't installed, and Gremlin installs Syncthing with it")
            return
        }
        phase = .installing
        Task {
            let result = await Command.run(brew, ["install", "syncthing"], timeout: 900, environment: Self.environment)
            if !result.ok { problem = SyncProblem("Couldn't install Syncthing: \(result.output.split(separator: "\n").last ?? "brew failed")") }
            phase = Syncthing.binary == nil ? .notInstalled : .starting
            apply()
        }
    }

    func setPaused(_ paused: Bool) {
        let peers = snapshot.peers
        for index in snapshot.peers.indices { snapshot.peers[index].paused = paused }
        Task {
            for peer in peers { _ = try? await Syncthing.call("PATCH", "config/devices/\(peer.id)", ["paused": paused]) }
            refresh()
        }
    }

    func rescan() {
        Task {
            _ = try? await Syncthing.call("POST", "db/scan")
            conflictsCheckedAt = .distantPast
            refresh()
        }
    }

    func dismissProblem() { problem = nil }

    func forget(_ repo: HeldRepo) {
        held.removeAll { $0.id == repo.id }
        save()
    }

    // MARK: Pulling

    func pullNow() { pull(force: true) }

    private func schedule() {
        timer?.invalidate()
        let timer = Timer(timeInterval: pullEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pull(force: false) }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func pullSoon(after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.pull(force: false) }
    }

    private func pull(force: Bool) {
        guard let config, !pulling, force || autoPull else { return }
        // A wake and the timer can land together.
        if !force, let lastPull, Date().timeIntervalSince(lastPull) < 120 { return }
        pulling = true
        let repos = Self.repos(config)
        repoCount = repos.count
        let before = Dictionary(uniqueKeysWithValues: held.map { ($0.path, $0.message) })
        Task {
            var stillHeld: [HeldRepo] = []
            var news: [PullEvent] = []
            for repo in repos {
                let (message, isProblem) = await Self.pullOne(repo)
                let name = repo.lastPathComponent
                if isProblem, let message {
                    stillHeld.append(HeldRepo(path: repo.path, message: message))
                    // A repo stuck for days would otherwise say so every 15 minutes.
                    if before[repo.path] != message { news.append(PullEvent(date: Date(), repo: name, text: message, problem: true)) }
                } else if let message {
                    news.append(PullEvent(date: Date(), repo: name, text: message))
                }
            }
            for event in news { Log.write("Sync: \(event.repo): \(event.text)") }
            held = stillHeld
            events = Array((news.reversed() + events).prefix(40))
            lastPull = Date()
            pulling = false
            save()
        }
    }

    nonisolated static let environment = [
        "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=10",
    ]

    nonisolated static func repos(_ config: SyncConfig) -> [URL] {
        var seen = Set<String>()
        var found: [URL] = []
        for pattern in config.pull?.repos ?? [] {
            for path in glob(SyncConfig.expand(pattern).path + "/.git") {
                let repo = URL(fileURLWithPath: path).deletingLastPathComponent()
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue, seen.insert(repo.path).inserted else { continue }
                found.append(repo)
            }
        }
        return found
    }

    private nonisolated static func glob(_ pattern: String) -> [String] {
        var result = glob_t()
        defer { globfree(&result) }
        guard Darwin.glob(pattern, 0, nil, &result) == 0 else { return [] }
        return (0..<Int(result.gl_pathc)).compactMap { result.gl_pathv[$0].map { String(cString: $0) } }.sorted()
    }

    private nonisolated static func git(_ repo: URL, _ arguments: [String], timeout: TimeInterval = 15) async -> (ok: Bool, output: String) {
        await Command.run("/usr/bin/git", ["-C", repo.path] + arguments, timeout: timeout, environment: environment)
    }

    /// Fast-forwards one repo, never merging, committing or pushing. Gives what happened, if anything, and whether
    /// the repo is held back.
    nonisolated static func pullOne(_ repo: URL) async -> (String?, Bool) {
        let git = repo.appendingPathComponent(".git")
        if ["MERGE_HEAD", "rebase-merge", "rebase-apply"].contains(where: { FileManager.default.fileExists(atPath: git.appendingPathComponent($0).path) }) {
            return ("skipped, a merge or rebase is in progress", true)
        }
        guard await Self.git(repo, ["rev-parse", "--abbrev-ref", "@{u}"]).ok else { return (nil, false) }
        let before = await Self.git(repo, ["rev-parse", "HEAD"]).output
        let pulled = await Self.git(repo, ["pull", "--ff-only", "--quiet"], timeout: 90)
        guard pulled.ok else {
            let lines = pulled.output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            let blocking = lines.filter { $0.hasPrefix("\t") }.map { $0.trimmingCharacters(in: .whitespaces) }
            if !blocking.isEmpty { return ("waiting, uncommitted edits here touch \(blocking.joined(separator: ", "))", true) }
            return (lines.last ?? "failed", true)
        }
        let after = await Self.git(repo, ["rev-parse", "HEAD"]).output
        return after == before ? (nil, false) : ("\(before.prefix(7))..\(after.prefix(7))", false)
    }

    // MARK: Syncthing

    private struct Saved: Codable {
        var held: [HeldRepo]
        var events: [PullEvent]
        var lastPull: Date?
    }

    private func save() {
        let saved = Saved(held: held, events: events, lastPull: lastPull)
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: stateFile, options: .atomic)
    }

    nonisolated static func apply(_ config: SyncConfig, me: String) async -> Result<Void, SyncProblem> {
        guard let mine = config.devices[me] else {
            return .failure(SyncProblem("sync.json has no device called \(me), this Mac's local host name"))
        }
        guard let binary = Syncthing.binary else { return .failure(SyncProblem("Syncthing isn't installed")) }
        let fm = FileManager.default
        if !fm.fileExists(atPath: Syncthing.configFile.path) {
            let made = await Command.run(binary, ["generate", "--no-port-probing"], timeout: 60, environment: ["STNODEFAULTFOLDER": "1"])
            guard made.ok else { return .failure(SyncProblem("Syncthing couldn't make its config: \(Command.firstLine(made.output))")) }
            do { try Syncthing.lockDownConfigFile() } catch { return .failure(SyncProblem("Syncthing's config couldn't be locked down: \(error.localizedDescription)")) }
        }
        if !(await Syncthing.alive()) {
            guard let brew = Syncthing.brew else { return .failure(SyncProblem("Syncthing isn't running and Homebrew isn't there to start it")) }
            _ = await Command.run(brew, ["services", "start", "syncthing"], timeout: 60, environment: environment)
            var up = false
            for _ in 0..<30 where !up {
                try? await Task.sleep(for: .seconds(1))
                up = await Syncthing.alive()
            }
            guard up else { return .failure(SyncProblem("Syncthing didn't come up on 127.0.0.1:8384")) }
        }
        do {
            try await Syncthing.call("PATCH", "config/options", Syncthing.lockdown)
            let myID = try await Syncthing.object("system/status")["myID"] as? String ?? ""
            guard myID == mine.id else {
                return .failure(SyncProblem("This Mac's Syncthing ID is \(myID), not the one sync.json lists for \(me)"))
            }
            for (name, device) in config.devices {
                let peer = name != me
                try await put("config/devices/\(device.id)", defaults: "config/defaults/device", [
                    "deviceID": device.id, "name": name, "addresses": peer ? device.addresses : ["dynamic"],
                    "allowedNetworks": peer ? config.allowedNetworks ?? [] : [], "autoAcceptFolders": false,
                ])
            }
            let wanted = Set(config.folders.map(\.id))
            for existing in try await Syncthing.call("GET", "config/folders") as? [[String: Any]] ?? [] {
                guard let id = existing["id"] as? String, !wanted.contains(id) else { continue }
                // Only Syncthing forgets it: the files stay where they are.
                try await Syncthing.call("DELETE", "config/folders/\(id)")
                Log.write("Sync: dropped folder \(id), its files left in place")
            }
            let devices = config.devices.values.map { ["deviceID": $0.id, "introducedBy": "", "encryptionPassword": ""] }.sorted { $0["deviceID"]! < $1["deviceID"]! }
            for folder in config.folders {
                if let needs = folder.needs, !fm.fileExists(atPath: SyncConfig.expand(needs).path) { continue }
                try writeIgnore(folder)
                var fields: [String: Any] = [
                    "id": folder.id, "label": folder.id, "path": folder.url.path, "type": "sendreceive", "devices": devices,
                    "maxConflicts": folder.maxConflicts ?? 10, "fsWatcherEnabled": folder.watch ?? true,
                    "rescanIntervalS": folder.rescanSeconds ?? 3600,
                ]
                if let days = folder.keepDays {
                    fields["versioning"] = ["type": "trashcan", "params": ["cleanoutDays": String(days)]]
                }
                try await put("config/folders/\(folder.id)", defaults: "config/defaults/folder", fields)
            }
            return .success(())
        } catch let failure as Syncthing.Failure {
            return .failure(SyncProblem("Syncthing said no (\(failure.status)): \(Command.firstLine(failure.text))"))
        } catch {
            return .failure(SyncProblem("Syncthing: \(error.localizedDescription)"))
        }
    }

    /// Writes only what differs, since a folder or device Syncthing is handed again restarts and drops its connection.
    private nonisolated static func put(_ path: String, defaults: String, _ fields: [String: Any]) async throws {
        let existing = try? await Syncthing.object(path)
        var merged = existing?.isEmpty == false ? existing! : try await Syncthing.object(defaults)
        for (key, value) in fields {
            if key == "versioning", var current = merged[key] as? [String: Any], let wanted = value as? [String: Any] {
                for (k, v) in wanted { current[k] = v }
                merged[key] = current
            } else {
                merged[key] = value
            }
        }
        if let existing, NSDictionary(dictionary: existing).isEqual(to: merged) { return }
        try await Syncthing.call("PUT", path, merged)
    }

    private nonisolated static func writeIgnore(_ folder: SyncConfig.Folder) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder.url, withIntermediateDirectories: true)
        if let mode = folder.mode.flatMap({ Int($0, radix: 8) }) {
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.url.path)
        }
        let file = folder.url.appendingPathComponent(".stignore")
        let text = folder.ignore.map { $0 + "\n" }.joined()
        if (try? String(contentsOf: file, encoding: .utf8)) != text { try text.write(to: file, atomically: true, encoding: .utf8) }
    }

    nonisolated static func read(_ config: SyncConfig, me: String) async -> SyncSnapshot {
        var snapshot = SyncSnapshot()
        let fm = FileManager.default
        let others = config.devices.filter { $0.key != me }.sorted { $0.key < $1.key }
        snapshot.peers = others.map { SyncPeer(id: $0.value.id, name: $0.key) }
        snapshot.folders = config.folders.map { folder in
            var state = SyncFolder(id: folder.id, url: folder.url)
            if let needs = folder.needs, !fm.fileExists(atPath: SyncConfig.expand(needs).path) {
                state.skipped = "\((needs as NSString).abbreviatingWithTildeInPath) isn't on this Mac"
            }
            return state
        }
        guard await Syncthing.alive() else { return snapshot }
        snapshot.running = true
        snapshot.myID = try? await Syncthing.object("system/status")["myID"] as? String
        let connections = (try? await Syncthing.object("system/connections"))?["connections"] as? [String: [String: Any]] ?? [:]
        let devices = (try? await Syncthing.call("GET", "config/devices") as? [[String: Any]]) ?? []
        for index in snapshot.peers.indices {
            let id = snapshot.peers[index].id
            let connection = connections[id] ?? [:]
            snapshot.peers[index].connected = connection["connected"] as? Bool ?? false
            snapshot.peers[index].address = connection["address"] as? String
            snapshot.peers[index].paused = devices.first { $0["deviceID"] as? String == id }?["paused"] as? Bool ?? false
            snapshot.peers[index].completion = (try? await Syncthing.object("db/completion?device=\(id)"))?["completion"] as? Double
        }
        let configured = Set(((try? await Syncthing.call("GET", "config/folders") as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String })
        let peer = snapshot.peers.first?.id
        for index in snapshot.folders.indices where snapshot.folders[index].skipped == nil {
            let id = snapshot.folders[index].id
            guard configured.contains(id) else {
                snapshot.folders[index].skipped = "Not set up in Syncthing yet"
                continue
            }
            guard let status = try? await Syncthing.object("db/status?folder=\(id)") else { continue }
            snapshot.folders[index].state = status["state"] as? String ?? ""
            snapshot.folders[index].files = status["localFiles"] as? Int ?? 0
            snapshot.folders[index].bytes = (status["localBytes"] as? NSNumber)?.int64Value ?? 0
            snapshot.folders[index].needFiles = status["needFiles"] as? Int ?? 0
            snapshot.folders[index].errors = (status["errors"] as? Int ?? 0) + (status["pullErrors"] as? Int ?? 0)
            if let peer {
                snapshot.folders[index].peerCompletion = (try? await Syncthing.object("db/completion?folder=\(id)&device=\(peer)"))?["completion"] as? Double
            }
        }
        return snapshot
    }

    /// The copies Syncthing keeps when both Macs changed the same file, named like notes.sync-conflict-20261217-101112-ABCDEFG.md.
    nonisolated static func findConflicts(in folders: [URL]) -> [String: [URL]] {
        var found: [String: [URL]] = [:]
        for folder in folders {
            guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { continue }
            var here: [URL] = []
            for case let url as URL in walk {
                if url.lastPathComponent == ".stversions" || url.lastPathComponent == ".git" {
                    walk.skipDescendants()
                } else if url.lastPathComponent.contains(".sync-conflict-") {
                    here.append(url)
                    if here.count >= 50 { break }
                }
            }
            found[folder.path] = here
        }
        return found
    }
}
