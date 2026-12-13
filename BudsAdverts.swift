import CoreBluetooth
import Foundation

/// Fast Pair devices put their battery levels in their Bluetooth LE advertisement while the case is open, unencrypted,
/// which is how a phone shows them without connecting. Listening needs no connection, so it works with the buds in
/// their case and connected elsewhere.
@MainActor
final class BudsAdverts: NSObject, CBCentralManagerDelegate {
    var onBattery: (_ left: BudsStream.Level?, _ right: BudsStream.Level?, _ case: BudsStream.Level?) -> Void = { _, _, _ in }

    private static let fastPair = CBUUID(string: "FE2C")
    private var central: CBCentralManager?
    private var wanted = false

    func start() {
        wanted = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        scan()
    }

    func stop() {
        wanted = false
        central?.stopScan()
    }

    private func scan() {
        guard wanted, let central, central.state == .poweredOn, !central.isScanning else { return }
        // Fast Pair sends its UUID only as service data, which a scan filtered by service may not match.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated { scan() }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi: NSNumber) {
        guard let data = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?[Self.fastPair],
              let levels = Self.battery(in: [UInt8](data)), rssi.intValue > -80 else { return }
        MainActor.assumeIsolated { onBattery(levels[0], levels[1], levels[2]) }
    }

    /// The advertisement a paired device sends: a flags byte, then fields whose header holds their length in the
    /// high nibble and their type in the low one. Types 3 and 4 are the battery, shown or hidden in the phone's UI.
    nonisolated static func battery(in bytes: [UInt8]) -> [BudsStream.Level?]? {
        guard bytes.count > 4, bytes[0] == 0 else { return nil }
        var i = 1
        while i < bytes.count {
            let length = Int(bytes[i] >> 4), type = bytes[i] & 0x0f
            let start = i + 1
            guard start + length <= bytes.count else { return nil }
            if (type == 3 || type == 4), length == 3 {
                return bytes[start..<(start + 3)].map { byte in
                    byte & 0x7f > 100 ? nil : BudsStream.Level(percent: Int(byte & 0x7f), charging: byte & 0x80 != 0)
                }
            }
            i = start + length
        }
        return nil
    }
}
