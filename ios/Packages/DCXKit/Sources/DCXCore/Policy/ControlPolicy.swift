import Foundation

/// Policy v2: owner-approved control of comfort functions through the car's own switch requests.
/// Mirrors `lab/dcxlab/control_policy.py`; shared vectors in `spec/test-vectors/control_policy_v2.json`.
///
/// A control may be sent only if ALL of these hold:
/// 1. It is in `data/control_catalog.json` and not in the refused list.
/// 2. Method `driver_request` (a switch message recorded from this car).
/// 3. Status is high enough: vehicle needs `vehicle_verified`, bench `bench_verified`. The simulator accepts any
///    control that has a simulator frame.
/// 4. The frame is a classic 11-bit data frame outside 0x700–0x7FF, ≤ 8 bytes, 1–10 repeats ≥ 20 ms apart.
/// 5. Every precondition is true, judged only from signals trusted for the target.
/// 6. The owner confirmed this action, and the same control was not sent in the last 2 s.
/// Diagnostic requests stay under `DiagnosticPolicy` (v1), unchanged.
public struct ControlFrame: Sendable, Hashable, Codable {
    public var bus: String
    public var canID: String
    public var data: String
    public var repeatCount: Int
    public var intervalMs: Int
    /// Recorded fact: the frame carries a rolling counter or checksum. `nil` means not checked yet.
    public var counterOrChecksum: Bool?
    /// Recorded fact: another module also sends this ID. `nil` means not checked yet.
    public var otherSender: Bool?

    enum CodingKeys: String, CodingKey {
        case bus, data
        case canID = "can_id", repeatCount = "repeat", intervalMs = "interval_ms"
        case counterOrChecksum = "counter_or_checksum", otherSender = "other_sender"
    }

    public var id: UInt32? { UInt32(canID.replacingOccurrences(of: "0x", with: ""), radix: 16) }
    public var bytes: [UInt8]? { [UInt8](hex: data) }

    public func frames() -> [CANFrame] {
        guard let id, let bytes, bytes.count <= 8 else { return [] }
        return Array(repeating: CANFrame(id: id, data: bytes, bus: bus == "MS" ? 1 : 0), count: max(1, repeatCount))
    }
}

public struct VehicleControl: Sendable, Hashable, Identifiable, Codable {
    public enum Status: String, Sendable, Codable, CaseIterable {
        case research, unrecorded, recorded, benchVerified = "bench_verified", vehicleVerified = "vehicle_verified"
        var rank: Int { switch self { case .research, .unrecorded: 0; case .recorded: 1; case .benchVerified: 2; case .vehicleVerified: 3 } }
    }

    public var id: String
    public var system: String
    public var name: String
    public var kind: String
    public var method: String
    public var preconditions: [String]
    public var readback: String
    public var status: Status
    public var vehicleFrame: ControlFrame?
    public var simulatorFrame: ControlFrame?
    public var risk: String
    public var notes: String
    public var action: String?
    public var defaultEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case id, system, kind, method, preconditions, readback, status, risk, notes, action
        case name = "name_no", vehicleFrame = "vehicle_frame", simulatorFrame = "simulator_frame",
             defaultEnabled = "default_enabled"
    }

    public var isAutomation: Bool { kind == "automation" }
}

public struct RefusedControl: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    public var name: String
    public var reason: String
    enum CodingKeys: String, CodingKey { case id, reason, name = "name_no" }
}

public struct ControlCatalog: Sendable, Decodable {
    public var schema: String
    public var note: String
    public var statuses: [String: String]
    public var preconditions: [String: String]
    public var controls: [VehicleControl]
    public var refused: [RefusedControl]

    public static let bundled: ControlCatalog = {
        do { return try VehicleKnowledge.load("control_catalog") } catch {
            preconditionFailure("control_catalog.json missing or invalid – run scripts/sync_shared.sh: \(error)")
        }
    }()

    public subscript(id: String) -> VehicleControl? { controls.first { $0.id == id } }
}

public struct ControlDecision: Sendable, Hashable {
    public var allowed: Bool
    public var reason: String
    public var failed: [String]

    public init(allowed: Bool, reason: String, failed: [String] = []) {
        self.allowed = allowed
        self.reason = reason
        self.failed = failed
    }

    static func deny(_ reason: String, _ failed: [String] = []) -> Self { .init(allowed: false, reason: reason, failed: failed) }
}

public enum ControlPolicy {
    public static let minRepeatInterval: Double = 2
    public static let speedZeroKmh: Double = 0.5

    public static func trusted(for target: DiagnosticPolicy.Target) -> Set<ReadingOrigin> {
        switch target {
        case .vehicle: [.verified]
        case .bench: [.verified, .probable]
        case .simulator: [.simulated, .verified, .probable]
        }
    }

