import DCXCore
import Foundation
import Testing
@testable import DCXTransport

@Suite(.serialized) struct DCXLinkClientTests {
    func makeClient(psk: [UInt8] = GatewayEmulatorCore.labPSK, frameLength: Int = 182)
        -> (DCXLinkClient, LoopbackGatewayChannel) {
        let channel = LoopbackGatewayChannel(maxFrameLength: frameLength, realtime: false)
        return (DCXLinkClient(channel: channel, psk: psk, kind: .gatewayBLE), channel)
    }

    @Test func handshakeAuthenticatesWithLabKey() async throws {
        let (client, _) = makeClient()
        try await client.connect()
        #expect(client.state == .ready)
        #expect(client.firmware == GatewayEmulatorCore.firmware)
        #expect(client.capabilities.contains(.simulator))
    }

    @Test func wrongKeyFailsClosed() async throws {
        let (client, channel) = makeClient(psk: Array(repeating: 7, count: 32))
        await #expect(throws: DiagnosticError.notAuthenticated) { try await client.connect() }
        #expect(client.state != .ready)
        #expect(!channel.gateway.authenticated)
    }

    @Test func diagnosticsThroughGatewayWithVehiclePolicy() async throws {
        let (client, _) = makeClient()
        try await client.connect()
        try await client.setMode(.diagRead)
        #expect(client.mode == .diagRead)
        let engine = DiagnosticEngine(transport: client, target: client.policyTarget)
        #expect(client.policyTarget == .vehicle)
        #expect(try await engine.readVIN() == VehicleSimulator.vin)
        let faults = try await engine.readOBDFaults()
        #expect(faults.stored[0x7E8] == ["P2002", "P0087"])
        let dtcs = try await engine.readModuleDTCs(ModuleAddress(name: "ECM", requestID: 0x7E0, responseID: 0x7E8))
        #expect(dtcs.count == 2)
    }

    @Test func smallMTUFragmentsTransparently() async throws {
        let (client, _) = makeClient(frameLength: 23)  // default ATT MTU 23 -> 7-byte payloads
        try await client.connect()
        try await client.setMode(.diagRead)
        let engine = DiagnosticEngine(transport: client, target: .vehicle)
        #expect(try await engine.readVIN() == VehicleSimulator.vin)
    }

    @Test func gatewayRejectsWhatAppPolicyWouldAlsoReject() async throws {
        let (client, channel) = makeClient()
        try await client.connect()
        try await client.setMode(.diagRead)
        // Bypass DiagnosticEngine on purpose: the firmware must still refuse.
        await #expect(throws: DiagnosticError.self) {
            _ = try await client.exchange(DiagnosticRequest(txID: 0x7E0, rxID: 0x7E8, payload: [0x27, 0x01]))
        }
        #expect(channel.gateway.txFrames == 0)
    }

    @Test func wrongModeIsReported() async throws {
        let (client, _) = makeClient()
        try await client.connect()
        await #expect(throws: DiagnosticError.wrongMode) {
            _ = try await client.exchange(DiagnosticRequest(txID: 0x7E0, rxID: 0x7E8, payload: [0x01, 0x0C]))
        }
    }

    @Test func passiveFramesAndLogSync() async throws {
        let (client, channel) = makeClient()
        var received: [CANFrame] = []
        client.onFrames = { received += $0 }
        try await client.connect()
        try await client.setMode(.passive)
        channel.gateway.pump(seconds: 0.5)
        try await Task.sleep(for: .milliseconds(50))
        #expect(received.count > 50)
        #expect(Set(received.map(\.id)).isSuperset(of: [0x0A0, 0x0B4, 0x1C2]))
        let log = try await client.syncLog()
        #expect(log.count == channel.gateway.log.count)
    }
}

@Suite(.serialized) struct ELM327Tests {
    @Test func parsesMultiFrameHeaderedResponse() throws {
        let text = """
        7E8 10 14 49 02 01 44 43 58
        7E8 21 53 49 4D 55 4C 41 54
        7E8 22 4F 52 30 30 30 30 31
        """
        let replies = try ELM327Link.parseResponse(text)
        #expect(replies.count == 1)
        #expect(OBD.decodeVIN(replies[0].payload) == "DCXSIMULATOR00001")
    }

    @Test func noDataIsTimeout() {
        #expect(throws: DiagnosticError.timeout) { try ELM327Link.parseResponse("NO DATA\r") }
    }

    @Test func endToEndAgainstEmulator() async throws {
        let link = ELM327Link(channel: ELM327EmulatorChannel())
        try await link.connect()
        #expect(link.state == .ready)
        #expect(link.firmware?.contains("ELM327") == true)
        #expect(!link.supportsPassiveCapture)
        let engine = DiagnosticEngine(transport: link, target: link.policyTarget)
        #expect(try await engine.readVIN() == VehicleSimulator.vin)
        let faults = try await engine.readOBDFaults()
        #expect(faults.stored[0x7E8] == ["P2002", "P0087"])
        await #expect(throws: DiagnosticError.self) { try await link.setMode(.passive) }
    }

    @Test func refusesMultiFrameRequests() async throws {
        let link = ELM327Link(channel: ELM327EmulatorChannel())
        try await link.connect()
        await #expect(throws: DiagnosticError.self) {
            _ = try await link.exchange(DiagnosticRequest(txID: 0x7E0, rxID: 0x7E8, payload: Array(repeating: 0x22, count: 9)))
        }
    }
}

@Suite struct SimulatedLinkTests {
    @Test func simulatedLinkStreamsWhenPassive() async throws {
        let link = SimulatedLink()
        var frames = 0
        link.onFrames = { frames += $0.count }
        try await link.connect()
        try await link.setMode(.passive)
        link.tick(seconds: 0.2)
        #expect(frames > 15)
        let engine = DiagnosticEngine(transport: link, target: link.policyTarget)
        #expect(link.policyTarget == .simulator)
        let replies = try await engine.send(DiagnosticRequest(txID: 0x6A1, rxID: 0x6A9, payload: [0x22, 0xDD, 0x20]))
        #expect(replies.first?.payload.prefix(3) == [0x62, 0xDD, 0x20])
        link.disconnect()
    }
}
