import Foundation

/// ISO 15765-2 for classic CAN (8-byte frames).
public enum ISOTP {
    public static let padByte: UInt8 = 0xAA
    public static let maxPayload = 4095

    public enum PCI: UInt8, Sendable { case single = 0, first = 1, consecutive = 2, flowControl = 3 }

    public struct Error: Swift.Error, Equatable, Sendable {
        public let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    public static func pci(of frame: [UInt8]) throws(Error) -> PCI {
        guard let first = frame.first else { throw Error("empty frame") }
        guard let pci = PCI(rawValue: first >> 4) else { throw Error("invalid PCI nibble") }
        return pci
    }

    static func pad(_ data: [UInt8], _ pad: UInt8?) -> [UInt8] {
        guard let pad else { return data }
        return data + [UInt8](repeating: pad, count: 8 - data.count)
    }

    public static func segment(_ payload: [UInt8], pad: UInt8? = padByte) throws(Error) -> [[UInt8]] {
        let n = payload.count
        guard n > 0 else { throw Error("empty payload") }
        guard n <= maxPayload else { throw Error("payload exceeds 4095 bytes") }
        if n <= 7 { return [Self.pad([UInt8(n)] + payload, pad)] }
        var frames: [[UInt8]] = [[0x10 | UInt8(n >> 8), UInt8(n & 0xFF)] + payload[0..<6]]
        var sn: UInt8 = 1
        var i = 6
        while i < n {
            frames.append(Self.pad([0x20 | sn] + payload[i..<min(i + 7, n)], pad))
            sn = (sn + 1) & 0x0F
            i += 7
        }
        return frames
    }

    public static func flowControl(blockSize: UInt8 = 0, stMin: UInt8 = 0, status: UInt8 = 0, pad: UInt8? = padByte) -> [UInt8] {
        Self.pad([0x30 | (status & 0x0F), blockSize, stMin], pad)
    }

    public enum FeedResult: Equatable, Sendable {
        case complete([UInt8])
        case needsFlowControl
        case waiting
    }

    public struct Reassembler: Sendable {
        private var expected = 0
        private var buffer: [UInt8] = []
        private var nextSN: UInt8 = 1
        private var active = false

        public init() {}

        public mutating func reset() { self = Reassembler() }

        public mutating func feed(_ frame: [UInt8]) throws(Error) -> FeedResult {
            switch try ISOTP.pci(of: frame) {
            case .single:
                let n = Int(frame[0] & 0x0F)
                guard n > 0, n <= 7, n <= frame.count - 1 else { reset(); throw Error("bad single frame length") }
                reset()
                return .complete(Array(frame[1...n]))
            case .first:
                guard frame.count == 8 else { throw Error("first frame must be 8 bytes") }
                let n = (Int(frame[0] & 0x0F) << 8) | Int(frame[1])
                guard n >= 8 else { reset(); throw Error("first frame length < 8") }
                reset()
                expected = n
                buffer = Array(frame[2..<8])
                active = true
                return .needsFlowControl
            case .consecutive:
                guard active else { throw Error("unexpected consecutive frame") }
                let sn = frame[0] & 0x0F
                guard sn == nextSN else { reset(); throw Error("sequence error") }
                nextSN = (nextSN + 1) & 0x0F
                let take = min(7, expected - buffer.count, frame.count - 1)
                buffer += frame[1..<(1 + take)]
                if buffer.count >= expected {
                    let out = Array(buffer.prefix(expected))
                    reset()
                    return .complete(out)
                }
                return .waiting
            case .flowControl:
                return .waiting
            }
        }
    }
}
