import Foundation

/// Everything the mechanic may reason about. Built by the app from read-only diagnostics.
public struct VehicleSnapshot: Sendable, Codable {
    public struct FaultCode: Sendable, Codable, Hashable {
        public var module: String
        public var code: String            // "P0087" or "P0087-16"
        public var status: UInt8?
        public var source: String          // "OBD 03", "UDS 19 02", …
        public init(module: String, code: String, status: UInt8? = nil, source: String) {
            self.module = module
            self.code = code
            self.status = status
            self.source = source
        }
    }

    public struct Reading: Sendable, Codable, Hashable {
        public var key: String             // "rpm", "coolant_c", "battery_v", …
        public var value: Double
        public var unit: String
        public var verification: Verification
        public init(key: String, value: Double, unit: String, verification: Verification) {
            self.key = key
            self.value = value
            self.unit = unit
            self.verification = verification
        }
    }

    public var date: Date
    public var vin: String?
    public var faults: [FaultCode]
    public var readings: [Reading]
    public var notes: [String]

    public init(date: Date = .now, vin: String? = nil, faults: [FaultCode] = [], readings: [Reading] = [], notes: [String] = []) {
        self.date = date
        self.vin = vin
        self.faults = faults
        self.readings = readings
        self.notes = notes
    }

    public func reading(_ key: String) -> Reading? { readings.first { $0.key == key } }

    /// Copy safe to send to a cloud model: VIN removed unless the user consented.
    public func redacted(includeVIN: Bool) -> VehicleSnapshot {
        var copy = self
        if !includeVIN { copy.vin = copy.vin.map { _ in "<skjult>" } }
        return copy
    }
}

public struct MechanicFinding: Sendable, Identifiable, Hashable {
    public enum Severity: Int, Sendable, Comparable {
        case info, advice, warning, critical
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .info: "Info"
            case .advice: "Råd"
            case .warning: "Advarsel"
            case .critical: "Kritisk"
            }
        }
    }

    public var id: String
    public var title: String
    public var explanation: String
    public var severity: Severity
    /// The concrete data this finding rests on (codes, readings).
    public var evidence: [String]
    /// Read-only checks or workshop actions. Never commands for the vehicle.
    public var nextSteps: [String]
    public var sources: [KnowledgeDocument]
    public var verification: Verification
    public var uncertainty: String
}

/// Generic engineering rules. They describe standard OBD semantics and common diesel failure
/// patterns, not verified Discovery 4 internals, and say so in every finding.
enum MechanicRules {
    static let articles: [KnowledgeDocument] = [
        KnowledgeDocument(id: "rule:dpf", title: "Partikkelfilter (DPF) – sot og regenerering",
                          text: "P2002, P2463, P242F, P2458 og P2459 peker mot partikkelfilteret: sotmengde, aske, effektivitet eller regenereringssyklus. Korte turer hindrer passiv regenerering. Sjekk differansetrykksensor (P2453) og slanger før filteret byttes. Tvungen regenerering gjøres med verksted-/forhandlerverktøy.",
                          source: "SAE J2012 + docs/research/01-kjoretoy-diagnostikk.md §4.3", verification: .probable),
        KnowledgeDocument(id: "rule:fuel-pressure", title: "Drivstofftrykk (common rail)",
                          text: "P0087 betyr for lavt trykk i skinne eller system. Vanlige årsaker på common rail-diesel: tett drivstoffilter, luft i systemet, svak lavtrykkspumpe, lekkasje, trykkregulator eller høytrykkspumpe. Les skinnetrykk ved tomgang og under last, og sammenlign med ønsket trykk hvis tilgjengelig.",
                          source: "SAE J2012 (generisk) + generell dieselkunnskap", verification: .probable),
        KnowledgeDocument(id: "rule:voltage", title: "Systemspenning og batteri",
                          text: "Lav spenning gir følgefeil i mange moduler, særlig U-koder (tapt kommunikasjon) og luftfjæring. Hvilespenning under ca. 12,2 V tyder på utladet batteri. Med motor i gang bør ladespenning ligge omtrent 13,5–14,8 V. Smartlading kan gi lavere verdier i perioder.",
                          source: "Generell 12 V-bilelektrikk", verification: .probable),
        KnowledgeDocument(id: "rule:u-codes", title: "Kommunikasjonsfeil (U-koder)",
                          text: "U0xxx-koder betyr at en modul mangler meldinger fra en annen. Flere samtidige U-koder peker oftere mot spenning, jord, kontakter eller CAN-ledninger enn mot én defekt modul. Lagrede U-koder etter batteribytte eller starthjelp kan være historiske.",
                          source: "SAE J2012 + generell CAN-feilsøking", verification: .probable),
        KnowledgeDocument(id: "rule:coolant", title: "Kjølevæsketemperatur",
                          text: "Normal driftstemperatur for de fleste dieselmotorer ligger omtrent 85–105 °C. Varige verdier over ca. 110 °C krever stopp og kontroll av kjølesystemet. P0128 betyr at motoren bruker for lang tid på å nå driftstemperatur, ofte termostat.",
                          source: "SAE J2012 + generell motorkunnskap", verification: .probable),
        KnowledgeDocument(id: "rule:egr-boost", title: "EGR og turbo",
                          text: "P0299 (undertrykk) og P0234 (overtrykk) gjelder ladetrykk. P0401–P0403 gjelder EGR. Sjekk slanger, intercooler, vakuum- eller elektrisk aktuator og sensorer før dyre komponenter byttes.",
                          source: "SAE J2012 (generisk)", verification: .probable),
        KnowledgeDocument(id: "rule:manufacturer-dtc", title: "Produsentspesifikke feilkoder",
                          text: "Koder med andre tegn 1 eller 3 (for eksempel P1xxx, C1xxx, B1xxx) er produsentspesifikke. Betydningen må hentes fra Land Rover-dokumentasjon (SDD/TOPIx) eller et verktøy som IIDTool. DCX gjetter ikke på betydningen.",
                          source: "SAE J2012", verification: .standard),
    ]

