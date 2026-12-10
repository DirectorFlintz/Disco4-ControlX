import Foundation

/// Synthetic Discovery 4 for development without hardware. Mirrors `lab/dcxlab/ecu_sim.py`.
///
/// ALL VALUES ARE SYNTHETIC. Addresses outside 0x7E0–0x7EF are lab-only (0x6A0–0x6AF) and make no
/// claim about the real vehicle.
public struct SimulatedVehicleState: Sendable {
    public var engineRunning = true
    public var t: Double = 0
    public var rpm: Double = 750
    public var speedKmh: Double = 0
    public var coolantC: Double = 20
    public var oilC: Double = 18
    public var intakeC: Double = 15
    public var ambientC: Double = 8
    public var batteryV: Double = 14.2
    public var mapKPa: Double = 101
    public var baroKPa: Double = 100
    public var mafGs: Double = 12
    public var railKPa: Double = 30_000
    public var loadPct: Double = 20
    public var egrPct: Double = 10
    public var fuelPct: Double = 62
    public var pedalPct: Double = 0
    public var fuelRateLh: Double = 1.4
    public var sootLoadPct: Double = 34
    public var rideHeightMm: [Double] = [0, 0, 0, 0]  // FL FR RL RR, relative to nominal
    public var gear = 0
    public var transOilC: Double = 15
    // Body state (synthetic). Selector: 0 P, 1 R, 2 N, 3 D. EPB: 0 released, 1 applied.
    public var selector = 0
    public var epb = 1
    public var ignition = 2
    public var doors: [String: Int] = Dictionary(uniqueKeysWithValues: Self.doorKeys.map { ($0, 0) })
    public var windows: [String: Double] = Dictionary(uniqueKeysWithValues: Self.windowKeys.map { ($0, 0) })
    public var windowTarget: Double?
    public var lights: [String: Int] = Dictionary(uniqueKeysWithValues: Self.lightKeys.map { ($0, 0) })
    public var easMode = 0  // 0 normal, 1 access, 2 off-road, 3 extended
    public var ffbh = 0
    private var rng = SplitMix64(seed: 4)

    public static let doorKeys = ["door_fl", "door_fr", "door_rl", "door_rr", "tailgate", "bonnet"]
    public static let windowKeys = ["window_fl", "window_fr", "window_rl", "window_rr"]
    public static let lightKeys = ["side_lights", "headlights_dipped", "headlights_main", "fog_front", "fog_rear",
                                   "indicator_left", "indicator_right", "interior_light"]
    static let easTargetMm: [Int: Double] = [0: 0, 1: -50, 2: 40, 3: 55]

    public init() {}

    public mutating func step(_ dt: Double) {
        guard dt > 0 else { return }
        t += dt
        guard engineRunning else {
            stepBody(dt)
            rpm = 0
            batteryV = max(11.8, batteryV - dt * 0.0005)
            return
        }
        let phase = t.truncatingRemainder(dividingBy: 120)
        let targetSpeed: Double = switch phase {
        case ..<20: 0
        case ..<45: (phase - 20) / 25 * 80
        case ..<95: 80 + 5 * sin(phase / 7)
        default: max(0, 80 - (phase - 95) / 25 * 80)
        }
        speedKmh += (targetSpeed - speedKmh) * min(1, dt * 0.8)
        pedalPct = max(0, min(100, (targetSpeed - speedKmh) * 6 + targetSpeed * 0.25))
        gear = speedKmh < 3 ? 0 : min(8, 1 + Int(speedKmh / 14))
        let parked = phase < 15  // synthetic: parked with EPB for the first 15 s of every cycle
        (selector, epb) = parked ? (0, 1) : (3, 0)
        lights["headlights_dipped"] = parked ? 0 : 1
        stepBody(dt)
        let ratios = [0, 4.7, 3.1, 2.1, 1.67, 1.29, 1.0, 0.84, 0.67]
        let targetRPM = gear == 0 ? 750 : max(750, speedKmh * ratios[gear] * 23)
        rpm += (targetRPM - rpm) * min(1, dt * 3) + rng.uniform(-6, 6)
        loadPct = max(8, min(100, 15 + pedalPct * 0.7))
        mapKPa = baroKPa + loadPct * 1.3
        mafGs = 8 + rpm / 60 * loadPct / 25
        railKPa = 25_000 + loadPct * 1_200
        fuelRateLh = 0.9 + loadPct * rpm / 25_000
        egrPct = max(0, 35 - loadPct * 0.4)
        coolantC += (89 - coolantC) * dt * 0.004
        oilC += (95 - oilC) * dt * 0.003
        transOilC += (80 - transOilC) * dt * 0.002
        batteryV = 14.1 + rng.uniform(-0.05, 0.05)
        fuelPct = max(0, fuelPct - fuelRateLh * dt / 3600 / 82 * 100)
        sootLoadPct = min(100, sootLoadPct + dt * 0.0005)
    }
}

