import DCXCore
import DCXTransport
import SwiftUI

struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model

    private var groupedFaults: [(module: String, faults: [VehicleSnapshot.FaultCode])] {
        Dictionary(grouping: model.faults, by: \.module)
            .map { ($0.key, $0.value) }
            .sorted { $0.module < $1.module }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Kjøretøy") {
                    LabeledContent("VIN", value: model.vin ?? "–")
                        .font(.subheadline.monospaced())
                    if let date = model.lastRead {
                        LabeledContent("Sist lest") { Text(date, format: .dateTime.day().month().hour().minute()) }
                    }
                    Button {
                        Task { await model.readAll() }
                    } label: {
                        HStack {
                            Label("Les alle feilkoder", systemImage: "arrow.down.doc")
                            Spacer()
                            if model.busy { ProgressView() }
                        }
                    }
                    .disabled(!model.isReady || model.busy)
                }

                if !model.reachableModules.isEmpty {
                    Section("Moduler") {
                        ForEach(model.reachableModules.keys.sorted(), id: \.self) { name in
                            LabeledContent(name) {
                                Text(model.reachableModules[name] == true ? "Svarte" : "Ingen svar")
                                    .foregroundStyle(model.reachableModules[name] == true ? Theme.ok : .secondary)
                            }
                        }
                    }
                }

                if model.lastRead != nil && model.faults.isEmpty {
                    Section { Label("Ingen feilkoder", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.ok) }
                }

                ForEach(groupedFaults, id: \.module) { group in
                    Section(group.module) {
                        ForEach(group.faults, id: \.self) { fault in
                            FaultRow(fault: fault)
                        }
                    }
                }

                Section {
                    NavigationLink("Kommunikasjonslogg") { ExchangeLogView() }
                    NavigationLink("Sikkerhetspolicy") { PolicyView() }
                } footer: {
                    Text("Sletting av feilkoder er blokkert mot bil i denne versjonen. Lagre en rapport først, og slett med verkstedverktøy etter reparasjon.")
                }
            }
            .listScreen()
            .navigationTitle("Diagnose")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { StatusPill(state: model.linkState) }
            }
        }
    }
}

struct FaultRow: View {
    @Environment(AppModel.self) private var model
    let fault: VehicleSnapshot.FaultCode

    var body: some View {
        let entry = model.knowledge.dtcs.lookup(fault.code)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(fault.code).font(.body.monospaced().weight(.semibold))
                Spacer()
                VerificationBadge(verification: entry == nil ? .unknown : .standard)
            }
            Text(entry?.descriptionNo ?? (DTCCatalog.isGeneric(fault.code)
                                          ? "Generisk kode, ikke i lokal katalog"
                                          : "Produsentspesifikk kode – betydning ikke dokumentert i DCX"))
                .font(.subheadline)
            if let type = model.knowledge.dtcs.failureType(fault.code) {
                Text("Feiltype: \(type)").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text(fault.source)
                if let status = fault.status {
                    Text("·")
                    Text(statusText(status))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func statusText(_ status: UInt8) -> String {
        var parts: [String] = []
        if status & 0x08 != 0 { parts.append("bekreftet") }
        if status & 0x04 != 0 { parts.append("ventende") }
        if status & 0x01 != 0 { parts.append("aktiv nå") }
        if status & 0x80 != 0 { parts.append("varsellampe") }
        return parts.isEmpty ? String(format: "status 0x%02X", status) : parts.joined(separator: ", ")
    }
}

struct ExchangeLogView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if model.exchanges.isEmpty {
                Text("Ingen forespørsler ennå.").foregroundStyle(.secondary)
            }
            ForEach(model.exchanges.reversed()) { exchange in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(String(format: "0x%03X", exchange.request.txID)).font(.caption.monospaced())
                        Text(exchange.request.payload.hexString).font(.caption.monospaced().weight(.semibold))
                        Spacer()
                        Text(exchange.level.rawValue).font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                    }
                    Text(outcome(exchange.outcome)).font(.caption).foregroundStyle(color(exchange.outcome)).lineLimit(3)
                    Text(exchange.date, format: .dateTime.hour().minute().second()).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .listScreen()
        .navigationTitle("Kommunikasjonslogg")
    }

    private func outcome(_ outcome: DiagnosticExchange.Outcome) -> String {
        switch outcome {
        case .replies(let replies):
            replies.map { String(format: "0x%03X: ", $0.rxID) + $0.payload.hexString }.joined(separator: "\n")
        case .rejected(let reason): "Blokkert: \(reason)"
        case .failed(let reason): "Feilet: \(reason)"
        }
    }

    private func color(_ outcome: DiagnosticExchange.Outcome) -> Color {
        switch outcome {
        case .replies: .secondary
        case .rejected: Theme.caution
        case .failed: Theme.danger
        }
    }
}

struct PolicyView: View {
    var body: some View {
        List {
            Section("Mot bilen") {
                row("L1", "Standard OBD-lesing (modus 01, 02, 03, 06, 07, 09, 0A)", Theme.ok)
                row("L2", "UDS-lesing: 22 (DID), 19 (feilkoder), 3E, 10 01. Bare 0x7E0–0x7E7 og moduler verifisert på bilen.", Theme.ok)
                row("L3", "Service (slette feilkoder, rutiner, reset, aktuatortest): blokkert i v1", Theme.caution)
                row("Aldri", "Skriving (2E, 3D), SecurityAccess (27), programmering (34–37), kommunikasjonskontroll (28, 85) og alt ukjent", Theme.danger)
            }
            Section("Simulator og benk") {
                Text("Alt er tillatt mot innebygd simulator og testbenk. Det er der fuzzing og eksperimenter skjer.")
            }
            Section {
                Text("Policyen håndheves to steder: i appen før sending, og i gatewayens fastvare. Språkmodellen har ingen vei til bilen.")
            }
        }
        .listScreen()
        .navigationTitle("Sikkerhetspolicy")
    }

    private func row(_ level: String, _ text: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(level).font(.caption.weight(.bold)).foregroundStyle(color).frame(width: 40, alignment: .leading)
            Text(text).font(.subheadline)
        }
    }
}
