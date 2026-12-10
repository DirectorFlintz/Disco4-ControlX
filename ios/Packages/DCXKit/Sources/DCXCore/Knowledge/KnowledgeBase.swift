import Foundation

/// A small citable passage. Every answer the mechanic gives points back to these.
public struct KnowledgeDocument: Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var text: String
    public var source: String
    public var verification: Verification

    public init(id: String, title: String, text: String, source: String, verification: Verification) {
        self.id = id
        self.title = title
        self.text = text
        self.source = source
        self.verification = verification
    }
}

/// Offline BM25 retrieval over the bundled knowledge. Same scoring as lab/dcxlab/ai/kb.py.
public struct KnowledgeBase: Sendable {
    public let documents: [KnowledgeDocument]
    private let termFrequencies: [[String: Int]]
    private let documentFrequency: [String: Int]
    private let averageLength: Double

    public init(documents: [KnowledgeDocument]) {
        self.documents = documents
        termFrequencies = documents.map { doc in
            Self.tokens(doc.title + " " + doc.text).reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        var df: [String: Int] = [:]
        for tf in termFrequencies { for term in tf.keys { df[term, default: 0] += 1 } }
        documentFrequency = df
        let total = termFrequencies.reduce(0) { $0 + $1.values.reduce(0, +) }
        averageLength = documents.isEmpty ? 1 : Double(total) / Double(documents.count)
    }

    public struct Hit: Sendable {
        public var document: KnowledgeDocument
        public var score: Double
    }

    public func search(_ query: String, limit: Int = 5) -> [Hit] {
        let terms = Set(Self.tokens(query))
        let n = Double(documents.count)
        let k1 = 1.5, b = 0.75
        var hits: [Hit] = []
        for (index, tf) in termFrequencies.enumerated() {
            let length = Double(tf.values.reduce(0, +))
            var score = 0.0
            for term in terms {
                guard let f = tf[term].map(Double.init) else { continue }
                let df = Double(documentFrequency[term] ?? 0)
                let idf = log(1 + (n - df + 0.5) / (df + 0.5))
                score += idf * f * (k1 + 1) / (f + k1 * (1 - b + b * length / averageLength))
            }
            if score > 0 { hits.append(Hit(document: documents[index], score: score)) }
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(limit))
    }

    static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
            .filter { $0.count > 1 }
    }

    /// Builds the corpus from the bundled matrices and DTC catalog.
    public static func bundled(_ knowledge: VehicleKnowledge = .bundled) -> KnowledgeBase {
        var docs: [KnowledgeDocument] = []
        for m in knowledge.ecus.modules {
            var text = [m.purpose, m.bus.map { "Buss: \($0)" }, m.diagProtocol, m.notes].compactMap { $0 }.joined(separator: ". ")
            if let rq = m.requestID, let rs = m.responseID {
                text += String(format: ". Diagnose-ID 0x%03X/0x%03X (%@)", rq, rs, m.verification.label)
            }
            docs.append(KnowledgeDocument(id: "ecu:\(m.id)", title: m.displayName, text: text,
                                          source: m.sources.first ?? "docs/research/ecu_findings.json",
                                          verification: m.verification))
        }
        for f in knowledge.features.features {
            let text = "\(f.purpose). ECU: \(f.ecu). Verktøy: \(f.documentedSupport.joined(separator: ", ")). "
                + "DCX: \(f.dcxSupport.label). Forutsetninger: \(f.prerequisites.joined(separator: "; ")). "
                + "Risiko: \(f.risk). Gjenoppretting: \(f.recovery). \(f.notes)"
            docs.append(KnowledgeDocument(id: "feature:\(f.id)", title: f.function, text: text,
                                          source: f.sources.first ?? "data/feature_matrix.json",
                                          verification: f.verification))
        }
        for c in knowledge.dtcs.codes {
            docs.append(KnowledgeDocument(id: "dtc:\(c.code)", title: "\(c.code) \(c.descriptionNo)",
                                          text: c.description, source: "SAE J2012 (generisk)", verification: .standard))
        }
        docs += MechanicRules.articles
        return KnowledgeBase(documents: docs)
    }
}
