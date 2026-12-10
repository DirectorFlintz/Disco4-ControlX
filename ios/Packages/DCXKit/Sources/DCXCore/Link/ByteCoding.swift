import Foundation

extension Array where Element == UInt8 {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    /// Reads a little-endian integer. Caller guarantees bounds.
    func readLE<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var value: T = 0
        for i in 0..<MemoryLayout<T>.size {
            value |= T(self[offset + i]) << (8 * i)
        }
        return value
    }

    func readBE<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var value: T = 0
        for i in 0..<MemoryLayout<T>.size {
            value = (value << 8) | T(self[offset + i])
        }
        return value
    }
}

public extension Array where Element == UInt8 {
    init?(hex: String) {
        let clean = hex.filter { !$0.isWhitespace }
        guard clean.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self = bytes
    }

    var hexString: String { map { String(format: "%02X", $0) }.joined() }
    var spacedHex: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
}

/// Bounds-checked sequential reader used by payload decoders.
struct ByteReader {
    let bytes: [UInt8]
    private(set) var offset: Int

    init(_ bytes: [UInt8], offset: Int = 0) {
        self.bytes = bytes
        self.offset = offset
    }

    var remaining: Int { bytes.count - offset }

    mutating func u8() throws(LinkError) -> UInt8 {
        guard remaining >= 1 else { throw LinkError(.invalidPayload, "truncated") }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func le<T: FixedWidthInteger>(_ type: T.Type) throws(LinkError) -> T {
        guard remaining >= MemoryLayout<T>.size else { throw LinkError(.invalidPayload, "truncated") }
        defer { offset += MemoryLayout<T>.size }
        return bytes.readLE(T.self, at: offset)
    }

    mutating func take(_ count: Int) throws(LinkError) -> [UInt8] {
        guard count >= 0, remaining >= count else { throw LinkError(.invalidPayload, "truncated") }
        defer { offset += count }
        return Array(bytes[offset..<offset + count])
    }

    mutating func rest() -> [UInt8] {
        defer { offset = bytes.count }
        return Array(bytes[offset...])
    }
}
