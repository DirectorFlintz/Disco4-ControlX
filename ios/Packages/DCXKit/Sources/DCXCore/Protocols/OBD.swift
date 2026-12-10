import Foundation

/// SAE J1979 / ISO 15031-5 decoding of standard OBD-II data.
public enum OBD {
    public static let functionalRequestID: UInt32 = 0x7DF
    public static let physicalRequestIDs: ClosedRange<UInt32> = 0x7E0...0x7E7
    public static let responseIDs: ClosedRange<UInt32> = 0x7E8...0x7EF

    static let letters: [Character] = ["P", "C", "B", "U"]

    public static func decodeDTC(_ hi: UInt8, _ lo: UInt8) -> String {
        let letter = letters[Int(hi >> 6)]
        return "\(letter)\((hi >> 4) & 0x03)\(String(hi & 0x0F, radix: 16, uppercase: true))\(String(format: "%02X", lo))"
    }

    public static func encodeDTC(_ code: String) -> [UInt8]? {
        let c = Array(code.uppercased())
        guard c.count == 5, let letter = letters.firstIndex(of: c[0]), let d1 = c[1].wholeNumberValue, d1 < 4,
              let d2 = c[2].hexDigitValue, let lo = UInt8(String(c[3...4]), radix: 16) else { return nil }
        return [UInt8(letter << 6) | UInt8(d1 << 4) | UInt8(d2), lo]
    }

    /// Mode 03/07/0A on CAN: [sid, count, hi, lo, ...].
    public static func decodeDTCList(_ response: [UInt8], expectedSID: UInt8 = 0x43) -> [String]? {
        guard response.count >= 2, response[0] == expectedSID else { return nil }
        let count = Int(response[1])
        guard response.count >= 2 + 2 * count else { return nil }
        return (0..<count).map { decodeDTC(response[2 + 2 * $0], response[3 + 2 * $0]) }
    }

    public static func decodeSupportedPIDs(base: UInt8, _ data: [UInt8]) -> [UInt8] {
        guard data.count >= 4 else { return [] }
        let bits = data.readBE(UInt32.self, at: 0)
        return (0..<32).compactMap { i in bits & (1 << (31 - UInt32(i))) != 0 ? base &+ UInt8(i + 1) : nil }
    }

    public struct MonitorStatus: Equatable, Sendable {
        public var milOn: Bool
        public var dtcCount: Int
        public var compressionIgnition: Bool
    }

    public static func decodeMonitorStatus(_ d: [UInt8]) -> MonitorStatus? {
        guard d.count >= 2 else { return nil }
        return MonitorStatus(milOn: d[0] & 0x80 != 0, dtcCount: Int(d[0] & 0x7F), compressionIgnition: d[1] & 0x08 != 0)
    }

    public static let obdStandards: [UInt8: String] = [
        1: "OBD-II (CARB)", 2: "OBD (EPA)", 3: "OBD og OBD-II", 4: "OBD-I", 5: "Ikke OBD-kompatibel",
        6: "EOBD (Europa)", 7: "EOBD og OBD-II", 8: "EOBD og OBD", 9: "EOBD, OBD og OBD-II", 10: "JOBD",
        13: "JOBD, EOBD og OBD-II", 17: "EMD", 33: "HD EOBD-I", 34: "HD EOBD-I N",
    ]

    /// Mode 09 PID 02 on CAN: [0x49, 0x02, count, 17 ASCII].
    public static func decodeVIN(_ response: [UInt8]) -> String? {
        guard response.count >= 4, response[0] == 0x49, response[1] == 0x02 else { return nil }
        return String(decoding: response[3...], as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
    }
}

/// A linear standard PID: value = raw * mul / div + offset.
public struct PIDDefinition: Codable, Hashable, Sendable, Identifiable {
    public var pid: String
    public var name: String
    public var name_no: String
    public var unit: String
    public var bytes: Int
    public var mul: Double
    public var div: Double
    public var offset: Double
    public var min: Double?
    public var max: Double?
    public var verification: String
    public var source: String
    public var diesel_relevance: String
    public var vehicle_support: String

    public var id: String { pid }
    public var code: UInt8 { UInt8(pid, radix: 16) ?? 0 }
    public var displayName: String { name_no }

    public func decode(_ data: [UInt8]) -> Double? {
        guard data.count >= bytes else { return nil }
        var raw: UInt64 = 0
        for b in data.prefix(bytes) { raw = (raw << 8) | UInt64(b) }
        return Double(raw) * mul / div + offset
    }

    public func encode(_ value: Double) -> [UInt8] {
        let maxRaw = Double((UInt64(1) << UInt64(8 * bytes)) - 1)
        let raw = UInt64(Swift.max(0, Swift.min(maxRaw, ((value - offset) * div / mul).rounded())))
        return (0..<bytes).reversed().map { UInt8((raw >> UInt64(8 * $0)) & 0xFF) }
    }
}

public struct PIDCatalog: Sendable {
    public let definitions: [UInt8: PIDDefinition]

    struct File: Decodable { let pids: [PIDDefinition] }

    public init(definitions: [PIDDefinition]) {
        self.definitions = Dictionary(uniqueKeysWithValues: definitions.map { ($0.code, $0) })
    }

    public static let standard: PIDCatalog = {
        guard let url = Bundle.module.url(forResource: "obd_pids", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            preconditionFailure("obd_pids.json missing from DCXCore resources – run scripts/sync_shared.sh")
        }
        return PIDCatalog(definitions: file.pids)
    }()

    public subscript(pid: UInt8) -> PIDDefinition? { definitions[pid] }

    public var sorted: [PIDDefinition] { definitions.values.sorted { $0.code < $1.code } }

    public enum Mode01Value: Equatable, Sendable {
        case supported([UInt8])
        case monitor(OBD.MonitorStatus)
        case standard(String)
        case number(Double, PIDDefinition)
    }

    /// Decodes a positive mode 01 response [0x41, pid, data...].
    public func decodeMode01(_ response: [UInt8]) -> (pid: UInt8, value: Mode01Value)? {
        guard response.count >= 2, response[0] == 0x41 else { return nil }
        let pid = response[1], data = Array(response.dropFirst(2))
        switch pid {
        case 0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0:
            return (pid, .supported(OBD.decodeSupportedPIDs(base: pid, data)))
        case 0x01:
            return OBD.decodeMonitorStatus(data).map { (pid, .monitor($0)) }
        case 0x1C:
            guard let b = data.first else { return nil }
            return (pid, .standard(OBD.obdStandards[b] ?? "ukjent (\(b))"))
        default:
            guard let def = definitions[pid], let v = def.decode(data) else { return nil }
            return (pid, .number(v, def))
        }
    }
}
