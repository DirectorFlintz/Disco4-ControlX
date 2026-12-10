import Foundation

public struct DiagnosticRequest: Equatable, Sendable {
    public var txID: UInt32
    /// Expected response ID, or nil for functional requests (any of 0x7E8–0x7EF).
    public var rxID: UInt32?
    public var payload: [UInt8]
    public var timeoutMs: UInt16

    public init(txID: UInt32, rxID: UInt32?, payload: [UInt8], timeoutMs: UInt16 = 500) {
        self.txID = txID
        self.rxID = rxID
        self.payload = payload
        self.timeoutMs = timeoutMs
    }
}

public struct DiagnosticReply: Equatable, Sendable {
    public var rxID: UInt32
    public var payload: [UInt8]
    public init(rxID: UInt32, payload: [UInt8]) {
        self.rxID = rxID
        self.payload = payload
    }
    public var isNegative: Bool { UDS.isNegative(payload) }
}

public enum DiagnosticError: Error, Equatable, Sendable, LocalizedError {
    case policyRejected(String)
    case timeout
    case notConnected
    case busError
    case notAuthenticated
    case wrongMode
    case negative(String)
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .policyRejected(let r): "Blokkert av sikkerhetspolicy: \(r)"
        case .timeout: "Ingen respons (timeout)"
        case .notConnected: "Ikke tilkoblet"
        case .busError: "CAN-bussfeil"
        case .notAuthenticated: "Gatewayen er ikke autentisert"
        case .wrongMode: "Gatewayen er ikke i diagnosemodus"
        case .negative(let r): "Negativ respons: \(r)"
        case .malformed(let r): "Ugyldig respons: \(r)"
        }
    }
}

/// Anything that can carry a diagnostic request to an ECU and return replies.
public protocol DiagnosticTransport: AnyObject {
    func exchange(_ request: DiagnosticRequest) async throws -> [DiagnosticReply]
}

/// One logged request/response, kept for traceability.
public struct DiagnosticExchange: Identifiable, Sendable {
    public let id = UUID()
    public let date: Date
    public let request: DiagnosticRequest
    public let level: DiagnosticPolicy.Level
    public let outcome: Outcome

    public enum Outcome: Sendable {
        case replies([DiagnosticReply])
        case rejected(String)
        case failed(String)
    }
}

public struct ModuleAddress: Hashable, Sendable, Codable {
    public var name: String
    public var requestID: UInt32
    public var responseID: UInt32
    public init(name: String, requestID: UInt32, responseID: UInt32) {
        self.name = name
        self.requestID = requestID
        self.responseID = responseID
    }
}

/// Catalog-driven, policy-checked diagnostic operations. The only path from the app to the vehicle.
public struct DiagnosticEngine {
    public let transport: any DiagnosticTransport
    public var policy: DiagnosticPolicy
    public var target: DiagnosticPolicy.Target
    public var onExchange: (@Sendable (DiagnosticExchange) -> Void)?
    public let catalog = PIDCatalog.standard

    public init(transport: any DiagnosticTransport, policy: DiagnosticPolicy = DiagnosticPolicy(),
                target: DiagnosticPolicy.Target, onExchange: (@Sendable (DiagnosticExchange) -> Void)? = nil) {
        self.transport = transport
        self.policy = policy
        self.target = target
        self.onExchange = onExchange
    }

    /// Sends one request after a policy check. Throws on policy rejection or transport failure.
    public func send(_ request: DiagnosticRequest) async throws -> [DiagnosticReply] {
        let decision = policy.evaluate(target: target, txID: request.txID, request: request.payload)
        guard decision.allowed else {
            onExchange?(DiagnosticExchange(date: .now, request: request, level: decision.level, outcome: .rejected(decision.reason)))
            throw DiagnosticError.policyRejected(decision.reason)
        }
        do {
            let replies = try await transport.exchange(request)
            onExchange?(DiagnosticExchange(date: .now, request: request, level: decision.level, outcome: .replies(replies)))
            return replies
        } catch {
            onExchange?(DiagnosticExchange(date: .now, request: request, level: decision.level, outcome: .failed("\(error)")))
            throw error
        }
    }

    func single(_ request: DiagnosticRequest) async throws -> [UInt8] {
        guard let reply = try await send(request).first else { throw DiagnosticError.timeout }
        if reply.isNegative { throw DiagnosticError.negative(UDS.describeNegative(reply.payload)) }
        return reply.payload
    }

