import DCXCore
import Foundation

/// A bidirectional byte pipe that carries DCX Link frames.
///
/// Datagram channels (BLE characteristics) deliver exactly one frame per `onReceive`.
/// Stream channels (TCP) deliver arbitrary chunks and are re-framed with `StreamDecoder`.
public protocol ByteChannel: AnyObject {
    var isStream: Bool { get }
    /// Largest frame the channel can write in one go (BLE: maximumWriteValueLength).
    var maxFrameLength: Int { get }
    var onReceive: (([UInt8]) -> Void)? { get set }
    var onClose: ((String?) -> Void)? { get set }
    func open() async throws
    func write(_ frame: [UInt8]) async throws
    func close()
}

public enum ChannelError: Error, LocalizedError, Equatable {
    case notOpen
    case unavailable(String)
    case closed(String)
    case timeout

    public var errorDescription: String? {
        switch self {
        case .notOpen: "Kanalen er ikke åpen"
        case .unavailable(let reason): "Ikke tilgjengelig: \(reason)"
        case .closed(let reason): "Forbindelsen ble lukket: \(reason)"
        case .timeout: "Tidsavbrudd"
        }
    }
}

/// In-process channel wired to a `GatewayEmulatorCore`. Used in tests and as an offline gateway.
public final class LoopbackGatewayChannel: ByteChannel {
    public let isStream = false
    public var maxFrameLength: Int
    public var onReceive: (([UInt8]) -> Void)?
    public var onClose: ((String?) -> Void)?
    public let gateway: GatewayEmulatorCore
    private var isOpen = false
    private var pumpTask: Task<Void, Never>?
    /// When false, tests drive time manually with `gateway.pump(seconds:)`.
    private let realtime: Bool

    public init(gateway: GatewayEmulatorCore = GatewayEmulatorCore(), maxFrameLength: Int = 182, realtime: Bool = true) {
        self.gateway = gateway
        self.maxFrameLength = maxFrameLength
        self.realtime = realtime
        gateway.maxPayload = maxFrameLength - DCXLink.overhead
    }

    public func open() async throws {
        isOpen = true
        gateway.send = { [weak self] frame in
            // Deliver asynchronously, like a radio, so the client never re-enters itself.
            Task { @MainActor [weak self] in self?.onReceive?(frame) }
        }
        guard realtime else { return }
        pumpTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                self?.gateway.pump(seconds: 0.05)
            }
        }
    }

    public func write(_ frame: [UInt8]) async throws {
        guard isOpen else { throw ChannelError.notOpen }
        precondition(frame.count <= maxFrameLength, "frame exceeds channel MTU")
        gateway.receive(frame)
    }

    public func close() {
        isOpen = false
        pumpTask?.cancel()
        pumpTask = nil
        gateway.send = { _ in }
        onClose?(nil)
    }
}
