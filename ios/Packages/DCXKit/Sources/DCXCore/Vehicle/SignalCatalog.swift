import Foundation

/// Broadcast CAN signals from `data/signal_catalog.json`. Mirrors `lab/dcxlab/signals.py`.
///
/// Every signal has two independent decodings:
/// * `simulator`: synthetic frames from the DCX simulator. Says nothing about the real car.
/// * `vehicle`: empty until the signal is found on the owner's car and confirmed by an experiment.
public enum SignalProfile: String, Sendable, Codable, CaseIterable {
    case simulator, vehicle
}

/// Bit layout of one signal inside a classic CAN frame.
///
/// Reads `length` bits from the integer built of the bytes starting at `byte` in `byteOrder`, shifted
/// `bit` places from the least significant bit. Value = raw × scale + offset.
public struct SignalLayout: Sendable, Hashable, Codable {
    public enum ByteOrder: String, Sendable, Codable { case big, little }

    public var bus: String
    public var canID: UInt32
    public var byte: Int
    public var bit: Int
    public var length: Int
    public var byteOrder: ByteOrder
    public var signed: Bool
    public var scale: Double
    public var offset: Double
    public var periodMs: Int?

    public init(bus: String = "HS", canID: UInt32, byte: Int, bit: Int = 0, length: Int, byteOrder: ByteOrder = .big,
                signed: Bool = false, scale: Double = 1, offset: Double = 0, periodMs: Int? = nil) {
        precondition((1...32).contains(length) && bit >= 0 && byte >= 0, "invalid signal layout")
        self.bus = bus
        self.canID = canID
        self.byte = byte
        self.bit = bit
        self.length = length
        self.byteOrder = byteOrder
        self.signed = signed
        self.scale = scale
        self.offset = offset
        self.periodMs = periodMs
    }

    enum CodingKeys: String, CodingKey {
        case bus, byte, bit, length, signed, scale, offset
        case canID = "can_id", byteOrder = "byte_order", periodMs = "period_ms"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let idText = try c.decode(String.self, forKey: .canID)
        guard let id = UInt32(idText.replacingOccurrences(of: "0x", with: ""), radix: 16) else {
            throw DecodingError.dataCorruptedError(forKey: .canID, in: c, debugDescription: "bad CAN ID \(idText)")
        }
        self.init(bus: try c.decode(String.self, forKey: .bus), canID: id, byte: try c.decode(Int.self, forKey: .byte),
                  bit: try c.decodeIfPresent(Int.self, forKey: .bit) ?? 0, length: try c.decode(Int.self, forKey: .length),
                  byteOrder: try c.decodeIfPresent(ByteOrder.self, forKey: .byteOrder) ?? .big,
                  signed: try c.decodeIfPresent(Bool.self, forKey: .signed) ?? false,
                  scale: try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1,
                  offset: try c.decodeIfPresent(Double.self, forKey: .offset) ?? 0,
                  periodMs: try c.decodeIfPresent(Int.self, forKey: .periodMs))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bus, forKey: .bus)
        try c.encode(String(format: "0x%03X", canID), forKey: .canID)
        try c.encode(byte, forKey: .byte)
        try c.encode(bit, forKey: .bit)
        try c.encode(length, forKey: .length)
        try c.encode(byteOrder, forKey: .byteOrder)
        try c.encode(signed, forKey: .signed)
        try c.encode(scale, forKey: .scale)
        try c.encode(offset, forKey: .offset)
        try c.encodeIfPresent(periodMs, forKey: .periodMs)
    }

    public var byteCount: Int { (bit + length + 7) / 8 }
    private var mask: UInt64 { length >= 64 ? .max : (UInt64(1) << UInt64(length)) - 1 }

    private func word(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        let ordered = byteOrder == .big ? Array(bytes) : bytes.reversed()
        return ordered.reduce(0) { ($0 << 8) | UInt64($1) }
    }

    public func raw(_ data: [UInt8]) -> Int64? {
        guard byte + byteCount <= data.count else { return nil }
        let value = (word(data[byte..<byte + byteCount]) >> UInt64(bit)) & mask
        if signed, value >> UInt64(length - 1) & 1 == 1 {
            return Int64(value) - Int64(1) << Int64(length)
        }
        return Int64(value)
    }

    public func decode(_ data: [UInt8]) -> Double? {
        raw(data).map { Double($0) * scale + offset }
    }

    /// Writes `value` into `data`, leaving the other bits untouched. Used by the simulator.
    public func encode(_ value: Double, into data: inout [UInt8]) {
        guard byte + byteCount <= data.count else { return }
        let rawValue = Int64(((value - offset) / scale).rounded(.toNearestOrEven))
        let bits = UInt64(bitPattern: rawValue) & mask
        var current = word(data[byte..<byte + byteCount])
        current = (current & ~(mask << UInt64(bit))) | (bits << UInt64(bit))
        var out = (0..<byteCount).map { UInt8(truncatingIfNeeded: current >> (8 * UInt64($0))) }  // little endian
        if byteOrder == .big { out.reverse() }
        data.replaceSubrange(byte..<byte + byteCount, with: out)
    }
}