    // MARK: Standard OBD-II (L1)

    public func readVIN() async throws -> String {
        let r = try await single(DiagnosticRequest(txID: OBD.functionalRequestID, rxID: nil, payload: [0x09, 0x02]))
        guard let vin = OBD.decodeVIN(r) else { throw DiagnosticError.malformed("VIN") }
        return vin
    }

    public func supportedPIDs(txID: UInt32 = 0x7E0, rxID: UInt32 = 0x7E8) async throws -> [UInt8] {
        var supported: [UInt8] = []
        var base: UInt8 = 0x00
        while true {
            let r = try await single(DiagnosticRequest(txID: txID, rxID: rxID, payload: [0x01, base]))
            guard case .supported(let pids)? = catalog.decodeMode01(r)?.value else { break }
            supported += pids.filter { $0 % 0x20 != 0 }
            guard pids.contains(base &+ 0x20), base < 0xC0 else { break }
            base &+= 0x20
        }
        return supported
    }

    public func readPID(_ pid: UInt8, txID: UInt32 = 0x7E0, rxID: UInt32 = 0x7E8) async throws -> PIDCatalog.Mode01Value {
        let r = try await single(DiagnosticRequest(txID: txID, rxID: rxID, payload: [0x01, pid], timeoutMs: 300))
        guard let decoded = catalog.decodeMode01(r), decoded.pid == pid else { throw DiagnosticError.malformed("PID \(pid)") }
        return decoded.value
    }

    public struct OBDFaults: Sendable, Equatable {
        public var stored: [UInt32: [String]] = [:]
        public var pending: [UInt32: [String]] = [:]
    }

    public func readOBDFaults() async throws -> OBDFaults {
        var faults = OBDFaults()
        for reply in try await send(DiagnosticRequest(txID: OBD.functionalRequestID, rxID: nil, payload: [0x03])) {
            faults.stored[reply.rxID] = OBD.decodeDTCList(reply.payload, expectedSID: 0x43) ?? []
        }
        for reply in try await send(DiagnosticRequest(txID: OBD.functionalRequestID, rxID: nil, payload: [0x07])) {
            faults.pending[reply.rxID] = OBD.decodeDTCList(reply.payload, expectedSID: 0x47) ?? []
        }
        return faults
    }

    // MARK: Manufacturer reads (L2)

    public func readModuleDTCs(_ module: ModuleAddress, statusMask: UInt8 = 0xFF) async throws -> [UDS.DTC] {
        let r = try await single(DiagnosticRequest(txID: module.requestID, rxID: module.responseID,
                                                   payload: UDS.readDTCByStatusRequest(mask: statusMask), timeoutMs: 1000))
        guard let parsed = UDS.parseDTCByStatus(r) else { throw DiagnosticError.malformed("ReadDTCInformation") }
        return parsed.dtcs
    }

    public func readDID(_ did: UInt16, from module: ModuleAddress) async throws -> [UInt8] {
        let r = try await single(DiagnosticRequest(txID: module.requestID, rxID: module.responseID,
                                                   payload: UDS.readDIDRequest(did), timeoutMs: 1000))
        guard let (got, value) = UDS.parseSingleDID(r), got == did else { throw DiagnosticError.malformed("DID") }
        return value
    }

    /// Reads the standard identification DIDs a module answers. Unsupported ones are skipped.
    public func identify(_ module: ModuleAddress, dids: [UInt16] = [0xF188, 0xF18C, 0xF190, 0xF187, 0xF191]) async -> [UInt16: String] {
        var out: [UInt16: String] = [:]
        for did in dids {
            if let value = try? await readDID(did, from: module) {
                out[did] = String(decoding: value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            }
        }
        return out
    }

    /// TesterPresent to each candidate. On the vehicle only verified addresses pass the policy.
    public func scan(_ candidates: [ModuleAddress]) async -> [ModuleAddress: Bool] {
        var result: [ModuleAddress: Bool] = [:]
        for module in candidates {
            let replies = try? await send(DiagnosticRequest(txID: module.requestID, rxID: module.responseID,
                                                            payload: [0x3E, 0x00], timeoutMs: 200))
            result[module] = replies?.contains { $0.payload.first == 0x7E || $0.payload.first == 0x7F } ?? false
        }
        return result
    }
}
