import DCXCore
import DCXTransport
import SwiftUI

struct MoreView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Kjøretøy") {
                    NavigationLink { VehicleStatusView() } label: { Label("Status og styring", systemImage: "car.side.lock.open") }
                    NavigationLink { ECUExplorerView() } label: { Label("ECU-utforsker", systemImage: "cpu") }
                    NavigationLink { FeatureMatrixView() } label: { Label("Funksjonsmatrise", systemImage: "square.grid.3x3") }
                    NavigationLink { ConfigurationDocsView() } label: { Label("Konfigurasjon (CCF)", systemImage: "doc.richtext") }
                    NavigationLink { MaintenanceView() } label: { Label("Vedlikehold", systemImage: "calendar.badge.clock") }
                }
                Section("Forskning") {
                    NavigationLink { CANResearchView() } label: { Label("CAN-forskning", systemImage: "point.3.connected.trianglepath.dotted") }
                    NavigationLink { ExchangeLogView() } label: { Label("Kommunikasjonslogg", systemImage: "list.bullet.rectangle") }
                    NavigationLink { PolicyView() } label: { Label("Sikkerhetspolicy", systemImage: "lock.shield") }
                }
                Section("App") {
                    NavigationLink { ConnectionView() } label: { Label("Tilkobling", systemImage: "antenna.radiowaves.left.and.right") }
                    NavigationLink { ReportsView() } label: { Label("Rapporter", systemImage: "doc.text.magnifyingglass") }
                    NavigationLink { SettingsView() } label: { Label("Innstillinger", systemImage: "gearshape") }
                }
            }
            .listScreen()
            .navigationTitle("Mer")
        }
    }
}

struct ECUExplorerView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""

    private var groups: [(bus: String, modules: [ECUModule])] {
        let filtered = model.knowledge.ecus.modules.filter {
            search.isEmpty || $0.displayName.localizedCaseInsensitiveContains(search)
                || ($0.purpose ?? "").localizedCaseInsensitiveContains(search)
        }
        let order = ["HS CAN", "MS CAN", "MOST", "Annet"]
        return Dictionary(grouping: filtered) { module -> String in
            let bus = module.bus ?? ""
            return order.first { bus.hasPrefix($0) } ?? "Annet"
        }
        .map { ($0.key, $0.value) }
        .sorted { order.firstIndex(of: $0.bus) ?? 9 < order.firstIndex(of: $1.bus) ?? 9 }
    }

    var body: some View {
        List {
            Section {
                ForEach(model.knowledge.ecus.buses, id: \.name) { bus in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(bus.name).font(.subheadline.weight(.semibold))
                            Text(bus.obdPins.isEmpty ? "Ikke på OBD" : "OBD-pinne \(bus.obdPins.map(String.init).joined(separator: "/"))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let rate = bus.bitrateKbps { Text("\(formatValue(rate)) kbit/s").font(.caption.monospacedDigit()) }
                        VerificationBadge(verification: bus.verification)
                    }
                }
            } header: {
                Text("Busser")
            }
            ForEach(groups, id: \.bus) { group in
                Section(group.bus) {
                    ForEach(group.modules) { module in
                        NavigationLink { ECUDetailView(module: module) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(module.acronym ?? "–").font(.subheadline.weight(.semibold))
                                    Text(module.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if let rq = module.requestID {
                                    Text(String(format: "%03X", rq)).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                VerificationBadge(verification: module.verification)
                            }
                        }
                    }
                }
            }
        }
        .listScreen()
        .searchable(text: $search, prompt: "Søk modul")
        .navigationTitle("ECU-utforsker")
    }
}

struct ECUDetailView: View {
    @Environment(AppModel.self) private var model
    let module: ECUModule
    @State private var identity: [UInt16: String] = [:]
    @State private var reading = false

