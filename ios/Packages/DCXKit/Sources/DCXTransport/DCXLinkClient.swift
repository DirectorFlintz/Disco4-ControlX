import DCXCore
import Foundation
import os

/// Phone side of DCX Link v1 (spec/dcx-link-v1.md) over any `ByteChannel`.
///
/// Handles handshake + PSK authentication, fragmentation, correlation ids, timeouts, passive CAN
/// streaming, status and log sync. Diagnostic requests are policy-checked by `DiagnosticEngine`
/// before they reach this client, and again by the gateway firmware.
@Observable
public final class DCXLinkClient: @MainActor VehicleLink {
    public let kind: LinkKind
    public private(set) var state: LinkState = .disconnected
    public let supportsPassiveCapture = true
    public private(set) var gatewayStatus: GatewayStatus?
    public private(set) var firmware: String?
    public private(set) var capabilities: GatewayCapabilities = []
    public private(set) var mode: GatewayMode = .idle
    public private(set) var lastGatewayError: String?
    public private(set) var framesReceived = 0
    @ObservationIgnored public var onFrames: (([CANFrame]) -> Void)?
    @ObservationIgnored public var handshakeTimeout: Duration = .seconds(3)

    @ObservationIgnored private let channel: any ByteChannel
    @ObservationIgnored private let psk: [UInt8]
    @ObservationIgnored private var reassembler = Reassembler()
    @ObservationIgnored private var streamDecoder = StreamDecoder()
    @ObservationIgnored private var seq: UInt16 = 0
    @ObservationIgnored private var nextCorrelation: UInt16 = 0
    @ObservationIgnored private var expectations: [Int: Expectation] = [:]
    @ObservationIgnored private var nextToken = 0
    @ObservationIgnored private var diagCollectors: [UInt16: DiagCollector] = [:]
    @ObservationIgnored private var logSink: (([CANRecord]) -> Void)?
    @ObservationIgnored private let logger = Logger(subsystem: "no.dcx.transport", category: "DCXLinkClient")

    public init(channel: any ByteChannel, psk: [UInt8], kind: LinkKind) {
        self.channel = channel
        self.psk = psk
        self.kind = kind
    }

    // MARK: Connection

