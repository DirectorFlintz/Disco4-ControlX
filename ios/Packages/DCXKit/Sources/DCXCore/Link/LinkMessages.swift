import CryptoKit
import Foundation

public enum GatewayMode: UInt8, Sendable, CaseIterable {
    case idle = 0, passive = 1, diagRead = 2
}

public enum DiagStatus: UInt8, Sendable {
    case ok = 0, timeout = 1, negative = 2, policyRejected = 3, busError = 4, notAuthenticated = 5, wrongMode = 6
}

public struct GatewayCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let passiveCapture = Self(rawValue: 1 << 0)
    public static let diagRead = Self(rawValue: 1 << 1)
    public static let logStorage = Self(rawValue: 1 << 2)
    public static let batteryMonitor = Self(rawValue: 1 << 3)
    public static let dualBus = Self(rawValue: 1 << 4)
    public static let simulator = Self(rawValue: 1 << 5)
    /// The gateway runs policy v2 controls (CONTROL_REQUEST / CONTROL_RESULT).
    public static let control = Self(rawValue: 1 << 6)
}

public enum LinkAuth {
    public static let label: [UInt8] = Array("DCX1".utf8)
    public static let macLength = 16

    public static func mac(psk: [UInt8], clientNonce: [UInt8], gatewayNonce: [UInt8]) -> [UInt8] {
        precondition(clientNonce.count == 16 && gatewayNonce.count == 16, "nonces must be 16 bytes")
        let key = SymmetricKey(data: psk)
        let code = HMAC<SHA256>.authenticationCode(for: label + clientNonce + gatewayNonce, using: key)
        return Array(Array(code).prefix(macLength))
    }

