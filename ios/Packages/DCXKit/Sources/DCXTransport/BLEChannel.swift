import CoreBluetooth
import DCXCore
import Foundation
import os

/// GATT layout of a BLE device that carries bytes on one write and one notify characteristic.
public struct BLEProfile: Sendable, Equatable {
    public var name: String
    public var serviceUUIDs: [String]
    public var writeUUIDs: [String]
    public var notifyUUIDs: [String]
    /// Text adapters (ELM327) stream; the DCX gateway sends one frame per notification.
    public var isStream: Bool
    public var restoreIdentifier: String

    /// DCX ESP32 gateway (spec/dcx-link-v1.md §1).
    public static let dcxGateway = BLEProfile(
        name: "DCX Gateway", serviceUUIDs: [DCXLink.serviceUUID], writeUUIDs: [DCXLink.rxCharacteristicUUID],
        notifyUUIDs: [DCXLink.txCharacteristicUUID], isStream: false, restoreIdentifier: "no.dcx.central.gateway")

    /// Common BLE ELM327 layouts (FFF0/FFF1/FFF2 and FFE0/FFE1). Vendors differ; OBDLink uses its own
    /// service, see docs/research/02-ios-ble-maskinvare.md.
    public static let elm327 = BLEProfile(
        name: "ELM327", serviceUUIDs: ["FFF0", "FFE0"], writeUUIDs: ["FFF2", "FFE1"], notifyUUIDs: ["FFF1", "FFE1"],
        isStream: true, restoreIdentifier: "no.dcx.central.elm327")
}

/// Core Bluetooth central channel. Follows Apple's background rules: the app declares
/// `bluetooth-central`, scans by service UUID, uses state restoration and pending connects.
/// It never tries to keep the app alive by other means.
public final class BLEChannel: NSObject, ByteChannel {
    public let profile: BLEProfile
    public var isStream: Bool { profile.isStream }
    public private(set) var maxFrameLength = 20
    public var onReceive: (([UInt8]) -> Void)?
    public var onClose: ((String?) -> Void)?
    public var scanTimeout: Duration = .seconds(12)
    public private(set) var peripheralName: String?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var openContinuation: CheckedContinuation<Void, any Error>?
    private var writeContinuations: [CheckedContinuation<Void, any Error>] = []
    private var poweredOnContinuation: CheckedContinuation<Void, any Error>?
    private var userClosed = false
    private let logger = Logger(subsystem: "no.dcx.transport", category: "BLE")
    private var knownPeripheralKey: String { "dcx.ble.known.\(profile.restoreIdentifier)" }

    public init(profile: BLEProfile) {
        self.profile = profile
        super.init()
    }

    private var serviceUUIDs: [CBUUID] { profile.serviceUUIDs.map(CBUUID.init(string:)) }

    // MARK: ByteChannel

    public func open() async throws {
        userClosed = false
        let central = ensureCentral()
        if central.state != .poweredOn {
            try await withCheckedThrowingContinuation { poweredOnContinuation = $0 }
        }
        try await withCheckedThrowingContinuation { continuation in
            openContinuation = continuation
            if let known = knownPeripheral(central) {
                attach(known)
                central.connect(known)
            } else {
                central.scanForPeripherals(withServices: serviceUUIDs)
            }
            Task { [weak self, scanTimeout] in
                try? await Task.sleep(for: scanTimeout)
                self?.failOpen(ChannelError.unavailable("fant ingen \(self?.profile.name ?? "enhet") innen tidsfristen"))
            }
        }
    }

    public func write(_ frame: [UInt8]) async throws {
        guard let peripheral, let writeCharacteristic, peripheral.state == .connected else { throw ChannelError.notOpen }
        let withResponse = writeCharacteristic.properties.contains(.write)
        if withResponse {
            try await withCheckedThrowingContinuation { continuation in
                writeContinuations.append(continuation)
                peripheral.writeValue(Data(frame), for: writeCharacteristic, type: .withResponse)
            }
        } else {
            peripheral.writeValue(Data(frame), for: writeCharacteristic, type: .withoutResponse)
        }
    }

    public func close() {
        userClosed = true
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        failWrites(ChannelError.closed("lukket"))
        failOpen(ChannelError.closed("lukket"))
    }

    /// Forgets the remembered device so the next `open()` scans again.
    public func forgetDevice() { UserDefaults.standard.removeObject(forKey: knownPeripheralKey) }

    // MARK: Helpers

