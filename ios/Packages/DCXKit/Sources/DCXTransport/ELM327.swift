import DCXCore
import Foundation
import os

/// Link to a commercial ELM327-compatible BLE adapter (text AT protocol over a byte stream).
///
/// Limits, by design:
/// - Single-frame requests only (≤ 7 bytes). Longer UDS requests are refused, not segmented.
/// - No passive capture: many ELM327 clones acknowledge frames while monitoring (not listen-only),
///   so the app never starts `ATMA` against a vehicle.
/// - The policy target is always `.vehicle`; `DiagnosticEngine` checks every request first.
@Observable
public final class ELM327Link: @MainActor VehicleLink {
    public let kind = LinkKind.elm327BLE
    public private(set) var state: LinkState = .disconnected
    public let supportsPassiveCapture = false
    public let gatewayStatus: GatewayStatus? = nil
    public private(set) var firmware: String?
    public private(set) var batteryVolts: Double?
    @ObservationIgnored public var onFrames: (([CANFrame]) -> Void)?

    @ObservationIgnored private let channel: any ByteChannel
    @ObservationIgnored private var buffer = ""
    @ObservationIgnored private var promptContinuation: CheckedContinuation<String, any Error>?
    @ObservationIgnored private var currentHeader: UInt32?
    @ObservationIgnored private var currentReceive: UInt32??
    @ObservationIgnored private var busy = false
    @ObservationIgnored private let logger = Logger(subsystem: "no.dcx.transport", category: "ELM327")

    public init(channel: any ByteChannel) {
        self.channel = channel
    }

    public func connect() async throws {
        state = .connecting
        channel.onReceive = { [weak self] bytes in self?.ingest(bytes) }
        channel.onClose = { [weak self] reason in
            self?.promptContinuation?.resume(throwing: DiagnosticError.notConnected)
            self?.promptContinuation = nil
            self?.state = reason.map { .failed($0) } ?? .disconnected
        }
        do {
            try await channel.open()
            state = .authenticating
            _ = try await command("ATZ", timeout: .seconds(3))
            for setup in ["ATE0", "ATL0", "ATS1", "ATH1", "ATAT1", "ATSP6"] {
                let reply = try await command(setup)
                guard reply.contains("OK") else { throw DiagnosticError.malformed("\(setup): \(reply)") }
            }
            firmware = try await command("ATI").trimmingCharacters(in: .whitespacesAndNewlines)
            let voltage = try await command("ATRV").filter { $0.isNumber || $0 == "." }
            batteryVolts = Double(voltage)
            currentHeader = nil
            currentReceive = nil
            state = .ready
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? "\(error)")
            channel.close()
            throw error
        }
    }

    public func disconnect() {
        channel.onClose = nil
        channel.close()
        promptContinuation?.resume(throwing: DiagnosticError.notConnected)
        promptContinuation = nil
        state = .disconnected
    }

    public func setMode(_ mode: GatewayMode) async throws {
        guard mode != .passive else { throw DiagnosticError.policyRejected("ELM327 støtter ikke sikker passiv lytting") }
    }

    @MainActor public func exchange(_ request: DiagnosticRequest) async throws -> [DiagnosticReply] {
        guard state.isReady else { throw DiagnosticError.notConnected }
        guard request.payload.count <= 7, !request.payload.isEmpty else {
            throw DiagnosticError.malformed("ELM327: kun enkeltrammer (≤ 7 byte) støttes")
        }
        guard !busy else { throw DiagnosticError.malformed("ELM327: én forespørsel om gangen") }
        busy = true
        defer { busy = false }

        if currentHeader != request.txID {
            _ = try await command(String(format: "ATSH%03X", request.txID))
            currentHeader = request.txID
        }
        let wantedReceive: UInt32? = request.txID == OBD.functionalRequestID ? nil : (request.rxID ?? request.txID + 8)
        if currentReceive != .some(wantedReceive) {
            _ = try await command(wantedReceive.map { String(format: "ATCRA%03X", $0) } ?? "ATAR")
            currentReceive = .some(wantedReceive)
        }
        let timeout = Duration.milliseconds(Int(request.timeoutMs) + 1500)
        let text = try await command(request.payload.hexString, timeout: timeout)
        return try Self.parseResponse(text)
    }

    /// Parses header-on (`ATH1`) output into reassembled ISO-TP payloads per responding ECU.
    static func parseResponse(_ text: String) throws -> [DiagnosticReply] {
        let lines = text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }
        var assemblers: [UInt32: ISOTP.Reassembler] = [:]
        var order: [UInt32] = []
        var replies: [DiagnosticReply] = []
        for line in lines where !line.isEmpty {
            let upper = line.uppercased()
            if upper.contains("NO DATA") { continue }
            if upper.contains("CAN ERROR") || upper.contains("BUS ERROR") || upper.contains("BUFFER FULL") {
                throw DiagnosticError.busError
            }
            if upper == "?" || upper.contains("UNABLE TO CONNECT") { throw DiagnosticError.malformed(line) }
            if upper.hasPrefix("SEARCHING") || upper.hasPrefix("STOPPED") { continue }
            let tokens = upper.split(separator: " ")
            guard tokens.count >= 2, let header = UInt32(tokens[0], radix: 16) else { continue }
            let frame = tokens.dropFirst().compactMap { UInt8($0, radix: 16) }
            guard frame.count == tokens.count - 1 else { throw DiagnosticError.malformed(line) }
            if assemblers[header] == nil {
                assemblers[header] = ISOTP.Reassembler()
                order.append(header)
            }
            do {
                if case .complete(let payload) = try assemblers[header]!.feed(frame) {
                    replies.append(DiagnosticReply(rxID: header, payload: payload))
                }
            } catch {
                throw DiagnosticError.malformed("ISO-TP: \(error.reason)")
            }
        }
        guard !replies.isEmpty else { throw DiagnosticError.timeout }
        return replies.sorted { order.firstIndex(of: $0.rxID)! < order.firstIndex(of: $1.rxID)! }
    }

    // MARK: Text I/O

    private func command(_ text: String, timeout: Duration = .seconds(2)) async throws -> String {
        guard promptContinuation == nil else { throw DiagnosticError.malformed("ELM327 opptatt") }
        buffer = ""
        try await channel.write(Array((text + "\r").utf8))
        return try await withCheckedThrowingContinuation { continuation in
            promptContinuation = continuation
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, let pending = self.promptContinuation else { return }
                self.promptContinuation = nil
                pending.resume(throwing: DiagnosticError.timeout)
            }
        }
    }

    private func ingest(_ bytes: [UInt8]) {
        buffer += String(decoding: bytes, as: UTF8.self)
        guard let prompt = buffer.firstIndex(of: ">") else { return }
        let reply = String(buffer[..<prompt])
        buffer = String(buffer[buffer.index(after: prompt)...])
        promptContinuation?.resume(returning: reply)
        promptContinuation = nil
    }
}

