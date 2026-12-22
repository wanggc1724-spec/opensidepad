import AVFoundation
import SwiftUI

/// The connection as the interface sees it.
@MainActor
final class Session: ObservableObject {
    enum State: Equatable { case idle, connecting, streaming }

    @Published private(set) var state = State.idle
    @Published private(set) var pairing = Pairing.load()
    @Published var error: String?

    let display = DisplayUIView()
    private var task: Task<Void, Never>?
    private var client: StreamClient?
    private var resumeWhenActive = false

    private let deviceName = UIDevice.current.name
    private let deviceID: UUID = {
        if let saved = UserDefaults.standard.string(forKey: "deviceID").flatMap(UUID.init) { return saved }
        let new = UUID()
        UserDefaults.standard.set(new.uuidString, forKey: "deviceID")
        return new
    }()

    func pair(host: String, port: UInt16, code: String) {
        run { [deviceName] in
            let client = try await StreamClient.open(host: host, port: port)
            defer { client.close() }
            let (token, name) = try await withTaskCancellationHandler {
                try await client.pair(code: code, deviceName: deviceName)
            } onCancel: { client.close() }
            return Pairing(host: host, port: port, token: token, name: name)
        }
    }

    func connect(to pairing: Pairing) {
        run { pairing }
    }

    func disconnect() {
        task?.cancel()
        client?.close()
    }

    /// iPadOS suspends the app's network in the background, so leave cleanly and come back.
    func scenePhaseChanged(to phase: ScenePhase) {
        if phase == .background, state != .idle {
            resumeWhenActive = true
            disconnect()
        } else if phase == .active, resumeWhenActive, let pairing {
            resumeWhenActive = false
            connect(to: pairing)
        }
    }

    private func run(_ target: @escaping () async throws -> Pairing) {
        let previous = task
        disconnect()
        error = nil
        task = Task {
            await previous?.value
            state = .connecting
            UIApplication.shared.isIdleTimerDisabled = true
            do {
                try await stream(target())
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            client = nil
            UIApplication.shared.isIdleTimerDisabled = false
            state = .idle
        }
    }

    private func stream(_ target: Pairing) async throws {
        let client = try await StreamClient.open(target)
        self.client = client
        defer { client.close() }
        try Task.checkCancellation()
        try await client.authenticate(token: target.token, deviceName: deviceName)
        target.save()
        pairing = target

        let audio = AudioPlayer()
        defer { audio.stop() }
        let layer = display.videoLayer
        layer.flushAndRemoveImage()
        var converter = FrameConverter()
        client.onCodec = { converter.codec = $0 }
        client.onAudio = audio.play
        client.onDisplayConfig = { [weak self] config in
            Task { @MainActor in
                self?.display.config = config
                self?.state = .streaming
            }
        }
        client.onVideo = { frame in
            // Decoding stops for good after an error, and needs a new keyframe to restart.
            if layer.status == .failed {
                layer.flush()
                client.send(Wire.forceKeyframeRequest)
            }
            if let sample = converter.sampleBuffer(from: frame) { layer.enqueue(sample) }
        }
        display.onTouch = { client.send(Wire.touch($0, action: $1)) }

        let size = UIScreen.main.nativeBounds.size
        client.send(Wire.capabilities(
            maxWidth: Int(max(size.width, size.height)), maxHeight: Int(min(size.width, size.height)),
            deviceID: deviceID, deviceName: deviceName
        ))
        client.send(Wire.forceKeyframeRequest)
        try await client.receive()
    }
}
