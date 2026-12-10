import DCXCore
import DCXTransport
import SwiftUI

struct ConnectionView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                ForEach(LinkKind.allCases) { kind in
                    Button {
                        model.select(kind)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.title).foregroundStyle(.primary)
                                Text(kind.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.kind == kind { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                    }
                }
            } header: {
                Text("Kilde")
            } footer: {
                Text("Simulator brukes mot policy-målet «simulator». Alle andre kilder regnes som bilen og får full sikkerhetspolicy.")
            }

            if model.kind == .gatewayTCP {
                Section("Emulator-adresse") {
                    TextField("Vert", text: $model.tcpHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Start emulatoren med: python3 -m dcxlab serve").font(.caption.monospaced())
                }
            }

            Section("Status") {
                LabeledContent("Tilstand") { StatusPill(state: model.linkState) }
                if let firmware = model.link?.firmware { LabeledContent("Fastvare", value: firmware) }
                LabeledContent("Passiv lytting", value: model.link?.supportsPassiveCapture == true ? "Ja" : "Nei")
                if let note = model.reconnectNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                if let error = model.lastError { Text(error).font(.caption).foregroundStyle(Theme.danger) }
                Toggle("Koble til automatisk igjen", isOn: $model.autoReconnect)
                if model.wantsConnection {
                    Button("Koble fra", role: .destructive) { model.disconnect() }
                } else {
                    Button("Koble til") { model.connect() }
                }
            }

            if model.kind == .gatewayBLE || model.kind == .gatewayTCP {
                Section {
                    LabeledContent("Nøkkel", value: model.usingLabPSK ? "Lab-nøkkel" : "Egen nøkkel")
                } header: {
                    Text("Gateway-autentisering")
                } footer: {
                    Text(model.usingLabPSK
                         ? "Lab-nøkkelen er offentlig og bare for emulator og benk. Legg inn egen nøkkel under Innstillinger før gatewayen monteres i bilen."
                         : "HMAC-SHA256 med egen nøkkel, i tillegg til BLE-paring med LE Secure Connections.")
                }
            }

            if model.kind == .gatewayBLE || model.kind == .elm327BLE {
                Section {
                    Button("Glem lagret enhet") {
                        BLEChannel(profile: model.kind == .gatewayBLE ? .dcxGateway : .elm327).forgetDevice()
                    }
                } footer: {
                    Text("I bakgrunnen holder iOS forbindelsen via Core Bluetooth. Appen vekkes ved data og gjenopprettes etter omstart, men ikke etter at den er tvunget avsluttet. Gatewayen logger lokalt og synkroniserer senere.")
                }
            }
        }
        .listScreen()
        .navigationTitle("Tilkobling")
    }
}
