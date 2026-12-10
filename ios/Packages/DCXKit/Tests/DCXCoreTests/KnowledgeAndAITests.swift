import Foundation
import Testing
@testable import DCXCore

@Suite struct KnowledgeTests {
    let knowledge = VehicleKnowledge.bundled

    @Test func matricesDecodeWithLabels() {
        #expect(knowledge.ecus.modules.count >= 30)
        #expect(knowledge.features.features.count >= 20)
        #expect(knowledge.ecus.vehicle.modelYear == 2016)
        let ecm = knowledge.module(requestID: 0x7E0)
        #expect(ecm?.acronym == "ECM")
        #expect(ecm?.verification == .probable)
    }

    @Test func nothingIsVerifiedOnVehicleYet() {
        // Only an on-vehicle experiment may flip this; research alone must not widen the policy.
        #expect(knowledge.ecus.verifiedRequestIDs.isEmpty)
    }

    @Test func writeFeaturesAreNeverImplemented() {
        for feature in knowledge.features.features where [.configWrite, .security, .flash].contains(feature.category) {
            #expect([.documentationOnly, .never].contains(feature.dcxSupport), "\(feature.id)")
            #expect(!feature.safeRead)
        }
    }

    @Test func dtcCatalogAndGenericRule() {
        #expect(knowledge.dtcs.lookup("P0087-16")?.descriptionNo.contains("trykk") == true)
        #expect(knowledge.dtcs.failureType("P0087-16") != nil)
        #expect(DTCCatalog.isGeneric("P0087"))
        #expect(DTCCatalog.isGeneric("P2002"))
        #expect(!DTCCatalog.isGeneric("P1234"))
        #expect(!DTCCatalog.isGeneric("C1A20"))
    }

    @Test func searchFindsAirSuspension() {
        let hits = KnowledgeBase.bundled(knowledge).search("luftfjæring høyde", limit: 3)
        #expect(hits.contains { $0.document.id.contains("RLM") || $0.document.id.contains("eas") })
    }
}

@Suite struct MechanicTests {
    let engine = MechanicEngine()

    @Test func dpfPatternIsCitedAndLabelled() {
        let snapshot = VehicleSnapshot(faults: [.init(module: "ECM", code: "P2002-00", source: "UDS 19 02"),
                                                .init(module: "ECM", code: "P2463", source: "OBD 03")])
        let findings = engine.analyze(snapshot)
        let dpf = try! #require(findings.first { $0.id == "pattern:dpf" })
        #expect(!dpf.sources.isEmpty)
        #expect(!dpf.verification.isTrustworthy, "patterns are generic, never presented as verified")
        #expect(dpf.evidence.contains("Feilkode P2002"))
    }

    @Test func unknownManufacturerCodeIsNotGuessed() {
        let findings = engine.analyze(VehicleSnapshot(faults: [.init(module: "RAS", code: "C1A20-64", source: "UDS 19 02")]))
        #expect(findings.first?.verification == .unknown)
        #expect(findings.first?.title.contains("ukjent") == true)
    }

    @Test func overheatingIsCritical() {
        let snapshot = VehicleSnapshot(readings: [.init(key: "coolant_c", value: 118, unit: "°C", verification: .standard)])
        #expect(engine.analyze(snapshot).first?.severity == .critical)
    }

    @Test func answerRefusesWithoutSources() {
        let result = engine.answer("qwertyuiop zxcvb")
        #expect(result.sources.isEmpty)
    }

    @Test func promptRedactsVINByDefault() throws {
        let snapshot = VehicleSnapshot(vin: "SALLAAA00000TEST1", faults: [.init(module: "ECM", code: "P0087", source: "OBD 03")])
        let prompt = try ClaudeClient.prompt(question: "Hva betyr dette?", snapshot: snapshot,
                                             findings: engine.analyze(snapshot), includeVIN: false)
        #expect(!prompt.contains("SALLAAA00000TEST1"))
        #expect(prompt.contains("P0087"))
        #expect(ClaudeClient.systemPrompt.contains("Ikke foreslå diagnosekommandoer"))
    }

    @Test func parseChecksRefusalBeforeContent() throws {
        let refusal = Data(#"{"stop_reason":"refusal","stop_details":{"category":"cyber"},"content":[]}"#.utf8)
        #expect(throws: ClaudeClient.ClientError.refused("cyber")) { try ClaudeClient.parse(refusal) }
        let ok = Data(#"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"Hei"}]}"#.utf8)
        #expect(try ClaudeClient.parse(ok) == "Hei")
    }
}

@Suite struct AnalysisTests {
    func capture(seconds: Double = 3) -> [CANFrame] {
        let sim = VehicleSimulator()
        var frames: [CANFrame] = []
        var t = 0.0
        while t < seconds {
            sim.advance(by: 0.01)
            frames += sim.broadcastFrames(at: t)
            t += 0.01
        }
        return frames
    }

    @Test func statisticsFindBroadcastPeriods() throws {
        let stats = CANAnalysis.idStatistics(capture())
        let engine = try #require(stats.first { $0.id == 0x0A0 })
        #expect(abs((engine.periodMs ?? 0) - 10) < 1.5)
        #expect(CANAnalysis.busLoadPercent(capture()) > 0)
    }

    @Test func findsCounterAndChecksumAsHypotheses() {
        let frames = capture()
        let counters = CANAnalysis.detectCounters(frames, id: 0x0A0)
        let checksums = CANAnalysis.detectXORChecksum(frames, id: 0x0A0)
        #expect(!counters.isEmpty)
        #expect(!checksums.isEmpty)
        #expect(counters.allSatisfy { $0.verification == .hypothesis })
    }

    @Test func correlatesRPMField() throws {
        let sim = VehicleSimulator()
        var frames: [CANFrame] = []
        var reference: [(time: Double, value: Double)] = []
        var t = 0.0
        while t < 6 {
            sim.advance(by: 0.01)
            frames += sim.broadcastFrames(at: t).filter { $0.id == 0x0A0 }
            if let rpm = sim.pidValue(0x0C) { reference.append((t, rpm)) }
            t += 0.01
        }
        let best = try #require(CANAnalysis.correlate(frames, id: 0x0A0, reference: reference).first)
        #expect(best.startByte == 0 && best.length == 2 && best.bigEndian)
        #expect(best.correlation > 0.99)
        #expect(abs(best.scale - 0.25) < 0.01)
    }
}