    /// Constant-time comparison.
    public static func verify(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in a.indices { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    public static func randomNonce() -> [UInt8] {
        var g = SystemRandomNumberGenerator()
        return (0..<16).map { _ in UInt8.random(in: 0...255, using: &g) }
    }
}

public struct Hello: Equatable, Sendable {
    public var protocolVersion: UInt8 = DCXLink.version
    public var clientNonce: [UInt8]
    public init(clientNonce: [UInt8], protocolVersion: UInt8 = DCXLink.version) {
        self.clientNonce = clientNonce
        self.protocolVersion = protocolVersion
    }
    public func encoded() -> [UInt8] { [protocolVersion] + clientNonce }
    public init(decoding p: [UInt8]) throws(LinkError) {
        guard p.count == 17 else { throw LinkError(.invalidPayload, "HELLO length") }
        self.init(clientNonce: Array(p[1...]), protocolVersion: p[0])
    }
}

public struct HelloAck: Equatable, Sendable {
    public var protocolVersion: UInt8
    public var capabilities: GatewayCapabilities
    public var gatewayNonce: [UInt8]
    public var mode: UInt8
    public var firmware: String

    public init(protocolVersion: UInt8 = 1, capabilities: GatewayCapabilities, gatewayNonce: [UInt8], mode: UInt8, firmware: String) {
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
        self.gatewayNonce = gatewayNonce
        self.mode = mode
        self.firmware = firmware
    }

    public func encoded() -> [UInt8] {
        let fw = Array(firmware.utf8.prefix(255))
        var out: [UInt8] = [protocolVersion]
        out.appendLE(capabilities.rawValue)
        out += gatewayNonce + [mode, UInt8(fw.count)] + fw
        return out
    }

    public init(decoding p: [UInt8]) throws(LinkError) {
        var r = ByteReader(p)
        let ver = try r.u8()
        let caps = try r.le(UInt32.self)
        let nonce = try r.take(16)
        let mode = try r.u8()
        let fwLen = Int(try r.u8())
        guard r.remaining == fwLen else { throw LinkError(.invalidPayload, "HELLO_ACK fw length") }
        let fw = String(decoding: try r.take(fwLen), as: UTF8.self)
        self.init(protocolVersion: ver, capabilities: GatewayCapabilities(rawValue: caps), gatewayNonce: nonce, mode: mode, firmware: fw)
    }
}

public struct DiagRequestPayload: Equatable, Sendable {
    public var correlation: UInt16
    public var bus: UInt8
    public var txID: UInt32
    public var rxID: UInt32
    public var timeoutMs: UInt16
    public var request: [UInt8]

    public init(correlation: UInt16, bus: UInt8 = 0, txID: UInt32, rxID: UInt32, timeoutMs: UInt16, request: [UInt8]) {
        self.correlation = correlation
        self.bus = bus
        self.txID = txID
        self.rxID = rxID
        self.timeoutMs = timeoutMs
        self.request = request
    }

    public func encoded() -> [UInt8] {
        var out: [UInt8] = []
        out.appendLE(correlation)
        out.append(bus)
        out.appendLE(txID)
        out.appendLE(rxID)
        out.appendLE(timeoutMs)
        return out + request
    }

    public init(decoding p: [UInt8]) throws(LinkError) {
        var r = ByteReader(p)
        self.init(correlation: try r.le(UInt16.self), bus: try r.u8(), txID: try r.le(UInt32.self),
                  rxID: try r.le(UInt32.self), timeoutMs: try r.le(UInt16.self), request: r.rest())
    }
}

public struct DiagResponsePayload: Equatable, Sendable {
    public var correlation: UInt16
    public var status: UInt8
    public var rxID: UInt32
    public var response: [UInt8]

    public init(correlation: UInt16, status: DiagStatus, rxID: UInt32, response: [UInt8]) {
        self.correlation = correlation
        self.status = status.rawValue
        self.rxID = rxID
        self.response = response
    }

    public var diagStatus: DiagStatus? { DiagStatus(rawValue: status) }

    public func encoded() -> [UInt8] {
        var out: [UInt8] = []
        out.appendLE(correlation)
        out.append(status)
        out.appendLE(rxID)
        return out + response
    }

    public init(decoding p: [UInt8]) throws(LinkError) {
        var r = ByteReader(p)
        correlation = try r.le(UInt16.self)
        status = try r.u8()
        rxID = try r.le(UInt32.self)
        response = r.rest()
    }
}

public enum ControlStatus: UInt8, Sendable {
    case sent = 0, policyRejected = 1, preconditionFailed = 2, wrongMode = 3, busError = 4
}

/// CONTROL_REQUEST: the app sends a catalog key, never CAN bytes. The gateway judges it with its own
/// compiled-in catalog and bus measurements (policy v2, `spec/dcx-link-v1.md` §5.1).
public struct ControlRequestPayload: Equatable, Sendable {
    public static let maxIDLength = 32

    public var correlation: UInt16
    /// Per-session counter the app raises each time the owner confirms. The gateway accepts each value once.
    public var confirm: UInt32
    public var confirmations: Confirmations
    public var controlID: String

    public struct Confirmations: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let outdoors = Self(rawValue: 1 << 0)
    }

    public init(correlation: UInt16, confirm: UInt32, confirmations: Confirmations = [], controlID: String) {
        self.correlation = correlation
        self.confirm = confirm
        self.confirmations = confirmations
        self.controlID = controlID
    }

    public func encoded() throws(LinkError) -> [UInt8] {
        let id = Array(controlID.utf8)
        guard (1...Self.maxIDLength).contains(id.count), id.allSatisfy({ (0x21...0x7E).contains($0) }) else {
            throw LinkError(.invalidPayload, "control_id length")
        }
        var out: [UInt8] = []
        out.appendLE(correlation)
        out.appendLE(confirm)
        out.append(confirmations.rawValue)
        out.append(UInt8(id.count))
        return out + id
    }

    public init(decoding p: [UInt8]) throws(LinkError) {
        var r = ByteReader(p)
        correlation = try r.le(UInt16.self)
        confirm = try r.le(UInt32.self)
        confirmations = Confirmations(rawValue: try r.u8())
        let count = Int(try r.u8())
        let id = try r.take(count)
        guard (1...Self.maxIDLength).contains(count), r.remaining == 0,
              id.allSatisfy({ (0x21...0x7E).contains($0) }) else {
            throw LinkError(.invalidPayload, "CONTROL_REQUEST length")
        }
        controlID = String(decoding: id, as: UTF8.self)
    }
}

public struct ControlResultPayload: Equatable, Sendable {
    public static let readbackUnknown = Int32.min

    public var correlation: UInt16
    public var status: UInt8
    /// Last trusted value of the control's readback signal x1000, or `readbackUnknown`.
    public var readback: Int32
    public var message: String

    public init(correlation: UInt16, status: ControlStatus, readback: Int32 = readbackUnknown, message: String) {
        self.correlation = correlation
        self.status = status.rawValue
        self.readback = readback
        self.message = message
    }

    public var controlStatus: ControlStatus? { ControlStatus(rawValue: status) }
    public var readbackValue: Double? { readback == Self.readbackUnknown ? nil : Double(readback) / 1000 }

