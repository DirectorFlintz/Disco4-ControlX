import DCXCore
import DCXTransport
import Foundation
import Observation
import os

struct LiveSample: Identifiable, Hashable {
    let id = UUID()
    let time: Date
    let value: Double
}

/// App state and the only place the UI reaches the vehicle. Every request goes through
/// `DiagnosticEngine`, which applies `DiagnosticPolicy` before anything leaves the phone.
@Observable
final class AppModel {
    let knowledge = VehicleKnowledge.bundled
    let mechanic = MechanicEngine()
    let catalog = PIDCatalog.standard
    @ObservationIgnored private let logger = Logger(subsystem: "no.dcx.DiscoveryControlX", category: "app")
    @ObservationIgnored private let defaults = UserDefaults.standard

    enum Keys {
        static let kind = "linkKind"
        static let host = "tcpHost"
        static let connectedBefore = "connectedBefore"
        static let apiKey = "anthropicAPIKey"
        static let psk = "gatewayPSK"
    }

    // MARK: Connection

    var kind: LinkKind {
        didSet { defaults.set(kind.rawValue, forKey: Keys.kind) }
    }
    var tcpHost: String {
        didSet { defaults.set(tcpHost, forKey: Keys.host) }
    }
    var autoReconnect = true
    private(set) var link: (any VehicleLink)?
    private(set) var wantsConnection = false
    private(set) var reconnectNote: String?
    var lastError: String?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var attempt = 0

    // MARK: Vehicle data

    private(set) var vin: String?
    private(set) var faults: [VehicleSnapshot.FaultCode] = []
    private(set) var reachableModules: [String: Bool] = [:]
    private(set) var lastRead: Date?
    private(set) var busy = false
    var livePIDs: [UInt8] = [0x0C, 0x05, 0x42, 0x0D, 0x23, 0x0B, 0x5C, 0x2F]
    private(set) var samples: [UInt8: [LiveSample]] = [:]
    private(set) var supportedPIDs: Set<UInt8>?
    private(set) var liveRunning = false
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    private(set) var labValues: [String: Double] = [:]

    // Live recording & favourites (read-only: these only store values that were already read).
    @ObservationIgnored private let recordStore = LiveRecordingStore(
        directory: URL.applicationSupportDirectory.appendingPathComponent("DCXRecordings", isDirectory: true))
    private(set) var recordings: [LiveRecording] = []
    private(set) var favorites: [FavoriteSet] = []
    private(set) var recording = false
    private(set) var recordCount = 0
    @ObservationIgnored private var recordStart: Date?
    @ObservationIgnored private var recordBuffer: [RecordedSample] = []

    private(set) var frames: [CANFrame] = []
    private(set) var capturing = false
    private(set) var exchanges: [DiagnosticExchange] = []

    // Status (policy v2 signal catalog) and controls
    let signals = SignalCatalog.bundled
    let controls = ControlCatalog.bundled
    private(set) var status = StatusTracker(profile: .simulator)
    private(set) var markers: [Double] = []
    private(set) var controlLog: [ControlLogEntry] = []
    private(set) var sendingControl: String?
    @ObservationIgnored private var lastSent: [String: Double] = [:]
    var autoAccess = AutoAccess(enabled: false)

    static let maxFrames = 30_000
    static let maxSamples = 150
    static let maxRecordings = 50

    init() {
        kind = LinkKind(rawValue: UserDefaults.standard.string(forKey: Keys.kind) ?? "") ?? .simulator
        tcpHost = UserDefaults.standard.string(forKey: Keys.host) ?? "127.0.0.1"
        status = StatusTracker(profile: signalProfile)
        recordings = recordStore.loadAll()
        favorites = recordStore.loadFavorites()
    }

    var linkState: LinkState { link?.state ?? .disconnected }
    var isReady: Bool { linkState.isReady }
    var policy: DiagnosticPolicy { DiagnosticPolicy(verifiedModuleIDs: knowledge.ecus.verifiedRequestIDs) }

    var engine: DiagnosticEngine? {
        guard let link, link.state.isReady else { return nil }
        return DiagnosticEngine(transport: link, policy: policy, target: link.policyTarget,
                                onExchange: { [weak self] exchange in
                                    Task { @MainActor in self?.record(exchange) }
                                })
    }

    var gatewayPSK: [UInt8] {
        if let hex = Keychain.get(Keys.psk), let key = [UInt8](hex: hex), key.count == 32 { return key }
        return GatewayEmulatorCore.labPSK
    }

    var usingLabPSK: Bool { gatewayPSK == GatewayEmulatorCore.labPSK }

