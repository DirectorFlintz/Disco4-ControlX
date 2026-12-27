import Charts
import DCXCore
import DCXTransport
import SwiftUI

struct LiveDataView: View {
    @Environment(AppModel.self) private var model
    @State private var showPicker = false
    @State private var showLogs = false
    @State private var pendingStop = false
    @State private var stopName = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if !model.isReady { NotConnectedCard() }
                    if model.recording { RecordingBanner(count: model.recordCount) }
                    ForEach(model.livePIDs, id: \.self) { pid in
                        PIDChartCard(pid: pid)
                    }
                    if !model.labValues.isEmpty { labCard }
                    Text("Standard OBD-PID-er (SAE J1979). Om din ECU støtter hver PID er ukjent til den er testet; bruk «Finn støttede» under PID-er.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .screenBackground()
            .navigationTitle("Live")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("PID-er", systemImage: "list.bullet") { showPicker = true }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Logger", systemImage: "waveform.path") { showLogs = true }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(model.recording ? "Stopp opptak" : "Start opptak",
                           systemImage: model.recording ? "stop.circle.fill" : "record.circle") {
                        if model.recording { stopName = ""; pendingStop = true } else { model.startRecording() }
                    }
                    .tint(model.recording ? .red : Theme.accent)
                    .disabled(!model.isReady)
                    Button(model.liveRunning ? "Stopp" : "Start", systemImage: model.liveRunning ? "pause.fill" : "play.fill") {
                        if model.liveRunning { model.stopLive() } else { model.startLive() }
                    }
                    .disabled(!model.isReady)
                }
            }
            .sheet(isPresented: $showPicker) { PIDPickerView() }
            .sheet(isPresented: $showLogs) { LiveLogsView() }
            .alert("Lagre opptak", isPresented: $pendingStop) {
                TextField("Navn (valgfritt)", text: $stopName)
                Button("Lagre") { model.stopRecording(name: stopName); stopName = "" }
                Button("Forkast opptak", role: .destructive) { model.cancelRecording(); stopName = "" }
                Button("Fortsett opptak", role: .cancel) {}
            } message: {
                Text("\(model.recordCount) målinger tatt opp.")
            }
        }
    }

    private var labCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionLabel(text: "Lab-DID (simulator)")
                    Spacer()
                    VerificationBadge(verification: .hypothesis)
                }
                ForEach(model.labValues.keys.sorted(), id: \.self) { key in
                    LabeledContent(key) {
                        Text(formatValue(model.labValues[key] ?? 0)).monospacedDigit()
                    }
                    .font(.subheadline)
                }
                Text("Syntetiske produsent-DID-er i simulatoren. De finnes ikke nødvendigvis på bilen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct RecordingBanner: View {
    let count: Int

    var body: some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: "record.circle.fill").foregroundStyle(.red).symbolEffect(.pulse)
                Text("Tar opp").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(count) målinger").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

struct PIDChartCard: View {
    @Environment(AppModel.self) private var model
    let pid: UInt8

    var body: some View {
        let definition = model.catalog[pid]
        let data = model.samples[pid] ?? []
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(definition?.name_no ?? String(format: "PID 0x%02X", pid))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if let definition { VerificationBadge(verification: definition.trust) }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(data.last.map { formatValue($0.value) } ?? "–")
                        .font(.system(.title, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(definition?.unit ?? "").foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "01 %02X", pid)).font(.caption.monospaced()).foregroundStyle(.tertiary)
                }
                Chart(data) { sample in
                    LineMark(x: .value("Tid", sample.time), y: .value("Verdi", sample.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Theme.accent)
                    AreaMark(x: .value("Tid", sample.time), y: .value("Verdi", sample.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(.linearGradient(colors: [Theme.accent.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom))
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 80)
                .accessibilityLabel("Graf for \(definition?.name_no ?? "PID")")
                if let supported = model.supportedPIDs, !supported.contains(pid) {
                    Label("ECU oppgir ikke støtte for denne PID-en", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(Theme.caution)
                }
            }
        }
    }
}

struct PIDPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showSaveFavorite = false
    @State private var favoriteName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Finn støttede PID-er (01 00/20/40 …)") {
                        Task { await model.detectSupportedPIDs() }
                    }
                    .disabled(!model.isReady)
                } footer: {
                    Text("Leser støttebitmapene fra ECM. Ren lesing, tillatt på nivå L1.")
                }
                Section("Favorittsett") {
                    ForEach(model.favorites) { fav in
                        Button {
                            model.applyFavorite(fav)
                            dismiss()
                        } label: {
                            HStack {
                                Text(fav.name).foregroundStyle(.primary)
                                Spacer()
                                Text("\(fav.pids.count) PID-er").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { indexes in
                        for i in indexes { model.deleteFavorite(model.favorites[i]) }
                    }
                    Button("Lagre nåværende utvalg som favoritt", systemImage: "star") {
                        favoriteName = ""
                        showSaveFavorite = true
                    }
                    .disabled(model.livePIDs.isEmpty)
                }
                Section("Standard PID-er") {
                    ForEach(model.catalog.sorted) { definition in
                        Button {
                            model.toggle(pid: definition.code)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(definition.name_no).foregroundStyle(.primary)
                                    Text("\(definition.pid) · \(definition.unit) · \(definition.diesel_relevance)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let supported = model.supportedPIDs {
                                    Image(systemName: supported.contains(definition.code) ? "checkmark.circle" : "xmark.circle")
                                        .foregroundStyle(supported.contains(definition.code) ? Theme.ok : .gray)
                                }
                                if model.livePIDs.contains(definition.code) {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                        }
                    }
                }
            }
            .listScreen()
            .navigationTitle("Velg PID-er")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Ferdig") { dismiss() } }
            }
            .alert("Nytt favorittsett", isPresented: $showSaveFavorite) {
                TextField("Navn", text: $favoriteName)
                Button("Lagre") { model.saveFavorite(name: favoriteName) }
                Button("Avbryt", role: .cancel) {}
            } message: {
                Text("Lagrer de \(model.livePIDs.count) valgte PID-ene som et sett.")
            }
        }
    }
}
