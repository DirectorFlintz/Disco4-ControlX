import DCXCore
import DCXTransport
import SwiftUI

struct MechanicView: View {
    @Environment(AppModel.self) private var model
    @State private var question = ""
    @State private var localSummary: String?
    @State private var localSources: [KnowledgeDocument] = []
    @State private var cloudAnswer: String?
    @State private var cloudError: String?
    @State private var asking = false
    @State private var shareVIN = false

    private var apiKey: String? { Keychain.get(AppModel.Keys.apiKey) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Label("Mekanikeren leser data og forklarer. Ingen forslag sendes til bilen.", systemImage: "lock.shield")
                        .font(.footnote.weight(.medium))
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.alpine.opacity(0.22), in: .rect(cornerRadius: 14, style: .continuous))
                    ForEach(model.findings) { finding in
                        FindingCard(finding: finding)
                    }
                    askCard
                }
                .padding()
            }
            .screenBackground()
            .navigationTitle("AI-mekaniker")
        }
    }

    private var askCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel(text: "Spør")
                TextField("For eksempel: hvorfor går partikkelfilteret tett?", text: $question, axis: .vertical)
                    .lineLimit(2...5)
                    .padding(10)
                    .background(Theme.surfaceRaised, in: .rect(cornerRadius: 12, style: .continuous))
                HStack {
                    Button("Lokal kunnskap") {
                        let result = model.mechanic.answer(question, snapshot: model.snapshot())
                        localSummary = result.summary
                        localSources = result.sources
                    }
                    .buttonStyle(.bordered)
                    .disabled(question.isEmpty)
                    Spacer()
                    Button {
                        Task { await askClaude() }
                    } label: {
                        if asking { ProgressView() } else { Text("Spør Claude") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(question.isEmpty || apiKey == nil || asking)
                }
                Toggle("Del VIN med Claude", isOn: $shareVIN).font(.subheadline)
                if apiKey == nil {
                    Text("Legg inn API-nøkkel under Mer → Innstillinger for å bruke Claude. Lokal kunnskap virker uten nett.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let localSummary {
                    Divider()
                    Text(localSummary).font(.subheadline)
                    ForEach(localSources) { source in
                        SourceLink(title: source.title, source: source.source)
                    }
                }
                if let cloudAnswer {
                    Divider()
                    Label("Claude (forklaring, ikke verifisert)", systemImage: "sparkles").font(.caption.weight(.semibold))
                    Text(markdown(cloudAnswer)).font(.subheadline).textSelection(.enabled)
                }
                if let cloudError {
                    Text(cloudError).font(.caption).foregroundStyle(Theme.danger)
                }
            }
        }
    }

    private func askClaude() async {
        guard let apiKey else { return }
        asking = true
        cloudError = nil
        defer { asking = false }
        let snapshot = model.snapshot()
        do {
            cloudAnswer = try await ClaudeClient(apiKey: apiKey)
                .explain(question: question, snapshot: snapshot, findings: model.mechanic.analyze(snapshot), includeVIN: shareVIN)
        } catch {
            cloudError = error.localizedDescription
        }
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

struct FindingCard: View {
    let finding: MechanicFinding
    @State private var expanded = false

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: finding.severity.symbol)
                        .foregroundStyle(finding.severity.color)
                        .font(.title3)
                        .accessibilityLabel(finding.severity.label)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(finding.title).font(.headline)
                        VerificationBadge(verification: finding.verification)
                    }
                    Spacer()
                }
                Text(finding.explanation).font(.subheadline).foregroundStyle(.secondary)
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        bullets("Bevis", finding.evidence)
                        bullets("Neste trygge steg", finding.nextSteps)
                        if !finding.sources.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                SectionLabel(text: "Kilder")
                                ForEach(finding.sources) { SourceLink(title: $0.title, source: $0.source) }
                            }
                        }
                        Text(finding.uncertainty).font(.caption).italic().foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Bevis, steg og kilder").font(.footnote.weight(.semibold))
                }
            }
        }
    }

    private func bullets(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: title)
            ForEach(items, id: \.self) { item in
                Label(item, systemImage: "circle.fill")
                    .labelStyle(BulletLabelStyle())
                    .font(.subheadline)
            }
        }
    }
}

struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 5)).foregroundStyle(.secondary)
            configuration.title
        }
    }
}
