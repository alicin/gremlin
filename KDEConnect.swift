import AppKit
import CryptoKit
import Network
import SystemConfiguration
import UserNotifications

// Talks to phones running the stock KDE Connect app, on the local network and over the tailnet: finding them,
// pairing, and keeping a connection to each. What travels over a connection is up to the features that register
// for a packet type with `on(_:_:)`.
@MainActor
final class KDEConnect: ObservableObject {
    struct Device: Identifiable, Equatable {
        enum Pairing: Equatable {
            case none
            /// This Mac asked, and waits for the phone.
            case asking(code: String)
            /// The phone asked, and the prompt is up.
            case asked(code: String)
        }

        var id: String
        var name: String
        var type: String
        var paired: Bool
        /// Where it's connected from, or nil while it's away.
        var address: String?
        var seen: Date?
        var pairing = Pairing.none

        var online: Bool { address != nil }
        var overTailnet: Bool { address.map(KDESockets.isTailnet) ?? false }

        var symbol: String {
            switch type {
            case "tablet": "ipad"
            case "desktop": "desktopcomputer"
            case "laptop": "laptopcomputer"
            case "tv": "tv"
            default: "smartphone"
            }
        }
    }

    private struct Stored: Codable {
        var id: String
        var name: String
        var type: String
        var certificate: Data
        var addresses: [String]
        var seen: Date?
    }

    private struct Request {
        let outgoing: Bool
        let code: String
        let timeout: DispatchWorkItem
    }

    // Read by the link threads.
    private final class Shared: @unchecked Sendable {
        private let lock = NSLock()
        private var _me: KDEMe?
        private var _pinned: [String: Data] = [:]

        var me: KDEMe? {
            get { lock.withLock { _me } }
            set { lock.withLock { _me = newValue } }
        }

        func pinned(_ id: String) -> Data? { lock.withLock { _pinned[id] } }
        func setPinned(_ pinned: [String: Data]) { lock.withLock { _pinned = pinned } }
    }

    @Published private(set) var devices: [Device] = []
    @Published private(set) var addresses: [String]
    @Published private(set) var problem: String?
    /// This Mac's name on the tailnet, for the phone's list of devices to reach by address.
    @Published private(set) var tailnetName: String?
    let name: String

    private let defaults = UserDefaults.standard
    private let shared = Shared()
    private let prompt = Prompt()
    private var stored: [String: Stored] = [:]
    private var links: [String: KDELink] = [:]
    private var connecting: Set<String> = []
    private var requests: [String: Request] = [:]
    private var handlers: [String: (String, [String: Any], KDEPayload?) -> Void] = [:]
    private var arrivals: [(String) -> Void] = []
    private var incoming: Set<String> = ["kdeconnect.ping"]
    private var outgoing: Set<String> = ["kdeconnect.ping"]
    private var tailnetPhones: [String] = []
    private var udp: Int32 = -1
    private var tcp: Int32 = -1
    private var bonjour: NetService?
    private var browser: NWBrowser?
    private var path: NWPathMonitor?
    private var lastPath: NWPath.Status?
    private var timer: Timer?
    private var announceSoon: DispatchWorkItem?
    private var started = false

    private static let devicesKey = "kdeConnectDevices"
    private static let addressesKey = "kdeConnectAddresses"
    private static let idKey = "kdeConnectID"

    init() {
        name = KDEPacket.cleanName(SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac")
        addresses = UserDefaults.standard.stringArray(forKey: Self.addressesKey) ?? []
        if let data = defaults.data(forKey: Self.devicesKey), let saved = try? JSONDecoder().decode([Stored].self, from: data) {
            stored = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        shared.setPinned(stored.mapValues(\.certificate))
        update()
    }

    // MARK: Starting

    func start() {
        guard !started else { return }
        started = true
        let saved = defaults.string(forKey: Self.idKey)
        // The keychain can put up a dialog, so the identity is read off the main thread.
        DispatchQueue.global(qos: .utility).async { [name] in
            let loaded = KDEIdentity.load(id: saved)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.begin(loaded, name: name) }
            }
        }
    }

