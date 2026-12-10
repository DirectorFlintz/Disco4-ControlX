import DCXCore
import Foundation
import Network

/// TCP stream channel to the gateway emulator (`python3 -m dcxlab serve`).
///
/// Core Bluetooth does not work in the iOS Simulator, so this is how the app talks to a
/// gateway during development. Frames are concatenated on the stream and re-framed by
/// `StreamDecoder` in the client.
public final class TCPChannel: ByteChannel {
    public let isStream = true
    /// The emulator serves with max_payload 480.
    public let maxFrameLength = 480 + DCXLink.overhead
    public var onReceive: (([UInt8]) -> Void)?
    public var onClose: ((String?) -> Void)?
    public let host: String
    public let port: UInt16
    private var connection: NWConnection?
    private var openContinuation: CheckedContinuation<Void, any Error>?

    public init(host: String = "127.0.0.1", port: UInt16 = 7070) {
        self.host = host
        self.port = port
    }

    public func open() async throws {
        close()
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw ChannelError.unavailable("ugyldig port") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.handle(state) }
        }
        try await withCheckedThrowingContinuation { continuation in
            openContinuation = continuation
            connection.start(queue: .main)
        }
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            openContinuation?.resume()
            openContinuation = nil
            receiveNext()
        case .waiting(let error), .failed(let error):
            if let continuation = openContinuation {
                openContinuation = nil
                connection?.cancel()
                continuation.resume(throwing: ChannelError.unavailable("\(host):\(port) – \(error.localizedDescription)"))
            } else {
                onClose?(error.localizedDescription)
            }
        case .cancelled:
            openContinuation?.resume(throwing: ChannelError.closed("avbrutt"))
            openContinuation = nil
        default:
            break
        }
    }

    private func receiveNext() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data, !data.isEmpty { self.onReceive?(Array(data)) }
                if isComplete || error != nil {
                    self.connection?.cancel()
                    self.connection = nil
                    self.onClose?(error?.localizedDescription ?? "motparten lukket forbindelsen")
                    return
                }
                self.receiveNext()
            }
        }
    }

    public func write(_ frame: [UInt8]) async throws {
        guard let connection else { throw ChannelError.notOpen }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: Data(frame), completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: ChannelError.closed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func close() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }
}
