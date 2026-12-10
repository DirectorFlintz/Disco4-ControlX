import Foundation

/// The ESP32 gateway's protocol logic (spec/dcx-link-v1.md), running against `VehicleSimulator`.
///
/// Sans-IO: feed received frames with `receive(_:)`, advance time with `pump(seconds:)`, and collect
/// outgoing frames through `send`. Mirrors `lab/dcxlab/gateway_emu.py`. Like the real gateway it
/// always applies the *vehicle* policy, so the emulator also exercises the safety path.
/// Unlike the Python emulator it answers at payload level (no ISO-TP on a virtual bus).
public final class GatewayEmulatorCore {
    public static let firmware = "dcx-gw-emu-swift 0.1.0"
    public static let labPSK: [UInt8] = Array(0..<32)
    public static let logCapacity = 50_000

    public var send: ([UInt8]) -> Void = { _ in }
    public let simulator: VehicleSimulator
    public private(set) var mode: GatewayMode = .idle
    public private(set) var authenticated = false
    public private(set) var filters: [LinkPayloads.Filter] = []
    public private(set) var log: [CANRecord] = []
    public private(set) var rxFrames: UInt32 = 0
    public private(set) var txFrames: UInt32 = 0
    public var maxPayload: Int

    private let psk: [UInt8]
    private let policy = DiagnosticPolicy()
    private var reassembler = Reassembler()
    private var seq: UInt16 = 0
    private var clientNonce: [UInt8] = []
    private var gatewayNonce: [UInt8] = []
    private var now: Double = 0
    private var pending: [CANRecord] = []
    private var sinceStatus: Double = 0

    public init(psk: [UInt8] = GatewayEmulatorCore.labPSK, maxPayload: Int = 166,
                simulator: VehicleSimulator = VehicleSimulator()) {
        self.psk = psk
        self.maxPayload = maxPayload
        self.simulator = simulator
    }

    public var capabilities: GatewayCapabilities { [.passiveCapture, .diagRead, .logStorage, .batteryMonitor, .simulator] }

    // MARK: Outbound

    private func emit(_ type: MessageType, _ payload: [UInt8]) {
        seq &+= 1
        let timestamp = UInt32(truncatingIfNeeded: Int64(now * 1000))
        guard let frames = try? Fragmenter.fragment(type: type.rawValue, seq: seq, timestampMs: timestamp,
                                                    payload: payload, maxPayload: maxPayload) else { return }
        frames.forEach(send)
    }

    private func error(_ code: LinkErrorCode, _ message: String) { emit(.error, ErrorPayload.encode(code, message)) }

    // MARK: Inbound

    public func receive(_ raw: [UInt8]) {
        do {
            if let message = try reassembler.feed(raw) { handle(message) }
        } catch {
            self.error(error.code, error.message)
        }
    }

    private func handle(_ message: LinkMessage) {
        guard let type = message.messageType else {
            error(.unsupportedType, String(format: "type 0x%02X", message.type))
            return
        }
        switch type {
        case .hello:
            guard let hello = try? Hello(decoding: message.payload) else {
                error(.invalidPayload, "bad hello")
                return
            }
            clientNonce = hello.clientNonce
            gatewayNonce = LinkAuth.randomNonce()
            authenticated = false
            let ack = HelloAck(capabilities: capabilities, gatewayNonce: gatewayNonce, mode: mode.rawValue,
                               firmware: Self.firmware)
            emit(.helloAck, ack.encoded())
            return
        case .auth:
            var ok = false
            if gatewayNonce.count == 16, clientNonce.count == 16, message.payload.count == LinkAuth.macLength {
                let expected = LinkAuth.mac(psk: psk, clientNonce: clientNonce, gatewayNonce: gatewayNonce)
                ok = LinkAuth.verify(expected, message.payload)
            }
            authenticated = ok
            emit(.authResult, LinkPayloads.authResult(ok: ok, sessionID: ok ? 0xC0FFEE : 0))
            return
        default:
            break
        }
        guard authenticated else {
            error(.notAuthenticated, "authenticate first")
            return
        }
        switch type {
        case .modeSet:
            guard message.payload.count == 1, let newMode = GatewayMode(rawValue: message.payload[0]) else {
                error(.invalidPayload, "bad mode")
                return
            }
            mode = newMode
            emit(.modeState, LinkPayloads.modeState(mode))
        case .filterSet:
            guard let list = try? LinkPayloads.decodeFilterSet(message.payload) else {
                error(.invalidPayload, "bad filter list")
                return
            }
            filters = list
            emit(.ack, LinkPayloads.ack(seq: message.seq))
        case .diagRequest:
            diagRequest(message.payload)
        case .logSyncRequest:
            guard let start = try? LinkPayloads.decodeU32(message.payload) else {
                error(.invalidPayload, "bad log sync request")
                return
            }
            let chunk = max(1, (maxPayload - 5) / 18)
            var index = Int(start)
            while index < log.count {
                let records = Array(log[index..<min(index + chunk, log.count)])
                emit(.logChunk, LinkPayloads.logChunk(first: UInt32(index), records: records))
                index += records.count
            }
            emit(.logSyncDone, LinkPayloads.u32(UInt32(log.count)))
        case .ack, .error:
            break
        default:
            error(.unsupportedType, String(format: "type 0x%02X", message.type))
        }
    }

