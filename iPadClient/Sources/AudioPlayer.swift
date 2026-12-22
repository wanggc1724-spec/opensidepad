import AVFoundation

/// Plays the host's sound: 48 kHz stereo, interleaved signed 16-bit PCM.
final class AudioPlayer {
    /// 100 ms: rides out Wi-Fi jitter, and is the most the sound can lag.
    private static let maxQueuedFrames = 4800

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private let lock = NSLock()
    private var queuedFrames = 0

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func play(_ pcm: Data) {
        let frames = pcm.count / 4
        guard frames > 0, startIfNeeded(), reserve(frames),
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

    /// False when the queue is full: that sound is dropped, so it can't fall behind the picture.
    private func reserve(_ frames: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard queuedFrames == 0 || queuedFrames + frames <= Self.maxQueuedFrames else { return false }
        queuedFrames += frames
        return true
    }

    private func release(_ frames: Int) {
        lock.lock()
        queuedFrames -= frames
        lock.unlock()
    }
}
