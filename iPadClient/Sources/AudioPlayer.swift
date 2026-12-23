import AVFoundation

/// Plays the host's sound: 48 kHz stereo, interleaved signed 16-bit PCM.
final class AudioPlayer {
    /// 150 ms, queued as silence whenever the queue has run dry. Starting again with an
    /// empty queue would leave every later Wi-Fi hiccup audible, as crackling.
    private static let reserveFrames = 7200
    /// 300 ms, the most the sound can lag.
    private static let maxQueuedFrames = 14400

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private let lock = NSLock()
    private var queuedFrames = 0
    private var skipping = false

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func play(_ pcm: Data) {
        let frames = pcm.count / 4
        guard frames > 0, startIfNeeded(), let silence = reserve(frames),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { bytes in
            for frame in 0..<frames {
                for channel in 0..<2 {
                    let sample = bytes.loadUnaligned(fromByteOffset: frame * 4 + channel * 2, as: Int16.self)
                    channels[channel][frame] = Float(Int16(littleEndian: sample)) / 32768
                }
            }
        }
        if silence > 0, let quiet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(silence)) {
            quiet.frameLength = quiet.frameCapacity // New buffers are zeroed.
            schedule(quiet)
        }
        schedule(buffer)
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        node.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in self?.release(frames) }
    }

    func stop() {
        node.stop()
        engine.stop()
    }

    /// The engine also stops by itself when the audio route changes (headphones, a call).
    private func startIfNeeded() -> Bool {
        if engine.isRunning { return true }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            node.play()
            return true
        } catch {
            return false
        }
    }

    /// The silence to queue first, or nil to drop this sound: once the queue has overflowed,
    /// until it is back at the reserve, so sound can't fall behind the picture.
    private func reserve(_ frames: Int) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        if queuedFrames <= Self.reserveFrames { skipping = false }
        if queuedFrames + frames > Self.maxQueuedFrames { skipping = true }
        if skipping { return nil }
        let silence = queuedFrames == 0 ? Self.reserveFrames : 0
        queuedFrames += silence + frames
        return silence
    }

    private func release(_ frames: Int) {
        lock.lock()
        queuedFrames -= frames
        lock.unlock()
    }
}
