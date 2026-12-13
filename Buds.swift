import AppKit
import CoreAudio
import CoreBluetooth
import IOBluetooth
import UserNotifications

/// Pixel Buds keep one slot for the phone, and the other moves between this Mac and the one paired with it. The Mac
/// holding them always lets go before the other connects: with three hosts the buds drop an idle one, which can be the phone.
@MainActor
final class Buds: NSObject, ObservableObject {
    enum Place: Equatable {
        case unknown
        case here
        case otherMac(String)
        case away
        case moving(String)
    }

    @Published private(set) var name: String?
    @Published private(set) var place = Place.unknown
    @Published private(set) var note: String?
    @Published private(set) var phoneCall = false
    @Published private(set) var bluetoothAllowed = CBManager.authorization == .allowedAlways
    /// Kept after the buds leave, with when it was last heard, which the open case keeps fresh.
    @Published private(set) var battery: (left: BudsStream.Level?, right: BudsStream.Level?, case: BudsStream.Level?)?
    @Published private(set) var batteryAt: Date?
    @Published private(set) var noise: BudsStream.Noise?
    @Published private(set) var noiseModes: [BudsStream.Noise] = []
    /// The buds only switch noise control with both of them in ears.
    @Published private(set) var noiseSettable = false
    @Published private(set) var switches: [Maestro.Switch: Bool] = [:]
    @Published private(set) var eq: [Double]?
    @Published private(set) var balance: Int?
    @Published private(set) var hold: (left: Maestro.HoldAction, right: Maestro.HoldAction)?
    @Published private(set) var settingsReady = false

    private let link: PeerLink
    private let phones: KDEConnect
    private let defaults = UserDefaults.standard
    private var device: IOBluetoothDevice?
    private var asker: CBCentralManager?
    private var lookedAt = Date.distantPast
    private var timer: Timer?
    private var moving = false
    private var releasing = false
    /// What the other Mac last said: nil when it didn't answer or isn't paired.
    private var peerHolds: Bool?
    private var peerAskedAt = Date.distantPast
    private var failedAt = Date.distantPast
    private var playingSince: [pid_t: Date] = [:]
    private var started: Set<pid_t> = []
    /// The phone's players by name, with the phone they're on and whether they play.
    private var phonePlayers: [String: (id: String, playing: Bool)] = [:]
    private var handedToPhoneAt = Date.distantPast
    private let stream = BudsStream()
    private let maestro = Maestro()
    private let adverts = BudsAdverts()
    private var listening = false
    private var maestroTriedAt = Date.distantPast
    /// The settings channel knows the case's level, which the Fast Pair one leaves out.
    private var maestroBattery: Maestro.Battery?
    private var streamTriedAt = Date.distantPast

    init(link: PeerLink, phones: KDEConnect) {
        self.link = link
        self.phones = phones
    }

    var enabled: Bool { defaults.bool(forKey: AppSwitch.budsFollow) }

