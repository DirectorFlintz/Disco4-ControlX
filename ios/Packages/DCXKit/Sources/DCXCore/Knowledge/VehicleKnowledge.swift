import Foundation

/// How sure we are about a fact. Mirrors the labels used in docs/research (DOKUMENTERT, SANNSYNLIG, …).
public enum Verification: String, Codable, Sendable, CaseIterable, Comparable {
    case verified        // confirmed on the user's own vehicle by a logged experiment
    case documented      // primary source (manufacturer, standard, tool vendor)
    case standard        // public standard (SAE J1979/J2012, ISO 15031)
    case probable        // consistent secondary sources
    case hypothesis      // single source, inference, or passive-analysis output
    case unknown

    public var label: String {
        switch self {
        case .verified: "Verifisert på bil"
        case .documented: "Dokumentert"
        case .standard: "Standard"
        case .probable: "Sannsynlig"
        case .hypothesis: "Hypotese"
        case .unknown: "Ukjent"
        }
    }

    /// Only these may be presented to the user as reliable values.
    public var isTrustworthy: Bool { self == .verified || self == .documented || self == .standard }

    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Self, b: Self) -> Bool { a.rank > b.rank }
}

public struct ECUModule: Codable, Sendable, Identifiable, Hashable {
    public var acronym: String?
    public var name: String
    public var purpose: String?
    public var bus: String?
    public var bitrateKbps: Double?
    public var diagProtocol: String?
    public var requestID: UInt32?
    public var responseID: UInt32?
    public var verification: Verification
    public var verifiedOnVehicle: Bool
    public var sources: [String]
    public var notes: String

    public var id: String { "\(acronym ?? "?")-\(name)" }
    public var displayName: String { acronym.map { "\($0) – \(name)" } ?? name }

    public var address: ModuleAddress? {
        guard let requestID, let responseID else { return nil }
        return ModuleAddress(name: acronym ?? name, requestID: requestID, responseID: responseID)
    }

    enum CodingKeys: String, CodingKey {
        case acronym, name, purpose, bus, notes, sources, verification
        case bitrateKbps = "bitrate_kbps", diagProtocol = "diag_protocol"
        case requestID = "request_id", responseID = "response_id", verifiedOnVehicle = "verified_on_vehicle"
    }
}

public struct BusInfo: Codable, Sendable, Hashable {
    public var name: String
    public var obdPins: [Int]
    public var bitrateKbps: Double?
    public var verification: Verification
    public var notes: String
    enum CodingKeys: String, CodingKey {
        case name, verification, notes
        case obdPins = "obd_pins", bitrateKbps = "bitrate_kbps"
    }
}

public struct ECUMatrix: Codable, Sendable {
    public struct Vehicle: Codable, Sendable {
        public var model: String
        public var modelYear: Int
        public var engine: String
        public var market: String
        enum CodingKeys: String, CodingKey { case model, engine, market, modelYear = "model_year" }
    }

    public var vehicle: Vehicle
    public var buses: [BusInfo]
    public var modules: [ECUModule]

    /// Request IDs the policy may treat as verified. Only modules proven on the user's own car.
    public var verifiedRequestIDs: Set<UInt32> {
        Set(modules.filter(\.verifiedOnVehicle).compactMap(\.requestID))
    }
}

public struct VehicleFeature: Codable, Sendable, Identifiable, Hashable {
    public enum Category: String, Codable, Sendable {
        case read, control, service, routine, configWrite = "config_write", security, flash
        public var label: String {
            switch self {
            case .read: "Lesing"
            case .control: "Styring (policy v2)"
            case .service: "Service"
            case .routine: "Rutine"
            case .configWrite: "Konfigurasjon"
            case .security: "Sikkerhet"
            case .flash: "Programmering"
            }
        }
    }

    public enum Support: String, Codable, Sendable {
        case implemented, research, documentationOnly = "documentation_only", blocked, never
        public var label: String {
            switch self {
            case .implemented: "Implementert"
            case .research: "Forskning"
            case .documentationOnly: "Kun dokumentasjon"
            case .blocked: "Blokkert"
            case .never: "Utenfor mandat"
            }
        }
    }

    public var id: String
    public var function: String
    public var ecu: String
    public var category: Category
    public var purpose: String
    public var documentedSupport: [String]
    public var dcxSupport: Support
    public var policyLevel: String
    public var safeRead: Bool
    public var prerequisites: [String]
    public var risk: String
    public var recovery: String
    public var verification: Verification
    public var sources: [String]
    public var notes: String

    enum CodingKeys: String, CodingKey {
        case id, function, ecu, category, purpose, prerequisites, risk, recovery, verification, sources, notes
        case documentedSupport = "documented_support", dcxSupport = "dcx_support", policyLevel = "policy_level"
        case safeRead = "safe_read"
    }
}

public struct FeatureMatrix: Codable, Sendable {
    public var features: [VehicleFeature]
}

public struct DTCCatalog: Codable, Sendable {
    public struct Entry: Codable, Sendable, Hashable {
        public var code: String
        public var description: String
        public var descriptionNo: String
        enum CodingKeys: String, CodingKey { case code, description, descriptionNo = "description_no" }
    }
    public struct FailureType: Codable, Sendable, Hashable {
        public var ftb: String
        public var descriptionNo: String
        enum CodingKeys: String, CodingKey { case ftb, descriptionNo = "description_no" }
    }

    public var source: String
    public var codes: [Entry]
    public var failureTypes: [FailureType]
    enum CodingKeys: String, CodingKey { case source, codes, failureTypes = "failure_types" }

    public func lookup(_ code: String) -> Entry? {
        let base = String(code.prefix(5)).uppercased()
        return codes.first { $0.code == base }
    }

    public func failureType(_ code: String) -> String? {
        guard let dash = code.firstIndex(of: "-") else { return nil }
        let ftb = code[code.index(after: dash)...].uppercased()
        return failureTypes.first { $0.ftb == ftb }?.descriptionNo
    }

    /// SAE J2012: second character 0 (and 2 for P) is generic; 1 and 3 are manufacturer specific.
    public static func isGeneric(_ code: String) -> Bool {
        let chars = Array(code.uppercased())
        guard chars.count >= 2 else { return false }
        switch chars[1] {
        case "0": return true
        case "2": return chars[0] == "P"
        case "3": return chars[0] == "P" && ("4"..."7").contains(chars.count > 2 ? chars[2] : "0")
        default: return false
        }
    }
}

/// Bundled reference data, decoded once. Built from data/*.json by scripts/build_matrices.py.
public struct VehicleKnowledge: Sendable {
    public let ecus: ECUMatrix
    public let features: FeatureMatrix
    public let dtcs: DTCCatalog

    public init(ecus: ECUMatrix, features: FeatureMatrix, dtcs: DTCCatalog) {
        self.ecus = ecus
        self.features = features
        self.dtcs = dtcs
    }

    public static let bundled: VehicleKnowledge = {
        do {
            return VehicleKnowledge(ecus: try load("ecu_matrix"), features: try load("feature_matrix"),
                                    dtcs: try load("dtc_generic"))
        } catch {
            preconditionFailure("knowledge resources missing or invalid – run scripts/sync_shared.sh: \(error)")
        }
    }()

    static func load<T: Decodable>(_ name: String) throws -> T {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    public func module(requestID: UInt32) -> ECUModule? {
        ecus.modules.first { $0.requestID == requestID }
    }

    public func module(responseID: UInt32) -> ECUModule? {
        ecus.modules.first { $0.responseID == responseID }
    }
}