    static func article(_ id: String) -> KnowledgeDocument? { articles.first { $0.id == id } }
}

/// Offline, evidence-grounded diagnosis. Produces findings only from data in the snapshot plus
/// cited knowledge. It has no access to any transport and cannot send anything to the vehicle.
public struct MechanicEngine: Sendable {
    public let knowledge: VehicleKnowledge
    public let base: KnowledgeBase

    public init(knowledge: VehicleKnowledge = .bundled, base: KnowledgeBase? = nil) {
        self.knowledge = knowledge
        self.base = base ?? .bundled(knowledge)
    }

    public func analyze(_ snapshot: VehicleSnapshot) -> [MechanicFinding] {
        var findings: [MechanicFinding] = []
        let codes = snapshot.faults.map { String($0.code.prefix(5)).uppercased() }
        let generic = "Basert på generisk OBD-betydning og vanlige dieselmønstre, ikke verifisert for din bil."

        // Each fault code: describe it, or say plainly that we do not know it.
        for fault in snapshot.faults {
            let base = String(fault.code.prefix(5)).uppercased()
            let ftb = knowledge.dtcs.failureType(fault.code)
            if let entry = knowledge.dtcs.lookup(base) {
                findings.append(MechanicFinding(
                    id: "dtc:\(fault.module):\(fault.code)", title: "\(fault.code): \(entry.descriptionNo)",
                    explanation: "\(entry.description)." + (ftb.map { " Feiltype: \($0)." } ?? ""),
                    severity: base.hasPrefix("U") ? .advice : .warning,
                    evidence: ["\(fault.module) rapporterte \(fault.code) via \(fault.source)"
                               + (fault.status.map { String(format: " (status 0x%02X)", $0) } ?? "")],
                    nextSteps: ["Lagre feilkodene i en rapport før noe annet gjøres."],
                    sources: [KnowledgeDocument(id: "dtc:\(base)", title: base, text: entry.description,
                                                source: "SAE J2012 (generisk)", verification: .standard)],
                    verification: .standard,
                    uncertainty: "Kodebeskrivelsen er standard. Årsaken på din bil er ikke fastslått."))
            } else {
                findings.append(MechanicFinding(
                    id: "dtc:\(fault.module):\(fault.code)", title: "\(fault.code): ukjent betydning",
                    explanation: DTCCatalog.isGeneric(base)
                        ? "Generisk kode som ikke finnes i den lokale katalogen ennå."
                        : "Produsentspesifikk kode. Betydningen er ikke dokumentert i DCX.",
                    severity: .advice,
                    evidence: ["\(fault.module) rapporterte \(fault.code) via \(fault.source)"],
                    nextSteps: ["Slå opp koden i Land Rover-dokumentasjon (SDD/TOPIx) eller med IIDTool."],
                    sources: MechanicRules.article("rule:manufacturer-dtc").map { [$0] } ?? [],
                    verification: .unknown,
                    uncertainty: "DCX gjetter ikke på betydningen av udokumenterte koder."))
            }
        }

        // Patterns across codes.
        let dpfCodes = codes.filter { ["P2002", "P2463", "P242F", "P2458", "P2459", "P2453"].contains($0) }
        if !dpfCodes.isEmpty {
            var evidence = dpfCodes.map { "Feilkode \($0)" }
            if let soot = snapshot.reading("dpf_soot_g") { evidence.append("Sotmengde \(soot.value) g (\(soot.verification.label))") }
            findings.append(pattern("pattern:dpf", "Mulig problem med partikkelfilter", .warning, evidence,
                                    ["Unngå mange korte turer; en lengre tur i jevn fart kan gi passiv regenerering.",
                                     "Kontroller slanger og differansetrykksensor før filteret byttes.",
                                     "Tvungen regenerering bare med verksted- eller forhandlerverktøy."],
                                    ["rule:dpf"], generic))
        }
        if codes.contains("P0087") || codes.contains("P0093") {
            findings.append(pattern("pattern:fuel", "Lavt drivstofftrykk", .warning,
                                    codes.filter { ["P0087", "P0093"].contains($0) }.map { "Feilkode \($0)" },
                                    ["Kontroller drivstoffilter og om det er luft i systemet.",
                                     "Se etter lekkasjer på lavtrykks- og returledninger.",
                                     "Logg skinnetrykk ved tomgang og under last."],
                                    ["rule:fuel-pressure"], generic))
        }
        let uCodes = codes.filter { $0.hasPrefix("U") }
        if uCodes.count >= 2 {
            findings.append(pattern("pattern:network", "Flere kommunikasjonsfeil samtidig", .warning,
                                    uCodes.map { "Feilkode \($0)" },
                                    ["Mål batterispenning i hvile og med motor i gang.",
                                     "Kontroller jordpunkter og kontakter før moduler mistenkes."],
                                    ["rule:u-codes", "rule:voltage"], generic))
        }
        if codes.contains(where: { ["P0299", "P0234", "P0401", "P0402", "P0403", "P2563"].contains($0) }) {
            findings.append(pattern("pattern:air", "Ladetrykk eller EGR", .advice,
                                    codes.filter { ["P0299", "P0234", "P0401", "P0402", "P0403", "P2563"].contains($0) }.map { "Feilkode \($0)" },
                                    ["Kontroller slanger og intercooler for lekkasjer.", "Sjekk aktuator og sensorledninger."],
                                    ["rule:egr-boost"], generic))
        }

        // Live readings. Only standard OBD values are used for thresholds.
        let running = (snapshot.reading("rpm")?.value ?? 0) > 400
        if let v = snapshot.reading("battery_v"), v.verification.isTrustworthy || v.verification == .probable {
            if running && v.value < 13.2 {
                findings.append(pattern("reading:charge-low", "Lav ladespenning", .warning,
                                        [String(format: "Spenning %.1f V med motor i gang", v.value)],
                                        ["Kontroller dynamo, reim og batteripoler."], ["rule:voltage"], generic))
            } else if !running && v.value < 12.2 {
                findings.append(pattern("reading:battery-low", "Lav batterispenning", .advice,
                                        [String(format: "Hvilespenning %.1f V", v.value)],
                                        ["Lad batteriet og test det med batteritester."], ["rule:voltage"], generic))
            } else if v.value > 15.2 {
                findings.append(pattern("reading:charge-high", "Høy systemspenning", .warning,
                                        [String(format: "Spenning %.1f V", v.value)],
                                        ["Kontroller ladesystemet."], ["rule:voltage"], generic))
            }
        }
        if let t = snapshot.reading("coolant_c"), t.value > 110 {
            findings.append(pattern("reading:coolant-high", "Høy kjølevæsketemperatur", .critical,
                                    [String(format: "Kjølevæske %.0f °C", t.value)],
                                    ["Stopp på trygt sted og la motoren kjøle seg ned.",
                                     "Kontroller kjølevæskenivå bare når motoren er kald."],
                                    ["rule:coolant"], generic))
        }

        if findings.isEmpty {
            findings.append(MechanicFinding(
                id: "none", title: "Ingen funn i dataene", explanation: "Snapshotet inneholder ingen feilkoder eller avvik DCX kjenner til.",
                severity: .info, evidence: ["\(snapshot.faults.count) feilkoder, \(snapshot.readings.count) målinger"],
                nextSteps: ["Les feilkoder fra alle moduler som er verifisert på bilen."], sources: [],
                verification: .standard, uncertainty: "Fravær av feilkoder betyr ikke at alt er i orden."))
        }
        return findings.sorted { $0.severity > $1.severity }
    }

