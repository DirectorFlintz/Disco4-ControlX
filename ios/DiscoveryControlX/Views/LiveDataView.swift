import Charts
import DCXCore
import DCXTransport
import SwiftUI

struct LiveDataView: View {
    @Environment(AppModel.self) private var model
    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if !model.isReady { NotConnectedCard() }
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button(model.liveRunning ? "Stopp" : "Start", systemImage: model.liveRunning ? "pause.fill" : "play.fill") {
                        if model.liveRunning { model.stopLive() } else { model.startLive() }
                    }
                    .disabled(!model.isReady)
                }
            }
            .sheet(isPresented: $showPicker) { PIDPickerView() }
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
        }
    }
}
