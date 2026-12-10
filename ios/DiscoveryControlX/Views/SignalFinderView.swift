import DCXCore
import DCXTransport
import SwiftUI

/// Guided search for a signal: listen passively, mark each time you do the action, rank the bits that react.
/// Results are hypotheses until confirmed by a repeated experiment (docs/research, EXP-003).
struct SignalFinderView: View {
    @Environment(AppModel.self) private var model
    var signal: VehicleSignal?
    @State private var candidates: [SignalCandidate] = []
    @State private var analysed = false

    var body: some View {
        List {
            Section {
                step(1, "Start lytting med DCX-gatewayen (listen-only) eller simulatoren.")
                step(2, "Gjør handlingen\(signal.map { " for «\($0.name.lowercased())»" } ?? ""), og trykk «Marker» rett etterpå.")
                step(3, "Gjenta 4–6 ganger. Veksle mellom av og på, med noen sekunder imellom.")
                step(4, "Trykk «Finn kandidater». Lagre opptaket under CAN-forskning før du går videre.")
            } header: {
                Text("Slik gjør du det")
            } footer: {
                Text("DCX sender ingenting på bussen under dette. Gjør bare handlinger du ellers gjør med bilens egne brytere.")
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.capturing ? "Lytter" : "Lytter ikke").font(.headline)
                        Text("\(model.frames.count) rammer · \(model.markers.count) markører")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.capturing ? "Stopp" : "Start") {
                        Task { if model.capturing { await model.stopCapture() } else { await model.startCapture() } }
                    }
                    .disabled(!model.isReady || model.link?.supportsPassiveCapture != true)
                }
                Button {
                    model.addMarker()
                } label: {
                    Label("Marker", systemImage: "flag.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.capturing)
                .sensoryFeedback(.impact, trigger: model.markers.count)
                Button("Finn kandidater") {
                    candidates = model.signalCandidates
                    analysed = true
                }
                .disabled(model.markers.count < 2)
                Button("Fjern markører", role: .destructive) { model.clearMarkers() }
                    .disabled(model.markers.isEmpty)
            }

            if analysed {
                Section {
                    if candidates.isEmpty {
                        Text("Ingen bit endret seg ved markørene uten også å endre seg mye ellers. Prøv flere markører eller et annet tidsvindu.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(candidates) { candidate in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(candidate.location).font(.subheadline.monospaced().weight(.semibold))
                                Spacer()
                                VerificationBadge(verification: .hypothesis)
                            }
                            Text(candidate.summary).font(.caption).foregroundStyle(.secondary)
                            ProgressView(value: min(1, candidate.score)).tint(Theme.accent)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text("Kandidater")
                } footer: {
                    Text("Alle kandidater er hypoteser. Et signal regnes som funnet først når et nytt opptak gir samme resultat, og funnet er ført inn i signalkatalogen med kilde.")
                }
            }
        }
        .listScreen()
        .navigationTitle(signal?.name ?? "Finn signal")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.caption.weight(.bold)).frame(width: 20, height: 20)
                .background(Theme.accent.opacity(0.2), in: .circle)
            Text(text).font(.subheadline)
        }
    }
}
