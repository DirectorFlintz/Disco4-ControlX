import DCXCore
import DCXTransport
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @Binding var tab: AppTab

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    vehicleCard
                    if model.kind == .simulator { simulatorBanner }
                    statusLink
                    metrics
                    faultCard
                    mechanicCard
                    if let status = model.link?.gatewayStatus { gatewayCard(status) }
                    Text("DCX leser bare data fra bilen. Styring av komfortfunksjoner er sperret til bryter-meldingen er tatt opp og verifisert på din bil. Skriving, koding og sikkerhetsfunksjoner er alltid sperret.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .screenBackground()
            .navigationTitle("Oversikt")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { StatusPill(state: model.linkState) }
            }
        }
    }

    private var statusLink: some View {
        NavigationLink { VehicleStatusView() } label: {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: "car.side.lock.open").font(.title2).foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Status og styring").font(.headline)
                        Text("Dører, vinduer, lys, luftfjæring, bremser og varmer")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var vehicleCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Discovery 4").font(.title2.weight(.bold))
                        Text("2016 · 3.0 TDV6 · \(model.knowledge.ecus.vehicle.market)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "car.side.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                }
                if let vin = model.vin {
                    LabeledContent("VIN") {
                        Text(vin).font(.footnote.monospaced())
                    }
                }
                Divider().overlay(.white.opacity(0.08))
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.kind.title).font(.subheadline.weight(.semibold))
                        Text(model.reconnectNote ?? model.lastError ?? model.linkState.label)
                            .font(.caption)
                            .foregroundStyle(model.lastError == nil ? Color.secondary : Theme.danger)
                            .lineLimit(2)
                    }
                    Spacer()
                    if model.wantsConnection {
                        Button("Koble fra", role: .destructive) { model.disconnect() }
                            .buttonStyle(.bordered)
                    } else {
                        Button("Koble til") { model.connect() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }

    private var simulatorBanner: some View {
        Label("Simulatormodus: verdier og feilkoder er syntetiske.", systemImage: "testtube.2")
            .font(.footnote.weight(.medium))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.alpine.opacity(0.22), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private var metrics: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: "Live")
                Spacer()
                Button(model.liveRunning ? "Stopp" : "Start live") {
                    if model.liveRunning { model.stopLive() } else { model.startLive() }
                }
                .font(.footnote.weight(.semibold))
                .disabled(!model.isReady)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                MetricTile(title: "Turtall", value: model.latest(0x0C), unit: "rpm", symbol: "gauge.with.needle")
                MetricTile(title: "Kjølevæske", value: model.latest(0x05), unit: "°C", symbol: "thermometer.medium")
                MetricTile(title: "Spenning", value: model.latest(0x42), unit: "V", symbol: "minus.plus.batteryblock")
                MetricTile(title: "Fart", value: model.latest(0x0D), unit: "km/t", symbol: "speedometer")
            }
        }
    }

    private var faultCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionLabel(text: "Feilkoder")
                    Spacer()
                    if let date = model.lastRead {
                        Text(date, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.lastRead == nil {
                    Text("Ikke lest ennå.").foregroundStyle(.secondary)
                } else if model.faults.isEmpty {
                    Label("Ingen feilkoder funnet", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.ok)
                } else {
                    ForEach(model.faults.prefix(3), id: \.self) { fault in
                        HStack(alignment: .firstTextBaseline) {
                            Text(fault.code).font(.subheadline.monospaced().weight(.semibold))
                            Text(model.knowledge.dtcs.lookup(fault.code)?.descriptionNo ?? "Produsentspesifikk")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(fault.module).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if model.faults.count > 3 {
                        Button("Vis alle \(model.faults.count)") { tab = .diagnostics }.font(.footnote)
                    }
                }
                Button {
                    Task { await model.readAll() }
                } label: {
                    Label(model.busy ? "Leser …" : "Les feilkoder", systemImage: "arrow.down.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!model.isReady || model.busy)
            }
        }
    }

    private var mechanicCard: some View {
        let top = model.findings.first
        return Button {
            tab = .mechanic
        } label: {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: top?.severity.symbol ?? "wrench.and.screwdriver")
                        .font(.title2)
                        .foregroundStyle(top?.severity.color ?? Theme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        SectionLabel(text: "AI-mekaniker")
                        Text(top?.title ?? "Ingen data").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text("\(model.findings.count) funn med kilder").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func gatewayCard(_ status: GatewayStatus) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(text: "Gateway")
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Batteri").foregroundStyle(.secondary)
                        Text(Double(status.batteryMillivolts) / 1000, format: .number.precision(.fractionLength(2))) + Text(" V")
                    }
                    GridRow {
                        Text("Buffer").foregroundStyle(.secondary)
                        Text("\(status.bufferPercent) %")
                    }
                    GridRow {
                        Text("Mottatt").foregroundStyle(.secondary)
                        Text("\(status.rxFrames) rammer")
                    }
                    GridRow {
                        Text("Logg").foregroundStyle(.secondary)
                        Text("\(status.logRecords) poster")
                    }
                }
                .font(.subheadline.monospacedDigit())
            }
        }
    }
}
