import SwiftData
import SwiftUI

@main
struct DiscoveryControlXApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .modelContainer(for: [ScanReport.self, MaintenanceTask.self, CaptureSession.self])
    }
}

enum AppTab: Hashable {
    case overview, live, diagnostics, mechanic, more
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: AppTab = .overview

    var body: some View {
        TabView(selection: $tab) {
            Tab("Oversikt", systemImage: "gauge.with.dots.needle.33percent", value: .overview) {
                DashboardView(tab: $tab)
            }
            Tab("Live", systemImage: "waveform.path.ecg", value: .live) {
                LiveDataView()
            }
            Tab("Diagnose", systemImage: "stethoscope", value: .diagnostics) {
                DiagnosticsView()
            }
            Tab("Mekaniker", systemImage: "wrench.and.screwdriver", value: .mechanic) {
                MechanicView()
            }
            Tab("Mer", systemImage: "square.grid.2x2", value: .more) {
                MoreView()
            }
        }
        .task { model.connectOnLaunchIfAppropriate() }
    }
}
