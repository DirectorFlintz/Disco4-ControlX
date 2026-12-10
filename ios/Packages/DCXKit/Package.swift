// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DCXKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "DCXKit", targets: ["DCXCore", "DCXTransport"]),
        .executable(name: "dcx-gateway-emu", targets: ["dcx-gateway-emu"]),
    ],
    targets: [
        // Pure, nonisolated protocol/diagnostics/simulation library. No UI, no radio.
        .target(
            name: "DCXCore",
            resources: [.process("Resources")],
            swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]
        ),
        // Transports (simulator, TCP, Core Bluetooth). UI-facing: main actor by default.
        .target(
            name: "DCXTransport",
            dependencies: ["DCXCore"],
            swiftSettings: [.defaultIsolation(MainActor.self),
                            .enableUpcomingFeature("NonisolatedNonsendingByDefault")]
        ),
        // macOS BLE peripheral that emulates the ESP32 gateway against the simulated vehicle.
        .executableTarget(
            name: "dcx-gateway-emu",
            dependencies: ["DCXCore", "DCXTransport"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "DCXCoreTests",
            dependencies: ["DCXCore"],
            resources: [.copy("Resources")]
        ),
        .testTarget(
            name: "DCXTransportTests",
            dependencies: ["DCXCore", "DCXTransport"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
