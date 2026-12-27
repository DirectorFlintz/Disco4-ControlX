import Foundation
import Testing
@testable import DCXCore

@Suite struct LiveRecordingTests {
    private func sample(_ pid: UInt8, _ t: TimeInterval, _ v: Double) -> RecordedSample {
        RecordedSample(pid: pid, time: Date(timeIntervalSinceReferenceDate: t), value: v)
    }

    private func recording(name: String = "økt") -> LiveRecording {
        LiveRecording(name: name, startedAt: Date(timeIntervalSinceReferenceDate: 0),
                      endedAt: Date(timeIntervalSinceReferenceDate: 10), source: "simulator",
                      samples: [sample(0x0C, 0, 800), sample(0x05, 0, 82), sample(0x0C, 1, 1200)])
    }

    @Test func `pids are unique and sorted and duration is the span`() {
        let rec = recording()
        #expect(rec.pids == [0x05, 0x0C])
        #expect(rec.samples(for: 0x0C).count == 2)
        #expect(rec.duration == 10)
    }

    @Test func `csv is long format with a header and a dot decimal`() {
        let csv = recording().csv()
        #expect(csv.hasSuffix("\n"))  // trailing newline per row
        let lines = csv.split(separator: "\n")  // drops the empty trailing line
        #expect(lines.first == "time,pid,value")
        #expect(lines.contains { $0.hasSuffix(",0x0C,1200.0") })
        #expect(lines.contains { $0.hasSuffix(",0x05,82.0") })
        #expect(lines.count == 4)  // header + 3 samples
    }

    @Test func `csv file name has no characters that are invalid in file names`() {
        #expect(recording(name: "11. des. 10:21").csvFileName == "11. des. 10-21.csv")
        #expect(recording(name: #"Tur 27/12: a\b*?"<>|"#).csvFileName == "Tur 27-12- a-b------.csv")
        #expect(recording(name: "Kald økt").csvFileName == "Kald økt.csv")
    }

    @Test func `store round-trips a recording and lists newest first`() throws {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = LiveRecordingStore(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }

        let older = LiveRecording(name: "gammel", startedAt: Date(timeIntervalSinceReferenceDate: 0),
                                  endedAt: Date(timeIntervalSinceReferenceDate: 5), source: "simulator",
                                  samples: [sample(0x0C, 0, 1)])
        let newer = LiveRecording(name: "ny", startedAt: Date(timeIntervalSinceReferenceDate: 100),
                                  endedAt: Date(timeIntervalSinceReferenceDate: 110), source: "kjøretøy",
                                  samples: [sample(0x05, 100, 2)])
        try store.save(older)
        try store.save(newer)

        let all = store.loadAll()
        #expect(all.map(\.name) == ["ny", "gammel"])
        #expect(all.first?.samples == newer.samples)

        try store.delete(id: older.id)
        #expect(store.loadAll().map(\.id) == [newer.id])
    }

    @Test func `favorites persist across loads`() throws {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = LiveRecordingStore(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(store.loadFavorites().isEmpty)
        let favs = [FavoriteSet(name: "Drivlinje", pids: [0x0C, 0x05, 0x42]),
                    FavoriteSet(name: "Luftfjæring", pids: [0x2F])]
        try store.saveFavorites(favs)
        #expect(store.loadFavorites() == favs)
    }

    @Test func `loading an empty or missing directory yields nothing`() {
        let store = LiveRecordingStore(directory: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #expect(store.loadAll().isEmpty)
        #expect(store.loadFavorites().isEmpty)
    }
}
