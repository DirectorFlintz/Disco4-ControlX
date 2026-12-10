import Foundation

/// DCX Link Protocol v1 (spec/dcx-link-v1.md). Byte-identical to `lab/dcxlab/link.py`.
public enum DCXLink {
    public static let magic: UInt8 = 0xDC
    public static let version: UInt8 = 1
    public static let headerLength = 14
    public static let overhead = 16
    public static let maxMessageLength = 16 * 1024
    public static let maxFragments = 255

    public static let serviceUUID = "9887E060-8F48-4228-95C5-E74684DE011B"
    public static let rxCharacteristicUUID = "8FB3CFBC-F1BB-4EA0-96D5-ECCE5B867D2C"  // phone -> gateway
    public static let txCharacteristicUUID = "8B5E6020-DA7A-4A5E-8C06-55F51B66CA91"  // gateway -> phone

    /// ATT MTU minus 3-byte ATT header minus protocol overhead.
    public static func maxPayload(forATTMTU mtu: Int) -> Int { max(1, mtu - 3 - overhead) }
    /// For a known maximum write length (CBPeripheral.maximumWriteValueLength).
    public static func maxPayload(forWriteLength length: Int) -> Int { max(1, length - overhead) }
}

public enum CRC16 {
    /// CRC-16/CCITT-FALSE: poly 0x1021, init 0xFFFF, no reflection. Check("123456789") = 0x29B1.
    public static func ccittFalse<C: Collection>(_ bytes: C, seed: UInt16 = 0xFFFF) -> UInt16 where C.Element == UInt8 {
        var crc = seed
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }
}

public enum LinkErrorCode: UInt16, Sendable {
    case badFrame = 0x0001
    case unsupportedType = 0x0002
    case notAuthenticated = 0x0003
    case authFailed = 0x0004
    case reassemblyOverflow = 0x0005
    case busy = 0x0006
    case invalidPayload = 0x0007
}

public struct LinkError: Error, Equatable, Sendable, CustomStringConvertible {
    public let code: LinkErrorCode
    public let message: String
    public init(_ code: LinkErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }
    public var description: String { "\(code): \(message)" }
}

public enum MessageType: UInt8, Sendable, CaseIterable {
    case hello = 0x01, helloAck = 0x02, auth = 0x03, authResult = 0x04
    case modeSet = 0x10, modeState = 0x11
    case canFrames = 0x20, filterSet = 0x21
    case diagRequest = 0x30, diagResponse = 0x31
    case status = 0x40
    case logSyncRequest = 0x50, logChunk = 0x51, logSyncDone = 0x52
    case controlRequest = 0x60, controlResult = 0x61
    case ack = 0x7E, error = 0x7F
}

public struct FrameFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let fragment = FrameFlags(rawValue: 0x01)
    public static let last = FrameFlags(rawValue: 0x02)
    public static let ackRequested = FrameFlags(rawValue: 0x04)
    public static let mac = FrameFlags(rawValue: 0x08)
}

/// One on-air frame.
public struct LinkFrame: Equatable, Sendable {
    public var type: UInt8
    public var flags: FrameFlags
    public var seq: UInt16
    public var timestampMs: UInt32
    public var fragIndex: UInt8
    public var fragCount: UInt8
    public var payload: [UInt8]

    public init(type: UInt8, seq: UInt16, timestampMs: UInt32, payload: [UInt8] = [],
                flags: FrameFlags = [], fragIndex: UInt8 = 0, fragCount: UInt8 = 1) {
        self.type = type
        self.flags = flags
        self.seq = seq
        self.timestampMs = timestampMs
        self.fragIndex = fragIndex
        self.fragCount = fragCount
        self.payload = payload
    }

    public func encoded() -> [UInt8] {
        precondition(payload.count <= Int(UInt16.max), "payload exceeds one frame")
        var out: [UInt8] = []
        out.reserveCapacity(DCXLink.overhead + payload.count)
        out.append(DCXLink.magic)
        out.append(DCXLink.version)
        out.append(type)
        out.append(flags.rawValue)
        out.appendLE(seq)
        out.appendLE(timestampMs)
        out.append(fragIndex)
        out.append(fragCount)
        out.appendLE(UInt16(payload.count))
        out.append(contentsOf: payload)
        out.appendLE(CRC16.ccittFalse(out))
        return out
    }

