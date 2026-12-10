// dcx-gateway-emu: a macOS BLE peripheral that behaves like the DCX ESP32 gateway.
//
// Lets the iPhone app be tested over real Bluetooth LE before any ESP32 hardware exists.
// The "vehicle" behind it is VehicleSimulator, and the vehicle safety policy is enforced exactly
// as on the gateway. Run: swift run dcx-gateway-emu   (grant Bluetooth access to the terminal).
import CoreBluetooth
import DCXCore
import Foundation

final class PeripheralEmulator: NSObject, @preconcurrency CBPeripheralManagerDelegate {
    private var manager: CBPeripheralManager!
    private let gateway = GatewayEmulatorCore()
    private var tx: CBMutableCharacteristic!
    private var rx: CBMutableCharacteristic!
    private var subscriber: CBCentral?
    private var outbox: [Data] = []
    private var timer: Timer?

    override init() {
        super.init()
        manager = CBPeripheralManager(delegate: self, queue: .main)
        gateway.send = { [weak self] frame in self?.enqueue(Data(frame)) }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        stateChanged(peripheral.state)
    }

    private func stateChanged(_ state: CBManagerState) {
        guard state == .poweredOn else {
            print("Bluetooth-tilstand: \(state.rawValue) (5 = på). Venter …")
            return
        }
        tx = CBMutableCharacteristic(type: CBUUID(string: DCXLink.txCharacteristicUUID), properties: [.notify],
                                     value: nil, permissions: [.readable])
        rx = CBMutableCharacteristic(type: CBUUID(string: DCXLink.rxCharacteristicUUID),
                                     properties: [.write, .writeWithoutResponse], value: nil, permissions: [.writeable])
        let service = CBMutableService(type: CBUUID(string: DCXLink.serviceUUID), primary: true)
        service.characteristics = [rx, tx]
        manager.add(service)
        manager.startAdvertising([CBAdvertisementDataLocalNameKey: "DCX-EMU",
                                  CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: DCXLink.serviceUUID)]])
        print("Annonserer DCX-EMU (\(DCXLink.serviceUUID)). Lab-PSK, kjøretøypolicy, simulert bil.")
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.gateway.pump(seconds: 0.05) }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        subscriber = central
        gateway.maxPayload = max(20, central.maximumUpdateValueLength) - DCXLink.overhead
        print("Klient abonnerer, maks notify \(central.maximumUpdateValueLength) byte")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        subscriber = nil
        outbox.removeAll()
        print("Klient koblet fra")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests where request.characteristic.uuid == rx.uuid {
            if let value = request.value { gateway.receive(Array(value)) }
        }
        if let first = requests.first { manager.respond(to: first, withResult: .success) }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        flush()
    }

    private func enqueue(_ data: Data) {
        guard subscriber != nil else { return }
        outbox.append(data)
        flush()
    }

    private func flush() {
        while let next = outbox.first {
            guard manager.updateValue(next, for: tx, onSubscribedCentrals: nil) else { return }
            outbox.removeFirst()
        }
    }
}

let emulator = PeripheralEmulator()
withExtendedLifetime(emulator) { RunLoop.main.run() }