/// A CAN ID published for a sibling platform (D3, L322, XF, FL2). Always a hypothesis for the D4:
/// shown only as a hint while searching with markers, never decoded and never sent.
public struct KnownCandidate: Sendable, Hashable, Codable {
    public var platform: String
    public var bus: String
    public var canID: String
    public var layout: String
    /// Verification level on the source platform, not on the D4.
    public var sourceLevel: Verification
    public var sources: [String]

    enum CodingKeys: String, CodingKey {
        case platform, bus, layout, sources
        case canID = "can_id", sourceLevel = "source_level"
    }

    /// Numeric ID when the entry names exactly one 11-bit ID.
    public var standardID: UInt32? {
        guard canID.hasPrefix("0x"), let value = UInt32(canID.dropFirst(2), radix: 16), value <= 0x7FF else { return nil }
        return value
    }
}

public struct VehicleSignal: Sendable, Hashable, Identifiable, Codable {
    public enum Kind: String, Sendable, Codable { case number, enumeration = "enum" }

    public var id: String
    public var system: String
    public var name: String
    public var unit: String
    public var kind: Kind
    public var values: [String: String]?
    public var vehicle: SignalLayout?
    public var vehicleVerification: Verification
    public var simulator: SignalLayout?
    public var obdFallback: String?
    public var experiment: String?
    public var sources: [String]
    public var notes: String
    private var vehicleCandidates: [KnownCandidate]?

    enum CodingKeys: String, CodingKey {
        case id, system, unit, kind, values, vehicle, simulator, experiment, sources, notes
        case name = "name_no", vehicleVerification = "vehicle_verification", obdFallback = "obd_fallback"
        case vehicleCandidates = "vehicle_candidates"
    }

    /// IDs from sibling platforms to look for first. Hypotheses for the D4.
    public var candidates: [KnownCandidate] { vehicleCandidates ?? [] }

    public func layout(_ profile: SignalProfile) -> SignalLayout? {
        profile == .simulator ? simulator : vehicle
    }

    /// Trust of a value decoded with this profile. Simulated values are never shown as vehicle facts.
    public func origin(_ profile: SignalProfile) -> ReadingOrigin {
        profile == .simulator ? .simulated : ReadingOrigin(vehicleVerification)
    }

    public func label(_ value: Double?) -> String {
        guard let value else { return "ukjent" }
        if kind == .enumeration, let values {
            let key = String(Int(value))
            return values[key] ?? "ukjent (\(key))"
        }
        let number = value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
        return unit.isEmpty ? number : "\(number) \(unit)"
    }
}

public struct SignalCatalog: Sendable, Decodable {
    public var schema: String
    public var note: String
    public var systems: [String: String]
    public var signals: [VehicleSignal]

    public static let bundled: SignalCatalog = {
        do { return try VehicleKnowledge.load("signal_catalog") } catch {
            preconditionFailure("signal_catalog.json missing or invalid – run scripts/sync_shared.sh: \(error)")
        }
    }()

    public subscript(id: String) -> VehicleSignal? { signals.first { $0.id == id } }

    /// System keys in display order.
    public static let systemOrder = ["powertrain", "electrical", "brakes", "doors", "windows", "lights", "suspension", "climate"]

    public func signals(in system: String) -> [VehicleSignal] { signals.filter { $0.system == system } }

    /// Signals whose sibling-platform candidates use this 11-bit ID, with the platform.
    public func knownUses(of canID: UInt32) -> [(signal: VehicleSignal, candidate: KnownCandidate)] {
        signals.flatMap { signal in
            signal.candidates.filter { $0.standardID == canID }.map { (signal, $0) }
        }
    }
}

/// Where a reading's meaning comes from. Control preconditions only trust some origins.
public enum ReadingOrigin: String, Sendable, Codable, Hashable {
    case simulated, verified, documented, standard, probable, hypothesis, unknown

    init(_ verification: Verification) {
        self = ReadingOrigin(rawValue: verification.rawValue) ?? .unknown
    }
}

public struct SignalReading: Sendable, Hashable {
    public var value: Double
    public var origin: ReadingOrigin
    public var timestamp: Double

    public init(value: Double, origin: ReadingOrigin, timestamp: Double = 0) {
        self.value = value
        self.origin = origin
        self.timestamp = timestamp
    }
}

/// Latest decoded value of every catalog signal that has a layout for the chosen profile.
public struct StatusTracker: Sendable {
    public let profile: SignalProfile
    public private(set) var readings: [String: SignalReading] = [:]
    private let byID: [UInt32: [VehicleSignal]]

    public init(profile: SignalProfile, catalog: SignalCatalog = .bundled) {
        self.profile = profile
        byID = Dictionary(grouping: catalog.signals.filter { $0.layout(profile) != nil }) { $0.layout(profile)!.canID }
    }

    public mutating func feed(_ frame: CANFrame) {
        guard !frame.extended, let signals = byID[frame.id] else { return }
        for signal in signals {
            if let value = signal.layout(profile)?.decode(frame.data) {
                readings[signal.id] = SignalReading(value: value, origin: signal.origin(profile), timestamp: frame.timestamp)
            }
        }
    }

    public mutating func feed(_ frames: [CANFrame]) { frames.forEach { feed($0) } }

    public func value(_ id: String) -> Double? { readings[id]?.value }

    public mutating func reset() { readings.removeAll() }
}