    var body: some View {
        List {
            Section {
                Text(module.name).font(.headline)
                if let purpose = module.purpose { Text(purpose).font(.subheadline) }
                LabeledContent("Verifikasjon") { VerificationBadge(verification: module.verification) }
                LabeledContent("Verifisert på din bil", value: module.verifiedOnVehicle ? "Ja" : "Nei")
            }
            Section("Diagnose") {
                LabeledContent("Buss", value: module.bus ?? "Ukjent")
                if let rate = module.bitrateKbps { LabeledContent("Bitrate", value: "\(formatValue(rate)) kbit/s") }
                LabeledContent("Protokoll", value: module.diagProtocol ?? "Ukjent")
                if let rq = module.requestID, let rs = module.responseID {
                    LabeledContent("Forespørsel/svar", value: String(format: "0x%03X / 0x%03X", rq, rs))
                } else {
                    LabeledContent("Diagnose-ID", value: "Ikke funnet")
                }
                if let decision = model.policyDecision(for: module) {
                    LabeledContent("Policy (\(model.kind.policyTarget.rawValue))") {
                        Text(decision.allowed ? "Lesing tillatt" : "Blokkert")
                            .foregroundStyle(decision.allowed ? Theme.ok : Theme.caution)
                    }
                    if !decision.allowed {
                        Text(decision.reason).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let address = module.address, model.policyDecision(for: module)?.allowed == true {
                Section {
                    Button {
                        Task {
                            reading = true
                            identity = await model.identify(address)
                            reading = false
                        }
                    } label: {
                        HStack {
                            Text("Les identifikasjon (22 F1xx)")
                            Spacer()
                            if reading { ProgressView() }
                        }
                    }
                    .disabled(!model.isReady || reading)
                    ForEach(identity.keys.sorted(), id: \.self) { did in
                        LabeledContent(String(format: "%04X", did), value: identity[did] ?? "")
                            .font(.caption.monospaced())
                    }
                }
            }
            if !module.notes.isEmpty {
                Section("Notater") { Text(module.notes).font(.subheadline) }
            }
            Section("Kilder") {
                ForEach(module.sources, id: \.self) { SourceLink(title: URL(string: $0)?.host() ?? $0, source: $0) }
            }
        }
        .listScreen()
        .navigationTitle(module.acronym ?? "Modul")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct FeatureMatrixView: View {
    @Environment(AppModel.self) private var model

    private var groups: [(category: VehicleFeature.Category, features: [VehicleFeature])] {
        let order: [VehicleFeature.Category] = [.read, .control, .service, .routine, .configWrite, .flash, .security]
        return order.compactMap { category in
            let features = model.knowledge.features.features.filter { $0.category == category }
            return features.isEmpty ? nil : (category, features)
        }
    }

    var body: some View {
        List {
            Section {
                Text("Inspirert av funksjonene i SDD og IIDTool. Bare lesing er implementert. Resten er dokumentert med forutsetninger, risiko og gjenoppretting.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(groups, id: \.category) { group in
                Section(group.category.label) {
                    ForEach(group.features) { feature in
                        NavigationLink { FeatureDetailView(feature: feature) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(feature.function).font(.subheadline)
                                    Text(feature.ecu).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(feature.dcxSupport.label)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(color(feature.dcxSupport))
                            }
                        }
                    }
                }
            }
        }
        .listScreen()
        .navigationTitle("Funksjonsmatrise")
    }

    private func color(_ support: VehicleFeature.Support) -> Color {
        switch support {
        case .implemented: Theme.ok
        case .research: Theme.accent
        case .documentationOnly: .secondary
        case .blocked: Theme.caution
        case .never: Theme.danger
        }
    }
}

struct FeatureDetailView: View {
    let feature: VehicleFeature

    var body: some View {
        List {
            Section {
                Text(feature.function).font(.headline)
                Text(feature.purpose).font(.subheadline)
                LabeledContent("ECU", value: feature.ecu)
                LabeledContent("Kategori", value: feature.category.label)
                LabeledContent("DCX", value: feature.dcxSupport.label)
                LabeledContent("Policy-nivå", value: feature.policyLevel)
                LabeledContent("Sikker lesing", value: feature.safeRead ? "Ja" : "Nei")
                LabeledContent("Verifikasjon") { VerificationBadge(verification: feature.verification) }
            }
            Section("Dokumentert støtte") { ForEach(feature.documentedSupport, id: \.self) { Text($0) } }
            Section("Forutsetninger") { ForEach(feature.prerequisites, id: \.self) { Text($0) } }
            Section("Risiko") { Text(feature.risk) }
            Section("Gjenoppretting") { Text(feature.recovery) }
            if !feature.notes.isEmpty { Section("Notater") { Text(feature.notes) } }
            Section("Kilder") { ForEach(feature.sources, id: \.self) { SourceLink(title: URL(string: $0)?.host() ?? $0, source: $0) } }
        }
        .listScreen()
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ConfigurationDocsView: View {
    var body: some View {
        List {
            Section {
                Label("Kun dokumentasjon. DCX leser eller skriver aldri CCF mot bilen.", systemImage: "hand.raised.fill")
                    .foregroundStyle(Theme.caution)
            }
            Section("Hva CCF er") {
                Text("Car Configuration File inneholder konfigurasjonen alle ECU-er på CAN-nettene trenger. Én ECU kringkaster innholdet jevnlig, og andre ECU-er har en sikkerhetskopi.")
                VerificationBadge(verification: .documented)
            }
            Section("Hvem eier CCF på D4") {
                Text("GAP lister «HSCAN/MSCAN CCF Msg Frequency» under BCM. Det tyder på at BCM kringkaster CCF på begge busser.")
                VerificationBadge(verification: .hypothesis)
            }
            Section("Risiko ved endring") {
                Text("Verktøy som skriver CCF slår av motoren, krever over 11,5 V, og kan slette feilkoder, radiominne og vindusinnlæring. En feil endring kan gjøre bilen ubrukelig.")
                VerificationBadge(verification: .documented)
            }
            Section("Trygg vei") {
                Text("Ta sikkerhetskopi med et etablert verktøy (IIDTool, SDD) før endringer. Endringer gjøres med det verktøyet, ikke med DCX.")
            }
            Section("Kilder") {
                SourceLink(title: "GAP IIDTool-manual V21", source: "https://www.fullfatrr.com/gallery/albums/userpics/10672/IIDToolV3.00.pdf")
                SourceLink(title: "GAP IIDTool", source: "https://www.gap-diagnostic.com/products/iidtool/")
            }
        }
        .listScreen()
        .navigationTitle("Konfigurasjon (CCF)")
    }
}