    func start() {
        stream.onBattery = { [weak self] left, right, inCase in
            guard self?.maestroBattery == nil else { return }
            self?.updateBattery(left, right, inCase)
        }
        adverts.onBattery = { [weak self] left, right, inCase in
            guard let self else { return }
            if batteryAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true { Log.write("Buds: battery from their case's broadcast") }
            updateBattery(left ?? battery?.left, right ?? battery?.right, inCase ?? battery?.case)
        }
        maestro.onBattery = { [weak self] battery in
            self?.maestroBattery = battery
            self?.updateBattery(battery.left, battery.right, battery.inCase)
        }
        maestro.onSwitch = { [weak self] which, on in self?.switches[which] = on }
        maestro.onEQ = { [weak self] bands in self?.eq = bands }
        maestro.onBalance = { [weak self] value in self?.balance = value }
        maestro.onHold = { [weak self] left, right in
            if let left, let right { self?.hold = (left, right) }
        }
        maestro.onReady = { [weak self] in self?.settingsReady = true }
        maestro.onClose = { [weak self] in self?.clearSettings() }
        stream.onNoise = { [weak self] current, offered, settable in
            if self?.noise != current { Log.write("Buds: noise control is \(current)") }
            self?.noise = current
            self?.noiseModes = offered
            self?.noiseSettable = settable
        }
        stream.onClose = { [weak self] in self?.clearStatus() }
        phones.declare(incoming: ["kdeconnect.mpris", "kdeconnect.telephony"], outgoing: ["kdeconnect.mpris.request"])
        phones.on("kdeconnect.mpris") { [weak self] id, body in self?.player(body, from: id) }
        phones.on("kdeconnect.telephony") { [weak self] _, body in self?.telephony(body) }
        phones.whenReady { [weak self] id in
            _ = self?.phones.send("kdeconnect.mpris.request", ["requestPlayerList": true], to: id)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    // MARK: Moving

    /// Brings the buds to this Mac. Nothing moves during a call on the phone or while a mic is in use on either Mac.
    func take(manual: Bool) {
        guard let device else { return refuse("No Pixel Buds are paired with this Mac", manual) }
        guard !moving, !device.isConnected() else { return }
        if phoneCall { return refuse("The phone is on a call", manual) }
        if let app = Meetings.micUsers().values.first { return refuse("\(Self.appName(app)) is using a mic", manual) }
        moving = true
        note = nil
        guard let peer = link.paired else { return connect(device, manual) }
        Log.write("Buds: asking \(peer.name) to let go of them")
        place = .moving("Asking \(peer.name)…")
        var ask = Message(type: "buds.release")
        ask.name = link.name
        link.request(ask) { [weak self] reply in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let reply else {
                    // Connecting while the other Mac might hold them could cost the phone its slot, so only a person does that.
                    return manual ? self.connect(device, manual) : self.finish("\(peer.name) didn't answer", manual)
                }
                if reply.ok == false { return self.finish(reply.error ?? "\(peer.name) kept them", manual) }
                if reply.status == "free" { return self.connect(device, manual) }
                self.waitForRelease(device, manual, until: Date().addingTimeInterval(8))
            }
        }
    }

    private func waitForRelease(_ device: IOBluetoothDevice, _ manual: Bool, until deadline: Date) {
        place = .moving("\(link.paired?.name ?? "The other Mac") is letting go…")
        link.request(Message(type: "buds.status")) { [weak self] reply in
            MainActor.assumeIsolated {
                guard let self else { return }
                if reply?.status == "free" {
                    // The buds need a moment after one host leaves before they take another.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        MainActor.assumeIsolated { self.connect(device, manual) }
                    }
                } else if Date() > deadline {
                    self.finish("\(self.link.paired?.name ?? "The other Mac") didn't let go", manual)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        MainActor.assumeIsolated { self.waitForRelease(device, manual, until: deadline) }
                    }
                }
            }
        }
    }

    private func connect(_ device: IOBluetoothDevice, _ manual: Bool) {
        place = .moving("Connecting…")
        let opened = Date()
        let status = device.openConnection(self)
        guard status == kIOReturnSuccess else { return finish("Bluetooth refused (\(status))", manual) }
        connecting = (opened, manual)
    }

    private var connecting: (at: Date, manual: Bool)?

    @objc nonisolated func connectionComplete(_ device: IOBluetoothDevice, status: IOReturn) {
        MainActor.assumeIsolated {
            guard let connecting else { return }
            self.connecting = nil
            let took = String(format: "%.1f", Date().timeIntervalSince(connecting.at))
            guard status == kIOReturnSuccess else {
                failedAt = Date()
                return finish("The buds didn't answer. Are they in the case?", connecting.manual)
            }
            Log.write("Buds: connected here in \(took) s")
            peerHolds = false
            finish(nil, connecting.manual)
            if macPlaying { pausePhone() }
        }
    }

    private func finish(_ problem: String?, _ manual: Bool) {
        moving = false
        if let problem { refuse(problem, manual) }
        tick()
    }

    private func refuse(_ problem: String, _ manual: Bool) {
        Log.write("Buds: not moving them: \(problem)")
        note = problem
        guard manual, !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = "The Pixel Buds stay put"
        content.body = problem
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "buds", content: content, trigger: nil))
    }

    /// What the other Mac's Gremlin asks: where the buds are, and to let go of them.
    func handle(_ message: Message) -> Message {
        var reply = Message(type: "reply")
        let here = device?.isConnected() == true
        switch message.type {
        case "buds.status":
            reply.status = here || releasing ? "here" : "free"
        case "buds.release":
            guard here, let device else {
                reply.ok = true
                reply.status = "free"
                break
            }
            if !enabled {
                reply.ok = false
                reply.error = "Moving the buds is off on \(link.name)"
            } else if phoneCall {
                reply.ok = false
                reply.error = "The phone is on a call"
            } else if let app = Meetings.micUsers().values.first {
                reply.ok = false
                reply.error = "\(Self.appName(app)) is using a mic on \(link.name)"
            } else {
                reply.ok = true
                reply.status = "here"
                release(device, to: message.name ?? link.paired?.name ?? "the other Mac")
            }
            if reply.ok == false { Log.write("Buds: kept them: \(reply.error ?? "")") }
        default:
            break
        }
        return reply
    }

    /// Goes quiet first: once the buds leave, this Mac's audio falls back to its speakers.
    private func release(_ device: IOBluetoothDevice, to other: String) {
        Log.write("Buds: letting go of them for \(other)")
        releasing = true
        place = .moving("Going to \(other)…")
        let quiet = macPlaying
        if quiet { Self.pressPlayPause() }
        DispatchQueue.main.asyncAfter(deadline: .now() + (quiet ? 0.4 : 0)) {
            MainActor.assumeIsolated {
                // An open channel would hold the link up after the device is told to close it.
                self.stream.close()
                self.maestro.close()
                self.clearStatus()
                self.clearSettings()
                device.closeConnection()
                self.waitForDisconnect(device, until: Date().addingTimeInterval(6))
            }
        }
    }

    private func waitForDisconnect(_ device: IOBluetoothDevice, until deadline: Date) {
        if device.isConnected(), Date() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                MainActor.assumeIsolated { self.waitForDisconnect(device, until: deadline) }
            }
            return
        }
        releasing = false
        peerHolds = !device.isConnected()
        tick()
    }

    // MARK: Watching

    private func tick() {
        findDevice()
        let here = device?.isConnected() == true
        if let peer = link.paired, !here, !moving, Date().timeIntervalSince(peerAskedAt) > 5 {
            peerAskedAt = Date()
            link.request(Message(type: "buds.status")) { [weak self] reply in
                MainActor.assumeIsolated {
                    self?.peerHolds = reply.map { $0.status == "here" }
                    self?.updatePlace(peer: peer.name)
                }
            }
        }
        updatePlace(peer: link.paired?.name)
        watchPlayers(here: here)
        followStream(here: here)
    }

    func setNoise(_ mode: BudsStream.Noise) {
        stream.setNoise(mode)
    }

    func set(_ which: Maestro.Switch, _ on: Bool) {
        switches[which] = on
        maestro.set(which, on)
    }

    func setEQ(_ bands: [Double]) {
        eq = bands
        maestro.setEQ(bands)
    }

    func setBalance(_ value: Int) {
        balance = value
        maestro.setBalance(value)
    }

    func setHold(left: Maestro.HoldAction, right: Maestro.HoldAction) {
        hold = (left, right)
        maestro.setHold(left: left, right: right)
    }

    /// Battery and noise control come over the buds' Fast Pair channel, which only this Mac's own connection carries.
    private func followStream(here: Bool) {
        if here, let device, !stream.isOpen, Date().timeIntervalSince(streamTriedAt) > 30 {
            streamTriedAt = Date()
            if !stream.open(device) { Log.write("Buds: no Fast Pair channel on them") }
        } else if !here, stream.isOpen {
            stream.close()
            clearStatus()
        }
        if !here, device != nil, !listening {
            listening = true
            adverts.start()
        } else if here, listening {
            listening = false
            adverts.stop()
        }
        if here, let device, !maestro.isOpen, Date().timeIntervalSince(maestroTriedAt) > 30 {
            maestroTriedAt = Date()
            if !maestro.open(device) { Log.write("Buds: no settings channel on them") }
        } else if !here, maestro.isOpen {
            maestro.close()
            clearSettings()
        }
    }

    private func clearSettings() {
        settingsReady = false
        switches = [:]
        eq = nil
        balance = nil
        hold = nil
        maestroBattery = nil
    }

    private func updateBattery(_ left: BudsStream.Level?, _ right: BudsStream.Level?, _ inCase: BudsStream.Level?) {
        battery = (left, right, inCase)
        batteryAt = Date()
    }

    private func clearStatus() {
        noise = nil
        noiseModes = []
        noiseSettable = false
    }

    private func updatePlace(peer: String?) {
        guard !moving, !releasing else { return }
        let place: Place = if device == nil { .unknown }
            else if device?.isConnected() == true { .here }
            else if peerHolds == true, let peer { .otherMac(peer) }
            else { .away }
        // Home's height follows the buds, so an unchanged place mustn't redraw it every second.
        if place != self.place { self.place = place }
    }

    private func findDevice() {
        guard device == nil, Date().timeIntervalSince(lookedAt) > 10 else { return }
        lookedAt = Date()
        // IOBluetooth asks for permission synchronously and holds the main thread until it's answered; CoreBluetooth asks without waiting.
        bluetoothAllowed = CBManager.authorization == .allowedAlways
        guard bluetoothAllowed else {
            if CBManager.authorization == .notDetermined, asker == nil { asker = CBCentralManager(delegate: nil, queue: nil) }
            return
        }
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        device = paired.first { ($0.name ?? "").localizedCaseInsensitiveContains("Pixel Buds") }
        if let device {
            name = device.name
            Log.write("Buds: found \(device.name ?? "Pixel Buds"), \(device.isConnected() ? "connected here" : "not connected here")")
            // Pausing this Mac when the phone starts presses play/pause, which needs Accessibility.
            if enabled, !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) {
                Log.write("Buds: pausing this Mac waits for Accessibility permission")
            }
        }
    }

    /// A player counts once it has played for a moment, so notification sounds and clicks move nothing.
    private func watchPlayers(here: Bool) {
        let now = Date()
        let playing = Set(Meetings.audioUse().filter { $0.value.output && !Self.isSystem($0.value.bundle) }.keys)
        playingSince = playingSince.filter { playing.contains($0.key) }
        started.formIntersection(playing)
        for pid in playing where playingSince[pid] == nil { playingSince[pid] = now }
        let fresh = playing.filter { !started.contains($0) && now.timeIntervalSince(playingSince[$0]!) >= 1.5 }
        guard !fresh.isEmpty else { return }
        started.formUnion(fresh)
        guard enabled, !moving, device != nil else { return }
        if here {
            pausePhone()
        } else if peerHolds != nil, Date().timeIntervalSince(failedAt) > 120, Self.speakersAreDefault() {
            Log.write("Buds: audio started here, taking them")
            take(manual: false)
        }
    }

    private var macPlaying: Bool {
        Meetings.audioUse().values.contains { $0.output && !Self.isSystem($0.bundle) }
    }

    private static func isSystem(_ bundle: String) -> Bool {
        bundle.isEmpty || ["com.apple.audio.", "com.apple.systemsound", "com.apple.CoreSpeech", "com.apple.siri",
                           "com.apple.accessibility", "com.apple.NotificationCenter", "com.apple.coreaudio"]
            .contains { bundle.hasPrefix($0) }
    }

    /// Only audio that fell back to the Mac's own speakers pulls the buds over: a chosen output, like a display's
    /// speakers or a DAC, means the buds aren't wanted.
    private static func speakersAreDefault() -> Bool {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyTransportType
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBuiltIn
    }

    private static func appName(_ bundle: String) -> String {
        // Browsers capture from a helper process, as in com.google.Chrome.helper; name the app it belongs to.
        let owner = bundle.range(of: ".helper", options: .caseInsensitive).map { String(bundle[..<$0.lowerBound]) }
        return (owner.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle))
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? "An app"
    }

    /// The play/pause key goes to whatever app macOS has as Now Playing. Posting it needs Accessibility.
    private static func pressPlayPause() {
        guard CGPreflightPostEventAccess() else { return Log.write("Buds: can't pause this Mac without Accessibility") }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data = (16 << 16) | ((down ? 0xA : 0xB) << 8)
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                               context: nil, subtype: 8, data1: data, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    // MARK: The phone

    // The buds never take the audio from a side that's playing, so whichever side starts pauses the other.
    private func pausePhone() {
        for (player, state) in phonePlayers where state.playing {
            Log.write("Buds: pausing \(player) on the phone")
            _ = phones.send("kdeconnect.mpris.request", ["player": player, "action": "Pause"], to: state.id)
            phonePlayers[player]?.playing = false
        }
    }

    private func player(_ body: [String: Any], from id: String) {
        if let list = body["playerList"] as? [String] {
            phonePlayers = phonePlayers.filter { list.contains($0.key) || $0.value.id != id }
            for player in list {
                _ = phones.send("kdeconnect.mpris.request", ["player": player, "requestNowPlaying": true], to: id)
            }
            return
        }
        guard let player = body["player"] as? String, let playing = body["isPlaying"] as? Bool else { return }
        // The first report after connecting is where the player already was, not a start.
        let was = phonePlayers[player]?.playing ?? playing
        phonePlayers[player] = (id, playing)
        if playing != was { Log.write("Buds: \(player) on the phone \(playing ? "is playing" : "stopped")") }
        // The Play sent below restarts the player after the buds paused it, and isn't a new start.
        guard playing, !was, enabled, device?.isConnected() == true, macPlaying,
              Date().timeIntervalSince(handedToPhoneAt) > 10 else { return }
        handedToPhoneAt = Date()
        // The buds pause the phone's player when they refuse it, so it plays again once this Mac is quiet.
        Log.write("Buds: \(player) started on the phone, pausing this Mac")
        Self.pressPlayPause()
        resume(player, on: id, tries: 5)
    }

    /// The buds keep refusing the phone until this Mac's audio stream closes, a second or more after the pause.
    private func resume(_ player: String, on id: String, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                guard tries > 0, Date().timeIntervalSince(self.handedToPhoneAt) < 8 else { return }
                if self.phonePlayers[player]?.playing != true {
                    _ = self.phones.send("kdeconnect.mpris.request", ["player": player, "action": "Play"], to: id)
                }
                self.resume(player, on: id, tries: tries - 1)
            }
        }
    }

    private func telephony(_ body: [String: Any]) {
        guard let event = body["event"] as? String, ["ringing", "talking", "missedCall"].contains(event) else { return }
        let call = event != "missedCall" && body["isCancel"] as? Bool != true
        guard call != phoneCall else { return }
        phoneCall = call
        Log.write(call ? "Buds: the phone is \(event == "ringing" ? "ringing" : "on a call")" : "Buds: the phone's call ended")
    }
}
