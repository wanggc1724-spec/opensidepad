import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation

/// Sends the sound of the apps on the tablet's display to the tablet. Those
/// apps go silent on the Mac; every other app keeps playing there.
///
/// Sound belongs to a process, not a window, so an app follows its largest
/// window. While the Mac plays through headphones, all sound stays in them.
/// Uses Core Audio process taps (macOS 14.2+). A tap ends with this
/// process, so the Mac can't be left muted.
final class TabletAudio {
    static var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    /// The wire format: 48 kHz stereo, interleaved signed 16-bit.
    private static let wireFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true)!

    private let displayID: () -> CGDirectDisplayID?
    private let onPCM: (Data) -> Void
    private let controlQueue = DispatchQueue(label: "tabletAudio.control", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "tabletAudio.io", qos: .userInteractive)
    private var timer: Timer?

    // controlQueue only
    private var stopped = false
    private var apps: Set<pid_t> = []
    private var lastFrames: [CGWindowID: CGRect] = [:]
    private var tapped: Set<AudioObjectID> = []
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    /// `displayID` is asked on the main thread; `onPCM` runs on an audio queue.
    init(displayID: @escaping () -> CGDirectDisplayID?, onPCM: @escaping (Data) -> Void) {
        self.displayID = displayID
        self.onPCM = onPCM
    }

    /// Main thread.
    func start() {
        guard #available(macOS 14.2, *), timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, let id = self.displayID() else { return }
            self.controlQueue.async { self.refresh(display: CGDisplayBounds(id)) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Main thread. Returns once the apps play on the Mac again.
    func stop() {
        timer?.invalidate()
        timer = nil
        guard #available(macOS 14.2, *) else { return }
        controlQueue.sync {
            stopped = true
            removeTap()
        }
    }

    // MARK: - Which apps

    /// The apps whose largest visible window is on `display`. An app with no
    /// visible window (minimized, hidden, another Space) stays where it was.
    static func appsOnDisplay(_ display: CGRect, windows: [(pid: pid_t, frame: CGRect)], previous: Set<pid_t>) -> Set<pid_t> {
        var largest: [pid_t: CGRect] = [:]
        for (pid, frame) in windows where frame.width * frame.height > (largest[pid].map { $0.width * $0.height } ?? 0) {
            largest[pid] = frame
        }
        let here = largest.filter { display.contains(CGPoint(x: $0.value.midX, y: $0.value.midY)) }.map(\.key)
        return previous.subtracting(largest.keys).union(here)
    }

    /// Leaves out every app that has a window in motion. Dragged windows, and
    /// all windows while Spaces slide, pass over displays they don't end up on.
    static func settled(_ windows: [(id: CGWindowID, pid: pid_t, frame: CGRect)], last: [CGWindowID: CGRect]) -> [(pid: pid_t, frame: CGRect)] {
        let moving = Set(windows.filter { last[$0.id] != $0.frame }.map(\.pid))
        return windows.filter { !moving.contains($0.pid) }.map { ($0.pid, $0.frame) }
    }

    /// Ordinary windows, and raised ones that cover most of a display: apps
    /// with their own full screen mode (抖音) put that window on a higher layer,
    /// and may not resize it with the display. Smaller raised windows are
    /// menus and panels.
    static func counts(layer: Int, frame: CGRect, displays: [CGRect]) -> Bool {
        layer == 0 || (layer > 0 && displays.contains { display in
            let shared = display.intersection(frame)
            return shared.width * shared.height > display.width * display.height / 2
        })
    }

    private static func visibleWindows() -> [(id: CGWindowID, pid: pid_t, frame: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let displays = Array(VirtualDisplayManager.displayFrames().values)
        return list.compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  counts(layer: layer, frame: frame, displays: displays) else { return nil }
            return (id, pid, frame)
        }
    }

    /// Browsers and Electron apps play sound from a helper process; this is
    /// the app that helper works for. Private, like CGVirtualDisplay.
    private static let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    @available(macOS 14.2, *)
    private func refresh(display: CGRect) {
        guard !stopped else { return }
        let windows = Self.visibleWindows()
        apps = Self.appsOnDisplay(display, windows: Self.settled(windows, last: lastFrames), previous: apps)
        lastFrames = Dictionary(windows.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })

        let processes = Self.playsThroughHeadphones() ? [] : Set(Self.audioProcesses().filter { process in
            guard let pid: pid_t = Self.read(process, kAudioProcessPropertyPID, 0) else { return false }
            return apps.contains(pid) || apps.contains(Self.responsiblePID?(pid) ?? pid)
        })
        guard processes != tapped else { return }

        removeTap()
        tapped = processes
        debugLog("Tablet audio: \(processes.count) audio process(es) of apps \(apps.sorted())")
        guard !processes.isEmpty else { return }
        do {
            try addTap(Array(processes))
        } catch {
            debugLog("Tablet audio failed: \(error)")
            removeTap()
        }
    }

    // MARK: - Headphones

    /// Bluetooth doesn't tell headphones from speakers; both are taken as the
    /// place the user wants to hear the Mac.
    static func isHeadphones(transport: UInt32, source: UInt32?) -> Bool {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return true
        case kAudioDeviceTransportTypeBuiltIn: return source == 0x6864_706E // 'hdpn', the headphone jack
        default: return false
        }
    }

    private static func playsThroughHeadphones() -> Bool {
        guard let device: AudioObjectID = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, 0),
              let transport: UInt32 = read(device, kAudioDevicePropertyTransportType, 0) else { return false }
        return isHeadphones(transport: transport, source: read(device, kAudioDevicePropertyDataSource, 0, scope: kAudioObjectPropertyScopeOutput))
    }

    // MARK: - Core Audio

    private static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    @available(macOS 14.2, *)
    private static func audioProcesses() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    @available(macOS 14.2, *)
    private func addTap(_ processes: [AudioObjectID]) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try Self.check(AudioHardwareCreateProcessTap(description, &tapID))

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "OpenSidePad tablet audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try Self.check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID))

        guard var asbd = Self.read(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
              let format = AVAudioFormat(streamDescription: &asbd),
              let converter = AVAudioConverter(from: format, to: Self.wireFormat) else {
            throw NSError(domain: "TabletAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported tap format"])
        }
        let onPCM = self.onPCM
        try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, ioQueue) { _, input, _, _, _ in
            if let pcm = Self.convert(input, format: format, with: converter) { onPCM(pcm) }
        })
        try Self.check(AudioDeviceStart(aggregateID, ioProcID))
        debugLog("Tablet audio started: \(format)")
    }

    @available(macOS 14.2, *)
    private func removeTap() {
        if let proc = ioProcID {
            AudioDeviceStop(aggregateID, proc)
            AudioDeviceDestroyIOProcID(aggregateID, proc)
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        tapped = []
    }

    static func convert(_ input: UnsafePointer<AudioBufferList>, format: AVAudioFormat, with converter: AVAudioConverter) -> Data? {
        guard let source = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input), source.frameLength > 0 else { return nil }
        let capacity = AVAudioFrameCount(Double(source.frameLength) * wireFormat.sampleRate / format.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: wireFormat, frameCapacity: capacity) else { return nil }
        var consumed = false
        converter.convert(to: output, error: nil) { _, status in
            status.pointee = consumed ? .noDataNow : .haveData
            defer { consumed = true }
            return consumed ? nil : source
        }
        guard output.frameLength > 0, let samples = output.int16ChannelData else { return nil }
        return Data(bytes: samples[0], count: Int(output.frameLength) * 4)
    }
}
