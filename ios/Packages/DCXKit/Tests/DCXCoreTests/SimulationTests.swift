import Foundation
import Testing
@testable import DCXCore

/// Minimal transport straight into the simulator; records what reached the "bus".
private final class DirectTransport: DiagnosticTransport {
    let simulator = VehicleSimulator()
    var sent: [DiagnosticRequest] = []
    func exchange(_ request: DiagnosticRequest) async throws -> [DiagnosticReply] {
        sent.append(request)
        let replies = simulator.handle(txID: request.txID, request: request.payload)
            .filter { request.rxID == nil || $0.rxID == request.rxID }
            .map { DiagnosticReply(rxID: $0.rxID, payload: $0.response) }
        if replies.isEmpty { throw DiagnosticError.timeout }
        return replies
    }
}

@Suite struct DiagnosticEngineTests {
    @Test func readsVINAndFaultsFromSimulator() async throws {
        let transport = DirectTransport()
        let engine = DiagnosticEngine(transport: transport, target: .simulator)
        #expect(try await engine.readVIN() == VehicleSimulator.vin)
        let faults = try await engine.readOBDFaults()
        #expect(faults.stored[0x7E8] == ["P2002", "P0087"])
        let dtcs = try await engine.readModuleDTCs(ModuleAddress(name: "ECM", requestID: 0x7E0, responseID: 0x7E8))
        #expect(dtcs.map(\.fullCode) == ["P2002-00", "P0087-16"])
    }

    @Test func liveRPMIsPlausible() async throws {
        let engine = DiagnosticEngine(transport: DirectTransport(), target: .simulator)
        guard case .number(let rpm, _) = try await engine.readPID(0x0C) else {
            Issue.record("expected numeric rpm")
            return
        }
        #expect((600...1000).contains(rpm))
    }

    @Test(arguments: [[0x2E, 0xF1, 0x90, 0x00], [0x27, 0x01], [0x31, 0x01, 0x02, 0x03], [0x14, 0xFF, 0xFF, 0xFF], [0x04]])
    func vehicleTargetBlocksWritesBeforeTransport(request: [UInt8]) async throws {
        let transport = DirectTransport()
        let engine = DiagnosticEngine(transport: transport, target: .vehicle)
        await #expect(throws: DiagnosticError.self) {
            _ = try await engine.send(DiagnosticRequest(txID: 0x7E0, rxID: 0x7E8, payload: request))
        }
        #expect(transport.sent.isEmpty, "a blocked request must never reach the transport")
    }

    @Test func unverifiedManufacturerModuleIsBlockedOnVehicle() async {
        let transport = DirectTransport()
        let engine = DiagnosticEngine(transport: transport, target: .vehicle)
        await #expect(throws: DiagnosticError.self) {
            _ = try await engine.readDID(0xF188, from: ModuleAddress(name: "ABS", requestID: 0x6A0, responseID: 0x6A8))
        }
        #expect(transport.sent.isEmpty)
    }
}

@Suite struct GatewayEmulatorCoreTests {
    /// Drives the sans-IO gateway with a hand-rolled client.
    final class Harness {
        let gateway = GatewayEmulatorCore()
        var inbox: [LinkMessage] = []
        var reassembler = Reassembler()
        var seq: UInt16 = 0

        init() {
            gateway.send = { [unowned self] frame in
                if let message = try? self.reassembler.feed(frame) { self.inbox.append(message) }
            }
        }

        func send(_ type: MessageType, _ payload: [UInt8]) throws {
            seq &+= 1
            for frame in try Fragmenter.fragment(type: type.rawValue, seq: seq, timestampMs: 0, payload: payload, maxPayload: 150) {
                gateway.receive(frame)
            }
        }

        func take(_ type: MessageType) -> [LinkMessage] {
            defer { inbox.removeAll { $0.messageType == type } }
            return inbox.filter { $0.messageType == type }
        }

        func handshake(psk: [UInt8] = GatewayEmulatorCore.labPSK) throws -> Bool {
            let nonce = LinkAuth.randomNonce()
            try send(.hello, Hello(clientNonce: nonce).encoded())
            let ack = try HelloAck(decoding: try #require(take(.helloAck).last).payload)
            try send(.auth, LinkAuth.mac(psk: psk, clientNonce: nonce, gatewayNonce: ack.gatewayNonce))
            return try LinkPayloads.decodeAuthResult(try #require(take(.authResult).last).payload).ok
        }
    }

    @Test func rejectsWrongKeyAndRefusesCommandsBeforeAuth() throws {
        let h = Harness()
        #expect(try h.handshake(psk: Array(repeating: 0x42, count: 32)) == false)
        try h.send(.modeSet, [GatewayMode.diagRead.rawValue])
        let error = try ErrorPayload.decode(try #require(h.take(.error).last).payload)
        #expect(error.code == LinkErrorCode.notAuthenticated.rawValue)
        #expect(h.gateway.mode == .idle)
    }

    @Test func functionalRequestYieldsOneResponsePerECU() throws {
        let h = Harness()
        #expect(try h.handshake())
        try h.send(.modeSet, [GatewayMode.diagRead.rawValue])
        try h.send(.diagRequest, DiagRequestPayload(correlation: 9, txID: 0x7DF, rxID: 0x7E8, timeoutMs: 200, request: [0x01, 0x0D]).encoded())
        let responses = try h.take(.diagResponse).map { try DiagResponsePayload(decoding: $0.payload) }
        #expect(Set(responses.map(\.rxID)) == [0x7E8, 0x7E9])
        #expect(responses.allSatisfy { $0.correlation == 9 && $0.diagStatus == .ok })
    }

    @Test func gatewayEnforcesVehiclePolicyItself() throws {
        let h = Harness()
        #expect(try h.handshake())
        try h.send(.modeSet, [GatewayMode.diagRead.rawValue])
        let before = h.gateway.txFrames
        try h.send(.diagRequest, DiagRequestPayload(correlation: 1, txID: 0x7E0, rxID: 0x7E8, timeoutMs: 200, request: [0x2E, 0xF1, 0x90, 0x41]).encoded())
        let response = try DiagResponsePayload(decoding: try #require(h.take(.diagResponse).last).payload)
        #expect(response.diagStatus == .policyRejected)
        #expect(h.gateway.txFrames == before, "nothing may be transmitted for a rejected request")
    }

    @Test func passiveCaptureStreamsAndLogs() throws {
        let h = Harness()
        #expect(try h.handshake())
        try h.send(.filterSet, LinkPayloads.filterSet([.init(id: 0x0A0, mask: 0x7FF)]))
        try h.send(.modeSet, [GatewayMode.passive.rawValue])
        h.gateway.pump(seconds: 1.0)
        let records = try h.take(.canFrames).flatMap { try CANRecord.decodeBatch($0.payload) }
        #expect(records.count >= 95 && records.count <= 101)
        #expect(records.allSatisfy { $0.id == 0x0A0 })
        #expect(h.gateway.log.count == records.count)
        #expect(!h.take(.status).isEmpty)
    }
}
