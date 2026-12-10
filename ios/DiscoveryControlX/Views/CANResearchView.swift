import DCXCore
import DCXTransport
import SwiftData
import SwiftUI

struct CANResearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var context
    @Query(sort: \CaptureSession.date, order: .reverse) private var sessions: [CaptureSession]

    var body: some View {
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.capturing ? "Lytter passivt" : "Stoppet").font(.headline)
                        Text("\(model.frames.count) rammer i minnet").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.capturing ? "Stopp" : "Start") {
                        Task {
                            if model.capturing { await model.stopCapture() } else { await model.startCapture() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.isReady || model.link?.supportsPassiveCapture != true)
                }
                if model.link?.supportsPassiveCapture != true {
                    Text("Passiv lytting krever DCX-gateway eller simulator. ELM327-adaptere sender ATMA-kommandoer og brukes ikke til dette.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Gatewayen står i listen-only: den kvitterer ikke og sender ingenting på bussen.")
            }

            if !model.frames.isEmpty {
                Section {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let stats = CANAnalysis.idStatistics(model.frames)
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent("Unike ID-er", value: "\(stats.count)")
                            LabeledContent("Busslast (estimat)",
                                           value: "\(formatValue(CANAnalysis.busLoadPercent(model.frames))) %")
                        }
                        .font(.subheadline.monospacedDigit())
                    }
                    NavigationLink("ID-tabell og hypoteser") { CANIDListView() }
                    NavigationLink("Finn signal med markører (\(model.markers.count))") { SignalFinderView() }
                    ShareLink(item: candumpText, preview: SharePreview("dcx-capture.log")) {
                        Label("Eksporter candump", systemImage: "square.and.arrow.up")
                    }
                    Button("Lagre økt") { save() }
                    Button("Tøm minnet", role: .destructive) { model.clearFrames() }
                } header: {
                    Text("Opptak")
                }
            }

            if !sessions.isEmpty {
                Section("Lagrede økter") {
                    ForEach(sessions) { session in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.date, format: .dateTime.day().month().hour().minute())
                            Text("\(session.frameCount) rammer · \(formatValue(session.durationSeconds)) s · \(session.source)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in offsets.map { sessions[$0] }.forEach(context.delete) }
                }
            }

            Section {
                Text("Alt som utledes her er hypoteser. Et signal regnes som verifisert først når et eksperiment med kjent fysisk tilstand bekrefter det gjentatte ganger.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .listScreen()
        .navigationTitle("CAN-forskning")
    }

    private var candumpText: String {
        model.frames.map { $0.candumpLine() }.joined(separator: "\n")
    }

    private func save() {
        let frames = model.frames
        let duration = (frames.last?.timestamp ?? 0) - (frames.first?.timestamp ?? 0)
        context.insert(CaptureSession(frameCount: frames.count, durationSeconds: duration, source: model.kind.title,
                                      candump: Data(candumpText.utf8)))
    }
}

struct CANIDListView: View {
    @Environment(AppModel.self) private var model
    @State private var stats: [CANAnalysis.IDStatistics] = []

    var body: some View {
        List(stats) { stat in
            NavigationLink { CANIDDetailView(id: stat.id) } label: {
                HStack {
                    Text(String(format: "%03X", stat.id)).font(.body.monospaced().weight(.semibold))
                    VStack(alignment: .leading) {
                        Text(stat.lastData.hexString).font(.caption.monospaced())
                        Text("\(stat.count) rammer · \(stat.periodMs.map { formatValue($0) + " ms" } ?? "–")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listScreen()
        .navigationTitle("ID-er")
        .task { stats = CANAnalysis.idStatistics(model.frames) }
        .refreshable { stats = CANAnalysis.idStatistics(model.frames) }
    }
}

struct CANIDDetailView: View {
    @Environment(AppModel.self) private var model
    let id: UInt32
    @State private var counters: [CANAnalysis.Hypothesis] = []
    @State private var checksums: [CANAnalysis.Hypothesis] = []
    @State private var candidates: [CANAnalysis.SignalCandidate] = []

    var body: some View {
        List {
            Section("Hypoteser: telleverk") {
                if counters.isEmpty { Text("Ingen funnet").foregroundStyle(.secondary) }
                ForEach(counters, id: \.self) { hypothesis(location: $0.location, detail: $0.detail, confidence: $0.confidence) }
            }
            Section("Hypoteser: sjekksum") {
                if checksums.isEmpty { Text("Ingen funnet").foregroundStyle(.secondary) }
                ForEach(checksums, id: \.self) { hypothesis(location: $0.location, detail: $0.detail, confidence: $0.confidence) }
            }
            Section {
                if candidates.isEmpty {
                    Text("Kjør live-data med turtall (PID 0C) samtidig med opptak for å finne kandidatfelt.")
                        .foregroundStyle(.secondary)
                }
                ForEach(candidates, id: \.self) { candidate in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Byte \(candidate.startByte), \(candidate.length * 8) bit \(candidate.bigEndian ? "BE" : "LE")")
                            .font(.subheadline.monospaced())
                        Text("r = \(candidate.correlation.formatted(.number.precision(.fractionLength(3)))) · skala \(candidate.scale.formatted(.number.precision(.significantDigits(3)))) · offset \(formatValue(candidate.offset))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Korrelasjon mot turtall")
            } footer: {
                Text("Korrelasjon er ikke bevis. Bekreft med kontrollerte tilstander (tomgang, turtallsøkning) og gjentatte opptak.")
            }
        }
        .listScreen()
        .navigationTitle(String(format: "ID %03X", id))
        .task { analyze() }
    }

    private func hypothesis(location: String, detail: String, confidence: Double) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(location).font(.subheadline.monospaced())
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VerificationBadge(verification: .hypothesis)
        }
    }

    private func analyze() {
        let frames = model.frames
        counters = CANAnalysis.detectCounters(frames, id: id)
        checksums = CANAnalysis.detectXORChecksum(frames, id: id)
        guard let rpm = model.samples[0x0C], let start = frames.first, let first = rpm.first else { return }
        // Align the phone clock (live samples) with the capture clock using the first samples of each.
        let offset = first.time.timeIntervalSinceReferenceDate - start.timestamp
        let reference = rpm.map { (time: $0.time.timeIntervalSinceReferenceDate - offset, value: $0.value) }
        candidates = CANAnalysis.correlate(frames, id: id, reference: reference)
    }
}