    private func diagRequest(_ payload: [UInt8]) {
        guard let request = try? DiagRequestPayload(decoding: payload) else {
            error(.invalidPayload, "bad diag request")
            return
        }
        func respond(_ status: DiagStatus, rxID: UInt32 = 0, _ bytes: [UInt8] = []) {
            emit(.diagResponse, DiagResponsePayload(correlation: request.correlation, status: status, rxID: rxID,
                                                   response: bytes).encoded())
        }
        guard mode == .diagRead else { return respond(.wrongMode) }
        let decision = policy.evaluate(target: .vehicle, txID: request.txID, request: request.request)
        guard decision.allowed else { return respond(.policyRejected, Array(decision.reason.utf8)) }
        txFrames &+= 1
        let functional = request.txID == OBD.functionalRequestID
        let replies = simulator.handle(txID: request.txID, request: request.request)
            .filter { functional ? (0x7E8...0x7EF).contains($0.rxID) : $0.rxID == request.rxID }
        guard !replies.isEmpty else { return respond(.timeout) }
        for reply in functional ? replies : [replies[0]] {
            respond(UDS.isNegative(reply.response) ? .negative : .ok, rxID: reply.rxID, reply.response)
        }
    }

    // MARK: Time

    public func status() -> GatewayStatus {
        GatewayStatus(batteryMillivolts: UInt16(clamping: Int(simulator.state.batteryV * 1000)), mode: mode.rawValue,
                      busState: mode == .idle ? 0 : 1, rxFrames: rxFrames, txFrames: txFrames, rxErrors: 0,
                      txErrors: 0, bufferPercent: UInt8(min(100, log.count * 100 / Self.logCapacity)),
                      temperatureC: 31, uptimeSeconds: UInt32(now), logRecords: UInt32(log.count))
    }

    /// Advances simulated time in 10 ms steps, captures broadcast frames, flushes them and sends STATUS each second.
    public func pump(seconds: Double) {
        let steps = max(1, Int((seconds / 0.01).rounded()))
        let dt = seconds / Double(steps)
        for _ in 0..<steps {
            now += dt
            simulator.advance(by: dt)
            for frame in simulator.broadcastFrames(at: now) {
                rxFrames &+= 1
                guard mode == .passive, filters.isEmpty || filters.contains(where: { $0.matches(frame.id) }) else { continue }
                let record = CANRecord(frame)
                pending.append(record)
                if log.count < Self.logCapacity { log.append(record) }
            }
        }
        guard authenticated else {
            pending.removeAll()
            return
        }
        let perMessage = max(1, min(255, (maxPayload - 1) / 18))
        while !pending.isEmpty {
            let batch = Array(pending.prefix(perMessage))
            pending.removeFirst(batch.count)
            emit(.canFrames, CANRecord.encodeBatch(batch))
        }
        sinceStatus += seconds
        if sinceStatus >= 1 {
            sinceStatus = 0
            emit(.status, status().encoded())
        }
    }
}
