import Foundation

/// Finds CAN bits that react to something the owner does (press a switch, open a door).
/// Mirrors `lab/dcxlab/discover.py`.
///
/// The owner marks the moment of each action. For every (CAN ID, byte, bit) we count how many markers are
/// followed by a change within a short window, and how often the bit changes elsewhere. Bits that change at
/// (almost) every marker and rarely otherwise rank first. Every result is a hypothesis until a repeated
/// experiment confirms it.
public struct SignalCandidate: Sendable, Hashable, Identifiable {
    public var canID: UInt32
    public var byte: Int
    public var bit: Int
    public var markerHits: Int
    public var markers: Int
    public var backgroundChanges: Int
    public var score: Double
    public var before: Int
    public var after: Int

    public var id: String { "\(canID)-\(byte)-\(bit)" }

    public var location: String { String(format: "0x%03X byte %d bit %d", canID, byte, bit) }

    public var summary: String {
        "Endret ved \(markerHits)/\(markers) markører, \(backgroundChanges) andre endringer, \(before)→\(after)"
    }
}

public enum SignalDiscovery {
    struct Key: Hashable { var id: UInt32; var byte: Int; var bit: Int }
    struct Change { var time: Double; var old: Int; var new: Int }

    static func bitChanges(_ frames: [CANFrame]) -> [Key: [Change]] {
        var last: [UInt32: [UInt8]] = [:]
        var out: [Key: [Change]] = [:]
        for frame in frames.sorted(by: { $0.timestamp < $1.timestamp }) {
            defer { last[frame.id] = frame.data }
            guard let previous = last[frame.id] else { continue }
            for i in 0..<min(previous.count, frame.data.count) {
                var diff = previous[i] ^ frame.data[i]
                while diff != 0 {
                    let bit = diff.trailingZeroBitCount
                    out[Key(id: frame.id, byte: i, bit: bit), default: []].append(
                        Change(time: frame.timestamp, old: Int(previous[i] >> bit & 1), new: Int(frame.data[i] >> bit & 1)))
                    diff &= diff - 1
                }
            }
        }
        return out
    }

    /// First index whose time is >= `value` (or > `value` when `strict`).
    static func bound(_ times: [Double], _ value: Double, strict: Bool) -> Int {
        var lo = 0, hi = times.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if strict ? times[mid] <= value : times[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    public static func candidates(_ frames: [CANFrame], markers: [Double], window: Double = 1.0,
                                  maxBackgroundPerMinute: Double = 6, limit: Int = 20) -> [SignalCandidate] {
        guard !markers.isEmpty, let first = frames.first, let last = frames.last else { return [] }
        let sortedMarkers = markers.sorted()
        let minutes = max((last.timestamp - first.timestamp) / 60, 1.0 / 60)
        var out: [SignalCandidate] = []
        for (key, changes) in bitChanges(frames) {
            let times = changes.map(\.time)
            var hits = 0
            var near = IndexSet()
            for marker in sortedMarkers {
                let lo = bound(times, marker - 0.2, strict: false)
                let hi = bound(times, marker + window, strict: true)
                if hi > lo {
                    hits += 1
                    near.insert(integersIn: lo..<hi)
                }
            }
            guard hits > 0, let firstNear = near.first else { continue }
            let background = changes.count - near.count
            if Double(background) / minutes > maxBackgroundPerMinute { continue }  // counters, noise
            let score = Double(hits) / Double(sortedMarkers.count) / Double(1 + background)
            let change = changes[firstNear]
            out.append(SignalCandidate(canID: key.id, byte: key.byte, bit: key.bit, markerHits: hits,
                                       markers: sortedMarkers.count, backgroundChanges: background, score: score,
                                       before: change.old, after: change.new))
        }
        out.sort { ($0.score, $1.canID, $1.byte, $1.bit) > ($1.score, $0.canID, $0.byte, $0.bit) }
        return Array(out.prefix(limit))
    }
}