extension SimulatedVehicleState {
    /// The simulated air suspension leaves raised modes by itself above its speed limits, like the real car.
    mutating func stepBody(_ dt: Double) {
        // Off-road above 50 km/h and access above 10 km/h are documented for the D4
        // (docs/research/03 section 3.4). The extended-mode limit is a simplification.
        if easMode == 2 && speedKmh > 50 || easMode == 3 && speedKmh > 30 || easMode == 1 && speedKmh > 10 {
            easMode = 0
        }
        let target = Self.easTargetMm[easMode] ?? 0
        let step = 25 * dt
        rideHeightMm = rideHeightMm.map { $0 + max(-step, min(step, target - $0)) }
        if let windowTarget {
            var done = true
            for key in Self.windowKeys {
                let w = windows[key] ?? 0
                let next = w + max(-20 * dt, min(20 * dt, windowTarget - w))
                windows[key] = next
                done = done && abs(next - windowTarget) < 0.5
            }
            if done { self.windowTarget = nil }
        }
    }

    public var easMoving: Int {
        let target = Self.easTargetMm[easMode] ?? 0
        return rideHeightMm.contains { abs($0 - target) > 1 } ? 1 : 0
    }

    /// Values for every simulator-profile signal in `data/signal_catalog.json`.
    public func signalValues() -> [String: Double] {
        var v: [String: Double] = [
            "gear_position": Double(selector), "epb_state": Double(epb), "ignition_state": Double(ignition),
            "eas_height_mode": Double(easMode), "eas_moving": Double(easMoving), "ambient_temp": ambientC,
            "ffbh_state": Double(ffbh), "vehicle_speed": speedKmh, "engine_rpm": rpm, "battery_voltage": batteryV,
            "coolant_temp": coolantC,
        ]
        doors.forEach { v[$0.key] = Double($0.value) }
        windows.forEach { v[$0.key] = $0.value.rounded(.toNearestOrEven) }
        lights.forEach { v[$0.key] = Double($0.value) }
        for (i, corner) in ["fl", "fr", "rl", "rr"].enumerated() { v["eas_height_\(corner)"] = rideHeightMm[i].rounded(.toNearestOrEven) }
        return v
    }

    /// Simulated car reacting to a switch request, with its own interlocks (speed limits).
    /// Mirrors `apply_switch` in `lab/dcxlab/ecu_sim.py`.
    public mutating func applySwitch(id: UInt32, command: UInt8) {
        switch (id, command) {
        case (0x6F0, 1) where speedKmh < 40:
            easMode = [1: 0, 0: 2, 2: 3][easMode] ?? easMode
        case (0x6F0, 2):
            easMode = [3: 2, 2: 0, 0: speedKmh < 8 ? 1 : 0][easMode] ?? easMode
        case (0x6F0, 3) where speedKmh < 8:
            easMode = 1
        case (0x6F1, 1), (0x6F1, 2):
            windowTarget = command == 1 ? 100 : 0
        case (0x6F2, 1):
            lights["interior_light", default: 0] ^= 1
        case (0x6F3, 1):
            ffbh = 2
        case (0x6F3, 2):
            ffbh = 0
        default:
            break
        }
    }
}

/// Deterministic PRNG so simulations are reproducible.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uniform(_ lo: Double, _ hi: Double) -> Double { Double.random(in: lo...hi, using: &self) }
}

public struct SimulatedModule: Sendable, Identifiable {
    public enum DIDValue: Sendable {
        case fixed([UInt8])
        case live(@Sendable (SimulatedVehicleState) -> [UInt8])
    }

    public var id: String { name }
    public var name: String
    public var requestID: UInt32
    public var responseID: UInt32
    public var answersOBD: Bool
    public var obdPIDs: Set<UInt8>
    public var dids: [UInt16: DIDValue]
    public var dtcs: [UDS.DTC]
}

