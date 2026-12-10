import DCXCore
import DCXTransport
import SwiftData
import SwiftUI

struct MaintenanceView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \MaintenanceTask.title) private var tasks: [MaintenanceTask]
    @State private var editing: MaintenanceTask?
    @State private var showNew = false

    static let templates = ["Motorolje og filter", "Drivstoffilter", "Luftfilter", "Kupéfilter", "Bremsevæske",
                            "Kjølevæske", "Girolje", "Fordelerkasse og differensialer", "Luftfjæring – visuell kontroll",
                            "Batteritest"]

    var body: some View {
        List {
            Section {
                Text("Intervaller hentes fra servicehefte eller verksted. DCX foreslår ikke intervaller.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(tasks) { task in
                Button { editing = task } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title).foregroundStyle(.primary)
                            Text(subtitle(task)).font(.caption).foregroundStyle(task.isOverdue ? Theme.danger : .secondary)
                        }
                        Spacer()
                        if task.isOverdue { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.danger) }
                    }
                }
            }
            .onDelete { offsets in offsets.map { tasks[$0] }.forEach(context.delete) }
            if tasks.isEmpty {
                Section("Forslag") {
                    ForEach(Self.templates, id: \.self) { title in
                        Button("Legg til «\(title)»") { context.insert(MaintenanceTask(title: title)) }
                    }
                }
            }
        }
        .listScreen()
        .navigationTitle("Vedlikehold")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Ny", systemImage: "plus") { showNew = true }
            }
        }
        .sheet(item: $editing) { MaintenanceEditor(task: $0) }
        .sheet(isPresented: $showNew) {
            MaintenanceEditor(task: nil)
        }
    }

    private func subtitle(_ task: MaintenanceTask) -> String {
        var parts: [String] = []
        if let last = task.lastDate { parts.append("Sist: \(last.formatted(date: .abbreviated, time: .omitted))") }
        if let km = task.lastKm { parts.append("\(km) km") }
        if let due = task.dueDate { parts.append("Neste: \(due.formatted(date: .abbreviated, time: .omitted))") }
        return parts.isEmpty ? "Ikke registrert" : parts.joined(separator: " · ")
    }
}

struct MaintenanceEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let task: MaintenanceTask?
    @State private var title = ""
    @State private var intervalMonths = ""
    @State private var intervalKm = ""
    @State private var lastKm = ""
    @State private var lastDate = Date.now
    @State private var hasLastDate = false
    @State private var notes = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Tittel", text: $title)
                Section("Intervall (fra servicehefte)") {
                    TextField("Måneder", text: $intervalMonths).keyboardType(.numberPad)
                    TextField("Kilometer", text: $intervalKm).keyboardType(.numberPad)
                }
                Section("Sist utført") {
                    Toggle("Registrert", isOn: $hasLastDate)
                    if hasLastDate {
                        DatePicker("Dato", selection: $lastDate, displayedComponents: .date)
                        TextField("Kilometerstand", text: $lastKm).keyboardType(.numberPad)
                    }
                }
                Section("Notater") { TextField("Notater", text: $notes, axis: .vertical) }
            }
            .navigationTitle(task == nil ? "Ny oppgave" : "Rediger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Avbryt") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lagre") { save() }.disabled(title.isEmpty)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let task else { return }
        title = task.title
        intervalMonths = task.intervalMonths.map(String.init) ?? ""
        intervalKm = task.intervalKm.map(String.init) ?? ""
        lastKm = task.lastKm.map(String.init) ?? ""
        hasLastDate = task.lastDate != nil
        lastDate = task.lastDate ?? .now
        notes = task.notes
    }

    private func save() {
        let target = task ?? MaintenanceTask(title: title)
        target.title = title
        target.intervalMonths = Int(intervalMonths)
        target.intervalKm = Int(intervalKm)
        target.lastDate = hasLastDate ? lastDate : nil
        target.lastKm = hasLastDate ? Int(lastKm) : nil
        target.notes = notes
        if task == nil { context.insert(target) }
        dismiss()
    }
}

struct ReportsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var context
    @Query(sort: \ScanReport.date, order: .reverse) private var reports: [ScanReport]
    @State private var includeVIN = false

    var body: some View {
        List {
            Section {
                Toggle("Ta med full VIN", isOn: $includeVIN)
                Button("Lag rapport nå") {
                    let findings = model.findings
                    context.insert(ScanReport(linkKind: model.kind.title, faultCount: model.faults.count,
                                              headline: findings.first?.title ?? "Ingen funn",
                                              markdown: model.reportMarkdown(includeVIN: includeVIN)))
                }
                .disabled(model.lastRead == nil)
            } footer: {
                Text(model.lastRead == nil ? "Les feilkoder først." : "Rapporten lagres lokalt og kan deles som tekst.")
            }
            Section("Lagrede") {
                ForEach(reports) { report in
                    NavigationLink {
                        ScrollView {
                            Text(report.markdown).font(.footnote.monospaced()).textSelection(.enabled).padding()
                        }
                        .screenBackground()
                        .toolbar { ShareLink(item: report.markdown) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(report.date, format: .dateTime.day().month().year().hour().minute())
                            Text("\(report.faultCount) feilkoder · \(report.headline) · \(report.linkKind)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .onDelete { offsets in offsets.map { reports[$0] }.forEach(context.delete) }
            }
        }
        .listScreen()
        .navigationTitle("Rapporter")
    }
}

struct SettingsView: View {
    @State private var apiKey = Keychain.get(AppModel.Keys.apiKey) ?? ""
    @State private var psk = Keychain.get(AppModel.Keys.psk) ?? ""
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                SecureField("API-nøkkel", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Claude (valgfritt)")
            } footer: {
                Text("Lagres i nøkkelringen på denne enheten. Bare feilkoder, målinger og lokale funn sendes, VIN bare hvis du slår det på. Svarene vises som forklaring og sendes aldri til bilen.")
            }
            Section {
                SecureField("64 heks-tegn", text: $psk)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
            } header: {
                Text("Gateway-nøkkel (PSK)")
            } footer: {
                Text("Tom = offentlig lab-nøkkel, bare for emulator og benk. Samme nøkkel må ligge i gatewayens NVS.")
            }
            Section {
                Button("Lagre") {
                    Keychain.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: AppModel.Keys.apiKey)
                    let cleaned = psk.trimmingCharacters(in: .whitespacesAndNewlines)
                    Keychain.set(cleaned.count == 64 && [UInt8](hex: cleaned) != nil ? cleaned : nil, for: AppModel.Keys.psk)
                    saved = true
                }
                if saved { Label("Lagret", systemImage: "checkmark").foregroundStyle(Theme.ok) }
            }
            Section("Om") {
                LabeledContent("Versjon", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                Text("Discovery Control X er et privat forsknings- og diagnoseverktøy. Det er ikke tilknyttet eller godkjent av bilprodusenten.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .listScreen()
        .navigationTitle("Innstillinger")
    }
}
