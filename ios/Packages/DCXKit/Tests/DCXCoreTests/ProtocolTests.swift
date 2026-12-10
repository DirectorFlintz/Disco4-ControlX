import Foundation
import Testing
@testable import DCXCore

@Suite struct ISOTPTests {
    @Test(arguments: [1, 6, 7, 8, 20, 62, 300])
    func segmentAndReassembleRoundTrip(length: Int) throws {
        let payload = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 7) }
        let frames = try ISOTP.segment(payload)
        var reassembler = ISOTP.Reassembler()
        var result: [UInt8]?
        for frame in frames {
            #expect(frame.count == 8)
            if case .complete(let bytes) = try reassembler.feed(frame) { result = bytes }
        }
        #expect(result == payload)
    }

    @Test func rejectsWrongSequenceNumber() throws {
        var frames = try ISOTP.segment(Array(repeating: 0x11, count: 20))
        frames[1][0] = 0x22  // SN 2 instead of 1
        var reassembler = ISOTP.Reassembler()
        _ = try reassembler.feed(frames[0])
        #expect(throws: ISOTP.Error.self) { try reassembler.feed(frames[1]) }
    }
}

@Suite struct OBDTests {
    @Test func dtcCodecRoundTrip() {
        for code in ["P0087", "P2002", "C1A20", "B1234", "U0100"] {
            let bytes = OBD.encodeDTC(code)!
            #expect(OBD.decodeDTC(bytes[0], bytes[1]) == code)
        }
    }

    @Test func decodesMode03() {
        #expect(OBD.decodeDTCList([0x43, 0x02, 0x20, 0x02, 0x00, 0x87]) == ["P2002", "P0087"])
    }

    @Test func pidCatalogDecodesRPM() throws {
        let rpm = try #require(PIDCatalog.standard[0x0C])
        #expect(rpm.decode([0x0B, 0xB8]) == 750)
        #expect(rpm.unit == "rpm")
    }

    @Test func supportedPIDBitmap() {
        #expect(OBD.decodeSupportedPIDs(base: 0x00, [0x80, 0x00, 0x00, 0x01]) == [0x01, 0x20])
    }
}

@Suite struct UDSTests {
    @Test func parsesDTCByStatus() throws {
        let response: [UInt8] = [0x59, 0x02, 0xFF, 0x20, 0x02, 0x00, 0x2C, 0x00, 0x87, 0x16, 0x09]
        let dtcs = try #require(UDS.parseDTCByStatus(response)).dtcs
        #expect(dtcs.map(\.code) == ["P2002", "P0087"])
        #expect(dtcs[1].fullCode == "P0087-16")
        #expect(dtcs[0].status == 0x2C)
    }

    @Test func describesNegativeResponse() {
        #expect(UDS.isNegative([0x7F, 0x22, 0x31]))
        #expect(UDS.describeNegative([0x7F, 0x22, 0x31]) != "positive")
        #expect(UDS.describeNegative([0x62, 0xF1, 0x90]) == "positive")
    }
}

@Suite struct CANLogTests {
    @Test func parsesCandump() throws {
        let text = """
        (1700000000.000100) can0 0A0#0BB8000000000001
        (1700000000.010100) can0 3E8#3754
        """
        let frames = try CANLogParser.parseCandump(text)
        #expect(frames.count == 2)
        #expect(frames[0].id == 0x0A0)
        #expect(frames[1].data == [0x37, 0x54])
        #expect(frames[0].candumpLine().contains("0A0#0BB8000000000001"))
    }
}