    private func ensureCentral() -> CBCentralManager {
        if let central { return central }
        var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: true]
        #if os(iOS)
        options[CBCentralManagerOptionRestoreIdentifierKey] = profile.restoreIdentifier
        #endif
        let central = CBCentralManager(delegate: self, queue: .main, options: options)
        self.central = central
        return central
    }

    private func knownPeripheral(_ central: CBCentralManager) -> CBPeripheral? {
        if let connected = central.retrieveConnectedPeripherals(withServices: serviceUUIDs).first { return connected }
        guard let string = UserDefaults.standard.string(forKey: knownPeripheralKey), let id = UUID(uuidString: string) else {
            return nil
        }
        return central.retrievePeripherals(withIdentifiers: [id]).first
    }

    private func attach(_ peripheral: CBPeripheral) {
        self.peripheral = peripheral
        peripheral.delegate = self
        peripheralName = peripheral.name
    }

    private func failOpen(_ error: any Error) {
        guard let continuation = openContinuation else { return }
        openContinuation = nil
        central?.stopScan()
        continuation.resume(throwing: error)
    }

    private func failWrites(_ error: any Error) {
        let pending = writeContinuations
        writeContinuations.removeAll()
        pending.forEach { $0.resume(throwing: error) }
    }

    private func finishOpenIfReady() {
        guard let peripheral, writeCharacteristic != nil, notifyCharacteristic?.isNotifying == true else { return }
        maxFrameLength = peripheral.maximumWriteValueLength(for: .withoutResponse)
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: knownPeripheralKey)
        logger.info("BLE ready, frame length \(self.maxFrameLength)")
        openContinuation?.resume()
        openContinuation = nil
    }
}

extension BLEChannel: @preconcurrency CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            poweredOnContinuation?.resume()
            poweredOnContinuation = nil
        case .unauthorized:
            poweredOnContinuation?.resume(throwing: ChannelError.unavailable("Bluetooth-tilgang er ikke gitt"))
            poweredOnContinuation = nil
        case .unsupported:
            poweredOnContinuation?.resume(throwing: ChannelError.unavailable("Bluetooth LE støttes ikke på denne enheten"))
            poweredOnContinuation = nil
        case .poweredOff:
            poweredOnContinuation?.resume(throwing: ChannelError.unavailable("Bluetooth er slått av"))
            poweredOnContinuation = nil
        default:
            break
        }
    }

    #if os(iOS)
    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        // iOS relaunched the app for a BLE event. Re-adopt the peripheral; the client re-handshakes.
        if let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first {
            attach(restored)
        }
    }
    #endif

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard openContinuation != nil, self.peripheral == nil || self.peripheral?.state != .connected else { return }
        central.stopScan()
        attach(peripheral)
        central.connect(peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices(serviceUUIDs)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        failOpen(ChannelError.unavailable(error?.localizedDescription ?? "tilkobling feilet"))
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                               error: (any Error)?) {
        writeCharacteristic = nil
        notifyCharacteristic = nil
        failWrites(ChannelError.closed("frakoblet"))
        failOpen(ChannelError.closed(error?.localizedDescription ?? "frakoblet"))
        onClose?(userClosed ? nil : (error?.localizedDescription ?? "enheten koblet fra"))
    }
}

extension BLEChannel: @preconcurrency CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard let service = peripheral.services?.first(where: { serviceUUIDs.contains($0.uuid) }) else {
            failOpen(ChannelError.unavailable("tjenesten finnes ikke på enheten"))
            return
        }
        let wanted = (profile.writeUUIDs + profile.notifyUUIDs).map(CBUUID.init(string:))
        peripheral.discoverCharacteristics(wanted, for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                           error: (any Error)?) {
        let characteristics = service.characteristics ?? []
        writeCharacteristic = characteristics.first {
            profile.writeUUIDs.map(CBUUID.init(string:)).contains($0.uuid)
                && ($0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse))
        }
        notifyCharacteristic = characteristics.first {
            profile.notifyUUIDs.map(CBUUID.init(string:)).contains($0.uuid)
                && ($0.properties.contains(.notify) || $0.properties.contains(.indicate))
        }
        guard let notifyCharacteristic, writeCharacteristic != nil else {
            failOpen(ChannelError.unavailable("mangler skrive- eller notify-karakteristikk"))
            return
        }
        peripheral.setNotifyValue(true, for: notifyCharacteristic)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                           error: (any Error)?) {
        if let error {
            failOpen(ChannelError.unavailable(error.localizedDescription))
            return
        }
        finishOpenIfReady()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                           error: (any Error)?) {
        guard error == nil, characteristic.uuid == notifyCharacteristic?.uuid, let value = characteristic.value else { return }
        onReceive?(Array(value))
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                           error: (any Error)?) {
        guard !writeContinuations.isEmpty else { return }
        let continuation = writeContinuations.removeFirst()
        if let error {
            continuation.resume(throwing: ChannelError.closed(error.localizedDescription))
        } else {
            continuation.resume()
        }
    }
}
