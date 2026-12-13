import Foundation
import IOBluetooth

/// The Fast Pair message stream: an RFCOMM channel where the buds report battery and noise control, framed as
/// group, code, a big-endian length and the data. The Pixel Buds take a mode change on it without the MAC the
/// spec asks for, which needs the account key only the phone holds.
@MainActor
final class BudsStream: NSObject, IOBluetoothRFCOMMChannelDelegate {
    struct Level: Equatable {
        let percent: Int
        let charging: Bool
    }

    enum Noise: UInt8, CaseIterable {
        case transparency = 0x80, adaptive = 0x40, off = 0x20, cancelling = 0x08
    }

    private static let uuid: [UInt8] = [0xdf, 0x21, 0xfe, 0x2c, 0x25, 0x15, 0x4f, 0xdb, 0x88, 0x86, 0xf1, 0x2c, 0x4d, 0x67, 0x92, 0x7c]
    // Some firmware lists the UUID with its bytes reversed.
    private static let services = [uuid, uuid.reversed()].map { IOBluetoothSDPUUID(bytes: $0, length: 16) }

    var onBattery: (_ left: Level?, _ right: Level?, _ case: Level?) -> Void = { _, _, _ in }
    var onNoise: (_ current: Noise, _ offered: [Noise], _ settable: Bool) -> Void = { _, _, _ in }
    var onClose: () -> Void = {}

    private var channel: IOBluetoothRFCOMMChannel?
    private var buffer = Data()
    private var offered: UInt8 = 0
    private var settable: UInt8 = 0

    var isOpen: Bool { channel != nil }

    func open(_ device: IOBluetoothDevice) -> Bool {
        guard channel == nil,
              let record = (device.services as? [IOBluetoothSDPServiceRecord])?.first(where: { $0.hasService(from: Self.services) })
        else { return false }
        var id: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&id) == kIOReturnSuccess else { return false }
        var opened: IOBluetoothRFCOMMChannel?
        guard device.openRFCOMMChannelAsync(&opened, withChannelID: id, delegate: self) == kIOReturnSuccess, let opened else { return false }
        channel = opened
        buffer = Data()
        return true
    }

    func close() {
        channel?.setDelegate(nil)
        channel?.close()
        channel = nil
    }

    func setNoise(_ noise: Noise) {
        guard offered & noise.rawValue != 0 else { return }
        send(0x08, 0x12, [0x01, offered, settable, noise.rawValue])
    }

    private func send(_ group: UInt8, _ code: UInt8, _ data: [UInt8]) {
        var bytes = [group, code, UInt8(data.count >> 8), UInt8(data.count & 0xff)] + data
        _ = channel?.writeSync(&bytes, length: UInt16(bytes.count))
    }

    private func read() {
        while buffer.count >= 4 {
            let b = [UInt8](buffer.prefix(4))
            let length = Int(b[2]) << 8 | Int(b[3])
            guard buffer.count >= 4 + length else { return }
            let data = [UInt8](buffer.dropFirst(4).prefix(length))
            buffer = Data(buffer.dropFirst(4 + length))
            handle(b[0], b[1], data)
        }
    }

    private func handle(_ group: UInt8, _ code: UInt8, _ data: [UInt8]) {
        switch (group, code) {
        case (0x03, 0x03) where data.count == 3:
            let levels = data.map { byte -> Level? in
                byte & 0x7f > 100 ? nil : Level(percent: Int(byte & 0x7f), charging: byte & 0x80 != 0)
            }
            onBattery(levels[0], levels[1], levels[2])
        case (0x08, 0x13) where data.count == 4:
            offered = data[1]
            settable = data[2]
            guard let current = Noise(rawValue: data[3]) else { return }
            onNoise(current, Noise.allCases.filter { offered & $0.rawValue != 0 }, settable != 0)
        case (0xff, 0x02):
            Log.write("Buds: the buds refused a message: \(data.map { String(format: "%02x", $0) }.joined())")
        default:
            break
        }
    }

    nonisolated func rfcommChannelOpenComplete(_ channel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        MainActor.assumeIsolated {
            guard channel === self.channel else { return }
            guard error == kIOReturnSuccess else {
                Log.write("Buds: their Fast Pair channel didn't open (\(error))")
                self.channel = nil
                return onClose()
            }
            send(0x08, 0x11, [])
        }
    }

    nonisolated func rfcommChannelData(_ channel: IOBluetoothRFCOMMChannel!, data pointer: UnsafeMutableRawPointer!, length: Int) {
        let chunk = Data(bytes: pointer, count: length)
        MainActor.assumeIsolated {
            guard channel === self.channel else { return }
            buffer.append(chunk)
            read()
        }
    }

    nonisolated func rfcommChannelClosed(_ channel: IOBluetoothRFCOMMChannel!) {
        MainActor.assumeIsolated {
            guard channel === self.channel else { return }
            self.channel = nil
            onClose()
        }
    }
}
