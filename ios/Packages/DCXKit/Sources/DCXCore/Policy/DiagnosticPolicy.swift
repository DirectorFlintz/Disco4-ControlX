import Foundation

/// Default-deny safety policy (docs/sikkerhetspolicy.md). Mirrors `dcxlab/policy.py` and `dcx_policy.c`.
public struct DiagnosticPolicy: Sendable {
    public enum Target: String, Sendable, Codable { case vehicle, bench, simulator }

    public enum Level: String, Sendable, Codable, Comparable {
        case standardRead = "L1", manufacturerRead = "L2", service = "L3", blocked = "BLOCKED"
        private var rank: Int { switch self { case .standardRead: 1; case .manufacturerRead: 2; case .service: 3; case .blocked: 4 } }
        public static func < (a: Level, b: Level) -> Bool { a.rank < b.rank }
    }

    public struct Decision: Equatable, Sendable {
        public var allowed: Bool
        public var level: Level
        public var reason: String
    }

    public static let obdReadModes: Set<UInt8> = [0x01, 0x02, 0x03, 0x06, 0x07, 0x09, 0x0A]
    public static let dtcReadSubfunctions: Set<UInt8> = [0x01, 0x02, 0x03, 0x04, 0x06, 0x0A]
    public static let maxDIDsPerRequest = 8
    static let serviceLevel: [UInt8: String] = [
        0x04: "OBD Clear DTC", 0x14: "ClearDiagnosticInformation", 0x31: "RoutineControl", 0x11: "ECUReset",
        0x2F: "InputOutputControlByIdentifier", 0x08: "OBD control of on-board system",
    ]
    static let alwaysBlocked: [UInt8: String] = [
        0x23: "ReadMemoryByAddress", 0x3D: "WriteMemoryByAddress", 0x27: "SecurityAccess",
        0x28: "CommunicationControl", 0x2E: "WriteDataByIdentifier", 0x34: "RequestDownload",
        0x35: "RequestUpload", 0x36: "TransferData", 0x37: "RequestTransferExit", 0x85: "ControlDTCSetting",
        0x29: "Authentication", 0x2C: "DynamicallyDefineDataIdentifier", 0x38: "RequestFileTransfer",
        0x87: "LinkControl",
    ]

    /// Manufacturer module request IDs verified per data/ecu_matrix.json.
    public var verifiedModuleIDs: Set<UInt32>

    public init(verifiedModuleIDs: Set<UInt32> = []) { self.verifiedModuleIDs = verifiedModuleIDs }

    public static func classify(_ req: [UInt8]) -> (Level, String) {
        guard let sid = req.first else { return (.blocked, "empty request") }
        if obdReadModes.contains(sid) {
            return req.count > 7 ? (.blocked, "OBD request too long") : (.standardRead, String(format: "OBD mode %02X", sid))
        }
        switch sid {
        case 0x22:
            let n = req.count - 1
            guard n >= 2, n.isMultiple(of: 2), n / 2 <= maxDIDsPerRequest else { return (.blocked, "malformed ReadDataByIdentifier") }
            return (.manufacturerRead, "ReadDataByIdentifier")
        case 0x19:
            guard req.count >= 2 else { return (.blocked, "ReadDTCInformation without subfunction") }
            guard dtcReadSubfunctions.contains(req[1]) else {
                return (.blocked, String(format: "ReadDTCInformation subfunction %02X not allowed", req[1]))
            }
            return (.manufacturerRead, String(format: "ReadDTCInformation/%02X", req[1]))
        case 0x3E:
            return req == [0x3E, 0x00] || req == [0x3E, 0x80] ? (.manufacturerRead, "TesterPresent")
                : (.blocked, "TesterPresent with unexpected format")
        case 0x10:
            return req == [0x10, 0x01] || req == [0x10, 0x81] ? (.manufacturerRead, "DiagnosticSessionControl default")
                : (.service, "non-default diagnostic session")
        default:
            if let name = serviceLevel[sid] { return (.service, name) }
            if let name = alwaysBlocked[sid] { return (.blocked, name) }
            return (.blocked, String(format: "unknown service 0x%02X (default deny)", sid))
        }
    }

    public func evaluate(target: Target, txID: UInt32, request: [UInt8]) -> Decision {
        let (level, reason) = Self.classify(request)
        if target != .vehicle { return Decision(allowed: true, level: level, reason: "\(target.rawValue): \(reason)") }
        if level == .blocked || level == .service {
            return Decision(allowed: false, level: level, reason: "blocked on vehicle: \(reason)")
        }
        if txID == OBD.functionalRequestID {
            return level == .standardRead ? Decision(allowed: true, level: level, reason: reason)
                : Decision(allowed: false, level: level, reason: "functional address only for OBD modes")
        }
        if OBD.physicalRequestIDs.contains(txID) || verifiedModuleIDs.contains(txID) {
            return Decision(allowed: true, level: level, reason: reason)
        }
        return Decision(allowed: false, level: level, reason: String(format: "address 0x%X not verified", txID))
    }
}
