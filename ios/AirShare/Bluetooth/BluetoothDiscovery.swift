import CoreBluetooth
import Foundation
import Network

/// BLE discovery. The peripheral exposes one readable characteristic with the TCP endpoint;
/// files never travel over BLE, and the TCP session authenticates the peer again.
final class BluetoothDiscovery: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, CBPeripheralManagerDelegate {
    static let service = CBUUID(string: "6E8F0A10-7C1B-4F0E-9B3A-A1B5A5E0A517")
    static let characteristic = CBUUID(string: "6E8F0A11-7C1B-4F0E-9B3A-A1B5A5E0A517")

    struct Advertisement: Codable, Equatable {
        let id: String
        let name: String
        let pf: String
        let port: UInt16
        let ips: [String]

        var peer: NearbyPeer {
            NearbyPeer(id: id, name: String(name.prefix(40)), platform: pf,
                       endpoints: ips.prefix(3).compactMap { LocalNetworkService.parseManual("\($0):\(port)") },
                       source: "Bluetooth")
        }
    }

    private var central: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var advertisement: Advertisement?
    private var wantScan = false
    private var connecting: [UUID: CBPeripheral] = [:]
    private var found: [UUID: NearbyPeer] = [:]
    var onPeers: (([NearbyPeer]) -> Void)?
    var onStatus: ((String) -> Void)?

    func advertise(_ advertisement: Advertisement?) {
        self.advertisement = advertisement
        if advertisement != nil, peripheralManager == nil {
            peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
        } else {
            updateAdvertising()
        }
    }

    func scan(_ on: Bool) {
        wantScan = on
        if on, central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        } else {
            updateScan()
        }
    }

    private func updateAdvertising() {
        guard let manager = peripheralManager, manager.state == .poweredOn else { return }
        manager.stopAdvertising()
        manager.removeAllServices()
        guard advertisement != nil else { return }
        let characteristic = CBMutableCharacteristic(
            type: Self.characteristic, properties: .read, value: nil, permissions: .readable)
        let service = CBMutableService(type: Self.service, primary: true)
        service.characteristics = [characteristic]
        manager.add(service)
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.service]])
    }

    private func updateScan() {
        guard let central, central.state == .poweredOn else { return }
        central.stopScan()
        if wantScan {
            found = [:]
            central.scanForPeripherals(withServices: [Self.service])
        }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        updateAdvertising()
    }

    func peripheralManager(_ manager: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard let advertisement, let data = try? JSONEncoder().encode(advertisement) else {
            manager.respond(to: request, withResult: .unlikelyError)
            return
        }
        guard request.offset <= data.count else {
            manager.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = data.subdata(in: request.offset..<data.count)
        manager.respond(to: request, withResult: .success)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOff: onStatus?("Bluetooth is off")
        case .unauthorized: onStatus?("Bluetooth permission denied")
        default: onStatus?("")
        }
        updateScan()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard connecting[peripheral.identifier] == nil, found[peripheral.identifier] == nil, connecting.count < 5 else { return }
        connecting[peripheral.identifier] = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.drop(peripheral) }
    }

    private func drop(_ peripheral: CBPeripheral) {
        guard connecting.removeValue(forKey: peripheral.identifier) != nil else { return }
        central?.cancelPeripheralConnection(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        drop(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { return drop(peripheral) }
        peripheral.discoverCharacteristics([Self.characteristic], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let c = service.characteristics?.first(where: { $0.uuid == Self.characteristic }) else { return drop(peripheral) }
        peripheral.readValue(for: c)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let data = characteristic.value, data.count <= 1024,
           let ad = try? JSONDecoder().decode(Advertisement.self, from: data) {
            found[peripheral.identifier] = ad.peer
            onPeers?(Array(found.values))
        }
        drop(peripheral)
    }
}