public final class VehicleSimulator {
    public static let vin = "DCXSIMULATOR00001"
    public private(set) var state = SimulatedVehicleState()
    public var modules: [SimulatedModule]
    private let catalog = PIDCatalog.standard
    private var broadcastNext: [UInt32: Double] = [:]
    private var counters: [UInt32: UInt8] = [:]
    public static let broadcastSchedule: [(id: UInt32, period: Double)] = [
        (0x0A0, 0.010), (0x0B4, 0.020), (0x1C2, 0.100), (0x3E8, 1.0),
        (0x6A0, 0.100), (0x6B0, 0.200), (0x6C0, 0.100), (0x6D0, 0.100), (0x6E0, 1.0),
    ]
    /// Body frames encoded straight from the signal catalog's simulator layouts (lengths in bytes).
    static let catalogFrames: [UInt32: Int] = [0x6A0: 4, 0x6B0: 4, 0x6C0: 2, 0x6D0: 6, 0x6E0: 2]
    /// Synthetic switch-request IDs the simulated car obeys (control_catalog.json `simulator_frame`).
    public static let switchIDs: Set<UInt32> = [0x6F0, 0x6F1, 0x6F2, 0x6F3]
    private let signalCatalog = SignalCatalog.bundled

    public init(withFaults: Bool = true) {
        let ascii: (String, Int?) -> [UInt8] = { text, width in
            var b = Array(text.utf8)
            if let width { b = Array((b + [UInt8](repeating: 0x20, count: max(0, width - b.count))).prefix(width)) }
            return b
        }
        let vin = Array(Self.vin.utf8)
        var ecm = SimulatedModule(
            name: "ECM", requestID: 0x7E0, responseID: 0x7E8, answersOBD: true,
            obdPIDs: [0x01, 0x04, 0x05, 0x0B, 0x0C, 0x0D, 0x0F, 0x10, 0x1C, 0x1F, 0x21, 0x23, 0x2C, 0x2F, 0x30, 0x31,
                      0x33, 0x42, 0x46, 0x49, 0x4D, 0x4E, 0x5C, 0x5E],
            dids: [0xF190: .fixed(vin), 0xF188: .fixed(ascii("SIM-ECM-SW-0001", 15)), 0xF18C: .fixed(ascii("SN000000001", 11)),
                   0xDD01: .live { s in UInt16(s.sootLoadPct * 10).bigEndianBytes },
                   0xDD02: .live { s in UInt16(s.batteryV * 1000).bigEndianBytes }],
            dtcs: [])
        var tcm = SimulatedModule(
            name: "TCM", requestID: 0x7E1, responseID: 0x7E9, answersOBD: true, obdPIDs: [0x01, 0x0D, 0x1C],
            dids: [0xF190: .fixed(vin), 0xF188: .fixed(ascii("SIM-TCM-SW-0001", 15)),
                   0xDD10: .live { s in [UInt8(s.gear)] },
                   0xDD11: .live { s in [UInt8(clamping: Int(s.transOilC + 40))] }],
            dtcs: [])
        let abs = SimulatedModule(name: "ABS", requestID: 0x6A0, responseID: 0x6A8, answersOBD: false, obdPIDs: [],
                                  dids: [0xF188: .fixed(ascii("SIM-ABS-SW-0001", 15))], dtcs: [])
        var susp = SimulatedModule(name: "RAS", requestID: 0x6A1, responseID: 0x6A9, answersOBD: false, obdPIDs: [],
                                   dids: [0xF188: .fixed(ascii("SIM-SUSP-SW-001", 15))], dtcs: [])
        for corner in 0..<4 {
            susp.dids[0xDD20 + UInt16(corner)] = .live { s in UInt16(Int(s.rideHeightMm[corner]) + 32768).bigEndianBytes }
        }
        var bcm = SimulatedModule(name: "BCM", requestID: 0x6A2, responseID: 0x6AA, answersOBD: false, obdPIDs: [],
                                  dids: [0xF188: .fixed(ascii("SIM-BCM-SW-0001", 15))], dtcs: [])
        let ipc = SimulatedModule(name: "IPC", requestID: 0x6A3, responseID: 0x6AB, answersOBD: false, obdPIDs: [],
                                  dids: [0xF188: .fixed(ascii("SIM-IPC-SW-0001", 15))], dtcs: [])
        if withFaults {
            ecm.dtcs = [UDS.DTC(code: "P2002", failureType: 0x00, status: 0x2C), UDS.DTC(code: "P0087", failureType: 0x16, status: 0x09)]
            susp.dtcs = [UDS.DTC(code: "C1A20", failureType: 0x64, status: 0x08)]
            bcm.dtcs = [UDS.DTC(code: "U0100", failureType: 0x87, status: 0x28)]
        }
        tcm.dtcs = []
        modules = [ecm, tcm, abs, susp, bcm, ipc]
    }

    public func advance(by dt: Double) { state.step(dt) }