    public func encoded() -> [UInt8] {
        var out: [UInt8] = []
        out.appendLE(correlation)
        out.append(status)
        out.appendLE(UInt32(bitPattern: readback))
        return out + Array(message.utf8)
    }

    public init(decoding p: [UInt8]) throws(LinkError) {
        var r = ByteReader(p)
        correlation = try r.le(UInt16.self)
        status = try r.u8()
        readback = Int32(bitPattern: try r.le(UInt32.self))
        message = String(decoding: r.rest(), as: UTF8.self)
    }
}

public struct CANRecord: Equatable, Sendable {
    public var timestampUs: UInt32
    public var id: UInt32
    public var extended: Bool
    public var bus: UInt8
    public var data: [UInt8]

    public init(timestampUs: UInt32, id: UInt32, extended: Bool = false, bus: UInt8 = 0, data: [UInt8]) {
        self.timestampUs = timestampUs
        self.id = id
        self.extended = extended
        self.bus = bus
        self.data = data
    }

    public static let headerSize = 10

    func encode(into out: inout [UInt8]) {
        out.appendLE(timestampUs)
        out.appendLE((id & 0x1FFF_FFFF) | (extended ? 0x8000_0000 : 0))
        out.append(bus)
        out.append(UInt8(data.count))
        out += data
    }

    public static func encodeBatch(_ records: [CANRecord]) -> [UInt8] {
        precondition(records.count <= 255)
        var out: [UInt8] = [UInt8(records.count)]
        for r in records { r.encode(into: &out) }
        return out
    }

    static func decodeRecords(_ reader: inout ByteReader, count: Int) throws(LinkError) -> [CANRecord] {
        var out: [CANRecord] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            let ts = try reader.le(UInt32.self)
            let rawID = try reader.le(UInt32.self)
            let bus = try reader.u8()
            let dlc = Int(try reader.u8())
            guard dlc <= 8 else { throw LinkError(.invalidPayload, "bad dlc") }
            out.append(CANRecord(timestampUs: ts, id: rawID & 0x1FFF_FFFF, extended: rawID & 0x8000_0000 != 0,
                                 bus: bus, data: try reader.take(dlc)))
        }
        guard reader.remaining == 0 else { throw LinkError(.invalidPayload, "trailing bytes") }
        return out
    }

    public static func decodeBatch(_ p: [UInt8]) throws(LinkError) -> [CANRecord] {
        var r = ByteReader(p)
        let count = Int(try r.u8())
        return try decodeRecords(&r, count: count)
    }

    /// LOG_CHUNK: first_record u32, count u8, records.
    public static func decodeLogChunk(_ p: [UInt8]) throws(LinkError) -> (first: UInt32, records: [CANRecord]) {
        var r = ByteReader(p)
        let first = try r.le(UInt32.self)
        let count = Int(try r.u8())
        return (first, try decodeRecords(&r, count: count))
    }
}

public struct GatewayStatus: Equatable, Sendable {
    public var batteryMillivolts: UInt16
    public var mode: UInt8
    public var busState: UInt8
    public var rxFrames: UInt32
    public var txFrames: UInt32
    public var rxErrors: UInt16
    public var txErrors: UInt16
    public var bufferPercent: UInt8
    public var temperatureC: Int8
    public var uptimeSeconds: UInt32
    public var logRecords: UInt32

    public static let size = 26

    public init(batteryMillivolts: UInt16, mode: UInt8, busState: UInt8, rxFrames: UInt32, txFrames: UInt32,
                rxErrors: UInt16, txErrors: UInt16, bufferPercent: UInt8, temperatureC: Int8,
                uptimeSeconds: UInt32, logRecords: UInt32) {
        self.batteryMillivolts = batteryMillivolts
        self.mode = mode
        self.busState = busState
        self.rxFrames = rxFrames
        self.txFrames = txFrames
        self.rxErrors = rxErrors
        self.txErrors = txErrors
        self.bufferPercent = bufferPercent
        self.temperatureC = temperatureC
        self.uptimeSeconds = uptimeSeconds
        self.logRecords = logRecords
    }

    public var batteryVolts: Double? { batteryMillivolts == 0 ? nil : Double(batteryMillivolts) / 1000 }

    public func encoded() -> [UInt8] {
        var out: [UInt8] = []
        out.appendLE(batteryMillivolts)
        out += [mode, busState]
        out.appendLE(rxFrames)
        out.appendLE(txFrames)
        out.appendLE(rxErrors)
        out.appendLE(txErrors)
        out.append(bufferPercent)
        out.append(UInt8(bitPattern: temperatureC))
        out.appendLE(uptimeSeconds)
        out.appendLE(logRecords)
        return out
    }

