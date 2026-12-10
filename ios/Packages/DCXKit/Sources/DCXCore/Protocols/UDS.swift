import Foundation

/// ISO 14229-1 constants and read-only helpers.
public enum UDS {
    public static let services: [UInt8: String] = [
        0x10: "DiagnosticSessionControl", 0x11: "ECUReset", 0x14: "ClearDiagnosticInformation",
        0x19: "ReadDTCInformation", 0x22: "ReadDataByIdentifier", 0x23: "ReadMemoryByAddress",
        0x27: "SecurityAccess", 0x28: "CommunicationControl", 0x2E: "WriteDataByIdentifier",
        0x2F: "InputOutputControlByIdentifier", 0x31: "RoutineControl", 0x34: "RequestDownload",
        0x35: "RequestUpload", 0x36: "TransferData", 0x37: "RequestTransferExit", 0x3D: "WriteMemoryByAddress",
        0x3E: "TesterPresent", 0x85: "ControlDTCSetting",
    ]

    public static let negativeResponseCodes: [UInt8: String] = [
        0x10: "generalReject", 0x11: "serviceNotSupported", 0x12: "subFunctionNotSupported",
        0x13: "incorrectMessageLengthOrInvalidFormat", 0x14: "responseTooLong", 0x21: "busyRepeatRequest",
        0x22: "conditionsNotCorrect", 0x24: "requestSequenceError", 0x25: "noResponseFromSubnetComponent",
        0x26: "failurePreventsExecutionOfRequestedAction", 0x31: "requestOutOfRange",
        0x33: "securityAccessDenied", 0x35: "invalidKey", 0x36: "exceedNumberOfAttempts",
        0x37: "requiredTimeDelayNotExpired", 0x70: "uploadDownloadNotAccepted", 0x72: "generalProgrammingFailure",
        0x78: "requestCorrectlyReceivedResponsePending", 0x7E: "subFunctionNotSupportedInActiveSession",
        0x7F: "serviceNotSupportedInActiveSession",
    ]

    /// ISO 14229-1 Annex C identifiers. Support on JLR modules is unknown until observed.
    public static let standardDIDs: [UInt16: String] = [
        0xF180: "Boot software ID", 0xF181: "Application software ID", 0xF186: "Active diagnostic session",
        0xF187: "Spare part number", 0xF188: "ECU software number", 0xF18A: "System supplier ID",
        0xF18B: "Manufacturing date", 0xF18C: "ECU serial number", 0xF190: "VIN",
        0xF191: "ECU hardware number", 0xF192: "Supplier hardware number", 0xF194: "Supplier software number",
        0xF197: "System name / engine type",
    ]

    public static let dtcStatusBits = [
        "testFailed", "testFailedThisOperationCycle", "pendingDTC", "confirmedDTC",
        "testNotCompletedSinceLastClear", "testFailedSinceLastClear", "testNotCompletedThisOperationCycle",
        "warningIndicatorRequested",
    ]

    public static func isNegative(_ r: [UInt8]) -> Bool { r.count >= 3 && r[0] == 0x7F }

    public static func describeNegative(_ r: [UInt8]) -> String {
        guard isNegative(r) else { return "positive" }
        let service = services[r[1]] ?? String(format: "0x%02X", r[1])
        let nrc = negativeResponseCodes[r[2]] ?? String(format: "NRC 0x%02X", r[2])
        return "\(service): \(nrc)"
    }

    public static func readDIDRequest(_ dids: UInt16...) -> [UInt8] {
        var out: [UInt8] = [0x22]
        for d in dids { out.appendBE(d) }
        return out
    }

    public static func readDTCByStatusRequest(mask: UInt8 = 0xFF) -> [UInt8] { [0x19, 0x02, mask] }

    public struct DTC: Equatable, Hashable, Sendable, Codable {
        public var code: String       // "P0087"
        public var failureType: UInt8  // ISO 14229 / SAE J2012 failure type byte
        public var status: UInt8

        public init(code: String, failureType: UInt8, status: UInt8) {
            self.code = code
            self.failureType = failureType
            self.status = status
        }

        public var fullCode: String { String(format: "%@-%02X", code, failureType) }
        public var statusFlags: [String] { UDS.dtcStatusBits.indices.filter { status & (1 << $0) != 0 }.map { UDS.dtcStatusBits[$0] } }
        public var isActive: Bool { status & 0x01 != 0 }
        public var isPending: Bool { status & 0x04 != 0 }
        public var isConfirmed: Bool { status & 0x08 != 0 }
        public var warningLamp: Bool { status & 0x80 != 0 }
    }

    /// 0x59 0x02 response -> (availability mask, DTCs).
    public static func parseDTCByStatus(_ r: [UInt8]) -> (mask: UInt8, dtcs: [DTC])? {
        guard r.count >= 3, r[0] == 0x59, r[1] == 0x02, (r.count - 3).isMultiple(of: 4) else { return nil }
        let dtcs = stride(from: 3, to: r.count, by: 4).map {
            DTC(code: OBD.decodeDTC(r[$0], r[$0 + 1]), failureType: r[$0 + 2], status: r[$0 + 3])
        }
        return (r[2], dtcs)
    }

    /// 0x62 response with a single DID.
    public static func parseSingleDID(_ r: [UInt8]) -> (did: UInt16, value: [UInt8])? {
        guard r.count >= 3, r[0] == 0x62 else { return nil }
        return (r.readBE(UInt16.self, at: 1), Array(r[3...]))
    }
}
