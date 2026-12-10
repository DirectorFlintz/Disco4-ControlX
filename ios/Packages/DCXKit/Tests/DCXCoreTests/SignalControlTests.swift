import Foundation
import Testing
@testable import DCXCore

private let parked: [String: SignalReading] = [
    "vehicle_speed": .init(value: 0, origin: .simulated),
    "gear_position": .init(value: 0, origin: .simulated),
    "epb_state": .init(value: 1, origin: .simulated),
]

@Suite struct SignalCatalogTests {
    let catalog = SignalCatalog.bundled

    @Test func `sibling candidates stay hints`() throws {
        let doors = try #require(catalog["door_fl"])
        #expect(doors.candidates.contains { $0.canID == "0x337" })
        #expect(catalog.knownUses(of: 0x337).contains { $0.signal.id == "door_fl" })
        for signal in catalog.signals {
            #expect(signal.vehicle == nil, "\(signal.id) must not decode on the car before it is verified")
            for candidate in signal.candidates {
                #expect(candidate.sourceLevel != .verified, "\(signal.id) \(candidate.canID)")
            }
        }
    }

    @Test func `vehicle profile stays empty until a signal is verified on the car`() {
        #expect(!catalog.signals.isEmpty)
        for signal in catalog.signals {
            #expect(signal.vehicle == nil, "\(signal.id)")
            #expect(signal.vehicleVerification == .unknown, "\(signal.id)")
            #expect(signal.simulator != nil, "\(signal.id)")
            #expect(signal.origin(.vehicle) == .unknown)
        }
    }

    @Test func `every system has a display name and order`() {
        for signal in catalog.signals {
            #expect(catalog.systems[signal.system] != nil)
            #expect(SignalCatalog.systemOrder.contains(signal.system))
        }
    }

    @Test func `layouts round trip signed, single bit and little endian`() {
        var data = [UInt8](repeating: 0, count: 4)
        let signed = SignalLayout(canID: 0x100, byte: 1, length: 8, signed: true)
        signed.encode(-5, into: &data)
        #expect(signed.decode(data) == -5)
        let bit = SignalLayout(canID: 0x100, byte: 0, bit: 3, length: 1)
        bit.encode(1, into: &data)
        #expect(data[0] == 0x08)
        let word = SignalLayout(canID: 0x100, byte: 2, length: 16, byteOrder: .little, scale: 0.1, offset: -40)
        word.encode(21.5, into: &data)
        #expect(abs((word.decode(data) ?? 0) - 21.5) < 1e-9)
        #expect(SignalLayout(canID: 0x100, byte: 3, length: 16).decode(data) == nil)  // out of frame
    }

    @Test func `simulator status decodes from catalog frames`() throws {
        let sim = VehicleSimulator()
        var tracker = StatusTracker(profile: .simulator)
        var t = 0.0
        func run(_ seconds: Double) {
            for _ in 0..<Int(seconds / 0.01) {
                t += 0.01
                sim.advance(by: 0.01)
                tracker.feed(sim.broadcastFrames(at: t))
            }
        }
        run(3)
        #expect(catalog["gear_position"]?.label(tracker.value("gear_position")) == "P")
        #expect(catalog["epb_state"]?.label(tracker.value("epb_state")) == "På")
        #expect(tracker.readings["gear_position"]?.origin == .simulated)
        sim.mutateState { $0.doors["tailgate"] = 1 }
        run(0.5)
        #expect(catalog["tailgate"]?.label(tracker.value("tailgate")) == "Åpen")
        sim.receive(CANFrame(id: 0x6F0, data: [3]))
        run(4)
        #expect(tracker.value("eas_height_mode") == 1)
        #expect((tracker.value("eas_height_fl") ?? 0) < -40)
    }

    @Test func `simulated car refuses access height at speed`() {
        var state = SimulatedVehicleState()
        state.speedKmh = 60
        state.applySwitch(id: 0x6F0, command: 3)
        #expect(state.easMode == 0)
    }
}

