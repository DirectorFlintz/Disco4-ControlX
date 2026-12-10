import DCXCore
import Foundation

public enum LinkState: Equatable, Sendable {
    case disconnected
    case connecting
    case authenticating
    case ready
    case failed(String)

    public var isReady: Bool { self == .ready }

    public var label: String {
        switch self {
        case .disconnected: "Frakoblet"
        case .connecting: "Kobler til …"
        case .authenticating: "Autentiserer …"
        case .ready: "Tilkoblet"
        case .failed(let reason): "Feil: \(reason)"
        }
    }
}

public enum LinkKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case simulator, gatewayTCP, gatewayBLE, elm327BLE

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .simulator: "Simulert kjøretøy"
        case .gatewayTCP: "Gateway-emulator (TCP)"
        case .gatewayBLE: "DCX ESP32-gateway (BLE)"
        case .elm327BLE: "ELM327-adapter (BLE)"
        }
    }

    public var subtitle: String {
        switch self {
        case .simulator: "Innebygd simulator, ingen maskinvare"
        case .gatewayTCP: "python3 -m dcxlab serve, for iOS-simulatoren"
        case .gatewayBLE: "Egen gateway med DCX Link v1, passiv CAN og logging"
        case .elm327BLE: "Kommersiell OBD-adapter, kun standard OBD og enkel UDS"
        }
    }

    /// Policy target the app must apply for this link. Only the built-in simulator is exempt.
    public var policyTarget: DiagnosticPolicy.Target { self == .simulator ? .simulator : .vehicle }
}

/// A connection to something that answers diagnostic requests (simulator, gateway, adapter).
public protocol VehicleLink: AnyObject, DiagnosticTransport {
    var kind: LinkKind { get }
    var state: LinkState { get }
    var supportsPassiveCapture: Bool { get }
    var gatewayStatus: GatewayStatus? { get }
    var firmware: String? { get }
    /// Receives each batch of passively captured frames on the main actor.
    var onFrames: (([CANFrame]) -> Void)? { get set }
    func connect() async throws
    func disconnect()
    func setMode(_ mode: GatewayMode) async throws
}

public extension VehicleLink {
    var policyTarget: DiagnosticPolicy.Target { kind.policyTarget }
}

/// A link that can put policy-v2 control frames on the bus. Only the simulator conforms today. The DCX gateway
/// gets CONTROL_REQUEST (0x60) once the first control is recorded and verified on the car; ELM327 never will.
/// Callers must pass `ControlPolicy.evaluate` first; this protocol does not check anything itself.
public protocol ControlSending: AnyObject {
    func sendControl(_ frames: [CANFrame]) async throws
}

/// In-process link to `VehicleSimulator`. No radio, no gateway protocol.
@Observable
public final class SimulatedLink: @MainActor VehicleLink {
    public let kind = LinkKind.simulator
    public private(set) var state: LinkState = .disconnected
    public let supportsPassiveCapture = true
    public private(set) var gatewayStatus: GatewayStatus?
    public let firmware: String? = "simulator"
    @ObservationIgnored public var onFrames: (([CANFrame]) -> Void)?
    @ObservationIgnored public let simulator: VehicleSimulator
    @ObservationIgnored public var latency: Duration = .milliseconds(12)
    @ObservationIgnored private var mode: GatewayMode = .idle
    @ObservationIgnored private var pumpTask: Task<Void, Never>?
    @ObservationIgnored private var simTime: Double = 0

    public init(simulator: VehicleSimulator = VehicleSimulator()) {
        self.simulator = simulator
    }

    public func connect() async throws {
        state = .connecting
        try await Task.sleep(for: .milliseconds(200))
        state = .ready
        startPump()
    }

    public func disconnect() {
        pumpTask?.cancel()
        pumpTask = nil
        mode = .idle
        state = .disconnected
    }

    public func setMode(_ mode: GatewayMode) async throws {
        guard state.isReady else { throw DiagnosticError.notConnected }
        self.mode = mode
    }

    @MainActor public func exchange(_ request: DiagnosticRequest) async throws -> [DiagnosticReply] {
        guard state.isReady else { throw DiagnosticError.notConnected }
        try await Task.sleep(for: latency)
        let replies = simulator.handle(txID: request.txID, request: request.payload)
            .filter { request.rxID == nil || $0.rxID == request.rxID }
            .map { DiagnosticReply(rxID: $0.rxID, payload: $0.response) }
        guard !replies.isEmpty else { throw DiagnosticError.timeout }
        return replies
    }

    /// Advances the simulator in real time so live values move even without passive capture.
    public func tick(seconds: Double) {
        let steps = max(1, Int((seconds / 0.01).rounded()))
        let dt = seconds / Double(steps)
        var frames: [CANFrame] = []
        for _ in 0..<steps {
            simTime += dt
            simulator.advance(by: dt)
            let due = simulator.broadcastFrames(at: simTime)
            if mode == .passive { frames += due }
        }
        gatewayStatus = GatewayStatus(
            batteryMillivolts: UInt16(clamping: Int(simulator.state.batteryV * 1000)), mode: mode.rawValue,
            busState: mode == .idle ? 0 : 1, rxFrames: 0, txFrames: 0, rxErrors: 0, txErrors: 0, bufferPercent: 0,
            temperatureC: 30, uptimeSeconds: UInt32(simTime), logRecords: 0)
        if !frames.isEmpty { onFrames?(frames) }
    }

    private func startPump() {
        pumpTask?.cancel()
        pumpTask = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                let now = ContinuousClock.now
                let elapsed = (now - last) / .seconds(1)
                last = now
                guard let self else { return }
                self.tick(seconds: min(elapsed, 0.5))
            }
        }
    }
}

extension SimulatedLink: ControlSending {
    /// Puts synthetic switch frames on the simulated bus. The simulated car applies its own interlocks.
    public func sendControl(_ frames: [CANFrame]) async throws {
        guard state.isReady else { throw DiagnosticError.notConnected }
        for frame in frames {
            simulator.receive(frame)
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