    public init(decoding p: [UInt8]) throws(LinkError) {
        guard p.count == Self.size else { throw LinkError(.invalidPayload, "STATUS length") }
        var r = ByteReader(p)
        batteryMillivolts = try r.le(UInt16.self)
        mode = try r.u8()
        busState = try r.u8()
        rxFrames = try r.le(UInt32.self)
        txFrames = try r.le(UInt32.self)
        rxErrors = try r.le(UInt16.self)
        txErrors = try r.le(UInt16.self)
        bufferPercent = try r.u8()
        temperatureC = Int8(bitPattern: try r.u8())
        uptimeSeconds = try r.le(UInt32.self)
        logRecords = try r.le(UInt32.self)
    }
}

public enum ErrorPayload {
    public static func encode(_ code: LinkErrorCode, _ message: String) -> [UInt8] {
        var out: [UInt8] = []
        out.appendLE(code.rawValue)
        return out + Array(message.utf8)
    }

    public static func decode(_ p: [UInt8]) throws(LinkError) -> (code: UInt16, message: String) {
        guard p.count >= 2 else { throw LinkError(.invalidPayload, "ERROR length") }
        return (p.readLE(UInt16.self, at: 0), String(decoding: p[2...], as: UTF8.self))
    }
}

/// Small fixed-layout payloads (spec §3). All little-endian.
public enum LinkPayloads {
    public static func authResult(ok: Bool, sessionID: UInt32) -> [UInt8] {
        var out: [UInt8] = [ok ? 0 : 1]
        out.appendLE(sessionID)
        return out
    }

    public static func decodeAuthResult(_ p: [UInt8]) throws(LinkError) -> (ok: Bool, sessionID: UInt32) {
        var r = ByteReader(p)
        let status = try r.u8()
        return (status == 0, try r.le(UInt32.self))
    }

    public static func modeState(_ mode: GatewayMode, reason: UInt8 = 0) -> [UInt8] { [mode.rawValue, reason] }

    public static func decodeModeState(_ p: [UInt8]) throws(LinkError) -> GatewayMode {
        guard let raw = p.first, let mode = GatewayMode(rawValue: raw) else { throw LinkError(.invalidPayload, "bad mode") }
        return mode
    }

    public struct Filter: Equatable, Sendable {
        public var id: UInt32
        public var mask: UInt32
        public init(id: UInt32, mask: UInt32) {
            self.id = id
            self.mask = mask
        }
        public func matches(_ canID: UInt32) -> Bool { canID & mask == id & mask }
    }

    public static func filterSet(_ filters: [Filter]) -> [UInt8] {
        precondition(filters.count <= 255)
        var out: [UInt8] = [UInt8(filters.count)]
        for f in filters {
            out.appendLE(f.id)
            out.appendLE(f.mask)
        }
        return out
    }

    public static func decodeFilterSet(_ p: [UInt8]) throws(LinkError) -> [Filter] {
        var r = ByteReader(p)
        let count = Int(try r.u8())
        var out: [Filter] = []
        for _ in 0..<count { out.append(Filter(id: try r.le(UInt32.self), mask: try r.le(UInt32.self))) }
        guard r.remaining == 0 else { throw LinkError(.invalidPayload, "bad filter list") }
        return out
    }

    public static func ack(seq: UInt16, status: UInt8 = 0) -> [UInt8] {
        var out: [UInt8] = []
        out.appendLE(seq)
        out.append(status)
        return out
    }

    public static func u32(_ value: UInt32) -> [UInt8] {
        var out: [UInt8] = []
        out.appendLE(value)
        return out
    }

    public static func decodeU32(_ p: [UInt8]) throws(LinkError) -> UInt32 {
        var r = ByteReader(p)
        return try r.le(UInt32.self)
    }

    public static func logChunk(first: UInt32, records: [CANRecord]) -> [UInt8] {
        precondition(records.count <= 255)
        var out = u32(first)
        out.append(UInt8(records.count))
        for record in records { record.encode(into: &out) }
        return out
    }
}

extension CANRecord {
    public init(_ frame: CANFrame) {
        self.init(timestampUs: UInt32(truncatingIfNeeded: Int64(frame.timestamp * 1_000_000)), id: frame.id,
                  extended: frame.extended, bus: frame.bus, data: frame.data)
    }

    public var canFrame: CANFrame {
        CANFrame(id: id, data: data, timestamp: Double(timestampUs) / 1_000_000, extended: extended, bus: bus)
    }
}
