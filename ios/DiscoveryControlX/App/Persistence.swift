import Foundation
import SwiftData

@Model
final class ScanReport {
    var date: Date
    var linkKind: String
    var faultCount: Int
    var headline: String
    var markdown: String

    init(date: Date = .now, linkKind: String, faultCount: Int, headline: String, markdown: String) {
        self.date = date
        self.linkKind = linkKind
        self.faultCount = faultCount
        self.headline = headline
        self.markdown = markdown
    }
}

@Model
final class MaintenanceTask {
    var title: String
    var intervalKm: Int?
    var intervalMonths: Int?
    var lastDate: Date?
    var lastKm: Int?
    var notes: String
    var createdAt: Date

    init(title: String, intervalKm: Int? = nil, intervalMonths: Int? = nil, lastDate: Date? = nil,
         lastKm: Int? = nil, notes: String = "") {
        self.title = title
        self.intervalKm = intervalKm
        self.intervalMonths = intervalMonths
        self.lastDate = lastDate
        self.lastKm = lastKm
        self.notes = notes
        self.createdAt = .now
    }

    var dueDate: Date? {
        guard let lastDate, let intervalMonths else { return nil }
        return Calendar.current.date(byAdding: .month, value: intervalMonths, to: lastDate)
    }

    var isOverdue: Bool { dueDate.map { $0 < .now } ?? false }
}

@Model
final class CaptureSession {
    var date: Date
    var frameCount: Int
    var durationSeconds: Double
    var source: String
    var note: String
    @Attribute(.externalStorage) var candump: Data

    init(date: Date = .now, frameCount: Int, durationSeconds: Double, source: String, note: String = "", candump: Data) {
        self.date = date
        self.frameCount = frameCount
        self.durationSeconds = durationSeconds
        self.source = source
        self.note = note
        self.candump = candump
    }
}