    func connectOnLaunchIfAppropriate() {
        guard link == nil else { return }
        if kind == .simulator || defaults.bool(forKey: Keys.connectedBefore) { connect() }
    }

    func connect() {
        wantsConnection = true
        attempt = 0
        if kind != .simulator { defaults.set(true, forKey: Keys.connectedBefore) }
        Task { await establish() }
        startWatchdog()
    }

    func disconnect() {
        wantsConnection = false
        watchdog?.cancel()
        watchdog = nil
        stopRecording()
        stopLive()
        capturing = false
        link?.disconnect()
        link = nil
        reconnectNote = nil
    }

    func select(_ newKind: LinkKind) {
        guard newKind != kind else { return }
        let reconnect = wantsConnection
        disconnect()
        kind = newKind
        vin = nil
        faults = []
        samples = [:]
        supportedPIDs = nil
        labValues = [:]
        status = StatusTracker(profile: signalProfile)
        markers = []
        autoAccess.enabled = false
        if reconnect { connect() }
    }

    private func makeLink() -> any VehicleLink {
        switch kind {
        case .simulator:
            return SimulatedLink()
        case .gatewayTCP:
            return DCXLinkClient(channel: TCPChannel(host: tcpHost, port: 7070), psk: gatewayPSK, kind: .gatewayTCP)
        case .gatewayBLE:
            return DCXLinkClient(channel: BLEChannel(profile: .dcxGateway), psk: gatewayPSK, kind: .gatewayBLE)
        case .elm327BLE:
            return ELM327Link(channel: BLEChannel(profile: .elm327))
        }
    }

    private func establish() async {
        link?.disconnect()
        let newLink = makeLink()
        newLink.onFrames = { [weak self] batch in self?.appendFrames(batch) }
        link = newLink
        lastError = nil
        do {
            try await newLink.connect()
            attempt = 0
            reconnectNote = nil
            logger.info("connected via \(self.kind.rawValue, privacy: .public)")
        } catch {
            lastError = error.localizedDescription
            logger.error("connect failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Reconnects with exponential backoff (1–30 s). Never for the simulator, never after the user
    /// disconnected. Background operation relies on Core Bluetooth state restoration, not on this loop.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                guard self.wantsConnection, self.autoReconnect, self.kind != .simulator else { continue }
                switch self.linkState {
                case .failed, .disconnected:
                    let delay = min(30, 1 << min(self.attempt, 5))
                    self.attempt += 1
                    self.reconnectNote = "Ny tilkobling om \(delay) s (forsøk \(self.attempt))"
                    try? await Task.sleep(for: .seconds(delay))
                    if self.wantsConnection, !Task.isCancelled { await self.establish() }
                default:
                    break
                }
            }
        }
    }

    // MARK: Diagnostics

    /// Gateways must be in DIAG_READ before requests. Leaves passive capture.
    private func prepareDiagnostics() async {
        guard let link else { return }
        capturing = false
        do {
            try await link.setMode(.diagRead)
        } catch {
            lastError = error.localizedDescription
        }
    }

    var candidateModules: [ModuleAddress] {
        var list = [ModuleAddress(name: "ECM", requestID: 0x7E0, responseID: 0x7E8),
                    ModuleAddress(name: "TCM", requestID: 0x7E1, responseID: 0x7E9)]
        if kind == .simulator {
            list += [("ABS", 0x6A0), ("RAS", 0x6A1), ("BCM", 0x6A2), ("IPC", 0x6A3)].map {
                ModuleAddress(name: $0.0, requestID: UInt32($0.1), responseID: UInt32($0.1) + 8)
            }
        } else {
            list += knowledge.ecus.modules.filter(\.verifiedOnVehicle).compactMap(\.address)
        }
        return list
    }

    func moduleName(responseID: UInt32) -> String {
        candidateModules.first { $0.responseID == responseID }?.name
            ?? knowledge.module(responseID: responseID)?.acronym
            ?? String(format: "0x%03X", responseID)
    }