    public func connect() async throws {
        guard state != .ready else { return }
        resetSession()
        state = .connecting
        channel.onReceive = { [weak self] bytes in self?.ingest(bytes) }
        channel.onClose = { [weak self] reason in self?.channelClosed(reason) }
        do {
            try await channel.open()
            state = .authenticating
            let nonce = LinkAuth.randomNonce()
            let hello = try await request(.hello, Hello(clientNonce: nonce).encoded(), reply: .helloAck,
                                          timeout: handshakeTimeout)
            let ack = try HelloAck(decoding: hello.payload)
            guard ack.protocolVersion == DCXLink.version else {
                throw ChannelError.unavailable("protokollversjon \(ack.protocolVersion) støttes ikke")
            }
            capabilities = ack.capabilities
            firmware = ack.firmware
            mode = GatewayMode(rawValue: ack.mode) ?? .idle
            let mac = LinkAuth.mac(psk: psk, clientNonce: nonce, gatewayNonce: ack.gatewayNonce)
            let auth = try await request(.auth, mac, reply: .authResult, timeout: handshakeTimeout)
            let result = try LinkPayloads.decodeAuthResult(auth.payload)
            guard result.ok else { throw DiagnosticError.notAuthenticated }
            state = .ready
            logger.info("Gateway ready: \(ack.firmware, privacy: .public)")
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? "\(error)")
            channel.close()
            failAll(error)
            throw error
        }
    }

    public func disconnect() {
        channel.onClose = nil
        channel.close()
        failAll(DiagnosticError.notConnected)
        state = .disconnected
    }

    private func channelClosed(_ reason: String?) {
        failAll(DiagnosticError.notConnected)
        if state == .ready || state == .authenticating {
            state = reason.map { .failed($0) } ?? .disconnected
        }
    }

    private func resetSession() {
        reassembler.reset()
        streamDecoder = StreamDecoder()
        failAll(DiagnosticError.notConnected)
        expectations.removeAll()
        diagCollectors.removeAll()
        gatewayStatus = nil
        lastGatewayError = nil
    }

    // MARK: Commands

    public func setMode(_ mode: GatewayMode) async throws {
        guard state.isReady else { throw DiagnosticError.notConnected }
        let reply = try await request(.modeSet, [mode.rawValue], flags: .ackRequested, reply: .modeState,
                                      timeout: .seconds(2))
        self.mode = try LinkPayloads.decodeModeState(reply.payload)
    }

    public func setFilters(_ filters: [LinkPayloads.Filter]) async throws {
        guard state.isReady else { throw DiagnosticError.notConnected }
        _ = try await request(.filterSet, LinkPayloads.filterSet(filters), flags: .ackRequested, reply: .ack,
                              timeout: .seconds(2))
    }

    /// Downloads records the gateway buffered while the phone was away (spec: LOG_SYNC_*).
    public func syncLog(from first: UInt32 = 0) async throws -> [CANRecord] {
        guard state.isReady else { throw DiagnosticError.notConnected }
        var records: [CANRecord] = []
        logSink = { records += $0 }
        defer { logSink = nil }
        _ = try await request(.logSyncRequest, LinkPayloads.u32(first), reply: .logSyncDone, timeout: .seconds(60))
        return records
    }

    @MainActor public func exchange(_ request: DiagnosticRequest) async throws -> [DiagnosticReply] {
        guard state.isReady else { throw DiagnosticError.notConnected }
        nextCorrelation &+= 1
        let correlation = nextCorrelation
        let functional = request.txID == OBD.functionalRequestID
        let payload = DiagRequestPayload(correlation: correlation, txID: request.txID,
                                         rxID: request.rxID ?? request.txID + 8, timeoutMs: request.timeoutMs,
                                         request: request.payload)
        let collector = DiagCollector(functional: functional)
        diagCollectors[correlation] = collector
        let margin = Duration.milliseconds(Int(request.timeoutMs) + 600)
        Task { [weak self] in
            try? await Task.sleep(for: margin)
            self?.finishDiag(correlation, error: DiagnosticError.timeout)
        }
        try await send(.diagRequest, payload.encoded())
        return try await withCheckedThrowingContinuation { continuation in
            if let outcome = collector.outcome {
                diagCollectors[correlation] = nil
                continuation.resume(with: outcome)
            } else {
                collector.continuation = continuation
            }
        }
    }

    // MARK: Outbound

    private func send(_ type: MessageType, _ payload: [UInt8], flags: FrameFlags = []) async throws {
        seq &+= 1
        let maxPayload = max(1, channel.maxFrameLength - DCXLink.overhead)
        let frames = try Fragmenter.fragment(type: type.rawValue, seq: seq, timestampMs: 0, payload: payload,
                                             maxPayload: maxPayload, extraFlags: flags)
        for frame in frames { try await channel.write(frame) }
    }

    // MARK: Inbound

    private func ingest(_ bytes: [UInt8]) {
        let frames = channel.isStream ? streamDecoder.feed(bytes) : [bytes]
        for frame in frames {
            do {
                if let message = try reassembler.feed(frame) { dispatch(message) }
            } catch {
                logger.error("Bad frame: \(error.description, privacy: .public)")
            }
        }
    }

    private func dispatch(_ message: LinkMessage) {
        switch message.messageType {
        case .canFrames:
            guard let records = try? CANRecord.decodeBatch(message.payload) else { return }
            framesReceived += records.count
            onFrames?(records.map(\.canFrame))
        case .status:
            gatewayStatus = try? GatewayStatus(decoding: message.payload)
        case .logChunk:
            if let chunk = try? CANRecord.decodeLogChunk(message.payload) { logSink?(chunk.records) }
        case .diagResponse:
            guard let response = try? DiagResponsePayload(decoding: message.payload) else { return }
            handleDiagResponse(response)
        case .modeState:
            if let newMode = try? LinkPayloads.decodeModeState(message.payload) { mode = newMode }
            fulfil(message)
        case .error:
            if let decoded = try? ErrorPayload.decode(message.payload) {
                lastGatewayError = String(format: "0x%04X ", decoded.code) + decoded.message
                logger.error("Gateway error \(decoded.code): \(decoded.message, privacy: .public)")
            }
        default:
            fulfil(message)
        }
    }

    private func handleDiagResponse(_ response: DiagResponsePayload) {
        guard let collector = diagCollectors[response.correlation] else { return }
        switch response.diagStatus {
        case .ok, .negative:
            collector.replies.append(DiagnosticReply(rxID: response.rxID, payload: response.response))
            if collector.functional {
                collector.settle?.cancel()
                let correlation = response.correlation
                collector.settle = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    self?.finishDiag(correlation, error: nil)
                }
            } else {
                finishDiag(response.correlation, error: nil)
            }
        case .timeout: finishDiag(response.correlation, error: DiagnosticError.timeout)
        case .policyRejected:
            let reason = String(decoding: response.response, as: UTF8.self)
            finishDiag(response.correlation, error: DiagnosticError.policyRejected("gateway: \(reason)"))
        case .wrongMode: finishDiag(response.correlation, error: DiagnosticError.wrongMode)
        case .notAuthenticated: finishDiag(response.correlation, error: DiagnosticError.notAuthenticated)
        case .busError, .none: finishDiag(response.correlation, error: DiagnosticError.busError)
        }
    }

    /// Completes a diagnostic exchange. Collected replies win over a late timeout.
    private func finishDiag(_ correlation: UInt16, error: (any Error)?) {
        guard let collector = diagCollectors[correlation], collector.outcome == nil else { return }
        collector.settle?.cancel()
        let outcome: Result<[DiagnosticReply], any Error> =
            collector.replies.isEmpty ? .failure(error ?? DiagnosticError.timeout) : .success(collector.replies)
        if let continuation = collector.continuation {
            diagCollectors[correlation] = nil
            continuation.resume(with: outcome)
        } else {
            collector.outcome = outcome
        }
    }

    // MARK: Expectations

    /// Sends a message and waits for its reply.
    ///
    /// The expectation is registered before the send, because the reply can arrive before the write is confirmed.
    /// The time limit starts after the send: iOS holds back the first write while the user answers the pairing
    /// question, and that time must not count against the gateway.
    private func request(_ type: MessageType, _ payload: [UInt8], flags: FrameFlags = [], reply: MessageType,
                         timeout: Duration) async throws -> LinkMessage {
        nextToken += 1
        let token = nextToken
        let expectation = Expectation { $0.messageType == reply }
        expectations[token] = expectation
        do {
            try await send(type, payload, flags: flags)
        } catch {
            expectations[token] = nil
            throw error
        }
        if let result = expectation.result {
            expectations[token] = nil
            return try result.get()
        }
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.resolve(token, .failure(DiagnosticError.timeout))
        }
        return try await withCheckedThrowingContinuation { expectation.continuation = $0 }
    }

    private func fulfil(_ message: LinkMessage) {
        guard let token = expectations.keys.sorted().first(where: {
            expectations[$0]?.result == nil && expectations[$0]?.match(message) == true
        }) else { return }
        resolve(token, .success(message))
    }

    private func resolve(_ token: Int, _ result: Result<LinkMessage, any Error>) {
        guard let expectation = expectations[token], expectation.result == nil else { return }
        if let continuation = expectation.continuation {
            expectations[token] = nil
            continuation.resume(with: result)
        } else {
            expectation.result = result
        }
    }

    private func failAll(_ error: any Error) {
        for token in Array(expectations.keys) { resolve(token, .failure(error)) }
        for correlation in Array(diagCollectors.keys) { finishDiag(correlation, error: error) }
    }
}

private final class Expectation {
    let match: (LinkMessage) -> Bool
    var result: Result<LinkMessage, any Error>?
    var continuation: CheckedContinuation<LinkMessage, any Error>?
    init(match: @escaping (LinkMessage) -> Bool) { self.match = match }
}

private final class DiagCollector {
    let functional: Bool
    var replies: [DiagnosticReply] = []
    var outcome: Result<[DiagnosticReply], any Error>?
    var continuation: CheckedContinuation<[DiagnosticReply], any Error>?
    var settle: Task<Void, Never>?
    init(functional: Bool) { self.functional = functional }
}
