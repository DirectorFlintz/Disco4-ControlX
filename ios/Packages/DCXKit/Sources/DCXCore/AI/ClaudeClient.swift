import Foundation

/// Optional cloud explanation via the Claude Messages API (raw HTTP; Swift has no official SDK).
///
/// Boundaries enforced here and in the app:
/// - The model only receives a redacted `VehicleSnapshot` and the cited local findings.
/// - Its text is shown to the user as an explanation. Nothing it returns is parsed into
///   requests, and this type has no access to any `DiagnosticTransport`.
/// - The API key lives in the Keychain on device; it is passed in, never stored here.
public struct ClaudeClient: Sendable {
    public var apiKey: String
    public var model: String
    public var effort: String
    public var session: URLSession

    public init(apiKey: String, model: String = "claude-opus-5-5", effort: String = "medium", session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.effort = effort
        self.session = session
    }

    public enum ClientError: Error, LocalizedError, Equatable {
        case http(Int, String)
        case refused(String?)
        case truncated
        case malformed

        public var errorDescription: String? {
            switch self {
            case .http(let code, let body): "Claude API svarte \(code): \(body.prefix(200))"
            case .refused(let category): "Modellen avslo forespørselen" + (category.map { " (\($0))" } ?? "")
            case .truncated: "Svaret ble avkortet (max_tokens)"
            case .malformed: "Uventet svar fra Claude API"
            }
        }
    }

    static let systemPrompt = """
    Du er en erfaren dieselmekaniker som forklarer diagnosedata for en 2016 Land Rover Discovery 4 \
    (L319, 3.0 TDV6) på norsk bokmål. Regler:
    1. Bruk bare dataene og kildene du får. Si tydelig hva som er dokumentert, sannsynlig eller ukjent.
    2. Ikke oppgi betydning av produsentspesifikke feilkoder eller signalverdier som ikke er dokumentert i kildene.
    3. Ikke foreslå diagnosekommandoer, CAN-meldinger, skriveoperasjoner, koding, CCF-endringer, \
    sikkerhetstilgang eller omgåelse av startsperre. Anbefal i stedet lesing, måling eller verksted.
    4. Prioriter sikkerhet: si fra når bilen ikke bør kjøres.
    5. Svar kort og strukturert: Oppsummering, Sannsynlige årsaker (med usikkerhet), Neste trygge steg, Kilder.
    """

    /// Builds the user message. Exposed for tests: verifies redaction and grounding.
    public static func prompt(question: String, snapshot: VehicleSnapshot, findings: [MechanicFinding],
                              includeVIN: Bool) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot.redacted(includeVIN: includeVIN))
        let local = findings.map { f in
            "- \(f.title) [\(f.verification.label), \(f.severity.label)]\n  Bevis: \(f.evidence.joined(separator: "; "))\n"
                + "  Kilder: \(f.sources.map { "\($0.title) (\($0.source))" }.joined(separator: "; "))"
        }.joined(separator: "\n")
        return """
        <snapshot>
        \(String(decoding: data, as: UTF8.self))
        </snapshot>
        <lokale_funn>
        \(local.isEmpty ? "(ingen)" : local)
        </lokale_funn>
        Spørsmål: \(question)
        """
    }

    public func explain(question: String, snapshot: VehicleSnapshot, findings: [MechanicFinding],
                        includeVIN: Bool = false) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": Self.systemPrompt,
            "output_config": ["effort": effort],
            "fallbacks": "default",
            "messages": [["role": "user", "content": try Self.prompt(question: question, snapshot: snapshot,
                                                                     findings: findings, includeVIN: includeVIN)]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ClientError.http(status, String(decoding: data, as: UTF8.self)) }
        return try Self.parse(data)
    }

    /// Extracts the text of a Messages API response. Checks `stop_reason` before reading content.
    public static func parse(_ data: Data) throws -> String {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ClientError.malformed }
        switch json["stop_reason"] as? String {
        case "refusal":
            let details = json["stop_details"] as? [String: Any]
            throw ClientError.refused(details?["category"] as? String)
        case "max_tokens":
            throw ClientError.truncated
        default:
            break
        }
        guard let content = json["content"] as? [[String: Any]] else { throw ClientError.malformed }
        let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw ClientError.malformed }
        return text
    }
}