    func readAll() async {
        guard let engine else {
            lastError = DiagnosticError.notConnected.localizedDescription
            return
        }
        busy = true
        defer { busy = false }
        await prepareDiagnostics()
        if let vin = try? await engine.readVIN() { self.vin = vin }

        var found: [VehicleSnapshot.FaultCode] = []
        var reach: [String: Bool] = [:]
        for module in candidateModules {
            do {
                let dtcs = try await engine.readModuleDTCs(module)
                reach[module.name] = true
                found += dtcs.map { .init(module: module.name, code: $0.fullCode, status: $0.status, source: "UDS 19 02") }
            } catch {
                reach[module.name] = false
            }
        }
        if let obd = try? await engine.readOBDFaults() {
            for (sourceName, table) in [("OBD 03 (lagret)", obd.stored), ("OBD 07 (ventende)", obd.pending)] {
                for (rx, codes) in table.sorted(by: { $0.key < $1.key }) {
                    let name = moduleName(responseID: rx)
                    for code in codes where !found.contains(where: { $0.module == name && $0.code.hasPrefix(code) }) {
                        found.append(.init(module: name, code: code, source: sourceName))
                    }
                }
            }
        }
        faults = found
        reachableModules = reach
        lastRead = .now
    }

    func detectSupportedPIDs() async {
        guard let engine else { return }
        await prepareDiagnostics()
        do {
            supportedPIDs = Set(try await engine.supportedPIDs())
        } catch {
            lastError = error.localizedDescription
        }
    }

    func identify(_ module: ModuleAddress) async -> [UInt16: String] {
        guard let engine else { return [:] }
        await prepareDiagnostics()
        return await engine.identify(module)
    }

    func policyDecision(for module: ECUModule) -> DiagnosticPolicy.Decision? {
        guard let requestID = module.requestID else { return nil }
        return policy.evaluate(target: kind.policyTarget, txID: requestID, request: [0x22, 0xF1, 0x88])
    }

    // MARK: Live data