/// ELM327 v1.5 emulator in front of `VehicleSimulator`, for tests and demos without an adapter.
public final class ELM327EmulatorChannel: ByteChannel {
    public let isStream = true
    public let maxFrameLength = 20
    public var onReceive: (([UInt8]) -> Void)?
    public var onClose: ((String?) -> Void)?
    public let simulator: VehicleSimulator
    private var line = ""
    private var header: UInt32 = 0x7DF
    private var receiveFilter: UInt32?
    private var echo = true
    private var headers = false
    private var spaces = true

    public init(simulator: VehicleSimulator = VehicleSimulator()) {
        self.simulator = simulator
    }

    public func open() async throws {}

    public func close() { onClose?(nil) }

    public func write(_ frame: [UInt8]) async throws {
        line += String(decoding: frame, as: UTF8.self)
        while let end = line.firstIndex(of: "\r") {
            let command = line[..<end].uppercased().replacingOccurrences(of: " ", with: "")
            line = String(line[line.index(after: end)...])
            let reply = respond(to: command)
            let echoed = echo ? command + "\r" : ""
            let out = Array((echoed + reply + "\r\r>").utf8)
            Task { @MainActor [weak self] in self?.onReceive?(out) }
        }
    }

    private func respond(to command: String) -> String {
        if command.hasPrefix("AT") {
            let at = command.dropFirst(2)
            switch at {
            case "Z": echo = true; headers = false; spaces = true; header = 0x7DF; receiveFilter = nil
                return "\rELM327 v1.5"
            case "I": return "ELM327 v1.5"
            case "E0": echo = false
            case "E1": echo = true
            case "H0": headers = false
            case "H1": headers = true
            case "S0": spaces = false
            case "S1": spaces = true
            case "AR": receiveFilter = nil
            case "RV": return String(format: "%.1fV", simulator.state.batteryV)
            default:
                if at.hasPrefix("SH"), let id = UInt32(at.dropFirst(2), radix: 16) {
                    header = id
                } else if at.hasPrefix("CRA"), let id = UInt32(at.dropFirst(3), radix: 16) {
                    receiveFilter = id
                } else if at.hasPrefix("MA") {
                    return "?"  // monitoring is deliberately unsupported
                }
            }
            return "OK"
        }
        guard let request = [UInt8](hex: command), !request.isEmpty else { return "?" }
        let replies = simulator.handle(txID: header, request: request)
            .filter { receiveFilter == nil || $0.rxID == receiveFilter }
        guard !replies.isEmpty else { return "NO DATA" }
        var lines: [String] = []
        for reply in replies {
            guard let frames = try? ISOTP.segment(reply.response, pad: nil) else { continue }
            for frame in frames {
                let bytes = spaces ? frame.spacedHex : frame.hexString
                lines.append(headers ? String(format: "%03X", reply.rxID) + (spaces ? " " : "") + bytes : bytes)
            }
        }
        return lines.joined(separator: "\r")
    }
}
