import Foundation

/// One recorded live-value point. Read-only: these come from live OBD/UDS reads already on screen.
public struct RecordedSample: Codable, Hashable, Sendable {
    public let pid: UInt8
    public let time: Date
    public let value: Double

    public init(pid: UInt8, time: Date, value: Double) {
        self.pid = pid
        self.time = time
        self.value = value
    }
}

/// A saved live-logging session: several PIDs recorded over time, like IIDControl's Live logs.
/// Nothing here writes to the vehicle; it stores values that were read.
public struct LiveRecording: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public let startedAt: Date
    public let endedAt: Date
    public let source: String  // "simulator", "kjøretøy" or "benk" — where the values came from
    public let samples: [RecordedSample]

    public init(id: UUID = UUID(), name: String, startedAt: Date, endedAt: Date, source: String,
                samples: [RecordedSample]) {
        self.id = id
        self.name = name
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.source = source
        self.samples = samples
    }

    public var duration: TimeInterval { max(0, endedAt.timeIntervalSince(startedAt)) }

    /// PIDs present in the recording, ascending.
    public var pids: [UInt8] { Array(Set(samples.map(\.pid))).sorted() }

    public func samples(for pid: UInt8) -> [RecordedSample] { samples.filter { $0.pid == pid } }

    /// File name for the exported CSV. Default names contain a clock time ("10:21"), and `:` and `/` are not
    /// valid in file names on every system, so such characters become `-`.
    public var csvFileName: String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        return name.components(separatedBy: invalid).joined(separator: "-") + ".csv"
    }

    /// Long-format CSV, one row per sample: `time,pid,value`. ISO-8601 UTC time, PID as hex,
    /// value with a `.` decimal separator regardless of locale.
    public func csv() -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out = "time,pid,value\n"
        for s in samples {
            out += "\(fmt.string(from: s.time)),0x\(String(format: "%02X", s.pid)),\(s.value)\n"
        }
        return out
    }
}

/// A named set of PIDs the user keeps on the Live screen, like IIDControl's favourite value lists.
public struct FavoriteSet: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var pids: [UInt8]

    public init(id: UUID = UUID(), name: String, pids: [UInt8]) {
        self.id = id
        self.name = name
        self.pids = pids
    }
}

/// On-disk store for recordings and favourites. Each recording is its own JSON file so one large
/// session does not reload every other; favourites live in a single file.
public struct LiveRecordingStore {
    public let directory: URL
    private var favoritesURL: URL { directory.appendingPathComponent("favorites.json") }

    public init(directory: URL) { self.directory = directory }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func url(for id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    public func save(_ recording: LiveRecording) throws {
        try ensureDirectory()
        try JSONEncoder().encode(recording).write(to: url(for: recording.id), options: .atomic)
    }

    public func delete(id: UUID) throws {
        let target = url(for: id)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
    }

    /// All stored recordings, newest first. Unreadable files are skipped rather than failing the load.
    public func loadAll() -> [LiveRecording] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                       includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != "favorites.json" }
            .compactMap { try? decoder.decode(LiveRecording.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func loadFavorites() -> [FavoriteSet] {
        guard let data = try? Data(contentsOf: favoritesURL) else { return [] }
        return (try? JSONDecoder().decode([FavoriteSet].self, from: data)) ?? []
    }

    public func saveFavorites(_ favorites: [FavoriteSet]) throws {
        try ensureDirectory()
        try JSONEncoder().encode(favorites).write(to: favoritesURL, options: .atomic)
    }
}