    func startLive() {
        guard liveTask == nil else { return }
        liveRunning = true
        liveTask = Task { [weak self] in
            await self?.prepareDiagnostics()
            while !Task.isCancelled {
                guard let self else { return }
                if let engine = self.engine {
                    for pid in self.livePIDs where !Task.isCancelled {
                        if case .number(let value, _)? = try? await engine.readPID(pid) {
                            self.append(pid: pid, value: value)
                        }
                    }
                    if self.kind == .simulator { await self.readLabValues(engine) }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    func stopLive() {
        liveTask?.cancel()
        liveTask = nil
        liveRunning = false
    }

    func toggle(pid: UInt8) {
        if let index = livePIDs.firstIndex(of: pid) {
            livePIDs.remove(at: index)
        } else {
            livePIDs.append(pid)
        }
    }

    private func append(pid: UInt8, value: Double) {
        var series = samples[pid, default: []]
        series.append(LiveSample(time: .now, value: value))
        if series.count > Self.maxSamples { series.removeFirst(series.count - Self.maxSamples) }
        samples[pid] = series
        if recording {
            recordBuffer.append(RecordedSample(pid: pid, time: .now, value: value))
            recordCount = recordBuffer.count
        }
    }

    // MARK: Recording (read-only: saves live values that were already read)

    var recordingSource: String { kind == .simulator ? "simulator" : "kjøretøy" }

    func startRecording() {
        guard !recording else { return }
        if !liveRunning { startLive() }
        recordBuffer = []
        recordCount = 0
        recordStart = .now
        recording = true
    }

    @discardableResult
    func stopRecording(name: String? = nil) -> LiveRecording? {
        guard recording, let start = recordStart else { return nil }
        recording = false
        recordStart = nil
        guard !recordBuffer.isEmpty else { return nil }
        let typed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = typed.isEmpty ? Self.recordingDateFormatter.string(from: start) : typed
        let rec = LiveRecording(name: title, startedAt: start, endedAt: .now, source: recordingSource,
                                samples: recordBuffer)
        recordBuffer = []
        do {
            try recordStore.save(rec)
            recordings.insert(rec, at: 0)
            while recordings.count > Self.maxRecordings, let last = recordings.last {
                try? recordStore.delete(id: last.id)
                recordings.removeLast()
            }
        } catch {
            lastError = "kunne ikke lagre opptak: \(error.localizedDescription)"
        }
        return rec
    }

    /// Stop recording without saving (user chose to discard).
    func cancelRecording() {
        recording = false
        recordStart = nil
        recordBuffer = []
        recordCount = 0
    }

    func deleteRecording(_ rec: LiveRecording) {
        try? recordStore.delete(id: rec.id)
        recordings.removeAll { $0.id == rec.id }
    }

    func renameRecording(_ rec: LiveRecording, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = recordings.firstIndex(where: { $0.id == rec.id }) else { return }
        var copy = recordings[i]
        copy.name = trimmed
        recordings[i] = copy
        try? recordStore.save(copy)
    }

    // MARK: Favourite PID sets (IIDControl-style saved value lists)

    func saveFavorite(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !livePIDs.isEmpty else { return }
        favorites.append(FavoriteSet(name: trimmed, pids: livePIDs))
        persistFavorites()
    }

    func applyFavorite(_ fav: FavoriteSet) { livePIDs = fav.pids }

    func deleteFavorite(_ fav: FavoriteSet) {
        favorites.removeAll { $0.id == fav.id }
        persistFavorites()
    }

    private func persistFavorites() {
        do { try recordStore.saveFavorites(favorites) }
        catch { lastError = "kunne ikke lagre favoritt: \(error.localizedDescription)" }
    }

    static let recordingDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d. MMM HH:mm"
        f.locale = Locale(identifier: "nb_NO")
        return f
    }()

    /// Simulator-only research DIDs. They exist to exercise the UI and are labelled as such.
    private func readLabValues(_ engine: DiagnosticEngine) async {
        let ecm = ModuleAddress(name: "ECM", requestID: 0x7E0, responseID: 0x7E8)
        let ras = ModuleAddress(name: "RAS", requestID: 0x6A1, responseID: 0x6A9)
        if let value = try? await engine.readDID(0xDD01, from: ecm), value.count == 2 {
            labValues["Sotbelastning %"] = Double(UInt16(value[0]) << 8 | UInt16(value[1])) / 10
        }
        for (index, corner) in ["VF", "HF", "VB", "HB"].enumerated() {
            if let value = try? await engine.readDID(0xDD20 + UInt16(index), from: ras), value.count == 2 {
                labValues["Høyde \(corner) mm"] = Double(Int(UInt16(value[0]) << 8 | UInt16(value[1])) - 32768)
            }
        }
    }

    func latest(_ pid: UInt8) -> Double? { samples[pid]?.last?.value }

    // MARK: Passive CAN

    private func appendFrames(_ batch: [CANFrame]) {
        frames.append(contentsOf: batch)
        if frames.count > Self.maxFrames { frames.removeFirst(frames.count - Self.maxFrames) }
        status.feed(batch)
        if let target = link?.policyTarget, autoAccess.update(target: target, state: status.readings) {
            Task { await sendControl("eas_access", confirmed: true, origin: "automatikk") }
        }
    }

    func startCapture() async {
        guard let link, link.supportsPassiveCapture else {
            lastError = "Valgt tilkobling støtter ikke passiv lytting."
            return
        }
        stopLive()
        do {
            try await link.setMode(.passive)
            capturing = true
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stopCapture() async {
        capturing = false
        try? await link?.setMode(.idle)
    }

    func clearFrames() {
        frames.removeAll()
        markers.removeAll()
    }

    // MARK: Status and controls (policy v2)

    /// Simulator frames are decoded with the synthetic layouts; every real link uses the vehicle profile,
    /// which stays empty until a signal is found and verified on the car.
    var signalProfile: SignalProfile { kind == .simulator ? .simulator : .vehicle }

    /// Marks "I did something now" on the capture clock, for `SignalDiscovery`.
    func addMarker() {
        guard let time = frames.last?.timestamp else { return }
        markers.append(time)
    }

    func clearMarkers() { markers.removeAll() }

    var signalCandidates: [SignalCandidate] { SignalDiscovery.candidates(frames, markers: markers) }

    func controlDecision(_ id: String, confirmations: Set<String> = []) -> ControlDecision {
        guard let link else { return ControlDecision(allowed: false, reason: "ikke tilkoblet") }
        let decision = ControlPolicy.evaluate(id, target: link.policyTarget, state: status.readings, confirmed: true,
                                              confirmations: confirmations, now: Self.clock, lastSent: lastSent,
                                              catalog: controls)
        guard decision.allowed else { return decision }
        return link is any ControlSending ? decision
            : ControlDecision(allowed: false, reason: "tilkoblingen kan ikke sende styring ennå")
    }

    /// Sends a control only after `ControlPolicy` allows it, then logs the result and the readback signal.
    func sendControl(_ id: String, confirmed: Bool, confirmations: Set<String> = [], origin: String = "deg") async {
        guard let link, sendingControl == nil else { return }
        let now = Self.clock
        let decision = ControlPolicy.evaluate(id, target: link.policyTarget, state: status.readings, confirmed: confirmed,
                                              confirmations: confirmations, now: now, lastSent: lastSent, catalog: controls)
        let control = controls[id]
        let frame = link.policyTarget == .simulator ? control?.simulatorFrame : control?.vehicleFrame
        guard decision.allowed, let control, let frame, let sender = link as? any ControlSending else {
            let reason = decision.allowed ? "tilkoblingen kan ikke sende styring ennå" : decision.reason
            log(id, origin: origin, outcome: "Avvist: \(reason)" + decision.failed.map { " – \($0)" }.joined())
            return
        }
        sendingControl = id
        defer { sendingControl = nil }
        lastSent[id] = now
        let before = status.readings[control.readback].map { signals[control.readback]?.label($0.value) ?? "" }
        do {
            try await sender.sendControl(frame.frames())
            log(id, origin: origin, outcome: "Sendt. \(signals[control.readback]?.name ?? control.readback) før: \(before ?? "ukjent")")
            logger.notice("control \(id, privacy: .public) sent by \(origin, privacy: .public)")
        } catch {
            log(id, origin: origin, outcome: "Feilet: \(error.localizedDescription)")
        }
    }

    private func log(_ id: String, origin: String, outcome: String) {
        controlLog.append(ControlLogEntry(date: .now, control: controls[id]?.name ?? id, origin: origin, outcome: outcome))
        if controlLog.count > 200 { controlLog.removeFirst(controlLog.count - 200) }
    }

    private static var clock: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: Log and reports

    private func record(_ exchange: DiagnosticExchange) {
        exchanges.append(exchange)
        if exchanges.count > 400 { exchanges.removeFirst(exchanges.count - 400) }
    }

    func snapshot() -> VehicleSnapshot {
        let keys: [UInt8: String] = [0x0C: "rpm", 0x05: "coolant_c", 0x42: "battery_v", 0x0D: "speed_kmh",
                                     0x23: "rail_kpa", 0x5C: "oil_c", 0x0B: "map_kpa", 0x2F: "fuel_pct"]
        var readings: [VehicleSnapshot.Reading] = []
        for (pid, key) in keys {
            guard let last = samples[pid]?.last, Date.now.timeIntervalSince(last.time) < 30, let def = catalog[pid] else { continue }
            readings.append(.init(key: key, value: last.value, unit: def.unit,
                                  verification: Verification(rawValue: def.verification) ?? .probable))
        }
        return VehicleSnapshot(vin: vin, faults: faults, readings: readings.sorted { $0.key < $1.key },
                               notes: kind == .simulator ? ["Data fra innebygd simulator, ikke fra bilen."] : [])
    }

    var findings: [MechanicFinding] { mechanic.analyze(snapshot()) }

    static func mask(_ vin: String) -> String {
        vin.count > 7 ? String(vin.prefix(3)) + "…" + String(vin.suffix(4)) : vin
    }

    func reportMarkdown(includeVIN: Bool) -> String {
        let snapshot = snapshot()
        let formatter = Date.FormatStyle(date: .abbreviated, time: .shortened)
        var out = "# Diagnoserapport – \(knowledge.ecus.vehicle.model)\n\n"
        out += "- Dato: \(snapshot.date.formatted(formatter))\n"
        out += "- Tilkobling: \(kind.title)\n"
        if let vin { out += "- VIN: \(includeVIN ? vin : Self.mask(vin))\n" }
        if kind == .simulator { out += "- **Merk:** data fra simulator, ikke fra bilen.\n" }
        out += "\n## Feilkoder (\(snapshot.faults.count))\n\n"
        for fault in snapshot.faults {
            let description = knowledge.dtcs.lookup(fault.code)?.descriptionNo ?? "ikke dokumentert i DCX"
            out += "- `\(fault.code)` \(fault.module): \(description) (\(fault.source))\n"
        }
        out += "\n## Målinger\n\n"
        for reading in snapshot.readings {
            out += "- \(reading.key): \(reading.value.formatted(.number.precision(.fractionLength(0...1)))) \(reading.unit) [\(reading.verification.label)]\n"
        }
        out += "\n## Funn\n\n"
        for finding in mechanic.analyze(snapshot) {
            out += "### \(finding.severity.label): \(finding.title)\n\(finding.explanation)\n\n"
            out += "- Bevis: \(finding.evidence.joined(separator: "; "))\n"
            out += "- Neste steg: \(finding.nextSteps.joined(separator: " "))\n"
            out += "- Usikkerhet: \(finding.uncertainty) [\(finding.verification.label)]\n\n"
        }
        out += "---\nLaget med Discovery Control X. Kun lesende diagnostikk. Ingen verdier er verifisert på bilen med mindre det står eksplisitt.\n"
        return out
    }
}

struct ControlLogEntry: Identifiable, Hashable {
    let id = UUID()
    let date: Date
    let control: String
    let origin: String
    let outcome: String
}