    /// A frame put on the simulated bus. Only the synthetic switch requests have an effect.
    public func receive(_ frame: CANFrame) {
        guard Self.switchIDs.contains(frame.id), let command = frame.data.first else { return }
        state.applySwitch(id: frame.id, command: command)
    }

    /// Test and UI hook: change body state directly (open a door, switch a light).
    public func mutateState(_ change: (inout SimulatedVehicleState) -> Void) { change(&state) }

    public func setEngineRunning(_ running: Bool) { state.engineRunning = running }

    /// Answers a diagnostic request. Functional OBD requests can yield several responses.
    public func handle(txID: UInt32, request: [UInt8]) -> [(rxID: UInt32, response: [UInt8])] {
        guard let sid = request.first else { return [] }
        if txID == OBD.functionalRequestID {
            guard DiagnosticPolicy.obdReadModes.contains(sid) || sid == 0x04 else { return [] }
            return modules.indices.filter { modules[$0].answersOBD }.compactMap { index in
                handleOBD(moduleIndex: index, request).map { (modules[index].responseID, $0) }
            }
        }
        guard let index = modules.firstIndex(where: { $0.requestID == txID }) else { return [] }
        var response: [UInt8]?
        switch sid {
        case 0x01, 0x02, 0x03, 0x04, 0x07, 0x09, 0x0A:
            response = modules[index].answersOBD ? handleOBD(moduleIndex: index, request) : [0x7F, sid, 0x11]
        case 0x22: response = readDID(index, request)
        case 0x19: response = readDTCInformation(index, request)
        case 0x3E: response = request.count >= 2 && request[1] & 0x80 != 0 ? nil : [0x7E, 0x00]
        case 0x10:
            response = request.count >= 2 && [0x01, 0x03].contains(request[1] & 0x7F)
                ? [0x50, request[1] & 0x7F, 0x00, 0x32, 0x01, 0xF4] : [0x7F, 0x10, 0x12]
        case 0x14:
            modules[index].dtcs.removeAll()
            response = [0x54]
        default: response = [0x7F, sid, 0x11]
        }
        return response.map { [(modules[index].responseID, $0)] } ?? []
    }

    private func handleOBD(moduleIndex index: Int, _ request: [UInt8]) -> [UInt8]? {
        let module = modules[index]
        switch request[0] {
        case 0x01:
            guard request.count >= 2 else { return [0x7F, 0x01, 0x13] }
            let pid = request[1]
            return obdPID(module, pid).map { [0x41, pid] + $0 }
        case 0x03, 0x07, 0x0A:
            let mask: UInt8 = [0x03: 0x08, 0x07: 0x04, 0x0A: 0x80][request[0]]!
            let codes = module.dtcs.filter { $0.status & mask != 0 && $0.code.hasPrefix("P") }
            return [request[0] + 0x40, UInt8(codes.count)] + codes.flatMap { OBD.encodeDTC($0.code) ?? [] }
        case 0x09 where request.count >= 2 && request[1] == 0x02:
            return [0x49, 0x02, 0x01] + Array(Self.vin.utf8)
        case 0x04:
            modules[index].dtcs.removeAll()
            return [0x44]
        default:
            return [0x7F, request[0], 0x12]
        }
    }

    private func obdPID(_ module: SimulatedModule, _ pid: UInt8) -> [UInt8]? {
        if [0x00, 0x20, 0x40, 0x60].contains(pid) {
            var bits: UInt32 = 0
            for p in module.obdPIDs.union([0x20, 0x40, 0x60]) where p > pid && Int(p) <= Int(pid) + 32 {
                bits |= 1 << (32 - UInt32(p - pid))
            }
            return bits == 0 ? nil : bits.bigEndianBytes
        }
        guard module.obdPIDs.contains(pid) else { return nil }
        switch pid {
        case 0x01:
            let confirmed = module.dtcs.filter(\.isConfirmed).count
            let mil = module.dtcs.contains(where: \.warningLamp)
            return [(mil ? 0x80 : 0) | UInt8(min(confirmed, 0x7F)), 0x08, 0, 0]
        case 0x1C: return [6]
        default:
            guard let def = catalog[pid], let value = pidValue(pid) else { return nil }
            return def.encode(value)
        }
    }