    private func begin(_ loaded: Result<KDEIdentity, KDEError>, name: String) {
        let identity: KDEIdentity
        switch loaded {
        case .success(let made): identity = made
        case .failure(let error):
            problem = "Couldn't make this Mac's KDE Connect certificate: \(error)"
            Log.write("KDE Connect: \(error)")
            return update()
        }
        if identity.id != defaults.string(forKey: Self.idKey) {
            // Phones pinned the old certificate, so the old pairings can't work anymore.
            if !stored.isEmpty { Log.write("KDE Connect: made a new identity, so the \(stored.count) paired devices have to pair again") }
            stored = [:]
            save()
            defaults.set(identity.id, forKey: Self.idKey)
        }
        var me = KDEMe(deviceID: identity.id, name: name, type: Self.macType(), identity: identity.identity, certificate: identity.certificate,
                       tcpPort: KDESockets.port, incoming: incoming.sorted(), outgoing: outgoing.sorted())
        guard let port = openTCP() else {
            problem = "Another app is using KDE Connect's ports, maybe the KDE Connect app for the Mac."
            Log.write("KDE Connect: no free port in 1716–1764")
            return update()
        }
        me.tcpPort = port
        shared.me = me
        if !openUDP() {
            problem = "Another app is using port 1716, so phones on this network can't find this Mac."
            Log.write("KDE Connect: UDP port 1716 is taken")
        }
        advertise(me)
        watchNetwork()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.dropAll() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.woke() }
        }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Log.write("KDE Connect: listening on \(port) as \(name)")
        refreshTailnet { self.announce() }
        update()
    }

    private static func macType() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model).hasPrefix("MacBook") ? "laptop" : "desktop"
    }

    // MARK: What features use

    /// Packets of this type from a paired device go to the handler, with the device's ID.
    func on(_ type: String, _ handler: @escaping (String, [String: Any]) -> Void) {
        handlers[type] = { id, body, _ in handler(id, body) }
    }

    /// Like `on`, for packets that may offer a payload to `fetch`.
    func on(_ type: String, withPayload handler: @escaping (String, [String: Any], KDEPayload?) -> Void) {
        handlers[type] = handler
    }

    /// Downloads a payload a paired device offered, on a thread of its own. `progress` is called there with the bytes
    /// so far, and stops the download by returning false.
    func fetch(_ payload: KDEPayload, from id: String, into file: FileHandle,
               progress: @escaping @Sendable (Int64) -> Bool) async throws {
        guard let address = links[id]?.address, let pinned = stored[id]?.certificate, let me = shared.me else {
            throw KDEError("the device isn't connected")
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            Thread.detachNewThread {
                do {
                    try KDELink.fetch(payload, from: address, deviceID: id, pinned: pinned, me: me, into: file, progress: progress)
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    func name(of id: String) -> String {
        stored[id]?.name ?? links[id]?.name ?? "the phone"
    }

    /// Runs whenever a paired device connects, or a connected one pairs.
    func whenReady(_ handler: @escaping (String) -> Void) {
        arrivals.append(handler)
    }

    /// Tells devices that connect from now on what this Mac sends and takes.
    func declare(incoming types: [String] = [], outgoing more: [String] = []) {
        incoming.formUnion(types)
        outgoing.formUnion(more)
        if var me = shared.me {
            me.incoming = incoming.sorted()
            me.outgoing = outgoing.sorted()
            shared.me = me
        }
    }

    @discardableResult
    func send(_ type: String, _ body: [String: Any], to id: String) -> Bool {
        guard stored[id] != nil, let link = links[id] else { return false }
        return link.send(type, body)
    }

    /// Whether a connected, paired device said it takes this packet type.
    func accepts(_ type: String, _ id: String) -> Bool {
        stored[id] != nil && links[id]?.incoming.contains(type) == true
    }

    /// Sends a packet offering `size` bytes from `file`, and returns once the device has taken them all.
    func offer(_ type: String, _ body: [String: Any], size: Int64, from file: FileHandle, to id: String,
               progress: @escaping @Sendable (Int64) -> Bool) async throws {
        guard let link = links[id], let pinned = stored[id]?.certificate, let me = shared.me else {
            throw KDEError("the device isn't connected")
        }
        let (listener, port) = try KDELink.listenForPayload()
        guard link.send(type, body, payload: KDEPayload(size: size, port: port)) else {
            Darwin.close(listener)
            throw KDEError("the device went away")
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            Thread.detachNewThread {
                do {
                    try KDELink.serve(listener, size: size, deviceID: id, pinned: pinned, me: me, from: file, progress: progress)
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    var pairedOnline: [Device] { devices.filter { $0.paired && $0.online } }

    // MARK: Actions

    func pair(_ id: String) {
        guard let link = links[id], stored[id] == nil, requests[id] == nil, let me = shared.me else { return }
        let timestamp = Int(Date().timeIntervalSince1970)
        guard link.send("kdeconnect.pair", ["pair": true, "timestamp": timestamp]) else { return }
        let code = Self.code(me.certificate, link.certificate, timestamp: timestamp)
        Log.write("KDE Connect: asked \(link.name) to pair, code \(code)")
        expect(id, outgoing: true, code: code)
    }

    func cancelPairing(_ id: String) {
        guard let request = requests.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        prompt.hide(id)
        links[id]?.send("kdeconnect.pair", ["pair": false])
        update()
    }

    func unpair(_ id: String) {
        guard let device = stored[id] else { return }
        links[id]?.send("kdeconnect.pair", ["pair": false])
        forget(id)
        Log.write("KDE Connect: unpaired \(device.name)")
    }

    func ping(_ id: String) {
        send("kdeconnect.ping", [:], to: id)
    }

    func addAddress(_ text: String) {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !addresses.contains(address) else { return }
        addresses.append(address)
        defaults.set(addresses, forKey: Self.addressesKey)
        announce()
    }

    func removeAddress(_ address: String) {
        addresses.removeAll { $0 == address }
        defaults.set(addresses, forKey: Self.addressesKey)
    }

    /// When the page opens: look again for phones, on the network and on the tailnet.
    func refresh() {
        guard shared.me != nil else { return }
        refreshTailnet { self.announce() }
    }

    // MARK: Announcing

    private func announce() {
        guard let me = shared.me else { return }
        let packet = KDEPacket.encode("kdeconnect.identity", me.identityBody())
        // Broadcasts don't cross the tailnet, so phones there get the announcement directly.
        let targets = ["255.255.255.255"] + addresses + stored.values.flatMap(\.addresses) + tailnetPhones
        let udp = self.udp
        DispatchQueue.global(qos: .utility).async {
            var unreachable = false
            for target in Array(NSOrderedSet(array: targets)) as? [String] ?? [] {
                guard let ip = KDESockets.resolve(target) else { continue }
                if !Self.sendUDP(packet, to: ip, on: udp) && errno == EHOSTUNREACH && target.hasPrefix("255.") { unreachable = true }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.localNetwork(allowed: !unreachable) }
            }
        }
        if let browser {
            for result in browser.browseResults { poke(result.endpoint, packet) }
        }
    }

    private nonisolated static func sendUDP(_ packet: Data, to ip: String, on fd: Int32) -> Bool {
        let socket = fd >= 0 ? fd : Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        defer { if fd < 0 { Darwin.close(socket) } }
        var target = KDESockets.address(ip, port: KDESockets.port)
        let sent = packet.withUnsafeBytes { bytes in
            withUnsafePointer(to: &target) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(socket, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        return sent > 0
    }

    /// The first broadcast fails until the user allows Gremlin on the local network.
    private func localNetwork(allowed: Bool) {
        let hint = "Allow Gremlin in System Settings › Privacy & Security › Local Network, so phones can find this Mac."
        if !allowed, problem == nil {
            problem = hint
            update()
        } else if allowed, problem == hint {
            problem = nil
            update()
        }
    }

    private func announceAfter(_ seconds: Double) {
        announceSoon?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.refreshTailnet { self?.announce() } }
        }
        announceSoon = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func tick() {
        if stored.keys.contains(where: { links[$0] == nil }) { refreshTailnet { self.announce() } }
    }

    private func woke() {
        // Connections rarely survive sleep, and a dead one would keep the phone from reconnecting.
        dropAll()
        announceAfter(3)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func dropAll() {
        for link in links.values { link.close() }
    }

    private func refreshTailnet(_ then: @escaping @MainActor () -> Void) {
        guard TailscaleCLI.binary != nil else { return then() }
        Task {
            let state = await TailscaleCLI.status()
            if let state, state.running {
                tailnetName = state.dnsName
                tailnetPhones = state.peers.filter { $0.online && ["android", "ios"].contains($0.os.lowercased()) }.compactMap(\.address)
            } else {
                tailnetPhones = []
            }
            then()
        }
    }

    private func watchNetwork() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard path.status == .satisfied else { return }
                    self.lastPath = path.status
                    self.announceAfter(2)
                }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        self.path = monitor
    }

    // Phones also look for `_kdeconnect._udp` over mDNS, which gets through networks that drop broadcasts.
    private func advertise(_ me: KDEMe) {
        let service = NetService(domain: "", type: "_kdeconnect._udp.", name: me.deviceID, port: Int32(KDESockets.port))
        service.setTXTRecord(NetService.data(fromTXTRecord: [
            "id": Data(me.deviceID.utf8), "name": Data(me.name.utf8), "type": Data(me.type.utf8), "protocol": Data("\(KDEMe.protocolVersion)".utf8),
        ]))
        service.publish()
        bonjour = service
        let browser = NWBrowser(for: .bonjour(type: "_kdeconnect._udp", domain: nil), using: .udp)
        browser.browseResultsChangedHandler = { _, changes in
            MainActor.assumeIsolated {
                guard let me = self.shared.me else { return }
                let packet = KDEPacket.encode("kdeconnect.identity", me.identityBody())
                for change in changes {
                    if case .added(let result) = change { self.poke(result.endpoint, packet) }
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    /// Sends this Mac's announcement to a device found over mDNS, which then connects.
    private func poke(_ endpoint: NWEndpoint, _ packet: Data) {
        if case .service(let name, _, _, _) = endpoint, name == shared.me?.deviceID { return }
        let connection = NWConnection(to: endpoint, using: .udp)
        connection.start(queue: .global(qos: .utility))
        connection.send(content: packet, completion: .contentProcessed { _ in connection.cancel() })
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { connection.cancel() }
    }

    // MARK: Sockets

    private func openUDP() -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        guard KDESockets.bind(fd, port: KDESockets.port) else {
            Darwin.close(fd)
            return false
        }
        udp = fd
        let shared = self.shared
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                var from = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
                }
                if count < 0 && errno != EINTR { return }
                guard count > 0, let (type, body, _) = KDEPacket.decode(Data(buffer[0..<count])), type == "kdeconnect.identity",
                      let id = body["deviceId"] as? String, KDEPacket.validID(id), id != shared.me?.deviceID,
                      KDEPacket.handheld(body["deviceType"]) else { continue }
                let ip = KDESockets.ip(of: from)
                let port = UInt16(clamping: body["tcpPort"] as? Int ?? Int(KDESockets.port))
                let version = body["protocolVersion"] as? Int ?? 7
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.heard(id, version: version, at: ip, port: port) }
                }
            }
        }
        return true
    }

    private func openTCP() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        guard let port = (KDESockets.port...1764).first(where: { KDESockets.bind(fd, port: $0) }), listen(fd, 16) == 0 else {
            Darwin.close(fd)
            return nil
        }
        tcp = fd
        let shared = self.shared
        Thread.detachNewThread {
            while true {
                var from = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let client = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(fd, $0, &length) }
                }
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                let ip = KDESockets.ip(of: from)
                Thread.detachNewThread {
                    guard let me = shared.me else {
                        Darwin.close(client)
                        return
                    }
                    do {
                        let link = try KDELink.accept(client, from: ip, me: me, pinned: shared.pinned)
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated { self.linked(link) }
                        }
                    } catch {
                        Log.write("KDE Connect: a device at \(ip) couldn't connect: \(error)")
                    }
                }
            }
        }
        return port
    }

    // MARK: Connections

    private func heard(_ id: String, version: Int, at ip: String, port: UInt16) {
        guard links[id] == nil, !connecting.contains(id), let me = shared.me else { return }
        connecting.insert(id)
        let pinned = stored[id]?.certificate
        Thread.detachNewThread {
            let result = Result { try KDELink.connect(to: ip, port: port, me: me, peer: (id, version), pinned: pinned) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.connecting.remove(id)
                    switch result {
                    case .success(let link): self.linked(link)
                    case .failure(let error): Log.write("KDE Connect: couldn't connect to \(ip): \(error)")
                    }
                }
            }
        }
    }

    // The newest connection wins: a phone that connects again has given up on the old one.
    private func linked(_ link: KDELink) {
        let id = link.deviceID
        guard KDEPacket.handheld(link.type) || stored[id] != nil else { return link.close() }
        if let old = links[id], old !== link { old.close() }
        links[id] = link
        if var device = stored[id] {
            device.name = link.name
            device.type = link.type
            device.addresses = Array(([link.address] + device.addresses.filter { $0 != link.address }).prefix(4))
            device.seen = Date()
            stored[id] = device
            save()
        }
        Log.write("KDE Connect: \(link.name) connected from \(link.address)\(stored[id] == nil ? ", not paired" : "")")
        Thread.detachNewThread {
            link.read { line in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.received(line, on: link) }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.closed(link) }
            }
        }
        update()
        if stored[id] != nil { arrivals.forEach { $0(id) } }
    }

    private func closed(_ link: KDELink) {
        guard links[link.deviceID] === link else { return }
        links[link.deviceID] = nil
        if stored[link.deviceID] != nil {
            stored[link.deviceID]?.seen = Date()
            save()
        }
        if requests[link.deviceID] != nil { cancelPairing(link.deviceID) }
        Log.write("KDE Connect: \(link.name) went away")
        update()
    }

    private func received(_ line: Data, on link: KDELink) {
        guard links[link.deviceID] === link, let (type, body, payload) = KDEPacket.decode(line) else { return }
        if type == "kdeconnect.pair" { return paired(body, on: link) }
        // Until the user pairs, a device can only ask to pair.
        guard stored[link.deviceID] != nil else { return }
        switch type {
        case "kdeconnect.ping": notify("Ping from “\(link.name)”", body["message"] as? String ?? "")
        default: handlers[type]?(link.deviceID, body, payload)
        }
    }

    // MARK: Pairing

    private func paired(_ body: [String: Any], on link: KDELink) {
        let id = link.deviceID
        guard body["pair"] as? Bool == true else {
            if let request = requests.removeValue(forKey: id) {
                request.timeout.cancel()
                prompt.hide(id)
                Log.write("KDE Connect: \(link.name) said no to pairing")
            }
            if stored[id] != nil {
                Log.write("KDE Connect: \(link.name) unpaired")
                forget(id)
            }
            return update()
        }
        if let request = requests[id], request.outgoing {
            return accept(link)
        }
        // A paired phone that asks again has lost the pairing on its side; this Mac still trusts its certificate.
        if stored[id] != nil {
            link.send("kdeconnect.pair", ["pair": true])
            return
        }
        guard requests[id] == nil, let me = shared.me else { return }
        let timestamp = body["timestamp"] as? Int ?? 0
        guard abs(Double(timestamp) - Date().timeIntervalSince1970) < 1800 else {
            return Log.write("KDE Connect: ignored a pairing request from \(link.name) with its clock off by more than 30 minutes")
        }
        let code = Self.code(me.certificate, link.certificate, timestamp: timestamp)
        Log.write("KDE Connect: \(link.name) asked to pair, code \(code)")
        expect(id, outgoing: false, code: code)
        prompt.show(id, icon: .app(nil), title: "Pair with “\(link.name)”?",
                    message: "Pair only if the phone shows the same code: \(code)", actions: [
                        .init(title: "Pair") { [weak self] in self?.answer(id, yes: true) },
                        .init(title: "Not Now") { [weak self] in self?.answer(id, yes: false) },
                    ], on: NSScreen.main)
    }

    private func expect(_ id: String, outgoing: Bool, code: String) {
        // KDE Connect gives up on a pairing request after 30 seconds.
        let timeout = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.requests.removeValue(forKey: id) != nil else { return }
                self.prompt.hide(id)
                self.update()
            }
        }
        requests[id] = Request(outgoing: outgoing, code: code, timeout: timeout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)
        update()
    }

    func answer(_ id: String, yes: Bool) {
        guard let request = requests[id], !request.outgoing, let link = links[id] else { return }
        guard yes else { return cancelPairing(id) }
        link.send("kdeconnect.pair", ["pair": true])
        accept(link)
    }

    private func accept(_ link: KDELink) {
        requests.removeValue(forKey: link.deviceID)?.timeout.cancel()
        stored[link.deviceID] = Stored(id: link.deviceID, name: link.name, type: link.type, certificate: link.certificate,
                                       addresses: [link.address], seen: Date())
        save()
        Log.write("KDE Connect: paired with \(link.name)")
        update()
        arrivals.forEach { $0(link.deviceID) }
    }

    private func forget(_ id: String) {
        stored[id] = nil
        save()
        update()
    }

    private func save() {
        shared.setPinned(stored.mapValues(\.certificate))
        defaults.set(try? JSONEncoder().encode(Array(stored.values)), forKey: Self.devicesKey)
    }

    /// The protocol's verification code: SHA-256 over both public keys, sorted, and the request's timestamp.
    static func code(_ mine: Data, _ theirs: Data, timestamp: Int) -> String {
        guard let a = KDEIdentity.publicKeyInfo(mine), let b = KDEIdentity.publicKeyInfo(theirs) else { return "?" }
        // The larger key goes first, as KDE Connect's apps hash them.
        let keys = [a, b].sorted { $1.lexicographicallyPrecedes($0) }
        let digest = SHA256.hash(data: keys[0] + keys[1] + Data(String(timestamp).utf8))
        return digest.prefix(4).map { String(format: "%02X", $0) }.joined()
    }

    // MARK: State

    private func update() {
        var all: [Device] = stored.values.map { device in
            Device(id: device.id, name: device.name, type: device.type, paired: true, address: links[device.id]?.address, seen: device.seen)
        }
        for link in links.values where stored[link.deviceID] == nil {
            all.append(Device(id: link.deviceID, name: link.name, type: link.type, paired: false, address: link.address, seen: Date()))
        }
        for index in all.indices {
            guard let request = requests[all[index].id] else { continue }
            all[index].pairing = request.outgoing ? .asking(code: request.code) : .asked(code: request.code)
        }
        all.sort { a, b in a.paired != b.paired ? a.paired : a.name.localizedStandardCompare(b.name) == .orderedAscending }
        if all != devices { devices = all }
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

// This Mac's certificate for KDE Connect: self-signed, with the device ID as its common name, as the protocol asks.
// The key and certificate live in the login keychain as one PKCS#12 item.
struct KDEIdentity: @unchecked Sendable {
    let id: String
    let identity: SecIdentity
    let certificate: Data

    private static let service = "com.bunniesinc.gremlin.kdeconnect"
    private static let passphrase = "gremlin"

    static func load(id saved: String?) -> Result<KDEIdentity, KDEError> {
        if let saved, let blob = KeychainItem.load(service: service, account: saved), let identity = open(blob, id: saved) {
            return .success(identity)
        }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        guard let blob = make(id) else { return .failure(KDEError("openssl couldn't make a certificate")) }
        guard let identity = open(blob, id: id) else { return .failure(KDEError("the new certificate didn't import")) }
        KeychainItem.save(blob, service: service, account: id, label: "Gremlin KDE Connect")
        if let saved { KeychainItem.delete(service: service, account: saved) }
        return .success(identity)
    }

    private static func open(_ blob: Data, id: String) -> KDEIdentity? {
        var items: CFArray?
        let options = [kSecImportExportPassphrase: passphrase, kSecImportToMemoryOnly: true] as [CFString: Any]
        guard SecPKCS12Import(blob as CFData, options as CFDictionary, &items) == errSecSuccess,
              let first = (items as? [[CFString: Any]])?.first, let found = first[kSecImportItemIdentity] else { return nil }
        let identity = found as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { return nil }
        return KDEIdentity(id: id, identity: identity, certificate: SecCertificateCopyData(certificate) as Data)
    }

    // macOS's own openssl, as in install.sh: `SecPKCS12Import` rejects what Homebrew's OpenSSL 3 writes.
    private static func make(_ id: String) -> Data? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gremlin-kdeconnect-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let openssl = "/usr/bin/openssl"
        guard run(openssl, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "3650", "-keyout", "key.pem", "-out", "cert.pem",
                            "-subj", "/CN=\(id)/O=Gremlin/OU=KDE Connect"], in: folder),
              run(openssl, ["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "id.p12", "-passout", "pass:\(passphrase)"], in: folder)
        else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent("id.p12"))
    }

    private static func run(_ path: String, _ arguments: [String], in folder: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// The certificate's SubjectPublicKeyInfo, which the pairing code is computed over.
    static func publicKeyInfo(_ certificate: Data) -> Data? {
        let bytes = [UInt8](certificate)
        // Returns where an element's contents start and where it ends.
        func element(_ at: Int) -> (contents: Int, end: Int)? {
            guard at + 1 < bytes.count else { return nil }
            var index = at + 1
            var length = Int(bytes[index])
            index += 1
            if length & 0x80 != 0 {
                let count = length & 0x7F
                guard count > 0, count <= 4, index + count <= bytes.count else { return nil }
                length = bytes[index..<index + count].reduce(0) { $0 << 8 | Int($1) }
                index += count
            }
            guard index + length <= bytes.count else { return nil }
            return (index, index + length)
        }
        // Certificate → tbsCertificate → [version], serial, signature, issuer, validity, subject, subjectPublicKeyInfo.
        guard let outer = element(0), let tbs = element(outer.contents) else { return nil }
        var index = tbs.contents
        if bytes[index] == 0xA0, let version = element(index) { index = version.end }
        for _ in 0..<5 {
            guard let skipped = element(index) else { return nil }
            index = skipped.end
        }
        guard let key = element(index) else { return nil }
        return Data(bytes[index..<key.end])
    }
}

enum KeychainItem {
    static func save(_ data: Data, service: String, account: String, label: String) {
        delete(service: service, account: account)
        SecItemAdd([
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecAttrLabel: label, kSecValueData: data,
        ] as CFDictionary, nil)
    }

    static func load(service: String, account: String) -> Data? {
        var result: AnyObject?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecReturnData: true,
        ] as CFDictionary, &result)
        return status == errSecSuccess ? result as? Data : nil
    }

    static func delete(service: String, account: String) {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
    }
}
