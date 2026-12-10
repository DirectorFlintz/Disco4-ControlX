import DCXCore
import DCXTransport
import SwiftUI

/// Every catalogued body/powertrain signal grouped by system, plus policy-v2 controls.
/// Simulator values are synthetic. Vehicle values appear only for signals verified on this car.
struct VehicleStatusView: View {
    @Environment(AppModel.self) private var model
    @State private var pending: VehicleControl?

    var body: some View {
        List {
            headerSection
            ForEach(SignalCatalog.systemOrder, id: \.self) { system in
                Section(model.signals.systems[system] ?? system) {
                    ForEach(model.signals.signals(in: system)) { SignalRow(signal: $0) }
                    ForEach(model.controls.controls.filter { $0.system == system && !$0.isAutomation }) { control in
                        ControlRow(control: control) { pending = control }
                    }
                }
            }
            automationSection
            refusedSection
            if !model.controlLog.isEmpty { logSection }
        }
        .listScreen()
        .navigationTitle("Status og styring")
        .confirmationDialog(pending?.name ?? "", isPresented: isConfirming, titleVisibility: .visible, presenting: pending) { control in
            if control.preconditions.contains("outdoors_confirmed") {
                Button("Bilen står ute – send") { send(control, confirmations: ["outdoors"]) }
            } else {
                Button("Send til \(model.link?.policyTarget == .simulator ? "simulatoren" : "bilen")") { send(control) }
            }
            Button("Avbryt", role: .cancel) {}
        } message: { control in
            Text(control.risk)
        }
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    private func send(_ control: VehicleControl, confirmations: Set<String> = []) {
        Task { await model.sendControl(control.id, confirmed: true, confirmations: confirmations) }
    }

    @ViewBuilder private var headerSection: some View {
        Section {
            if !model.isReady {
                NotConnectedCard().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.capturing ? "Lytter på bussen" : "Lytter ikke").font(.headline)
                        Text(model.signalProfile == .simulator ? "Simulatorprofil" : "Bilprofil")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.link?.supportsPassiveCapture == true {
                        Button(model.capturing ? "Stopp" : "Start lytting") {
                            Task { if model.capturing { await model.stopCapture() } else { await model.startCapture() } }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        } footer: {
            Text(model.signalProfile == .simulator
                 ? "Verdiene er syntetiske og kommer fra simulatoren. De sier ingenting om bilen din."
                 : "Status leses passivt fra bussen og krever DCX-gatewayen. Et signal vises først når det er funnet og bekreftet på din bil. Trykk «Finn signal» for å lete etter det.")
        }
    }

    private var automationSection: some View {
        @Bindable var model = model
        let canEnable = model.link?.policyTarget == .simulator
            || model.controls["eas_access"]?.status == .vehicleVerified
        return Section {
            Toggle(isOn: $model.autoAccess.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatisk tilgangshøyde")
                    Text("Når bilen står stille i P med parkeringsbremsen på").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!canEnable)
        } header: {
            Text("Automatikk")
        } footer: {
            Text("Bilen senker seg uten at du trykker, én gang hver gang du setter bilen i park. Slår du den på mens bilen står parkert, skjer ingenting før neste parkering. Sjekk at ingen er under eller inntil bilen. I appen kjører dette bare mens appen er åpen. På bilen skal automatikken ligge i gatewayen, og den er sperret til høydebryteren er tatt opp og verifisert.")
        }
    }

    private var refusedSection: some View {
        Section {
            ForEach(model.controls.refused) { refused in
                VStack(alignment: .leading, spacing: 4) {
                    Label(refused.name, systemImage: "nosign").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.danger)
                    Text(refused.reason).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Gjøres ikke av DCX")
        }
    }

    private var logSection: some View {
        Section("Styringslogg") {
            ForEach(model.controlLog.suffix(12).reversed()) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(entry.control) · \(entry.origin)").font(.subheadline.weight(.semibold))
                    Text(entry.outcome).font(.caption).foregroundStyle(.secondary)
                    Text(entry.date, style: .time).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

private struct SignalRow: View {
    @Environment(AppModel.self) private var model
    let signal: VehicleSignal

    var body: some View {
        let profile = model.signalProfile
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(signal.name)
                if profile == .simulator {
                    SimulatedBadge()
                } else {
                    VerificationBadge(verification: signal.vehicleVerification)
                }
            }
            Spacer()
            if signal.layout(profile) == nil {
                NavigationLink { SignalFinderView(signal: signal) } label: {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Ikke funnet ennå").font(.subheadline).foregroundStyle(.secondary)
                        Text("Finn signal").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                }
                .fixedSize()
            } else {
                Text(display(model.status.value(signal.id)))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(model.status.value(signal.id) == nil ? .secondary : .primary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func display(_ value: Double?) -> String {
        guard let value, signal.kind == .number else { return signal.label(value) }
        return signal.unit.isEmpty ? formatValue(value) : "\(formatValue(value)) \(signal.unit)"
    }
}

private struct ControlRow: View {
    @Environment(AppModel.self) private var model
    let control: VehicleControl
    let action: () -> Void

    var body: some View {
        let needsOutdoors: Set<String> = control.preconditions.contains("outdoors_confirmed") ? ["outdoors"] : []
        let decision = model.controlDecision(control.id, confirmations: needsOutdoors)
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Label(control.name, systemImage: "hand.tap").font(.subheadline.weight(.semibold))
                    Text("På bilen: \(model.controls.statuses[control.status.rawValue] ?? control.status.rawValue)")
                        .font(.caption2).foregroundStyle(.secondary)
                    if !decision.allowed {
                        Text(friendly(([decision.reason] + decision.failed).joined(separator: " · ")))
                            .font(.caption).foregroundStyle(Theme.caution)
                    }
                }
                Spacer()
                if model.sendingControl == control.id { ProgressView() }
            }
        }
        .disabled(!decision.allowed || model.sendingControl != nil)
    }

    /// Policy reasons use catalog keys so they match the shared vectors; show Norwegian names instead.
    private func friendly(_ text: String) -> String {
        var out = text
        for (key, name) in model.controls.preconditions { out = out.replacingOccurrences(of: "\(key) er ikke oppfylt", with: "\(name.lowercased()): nei") }
        for signal in model.signals.signals { out = out.replacingOccurrences(of: signal.id, with: signal.name.lowercased()) }
        return out.prefix(1).uppercased() + out.dropFirst()
    }
}

struct SimulatedBadge: View {
    var body: some View {
        Text("Simulert")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(Theme.alpine)
            .background(Theme.alpine.opacity(0.15), in: .capsule)
            .accessibilityLabel("Simulert verdi, ikke fra bilen")
    }
}