    public func pidValue(_ pid: UInt8) -> Double? {
        let s = state
        return switch pid {
        case 0x04: s.loadPct
        case 0x05: s.coolantC
        case 0x0B: s.mapKPa
        case 0x0C: s.rpm
        case 0x0D: s.speedKmh
        case 0x0F: s.intakeC
        case 0x10: s.mafGs
        case 0x1F: s.t
        case 0x21: 0
        case 0x23: s.railKPa
        case 0x2C: s.egrPct
        case 0x2F: s.fuelPct
        case 0x30: 12
        case 0x31: 1840
        case 0x33: s.baroKPa
        case 0x42: s.batteryV
        case 0x46: s.ambientC
        case 0x49: s.pedalPct
        case 0x4D: 0
        case 0x4E: 3600
        case 0x5C: s.oilC
        case 0x5E: s.fuelRateLh
        default: nil
        }
    }

    private func readDID(_ index: Int, _ request: [UInt8]) -> [UInt8] {
        guard request.count >= 3, (request.count - 1).isMultiple(of: 2) else { return [0x7F, 0x22, 0x13] }
        var out: [UInt8] = [0x62]
        for i in stride(from: 1, to: request.count, by: 2) {
            let did = request.readBE(UInt16.self, at: i)
            guard let value = modules[index].dids[did] else { return [0x7F, 0x22, 0x31] }
            out += did.bigEndianBytes
            switch value {
            case .fixed(let bytes): out += bytes
            case .live(let fn): out += fn(state)
            }
        }
        return out
    }

    private func readDTCInformation(_ index: Int, _ request: [UInt8]) -> [UInt8] {
        guard request.count >= 2 else { return [0x7F, 0x19, 0x13] }
        let dtcs = modules[index].dtcs
        switch request[1] {
        case 0x02:
            guard request.count >= 3 else { return [0x7F, 0x19, 0x13] }
            let mask = request[2]
            return [0x59, 0x02, 0xFF] + dtcs.filter { $0.status & mask != 0 }.flatMap { (OBD.encodeDTC($0.code) ?? [0, 0]) + [$0.failureType, $0.status] }
        case 0x01:
            guard request.count >= 3 else { return [0x7F, 0x19, 0x13] }
            let n = UInt16(dtcs.filter { $0.status & request[2] != 0 }.count)
            return [0x59, 0x01, 0xFF, 0x01] + n.bigEndianBytes
        case 0x0A:
            return [0x59, 0x0A, 0xFF] + dtcs.flatMap { (OBD.encodeDTC($0.code) ?? [0, 0]) + [$0.failureType, $0.status] }
        default:
            return [0x7F, 0x19, 0x12]
        }
    }

    /// Synthetic broadcast frames due in (now - dt, now]. Encodings documented in ecu_sim.py.
    public func broadcastFrames(at now: Double) -> [CANFrame] {
        var out: [CANFrame] = []
        for (id, period) in Self.broadcastSchedule where now + 1e-9 >= broadcastNext[id, default: 0] {
            broadcastNext[id] = now + period
            out.append(CANFrame(id: id, data: broadcastPayload(id), timestamp: now))
        }
        return out
    }

    private func broadcastPayload(_ id: UInt32) -> [UInt8] {
        if let length = Self.catalogFrames[id] {
            let values = state.signalValues()
            var data = [UInt8](repeating: 0, count: length)
            for signal in signalCatalog.signals {
                guard let layout = signal.simulator, layout.canID == id, let value = values[signal.id] else { continue }
                layout.encode(value, into: &data)
            }
            return data
        }
        let s = state
        let c = (counters[id].map { $0 &+ 1 } ?? 0) & 0x0F
        counters[id] = c
        var body: [UInt8]
        switch id {
        case 0x0A0:
            let raw = UInt16(clamping: Int(s.rpm * 4))
            body = raw.bigEndianBytes + [UInt8(clamping: Int(s.pedalPct * 2.55)), 0, 0, 0, 0, c]
        case 0x0B4:
            let raw = UInt16(clamping: Int(s.speedKmh * 100))
            body = raw.bigEndianBytes + [UInt8(s.gear), 0, 0, 0, 0, c]
        case 0x1C2:
            body = [UInt8(clamping: Int(s.coolantC + 40)), UInt8(clamping: Int(s.oilC + 40)), 0, 0]
        default:
            body = UInt16(clamping: Int(s.batteryV * 1000)).bigEndianBytes
        }
        if id == 0x0A0 || id == 0x0B4 {
            let x = body.prefix(7).reduce(0, ^)
            body[7] = ((x & 0x0F) << 4) | (body[7] & 0x0F)
        }
        return body
    }
}

extension FixedWidthInteger {
    var bigEndianBytes: [UInt8] {
        (0..<MemoryLayout<Self>.size).reversed().map { UInt8(truncatingIfNeeded: self >> (8 * $0)) }
    }
}
