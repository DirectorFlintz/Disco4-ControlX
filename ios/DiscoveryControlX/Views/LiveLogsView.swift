import Charts
import DCXCore
import SwiftUI
import UniformTypeIdentifiers

/// CSV wrapped for ShareLink. Export only — nothing here reaches the vehicle.
struct CSVDocument: Transferable {
    let fileName: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { Data($0.text.utf8) }
            .suggestedFileName { $0.fileName }
    }
}

/// Saved Live recordings (IIDControl-style logs): list, open, export CSV, delete.
struct LiveLogsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.recordings.isEmpty {
                    ContentUnavailableView("Ingen opptak ennå", systemImage: "waveform.path",
                                           description: Text("Trykk på opptaksknappen på Live-skjermen for å ta opp verdier over tid."))
                } else {
                    List {
                        ForEach(model.recordings) { rec in
                            NavigationLink {
                                RecordingDetailView(recording: rec)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rec.name).font(.body)
                                    Text("\(Self.stamp.string(from: rec.startedAt)) · \(duration(rec)) · \(rec.samples.count) målinger · \(rec.pids.count) PID-er · \(rec.source)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { indexes in
                            for i in indexes { model.deleteRecording(model.recordings[i]) }
                        }
                    }
                    .listScreen()
                }
            }
            .navigationTitle("Logger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } } }
        }
    }

    private func duration(_ rec: LiveRecording) -> String {
        let s = Int(rec.duration.rounded())
        return s >= 60 ? "\(s / 60) min \(s % 60) s" : "\(s) s"
    }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d. MMM yyyy HH:mm"
        f.locale = Locale(identifier: "nb_NO")
        return f
    }()
}

struct RecordingDetailView: View {
    @Environment(AppModel.self) private var model
    let recording: LiveRecording
    @State private var showRename = false
    @State private var newName = ""

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(recording.pids, id: \.self) { pid in
                    recordingChart(pid)
                }
            }
            .padding()
        }
        .screenBackground()
        .navigationTitle(recording.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: CSVDocument(fileName: recording.csvFileName, text: recording.csv()),
                          preview: SharePreview(recording.csvFileName)) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Gi nytt navn", systemImage: "pencil") {
                    newName = recording.name
                    showRename = true
                }
            }
        }
        .alert("Gi nytt navn", isPresented: $showRename) {
            TextField("Navn", text: $newName)
            Button("Lagre") { model.renameRecording(recording, to: newName) }
            Button("Avbryt", role: .cancel) {}
        }
    }

    private func recordingChart(_ pid: UInt8) -> some View {
        let definition = model.catalog[pid]
        let data = recording.samples(for: pid)
        let values = data.map(\.value)
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(definition?.name_no ?? String(format: "PID 0x%02X", pid))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(String(format: "01 %02X", pid)).font(.caption.monospaced()).foregroundStyle(.tertiary)
                }
                if let lo = values.min(), let hi = values.max() {
                    Text("min \(formatValue(lo)) · maks \(formatValue(hi)) · snitt \(formatValue(values.reduce(0, +) / Double(values.count))) \(definition?.unit ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Chart(data, id: \.time) { sample in
                    LineMark(x: .value("Tid", sample.time), y: .value("Verdi", sample.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Theme.accent)
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 90)
            }
        }
    }
}