@Suite struct ControlPolicyTests {
    @Test func `catalog controls have no vehicle frames and none are verified`() {
        let catalog = ControlCatalog.bundled
        for control in catalog.controls {
            #expect(control.vehicleFrame == nil, "\(control.id)")
            #expect(control.status != .vehicleVerified, "\(control.id)")
            #expect(SignalCatalog.bundled[control.readback] != nil, "\(control.id)")
            for name in control.preconditions { #expect(catalog.preconditions[name] != nil) }
        }
        #expect(catalog.refused.contains { $0.id == "eas_hold_at_speed" })
    }

    @Test func `vehicle needs verified recording and verified signals`() throws {
        var catalog = ControlCatalog.bundled
        #expect(ControlPolicy.evaluate("eas_access", target: .vehicle, state: parked, confirmed: true).reason
            == "status 'unrecorded' er for lav for vehicle")
        let index = try #require(catalog.controls.firstIndex { $0.id == "eas_access" })
        catalog.controls[index].status = .vehicleVerified
        var frame = ControlFrame(bus: "HS", canID: "0x2F4", data: "03", repeatCount: 1, intervalMs: 50)
        frame.counterOrChecksum = false
        frame.otherSender = false
        catalog.controls[index].vehicleFrame = frame
        let unverified = ControlPolicy.evaluate("eas_access", target: .vehicle, state: parked, confirmed: true, catalog: catalog)
        #expect(!unverified.allowed)
        #expect(unverified.failed.allSatisfy { $0.contains("ikke verifisert") })
        let real = parked.mapValues { SignalReading(value: $0.value, origin: .verified) }
        #expect(ControlPolicy.evaluate("eas_access", target: .vehicle, state: real, confirmed: true, catalog: catalog).allowed)
        catalog.controls[index].vehicleFrame?.canID = "0x7E0"
        #expect(ControlPolicy.evaluate("eas_access", target: .vehicle, state: real, confirmed: true, catalog: catalog)
            .reason.contains("diagnose-ID"))
    }

    @Test func `repeat guard and confirmation`() {
        #expect(!ControlPolicy.evaluate("eas_access", target: .simulator, state: parked, confirmed: false).allowed)
        #expect(!ControlPolicy.evaluate("eas_access", target: .simulator, state: parked, confirmed: true, now: 10,
                                        lastSent: ["eas_access": 9]).allowed)
        #expect(ControlPolicy.evaluate("eas_access", target: .simulator, state: parked, confirmed: true, now: 10,
                                       lastSent: ["eas_access": 7]).allowed)
    }

    @Test func `auto access fires once each time the car is parked`() {
        var auto = AutoAccess(enabled: true)
        var driving = parked
        driving["gear_position"] = .init(value: 3, origin: .simulated)
        let fired = [parked, driving, parked, parked, driving, parked].map { auto.update(target: .simulator, state: $0) }
        #expect(fired == [false, false, true, false, false, true])
        var late = AutoAccess()
        _ = late.update(target: .simulator, state: driving)
        _ = late.update(target: .simulator, state: parked)
        late.enabled = true
        let lateFired = late.update(target: .simulator, state: parked)
        #expect(!lateFired, "turning it on while parked must not lower the car")
        var missing = AutoAccess(enabled: true)
        _ = missing.update(target: .simulator, state: ["vehicle_speed": .init(value: 0, origin: .simulated)])
        let missingFired = missing.update(target: .simulator, state: parked)
        #expect(!missingFired, "missing signals must not arm it")
        var off = AutoAccess(enabled: false)
        let offFired = off.update(target: .simulator, state: parked)
        #expect(!offFired)
        var real = AutoAccess(enabled: true)
        let realFired = real.update(target: .vehicle, state: parked.mapValues { .init(value: $0.value, origin: .unknown) })
        #expect(!realFired)
    }

    @Test func `matches shared policy v2 frame vectors`() throws {
        let url = try #require(Bundle.module.url(forResource: "control_frames_v2", withExtension: "json", subdirectory: "Resources"))
        let vectors = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        #expect(vectors.count >= 10)
        for vector in vectors {
            let real = try #require(vector["real"] as? Bool)
            var frame: ControlFrame?
            if let raw = vector["frame"] as? [String: Any] {
                frame = try JSONDecoder().decode(ControlFrame.self, from: JSONSerialization.data(withJSONObject: raw))
            }
            let expected = vector["reason"] as? String
            #expect(ControlPolicy.checkFrame(frame, real: real) == expected, "\(vector)")
        }
    }

    @Test func `real frames need counter and sender facts`() {
        var frame = ControlFrame(bus: "MS", canID: "0x123", data: "01", repeatCount: 1, intervalMs: 50)
        #expect(ControlPolicy.checkFrame(frame) == nil)
        #expect(ControlPolicy.checkFrame(frame, real: true) == "ukjent om meldingen har teller eller sjekksum")
        frame.counterOrChecksum = false
        frame.otherSender = true
        #expect(ControlPolicy.checkFrame(frame, real: true) == "en annen modul sender samme ID")
        frame.otherSender = false
        #expect(ControlPolicy.checkFrame(frame, real: true) == nil)
    }

    @Test func `matches shared policy v2 vectors`() throws {
        let url = try #require(Bundle.module.url(forResource: "control_policy_v2", withExtension: "json", subdirectory: "Resources"))
        let vectors = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        #expect(vectors.count >= 10)
        for vector in vectors {
            let id = try #require(vector["control"] as? String)
            let targetName = try #require(vector["target"] as? String)
            let target = try #require(DiagnosticPolicy.Target(rawValue: targetName))
            let rawState = try #require(vector["state"] as? [String: [Any]])
            var state: [String: SignalReading] = [:]
            for (key, pair) in rawState {
                let value = try #require((pair[0] as? NSNumber)?.doubleValue)
                let originName = try #require(pair[1] as? String)
                state[key] = SignalReading(value: value, origin: try #require(ReadingOrigin(rawValue: originName)))
            }
            let confirmations = Set(try #require(vector["confirmations"] as? [String]))
            let confirmed = try #require(vector["confirmed"] as? Bool)
            let decision = ControlPolicy.evaluate(id, target: target, state: state, confirmed: confirmed,
                                                  confirmations: confirmations)
            #expect(decision.allowed == (vector["allowed"] as? Bool), "\(id) \(target)")
            #expect(decision.reason == (vector["reason"] as? String), "\(id) \(target)")
            #expect(decision.failed.count == (vector["failed"] as? Int), "\(id) \(target)")
            #expect(decision.failed == (vector["failed_reasons"] as? [String]), "\(id) \(target)")
        }
    }
}

@Suite struct SignalDecodeVectorTests {
    @Test func `decodes like the Python reference and the gateway`() throws {
        let url = try #require(Bundle.module.url(forResource: "signal_decode", withExtension: "json", subdirectory: "Resources"))
        let vectors = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        #expect(vectors.count >= 40)
        for vector in vectors {
            let layoutObject = try #require(vector["layout"])
            let layout = try JSONDecoder().decode(SignalLayout.self,
                                                  from: try JSONSerialization.data(withJSONObject: layoutObject))
            let hex = try #require(vector["data"] as? String)
            let data = try #require([UInt8](hex: hex))
            let want = (vector["value"] as? NSNumber)?.doubleValue
            let got = layout.decode(data)
            #expect((got == nil) == (want == nil), "\(vector)")
            if let got, let want { #expect(abs(got - want) < 1e-9, "\(vector)") }
        }
    }
}

@Suite struct SignalDiscoveryTests {
    @Test func `marked door is the top candidate`() throws {
        let sim = VehicleSimulator()
        var frames: [CANFrame] = []
        var markers: [Double] = []
        var t = 0.0
        func run(_ seconds: Double) {
            for _ in 0..<Int(seconds / 0.01) {
                t += 0.01
                sim.advance(by: 0.01)
                frames += sim.broadcastFrames(at: t)
            }
        }
        run(2)
        for _ in 0..<4 {
            sim.mutateState { $0.doors["door_rl", default: 0] ^= 1 }
            markers.append(t)
            run(3)
        }
        let best = try #require(SignalDiscovery.candidates(frames, markers: markers).first)
        #expect((best.canID, best.byte, best.bit) == (0x6A0, 0, 2))
        #expect(best.markerHits == 4)
    }

    @Test func `no markers gives no candidates`() {
        #expect(SignalDiscovery.candidates([CANFrame(id: 1, data: [0])], markers: []).isEmpty)
    }
}
