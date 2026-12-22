import Foundation
import Network

enum StreamError: LocalizedError {
    case unreachable, rejected, codeRejected, hostTooOld, badData, closed

    var errorDescription: String? {
        switch self {
        case .unreachable:
            return "Can't reach the computer. Check that both are on the same Wi-Fi, "
                + "and that OpenSidePad is allowed in Settings → Privacy & Security → Local Network."
        case .rejected: return "This iPad is no longer paired. Pair it again."
        case .codeRejected: return "The pairing code was not accepted. Each code works once."
        case .hostTooOld: return "Update OpenSidePad on the computer to pair with a code."
        case .badData: return "The computer sent something unexpected."
        case .closed: return "The connection was closed."
        }
    }
}

/// One TCP connection to the host.
final class StreamClient {
    struct DisplayConfig: Equatable {
        var width: Int
        var height: Int
        var flipHorizontal: Bool
        var flipVertical: Bool
    }

    // Called on a background thread.
    var onDisplayConfig: ((DisplayConfig) -> Void)?
    var onCodec: ((VideoCodec) -> Void)?
    var onVideo: ((Data) -> Void)?
    var onAudio: ((Data) -> Void)?

    private let connection: NWConnection

    private init(_ connection: NWConnection) { self.connection = connection }

    static func open(host: String, port: UInt16) async throws -> StreamClient {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let connection = NWConnection(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: NWParameters(tls: nil, tcp: tcp)
        )
        let queue = DispatchQueue(label: "stream", qos: .userInteractive)
        try Task.checkCancellation()
        // `.waiting` is not a failure: it is also the state while iPadOS asks for local network access.
        return try await withTaskCancellationHandler {
            try await start(connection, on: queue)
        } onCancel: { connection.cancel() }
    }

    private static func start(_ connection: NWConnection, on queue: DispatchQueue) async throws -> StreamClient {
        try await withCheckedThrowingContinuation { continuation in
            var pending: CheckedContinuation<StreamClient, Error>? = continuation
            func finish(_ result: Result<StreamClient, Error>) {
                pending?.resume(with: result)
                pending = nil
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success(StreamClient(connection)))
                case .failed, .cancelled: finish(.failure(StreamError.unreachable))
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + 8) {
                if pending != nil { connection.cancel() }
            }
            connection.start(queue: queue)
        }
    }

    static func open(_ pairing: Pairing) async throws -> StreamClient {
        for host in [pairing.host] + pairing.altHosts {
            if let client = try? await open(host: host, port: pairing.port) { return client }
            try Task.checkCancellation()
        }
        throw StreamError.unreachable
    }

    /// Trades the one-time code for the token used from then on.
    func pair(code: String, deviceName: String) async throws -> (token: Data, name: String) {
        send(Wire.pairingRequest(code: code, deviceName: deviceName))
        let header = try await read(5)
        if header.prefix(4) == Wire.handshakeResponseMagic { throw StreamError.hostTooOld }
        guard header.prefix(4) == Wire.pairingResponseMagic else { throw StreamError.badData }
        guard header.last == 0 else { throw StreamError.codeRejected }
        let token = try await read(32)
        let name = try await read(Int(try await read(1)[0]))
        return (token, String(decoding: name, as: UTF8.self))
    }

    func authenticate(token: Data, deviceName: String) async throws {
        send(Wire.authRequest(token: token, deviceName: deviceName))
        let response = try await read(5)
        guard response.prefix(4) == Wire.handshakeResponseMagic else { throw StreamError.badData }
        guard response.last == 0 else { throw StreamError.rejected }
    }

    /// Reads until the connection ends, which always throws.
    func receive() async throws {
        while true {
            switch try await read(1)[0] {
            case Wire.FromHost.video:
                let size = try await read(4).bigEndianInt(at: 0)
                onVideo?(try await read(size, max: Wire.maxFrameSize))

            case Wire.FromHost.videoWithMetadata:
                let header = try await read(13)
                let frame = try await read(header.bigEndianInt(at: 0), max: Wire.maxFrameSize)
                if header[4] & Wire.ackRequestedFlag != 0 { send(Wire.frameAck(header.suffix(8))) }
                onVideo?(frame)

            case Wire.FromHost.displayConfig:
                let body = try await read(12)
                // The rotation in the low digits needs no work here: the picture arrives upright.
                let flips = body.bigEndianInt(at: 8) / 1000
                onDisplayConfig?(DisplayConfig(
                    width: body.bigEndianInt(at: 0), height: body.bigEndianInt(at: 4),
                    flipHorizontal: flips & 1 != 0, flipVertical: flips & 2 != 0
                ))

            case Wire.FromHost.codecSelected:
                onCodec?(try await read(1)[0] == 0 ? .hevc : .h264)

            case Wire.FromHost.audio:
                let size = try await read(4).bigEndianInt(at: 0)
                onAudio?(try await read(size, max: Wire.maxAudioSize))

            case Wire.FromHost.pong, Wire.FromHost.desktopGeometry:
                _ = try await read(8)

            default:
                throw StreamError.badData
            }
        }
    }

    func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() { connection.cancel() }

    private func read(_ count: Int, max: Int = 255) async throws -> Data {
        guard count > 0, count <= max else { throw StreamError.badData }
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                if let data, data.count == count {
                    continuation.resume(returning: Data(data))
                } else {
                    continuation.resume(throwing: StreamError.closed)
                }
            }
        }
    }
}
