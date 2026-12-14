import Foundation
import IOBluetooth

/// The Pixel Buds' settings protocol, as the Pixel Buds app speaks it: pigweed RPC calls in protobuf, framed like HDLC
/// over RFCOMM. Google doesn't document it; the IDs here follow qzed/pbpctrl's reverse engineering.
@MainActor
final class Maestro: NSObject, IOBluetoothRFCOMMChannelDelegate {
    enum Switch: Int, CaseIterable {
        case inEarDetection = 2, touchControls = 4, multipoint = 11, volumeEQ = 15, mono = 19, loudSoundAlerts = 21,
             conversationDetection = 22
    }

    enum HoldAction: Int, CaseIterable {
        case notifications = 1, previous, next, playPause, noiseControl, assistant
    }

    struct Battery: Equatable {
        var left: BudsStream.Level?
        var right: BudsStream.Level?
        var inCase: BudsStream.Level?
    }

    var onBattery: (Battery) -> Void = { _ in }
    var onSwitch: (Switch, Bool) -> Void = { _, _ in }
    var onEQ: ([Double]) -> Void = { _ in }
    var onBalance: (Int) -> Void = { _ in }
    var onNoise: (BudsStream.Noise) -> Void = { _ in }
    var onHold: (_ left: HoldAction?, _ right: HoldAction?) -> Void = { _, _ in }
    var onReady: () -> Void = {}
    var onClose: () -> Void = {}

    private static let uuid: [UInt8] = [0x25, 0xe9, 0x7f, 0xf7, 0x24, 0xce, 0x4c, 0x4c, 0x89, 0x51, 0xf7, 0x64, 0xa7, 0x08, 0xf7, 0xb5]
    private static let services = [uuid, uuid.reversed()].map { IOBluetoothSDPUUID(bytes: $0, length: 16) }
    private static let service = hash("maestro_pw.Maestro")
    private static let softwareInfo = hash("GetSoftwareInfo")
    private static let runtimeInfo = hash("SubscribeRuntimeInfo")
    private static let readSetting = hash("ReadSetting")
    private static let writeSetting = hash("WriteSetting")
    private static let settingsChanges = hash("SubscribeToSettingsChanges")
    private static let eq = 16, balance = 17, hold = 7, noise = 13
    private static let noiseValues: [BudsStream.Noise: UInt64] = [.off: 1, .cancelling: 2, .transparency: 3, .adaptive: 4]

    private var channel: IOBluetoothRFCOMMChannel?
    private var buffer: [UInt8] = []
    private var rpcChannel: UInt32?
    private var reads: [Int] = []
    private var reading: Int?
    private var readSentAt = Date.distantPast

    var isOpen: Bool { channel != nil }
    var isReady: Bool { rpcChannel != nil }

