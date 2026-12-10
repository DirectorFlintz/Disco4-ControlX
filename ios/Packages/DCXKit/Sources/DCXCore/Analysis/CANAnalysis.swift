import Foundation

/// Passive CAN log analysis. Swift port of lab/dcxlab/analysis.py.
///
/// Everything this produces about unknown traffic is a hypothesis. It must be confirmed by a
/// repeatable experiment before the app may present it as a verified signal.
public enum CANAnalysis {
    public struct IDStatistics: Sendable, Identifiable, Hashable {
        public var id: UInt32
        public var count: Int
        public var periodMs: Double?
        public var jitterMs: Double?
        public var dlcs: [Int]
        public var lastData: [UInt8]
    }

    public static func idStatistics(_ frames: [CANFrame]) -> [IDStatistics] {
        Dictionary(grouping: frames, by: \.id).map { id, group in
            let times = group.map(\.timestamp)
            let gaps = zip(times, times.dropFirst()).map { ($1 - $0) * 1000 }
            let period = gaps.isEmpty ? nil : gaps.reduce(0, +) / Double(gaps.count)
            let jitter = period.map { p in (gaps.map { ($0 - p) * ($0 - p) }.reduce(0, +) / Double(gaps.count)).squareRoot() }
            return IDStatistics(id: id, count: group.count, periodMs: period, jitterMs: jitter,
                                dlcs: Set(group.map(\.dlc)).sorted(), lastData: group.last?.data ?? [])
        }.sorted { $0.id < $1.id }
    }

    /// Approximate bus load with 11-bit frames and ~20 % bit stuffing.
    public static func busLoadPercent(_ frames: [CANFrame], bitrate: Double = 500_000) -> Double {
        guard let first = frames.first, let last = frames.last, last.timestamp > first.timestamp else { return 0 }
        let bits = frames.reduce(0.0) { $0 + Double(47 + 8 * $1.dlc) * 1.2 }
        return 100 * bits / (bitrate * (last.timestamp - first.timestamp))
    }

    public struct Hypothesis: Sendable, Hashable {
        public var canID: UInt32
        public var kind: String
        public var location: String
        public var confidence: Double
        public var detail: String
        public let verification = Verification.hypothesis
    }

    public static func detectCounters(_ frames: [CANFrame], id: UInt32, minFrames: Int = 20) -> [Hypothesis] {
        let group = frames.filter { $0.id == id }
        guard group.count >= minFrames, let width = group.map(\.dlc).min() else { return [] }
        var out: [Hypothesis] = []
        for i in 0..<width {
            for (name, mask, shift, mod) in [("byte", 0xFF, 0, 256), ("lo-nibble", 0x0F, 0, 16), ("hi-nibble", 0xF0, 4, 16)] {
                let values = group.map { (Int($0.data[i]) & mask) >> shift }
                guard Set(values).count >= min(mod, 4) else { continue }
                let hits = zip(values, values.dropFirst()).filter { ($0 + 1) % mod == $1 }.count
                let ratio = Double(hits) / Double(values.count - 1)
                if ratio > 0.95 {
                    out.append(Hypothesis(canID: id, kind: "rolling_counter", location: "byte \(i) \(name)",
                                          confidence: ratio, detail: "øker med 1 mod \(mod) i \(Int(ratio * 100)) % av rammene"))
                }
            }
        }
        return out
    }

    public static func detectXORChecksum(_ frames: [CANFrame], id: UInt32) -> [Hypothesis] {
        let group = frames.filter { $0.id == id && $0.dlc >= 2 }
        guard group.count >= 10, let width = group.first?.dlc else { return [] }
        var out: [Hypothesis] = []
        for position in 0..<width {
            for name in ["byte", "hi-nibble", "lo-nibble"] {
                let ok = group.filter { frame in
                    guard frame.dlc == width else { return false }
                    let x = frame.data.enumerated().filter { $0.offset != position }.reduce(UInt8(0)) { $0 ^ $1.element }
                    let b = frame.data[position]
                    return switch name {
                    case "byte": b == x
                    case "hi-nibble": b >> 4 == x & 0x0F
                    default: b & 0x0F == x & 0x0F
                    }
                }.count
                let ratio = Double(ok) / Double(group.count)
                if ratio > 0.98 {
                    out.append(Hypothesis(canID: id, kind: "xor_checksum", location: "byte \(position) \(name)",
                                          confidence: ratio, detail: "lik XOR av de andre bytene"))
                }
            }
        }
        return out
    }

    public struct SignalCandidate: Sendable, Hashable {
        public var canID: UInt32
        public var startByte: Int
        public var length: Int
        public var bigEndian: Bool
        public var correlation: Double
        public var scale: Double
        public var offset: Double
        public let verification = Verification.hypothesis
    }

    /// Byte fields of `id` that track a reference series, e.g. OBD PID 0x0C (rpm) logged in parallel.
    public static func correlate(_ frames: [CANFrame], id: UInt32, reference: [(time: Double, value: Double)],
                                 top: Int = 5) -> [SignalCandidate] {
        let pairs = frames.filter { $0.id == id }.compactMap { frame in
            interpolate(reference, at: frame.timestamp).map { (frame, $0) }
        }
        guard pairs.count >= 10, let width = pairs.map(\.0.dlc).min() else { return [] }
        let ys = pairs.map(\.1)
        var candidates: [SignalCandidate] = []
        for i in 0..<width {
            var fields: [(Int, Bool, ([UInt8]) -> Double)] = [(1, true, { Double($0[i]) })]
            if i + 1 < width {
                fields.append((2, true, { Double(UInt16($0[i]) << 8 | UInt16($0[i + 1])) }))
                fields.append((2, false, { Double(UInt16($0[i]) | UInt16($0[i + 1]) << 8) }))
            }
            for (length, bigEndian, get) in fields {
                let xs = pairs.map { get($0.0.data) }
                let r = pearson(xs, ys)
                if abs(r) > 0.5 {
                    let (scale, offset) = linearFit(xs, ys)
                    candidates.append(SignalCandidate(canID: id, startByte: i, length: length, bigEndian: bigEndian,
                                                      correlation: r, scale: scale, offset: offset))
                }
            }
        }
        return Array(candidates.sorted { (abs($0.correlation), -$0.length) > (abs($1.correlation), -$1.length) }.prefix(top))
    }

    static func interpolate(_ reference: [(time: Double, value: Double)], at t: Double) -> Double? {
        guard let i = reference.firstIndex(where: { $0.time >= t }), i > 0 else { return nil }
        let (a, b) = (reference[i - 1], reference[i])
        return b.time == a.time ? a.value : a.value + (b.value - a.value) * (t - a.time) / (b.time - a.time)
    }

    static func pearson(_ xs: [Double], _ ys: [Double]) -> Double {
        let n = Double(xs.count)
        guard n >= 3 else { return 0 }
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        let sxx = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        let syy = ys.reduce(0) { $0 + ($1 - my) * ($1 - my) }
        guard sxx > 0, syy > 0 else { return 0 }
        return zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / (sxx * syy).squareRoot()
    }

    static func linearFit(_ xs: [Double], _ ys: [Double]) -> (Double, Double) {
        let n = Double(xs.count)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        let sxx = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        guard sxx > 0 else { return (0, my) }
        let slope = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / sxx
        return (slope, my - slope * mx)
    }
}
