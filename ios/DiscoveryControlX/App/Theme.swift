import DCXCore
import DCXTransport
import SwiftUI

/// Dark, utilitarian palette: graphite, alpine green and sand. No manufacturer marks or logos.
enum Theme {
    static let background = Color(red: 0.047, green: 0.063, blue: 0.055)
    static let surface = Color(red: 0.094, green: 0.114, blue: 0.106)
    static let surfaceRaised = Color(red: 0.135, green: 0.157, blue: 0.147)
    static let accent = Color(red: 0.80, green: 0.71, blue: 0.52)
    static let alpine = Color(red: 0.31, green: 0.53, blue: 0.41)
    static let ok = Color(red: 0.42, green: 0.76, blue: 0.54)
    static let caution = Color(red: 0.96, green: 0.75, blue: 0.32)
    static let danger = Color(red: 0.94, green: 0.40, blue: 0.34)
}

extension View {
    func screenBackground() -> some View {
        background(Theme.background.ignoresSafeArea())
    }

    func listScreen() -> some View {
        scrollContentBackground(.hidden).background(Theme.background.ignoresSafeArea())
    }
}

struct Card<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Theme.surface, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.06))
            }
    }
}

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
    }
}

struct VerificationBadge: View {
    let verification: Verification

    var body: some View {
        Text(verification.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: .capsule)
            .accessibilityLabel("Verifikasjon: \(verification.label)")
    }

    private var color: Color {
        switch verification {
        case .verified, .documented, .standard: Theme.ok
        case .probable: Theme.caution
        case .hypothesis: .orange
        case .unknown: .gray
        }
    }
}

struct StatusPill: View {
    let state: LinkState

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(shortLabel).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.14), in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tilkobling: \(state.label)")
    }

    private var shortLabel: String {
        switch state {
        case .failed: "Feil"
        default: state.label
        }
    }

    private var color: Color {
        switch state {
        case .ready: Theme.ok
        case .connecting, .authenticating: Theme.caution
        case .failed: Theme.danger
        case .disconnected: .gray
        }
    }
}

extension MechanicFinding.Severity {
    var color: Color {
        switch self {
        case .info: .gray
        case .advice: Theme.accent
        case .warning: Theme.caution
        case .critical: Theme.danger
        }
    }

    var symbol: String {
        switch self {
        case .info: "info.circle.fill"
        case .advice: "lightbulb.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }
}

struct MetricTile: View {
    let title: String
    let value: Double?
    let unit: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value.map(formatValue) ?? "–")
                    .font(.system(.title2, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(unit).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.surface, in: .rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

func formatValue(_ value: Double) -> String {
    abs(value) >= 100 ? value.formatted(.number.precision(.fractionLength(0)))
        : value.formatted(.number.precision(.fractionLength(0...1)))
}

extension PIDDefinition {
    var trust: Verification { Verification(rawValue: verification) ?? .probable }
}

struct NotConnectedCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label("Ikke tilkoblet", systemImage: "bolt.horizontal.circle")
                    .font(.headline)
                Text("Koble til simulator, gateway eller OBD-adapter for å lese data.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Koble til \(model.kind.title)") { model.connect() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

struct SourceLink: View {
    let title: String
    let source: String

    var body: some View {
        if let url = URL(string: source), url.scheme?.hasPrefix("http") == true {
            Link(destination: url) {
                Label(title, systemImage: "link").font(.footnote).lineLimit(2)
            }
        } else {
            Label("\(title) – \(source)", systemImage: "doc.text").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