    func open(_ device: IOBluetoothDevice) -> Bool {
        guard channel == nil,
              let record = (device.services as? [IOBluetoothSDPServiceRecord])?.first(where: { $0.hasService(from: Self.services) })
        else { return false }
        var id: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&id) == kIOReturnSuccess else { return false }
        var opened: IOBluetoothRFCOMMChannel?
        guard device.openRFCOMMChannelAsync(&opened, withChannelID: id, delegate: self) == kIOReturnSuccess, let opened else { return false }
        channel = opened
        buffer = []
        rpcChannel = nil
        return true
    }

    func close() {
        channel?.setDelegate(nil)
        channel?.close()
        channel = nil
        rpcChannel = nil
        reads = []
        reading = nil
    }

    func set(_ setting: Switch, _ on: Bool) {
        write(PB.varint(setting.rawValue, on ? 1 : 0))
    }

    func setEQ(_ bands: [Double]) {
        write(PB.bytes(Self.eq, bands.prefix(5).enumerated().flatMap { PB.float($0.offset + 1, Float($0.element)) }))
    }

    /// -100 is all left, 100 all right.
    func setNoise(_ mode: BudsStream.Noise) {
        if let value = Self.noiseValues[mode] { write(PB.varint(Self.noise, value)) }
    }

    func setBalance(_ value: Int) {
        let n = max(-100, min(100, value))
        write(PB.varint(Self.balance, UInt64(n > 0 ? (n - 1) << 1 | 1 : -n << 1)))
    }

    func setHold(left: HoldAction, right: HoldAction) {
        func side(_ action: HoldAction) -> [UInt8] { PB.bytes(4, PB.varint(1, UInt64(action.rawValue))) }
        write(PB.bytes(Self.hold, PB.bytes(1, side(left)) + PB.bytes(2, side(right))))
    }

    private func write(_ value: [UInt8]) {
        call(Self.writeSetting, PB.bytes(4, value))
    }

    // MARK: Calls

    private func call(_ method: UInt32, _ payload: [UInt8], on rpc: UInt32? = nil) {
        guard let channel, let rpc = rpc ?? rpcChannel else { return }
        let packet = PB.varint(2, UInt64(rpc)) + PB.fixed32(3, Self.service) + PB.fixed32(4, method) + PB.bytes(5, payload)
        var frame = HDLC.frame(address: Self.address(rpc), payload: packet)
        _ = channel.writeSync(&frame, length: UInt16(frame.count))
    }

    /// Each RPC channel is one route through the buds: the app's two endpoints to the case or either bud's core.
    private static func address(_ rpc: UInt32) -> UInt32 {
        let source: UInt32 = rpc <= 22 ? 10 : 13
        let target: [UInt32] = [2, 3, 5, 4, 6]
        return source << 6 | target[Int(rpc - 18) % 5] << 10
    }

    /// The buds announce their channel unasked right after the connection opens; if that was missed, asking each
    /// route for its software version finds the one that answers.
    private func discover(_ routes: [UInt32]) {
        guard rpcChannel == nil, channel != nil, let route = routes.first else { return }
        call(Self.softwareInfo, [], on: route)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated { self.discover(Array(routes.dropFirst())) }
        }
    }

    private func ready(_ rpc: UInt32) {
        guard rpcChannel == nil else { return }
        rpcChannel = rpc
        Log.write("Buds: settings channel open")
        call(Self.runtimeInfo, [])
        call(Self.settingsChanges, [])
        reads = [Self.noise] + Switch.allCases.map(\.rawValue) + [Self.eq, Self.balance, Self.hold]
        readNext()
        onReady()
    }

    /// Calls to one method share a call ID, so reads go one at a time.
    private func readNext() {
        guard reading == nil || Date().timeIntervalSince(readSentAt) > 2 else { return }
        guard !reads.isEmpty else { reading = nil; return }
        let id = reads.removeFirst()
        reading = id
        readSentAt = Date()
        call(Self.readSetting, PB.varint(4, UInt64(id)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.1) {
            MainActor.assumeIsolated { if self.reading == id { self.reading = nil; self.readNext() } }
        }
    }

    private func receive(_ packet: [UInt8]) {
        let fields = PB.decode(packet)
        let type = fields[1]?.number ?? 0
        guard let rpc = fields[2]?.number.map(UInt32.init), let method = fields[4]?.number.map(UInt32.init) else { return }
        let payload = fields[5]?.data ?? []
        if method == Self.softwareInfo, type == 1 { return ready(rpc) }
        guard rpc == rpcChannel else { return }
        switch method {
        case Self.runtimeInfo: runtime(payload)
        case Self.settingsChanges: setting(payload)
        case Self.readSetting:
            if type == 1 { setting(payload) }
            reading = nil
            readNext()
        case Self.writeSetting where (fields[6]?.number ?? 0) != 0:
            Log.write("Buds: the buds turned down a setting (status \(fields[6]?.number ?? 0))")
        default: break
        }
    }

    private func runtime(_ payload: [UInt8]) {
        guard let battery = PB.decode(payload)[6]?.data else { return }
        let parts = PB.decode(battery)
        func level(_ field: Int) -> BudsStream.Level? {
            guard let part = parts[field]?.data else { return nil }
            let info = PB.decode(part)
            guard let percent = info[1]?.number, percent <= 100 else { return nil }
            return BudsStream.Level(percent: Int(percent), charging: info[2]?.number == 2)
        }
        onBattery(Battery(left: level(2), right: level(3), inCase: level(1)))
    }

    private func setting(_ payload: [UInt8]) {
        guard let value = PB.decode(payload)[4]?.data, let (id, field) = PB.decode(value).first else { return }
        if let which = Switch(rawValue: id), let number = field.number { return onSwitch(which, number != 0) }
        switch id {
        case Self.noise:
            if let raw = field.number, let mode = Self.noiseValues.first(where: { $0.value == raw })?.key { onNoise(mode) }
        case Self.eq:
            let bands = PB.decode(field.data ?? [])
            onEQ((1...5).map { Double(Float(bitPattern: UInt32(bands[$0]?.number ?? 0))) })
        case Self.balance:
            guard let raw = field.number.map(Int.init) else { return }
            onBalance(raw & 1 == 1 ? (raw >> 1) + 1 : -(raw >> 1))
        case Self.hold:
            let sides = PB.decode(field.data ?? [])
            func action(_ side: Int) -> HoldAction? {
                guard let target = sides[side]?.data, let type = PB.decode(target)[4]?.data,
                      let raw = PB.decode(type)[1]?.number else { return nil }
                return HoldAction(rawValue: Int(raw))
            }
            onHold(action(1), action(2))
        default: break
        }
    }

    // MARK: RFCOMM

    nonisolated func rfcommChannelOpenComplete(_ channel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        MainActor.assumeIsolated {
            guard channel === self.channel else { return }
            guard error == kIOReturnSuccess else {
                Log.write("Buds: their settings channel didn't open (\(error))")
                self.channel = nil
                return onClose()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { self.discover([21, 19, 26, 24, 18, 23]) }
            }
        }
    }

    nonisolated func rfcommChannelData(_ channel: IOBluetoothRFCOMMChannel!, data pointer: UnsafeMutableRawPointer!, length: Int) {
        let chunk = [UInt8](UnsafeRawBufferPointer(start: pointer, count: length))
        MainActor.assumeIsolated {
            guard channel === self.channel else { return }
            buffer += chunk
            for packet in HDLC.frames(&buffer) { receive(packet) }
        }
    }

    nonisolated func rfcommChannelClosed(_ channel: IOBluetoothRFCOMMChannel!) {
        MainActor.assumeIsolated {
            guard channel === self.channel else { return }
            close()
            onClose()
        }
    }

    /// pigweed's name hash for RPC services and methods.
    private static func hash(_ name: String) -> UInt32 {
        var hash = UInt32(truncatingIfNeeded: name.utf8.count)
        var coefficient: UInt32 = 65599
        for byte in name.utf8 {
            hash &+= coefficient &* UInt32(byte)
            coefficient &*= 65599
        }
        return hash
    }
}