    /// Free-text question answered from the knowledge base only. Returns cited passages.
    public func answer(_ question: String, snapshot: VehicleSnapshot? = nil) -> (summary: String, sources: [KnowledgeDocument]) {
        var query = question
        if let snapshot { query += " " + snapshot.faults.map(\.code).joined(separator: " ") }
        let hits = base.search(query, limit: 4)
        guard !hits.isEmpty else {
            return ("Fant ingen relevante kilder i den lokale kunnskapsbasen. DCX svarer ikke uten kilde.", [])
        }
        let lines = hits.map { "• \($0.document.title) [\($0.document.verification.label)]: \($0.document.text)" }
        return ("Fra lokal kunnskapsbase (ikke verifisert på din bil):\n" + lines.joined(separator: "\n"), hits.map(\.document))
    }

    private func pattern(_ id: String, _ title: String, _ severity: MechanicFinding.Severity, _ evidence: [String],
                         _ steps: [String], _ articleIDs: [String], _ uncertainty: String) -> MechanicFinding {
        let sources = articleIDs.compactMap(MechanicRules.article)
        return MechanicFinding(id: id, title: title, explanation: sources.first?.text ?? "", severity: severity,
                               evidence: evidence, nextSteps: steps, sources: sources,
                               verification: sources.map(\.verification).min() ?? .hypothesis, uncertainty: uncertainty)
    }
}