    /// Why a control frame may not be sent, or `nil`. Mirrors `check_frame` in `lab/dcxlab/control_policy.py`.
    /// For the car and the bench (`real`) the frame must also be recorded as having no counter or checksum,
    /// and no other module may send the same ID (bit errors, bus-off of the real module).
    public static func checkFrame(_ frame: ControlFrame?, real: Bool = false) -> String? {
        guard let frame else { return "ingen melding tatt opp" }
        guard let id = frame.id, let data = frame.bytes else { return "ugyldig melding" }
        if id > 0x7FF { return "bare 11-bit ID" }
        if (0x700...0x7FF).contains(id) { return "diagnose-ID-er (0x700-0x7FF) kan ikke sendes som styring" }
        if data.count > 8 { return "mer enn 8 byte" }
        if !["HS", "MS"].contains(frame.bus) { return "ukjent buss" }
        if !(1...10).contains(frame.repeatCount) { return "1-10 repetisjoner" }
        if frame.repeatCount > 1, frame.intervalMs < 20 { return "minst 20 ms mellom repetisjoner" }
        if real {
            guard let counter = frame.counterOrChecksum else { return "ukjent om meldingen har teller eller sjekksum" }
            if counter { return "meldingen har teller eller sjekksum" }
            guard let other = frame.otherSender else { return "ukjent om en annen modul sender samme ID" }
            if other { return "en annen modul sender samme ID" }
        }
        return nil
    }

    /// `nil` when the precondition holds, otherwise why not.
    public static func precondition(_ name: String, state: [String: SignalReading], trusted: Set<ReadingOrigin>,
                                    confirmations: Set<String>) -> String? {
        if name == "outdoors_confirmed" {
            return confirmations.contains("outdoors") ? nil : "du må bekrefte at bilen står ute"
        }
        let rule: (signal: String, test: (Double) -> Bool)? = switch name {
        case "speed_zero": ("vehicle_speed", { $0 <= speedZeroKmh })
        case "gear_park": ("gear_position", { Int($0) == 0 })
        case "epb_applied": ("epb_state", { Int($0) == 1 })
        case "ignition_on": ("ignition_state", { Int($0) >= 2 })
        case "engine_running": ("engine_rpm", { $0 > 400 })
        default: nil
        }
        guard let rule else { return "ukjent forutsetning \(name)" }
        guard let reading = state[rule.signal] else { return "\(rule.signal) er ikke målt" }
        guard trusted.contains(reading.origin) else { return "\(rule.signal) er ikke verifisert (\(reading.origin.rawValue))" }
        return rule.test(reading.value) ? nil : "\(name) er ikke oppfylt"
    }

    public static func evaluate(_ controlID: String, target: DiagnosticPolicy.Target, state: [String: SignalReading],
                                confirmed: Bool, confirmations: Set<String> = [], now: Double = 0,
                                lastSent: [String: Double] = [:], catalog: ControlCatalog = .bundled) -> ControlDecision {
        if catalog.refused.contains(where: { $0.id == controlID }) { return .deny("avvist i policy v2") }
        guard let control = catalog[controlID] else { return .deny("ukjent styrefunksjon") }
        if control.isAutomation { return .deny("automatikk sender via sin handling, ikke direkte") }
        let frame: ControlFrame?
        if target == .simulator {
            frame = control.simulatorFrame
        } else {
            guard control.method == "driver_request" else {
                return .deny("metoden '\(control.method)' er ikke implementert")
            }
            let needed = target == .vehicle ? 3 : 2
            guard control.status.rank >= needed else {
                return .deny("status '\(control.status.rawValue)' er for lav for \(target.rawValue)")
            }
            frame = control.vehicleFrame
        }
        if let problem = checkFrame(frame, real: target != .simulator) { return .deny(problem) }
        let failed = control.preconditions.compactMap {
            precondition($0, state: state, trusted: trusted(for: target), confirmations: confirmations)
        }
        if !failed.isEmpty { return .deny("forutsetning ikke oppfylt", failed) }
        if !confirmed { return .deny("mangler bekreftelse fra deg") }
        if let last = lastSent[controlID], now - last < minRepeatInterval { return .deny("sendt for under 2 s siden") }
        return ControlDecision(allowed: true, reason: "tillatt")
    }
}

/// Fires eas_access once each time the car is seen going into park: speed 0, gear P and EPB applied.
/// It arms only after a trusted signal shows the car out of park, so turning it on while parked,
/// or connecting to a parked car, does nothing until the next time the car is parked.
/// Belongs in the gateway for the real car (iOS cannot run reliably in the background).
public struct AutoAccess: Sendable {
    public static let parkConditions = ["speed_zero", "gear_park", "epb_applied"]
    public var enabled: Bool
    private var armed = false

    public init(enabled: Bool = false) { self.enabled = enabled }

    public mutating func update(target: DiagnosticPolicy.Target, state: [String: SignalReading]) -> Bool {
        let trusted = ControlPolicy.trusted(for: target)
        let reasons = Self.parkConditions.map {
            (name: $0, reason: ControlPolicy.precondition($0, state: state, trusted: trusted, confirmations: []))
        }
        if reasons.allSatisfy({ $0.reason == nil }) {
            let fire = enabled && armed
            armed = false
            return fire
        }
        if reasons.contains(where: { $0.reason == "\($0.name) er ikke oppfylt" }) { armed = true }
        return false
    }
}