/// Frames as pigweed's HDLC: flag, address, control, payload and a little-endian CRC-32, with flag and escape bytes escaped.
private enum HDLC {
    static func frame(address: UInt32, payload: [UInt8]) -> [UInt8] {
        var body: [UInt8] = []
        var rest = address
        repeat {
            let low = UInt8(rest & 0x7f)
            rest >>= 7
            body.append(low << 1 | (rest == 0 ? 1 : 0))
        } while rest != 0
        body.append(0x03)
        body += payload
        let crc = CRC32.of(body)
        body += [UInt8(crc & 0xff), UInt8(crc >> 8 & 0xff), UInt8(crc >> 16 & 0xff), UInt8(crc >> 24)]
        var out: [UInt8] = [0x7e]
        for byte in body {
            if byte == 0x7e || byte == 0x7d { out += [0x7d, byte ^ 0x20] } else { out.append(byte) }
        }
        return out + [0x7e]
    }

    /// Takes whole frames off the front of the buffer and returns their payloads.
    static func frames(_ buffer: inout [UInt8]) -> [[UInt8]] {
        var packets: [[UInt8]] = []
        while let start = buffer.firstIndex(of: 0x7e) {
            guard let end = buffer[(start + 1)...].firstIndex(of: 0x7e) else {
                buffer.removeFirst(start)
                break
            }
            var body: [UInt8] = []
            var escaped = false
            for byte in buffer[(start + 1)..<end] {
                if byte == 0x7d { escaped = true; continue }
                body.append(escaped ? byte ^ 0x20 : byte)
                escaped = false
            }
            buffer.removeFirst(end)
            guard body.count >= 6 else { continue }
            let crc = body.suffix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
            let content = Array(body.dropLast(4))
            guard CRC32.of(content) == crc, let control = content.firstIndex(where: { $0 & 1 == 1 }).map({ $0 + 1 }),
                  control < content.count, content[control] == 0x03 else { continue }
            packets.append(Array(content[(control + 1)...]))
        }
        return packets
    }
}

private enum CRC32 {
    static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func of(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(UInt32.max) { table[Int(($0 ^ UInt32($1)) & 0xff)] ^ ($0 >> 8) }
    }
}

/// Just enough protobuf: varints, fixed32 and length-delimited fields, keeping the last value of each field.
private enum PB {
    struct Field {
        var number: UInt64?
        var data: [UInt8]?
    }

    static func key(_ field: Int, _ wire: UInt64) -> [UInt8] { raw(UInt64(field) << 3 | wire) }

    static func raw(_ value: UInt64) -> [UInt8] {
        var out: [UInt8] = []
        var rest = value
        repeat {
            let low = UInt8(rest & 0x7f)
            rest >>= 7
            out.append(rest == 0 ? low : low | 0x80)
        } while rest != 0
        return out
    }

    static func varint(_ field: Int, _ value: UInt64) -> [UInt8] { key(field, 0) + raw(value) }
    static func bytes(_ field: Int, _ value: [UInt8]) -> [UInt8] { key(field, 2) + raw(UInt64(value.count)) + value }

    static func fixed32(_ field: Int, _ value: UInt32) -> [UInt8] {
        key(field, 5) + [UInt8(value & 0xff), UInt8(value >> 8 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 24)]
    }

    static func float(_ field: Int, _ value: Float) -> [UInt8] { fixed32(field, value.bitPattern) }

    static func decode(_ bytes: [UInt8]) -> [Int: Field] {
        var fields: [Int: Field] = [:]
        var i = 0
        func next() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while i < bytes.count, shift < 64 {
                let byte = bytes[i]
                i += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while i < bytes.count, let key = next() {
            let field = Int(key >> 3)
            switch key & 7 {
            case 0: guard let v = next() else { return fields }; fields[field] = Field(number: v)
            case 1: guard i + 8 <= bytes.count else { return fields }; i += 8
            case 2:
                guard let n = next(), i + Int(n) <= bytes.count else { return fields }
                fields[field] = Field(data: Array(bytes[i..<(i + Int(n))]))
                i += Int(n)
            case 5:
                guard i + 4 <= bytes.count else { return fields }
                let v = bytes[i..<(i + 4)].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * $1.offset) }
                fields[field] = Field(number: v)
                i += 4
            default: return fields
            }
        }
        return fields
    }
}