    public init(decoding raw: [UInt8]) throws(LinkError) {
        guard raw.count >= DCXLink.overhead else { throw LinkError(.badFrame, "frame shorter than header") }
        guard raw[0] == DCXLink.magic else { throw LinkError(.badFrame, "bad magic") }
        guard raw[1] == DCXLink.version else { throw LinkError(.badFrame, "unsupported version \(raw[1])") }
        let payloadLength = Int(raw.readLE(UInt16.self, at: 12))
        guard raw.count == DCXLink.overhead + payloadLength else { throw LinkError(.badFrame, "length mismatch") }
        let crcOffset = DCXLink.headerLength + payloadLength
        guard raw.readLE(UInt16.self, at: crcOffset) == CRC16.ccittFalse(raw[0..<crcOffset]) else {
            throw LinkError(.badFrame, "crc mismatch")
        }
        let fragIndex = raw[10], fragCount = raw[11]
        guard fragCount > 0, fragIndex < fragCount else { throw LinkError(.badFrame, "bad fragment indices") }
        self.init(type: raw[2], seq: raw.readLE(UInt16.self, at: 4), timestampMs: raw.readLE(UInt32.self, at: 6),
                  payload: Array(raw[DCXLink.headerLength..<crcOffset]), flags: FrameFlags(rawValue: raw[3]),
                  fragIndex: fragIndex, fragCount: fragCount)
    }
}

/// A complete (reassembled) message.
public struct LinkMessage: Equatable, Sendable {
    public var type: UInt8
    public var seq: UInt16
    public var timestampMs: UInt32
    public var flags: FrameFlags
    public var payload: [UInt8]

    public var messageType: MessageType? { MessageType(rawValue: type) }
}

public enum Fragmenter {
    public static func fragment(type: UInt8, seq: UInt16, timestampMs: UInt32, payload: [UInt8],
                                maxPayload: Int, extraFlags: FrameFlags = []) throws(LinkError) -> [[UInt8]] {
        guard payload.count <= DCXLink.maxMessageLength else { throw LinkError(.invalidPayload, "message too large") }
        precondition(maxPayload >= 1, "maxPayload must be >= 1")
        let chunks: [ArraySlice<UInt8>] = payload.isEmpty
            ? [[]]
            : stride(from: 0, to: payload.count, by: maxPayload).map { payload[$0..<min($0 + maxPayload, payload.count)] }
        guard chunks.count <= DCXLink.maxFragments else { throw LinkError(.invalidPayload, "too many fragments") }
        let count = UInt8(chunks.count)
        return chunks.enumerated().map { index, chunk in
            var flags = extraFlags
            if count > 1 {
                flags.insert(.fragment)
                if index == chunks.count - 1 { flags.insert(.last) }
            }
            return LinkFrame(type: type, seq: seq, timestampMs: timestampMs, payload: Array(chunk), flags: flags,
                             fragIndex: UInt8(index), fragCount: count).encoded()
        }
    }
}

/// Collects fragments into messages. One in-flight message per sender.
public struct Reassembler: Sendable {
    public let maxLength: Int
    private var parts: [UInt8] = []
    private var key: (type: UInt8, seq: UInt16, count: UInt8)?
    private var nextIndex: UInt8 = 0

    public init(maxLength: Int = DCXLink.maxMessageLength) { self.maxLength = maxLength }

    public mutating func reset() {
        parts = []
        key = nil
        nextIndex = 0
    }

    public mutating func feed(_ raw: [UInt8]) throws(LinkError) -> LinkMessage? {
        let frame = try LinkFrame(decoding: raw)
        if frame.fragCount == 1 {
            reset()
            return LinkMessage(type: frame.type, seq: frame.seq, timestampMs: frame.timestampMs,
                               flags: frame.flags, payload: frame.payload)
        }
        if frame.fragIndex == 0 {
            parts = []
            key = (frame.type, frame.seq, frame.fragCount)
            nextIndex = 0
        } else if let k = key, k.type == frame.type, k.seq == frame.seq, k.count == frame.fragCount,
                  frame.fragIndex == nextIndex {
            // in order
        } else {
            reset()
            throw LinkError(.badFrame, "out-of-order fragment")
        }
        parts.append(contentsOf: frame.payload)
        nextIndex += 1
        guard parts.count <= maxLength else {
            reset()
            throw LinkError(.reassemblyOverflow, "message exceeds max length")
        }
        if frame.fragIndex == frame.fragCount - 1 {
            let message = LinkMessage(type: frame.type, seq: frame.seq, timestampMs: frame.timestampMs,
                                      flags: frame.flags.subtracting([.fragment, .last]), payload: parts)
            reset()
            return message
        }
        return nil
    }
}

/// Splits a byte stream (TCP) into frames using `payload_len`.
public struct StreamDecoder: Sendable {
    private var buffer: [UInt8] = []
    public init() {}

    public mutating func feed(_ data: [UInt8]) -> [[UInt8]] {
        buffer.append(contentsOf: data)
        var frames: [[UInt8]] = []
        while true {
            if let start = buffer.firstIndex(of: DCXLink.magic), start > 0 {
                buffer.removeFirst(start)
            } else if buffer.first != DCXLink.magic {
                buffer.removeAll()
            }
            guard buffer.count >= DCXLink.headerLength else { break }
            let payloadLength = Int(buffer.readLE(UInt16.self, at: 12))
            if payloadLength > DCXLink.maxMessageLength {
                buffer.removeFirst()
                continue
            }
            let total = DCXLink.overhead + payloadLength
            guard buffer.count >= total else { break }
            frames.append(Array(buffer[0..<total]))
            buffer.removeFirst(total)
        }
        return frames
    }
}
