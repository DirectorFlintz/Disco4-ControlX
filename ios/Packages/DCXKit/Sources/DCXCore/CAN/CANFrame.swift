import Foundation

public struct CANFrame: Equatable, Hashable, Sendable, Codable {
    public var id: UInt32
    public var data: [UInt8]
    /// Seconds (capture clock).
    public var timestamp: Double
    public var extended: Bool
    public var bus: UInt8

    public init(id: UInt32, data: [UInt8], timestamp: Double = 0, extended: Bool = false, bus: UInt8 = 0) {
        precondition(data.count <= 8, "classic CAN carries at most 8 bytes")
        self.id = id
        self.data = data
        self.timestamp = timestamp
        self.extended = extended
        self.bus = bus
    }

    public var dlc: Int { data.count }

    public var idString: String { extended ? String(format: "%08X", id) : String(format: "%03X", id) }

    public func candumpLine(interface: String = "can0") -> String {
        String(format: "(%.6f) %@ %@#%@", timestamp, interface, idString, data.hexString)
    }
}

public enum CANLogError: Error, Equatable {
    case badLine(Int, String)
}

public enum CANLogParser {
    /// `candump -L` format: `(1609459200.123456) can0 7E8#0441057B`.
    public static func parseCandump(_ text: String) throws -> [CANFrame] {
        var frames: [CANFrame] = []
        for (number, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 3, parts[0].hasPrefix("("), parts[0].hasSuffix(")"),
                  let ts = Double(parts[0].dropFirst().dropLast()) else {
                throw CANLogError.badLine(number + 1, line)
            }
            let idData = parts[2].split(separator: "#", omittingEmptySubsequences: false)
            guard idData.count == 2, let id = UInt32(idData[0], radix: 16), let data = [UInt8](hex: String(idData[1])),
                  data.count <= 8 else {
                throw CANLogError.badLine(number + 1, line)
            }
            let busDigits = parts[1].filter(\.isNumber)
            frames.append(CANFrame(id: id, data: data, timestamp: ts, extended: idData[0].count > 3,
                                   bus: UInt8(busDigits) ?? 0))
        }
        return frames
    }

    /// SavvyCAN GVRET CSV: `Time Stamp,ID,Extended,Bus,LEN,D1..D8` (timestamp µs).
    public static func parseSavvyCSV(_ text: String) throws -> [CANFrame] {
        var lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard !lines.isEmpty else { return [] }
        let header = lines.removeFirst().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        func column(_ names: String...) -> Int? { names.lazy.compactMap { header.firstIndex(of: $0) }.first }
        guard let tsCol = column("Time Stamp", "Timestamp"), let idCol = column("ID"),
              let lenCol = column("LEN", "Len") else { throw CANLogError.badLine(1, "missing columns") }
        let extCol = column("Extended"), busCol = column("Bus")
        let d1 = column("D1") ?? lenCol + 1
        return try lines.enumerated().map { index, line in
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count > lenCol, let ts = Double(f[tsCol]), let id = UInt32(f[idCol], radix: 16),
                  let n = Int(f[lenCol]), n <= 8, f.count >= d1 + n else {
                throw CANLogError.badLine(index + 2, line)
            }
            let data = try (0..<n).map { i -> UInt8 in
                guard let b = UInt8(f[d1 + i], radix: 16) else { throw CANLogError.badLine(index + 2, line) }
                return b
            }
            let ext = extCol.map { ["true", "1"].contains(f[$0].lowercased()) } ?? false
            return CANFrame(id: id, data: data, timestamp: ts / 1e6, extended: ext,
                            bus: busCol.flatMap { UInt8(f[$0]) } ?? 0)
        }
    }

    public static func parse(_ text: String, fileExtension: String) throws -> [CANFrame] {
        fileExtension.lowercased() == "csv" ? try parseSavvyCSV(text) : try parseCandump(text)
    }
}
