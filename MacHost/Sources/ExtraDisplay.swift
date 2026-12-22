import CoreGraphics
import Foundation

/// A second or third tablet: its own virtual display, capture, server and
/// sound, on the main port + `slot`. Takes USB and Wi-Fi alike: adb reverse
/// points a USB tablet at this port, a Wi-Fi tablet gets it from this
/// display's own QR code. The display exists only while a tablet uses it.
///
/// Uses the Mac's current settings; only the display's position is its own.
/// Main thread only.
final class ExtraDisplay {
    private let slot: Int
    private let settings: DisplaySettings
    private let onTouch: (CGDirectDisplayID, Float, Float, Int, Int, Float, Float) -> Void
    private let onWirelessTablet: (String) -> Void
    private let onStatus: (String) -> Void

    private let manager: VirtualDisplayManager
    private var capture: ScreenCapture?
    private var server: StreamingServer?
    private var audio: TabletAudio?
    private var clientConnected = false
    private var stopped = false
    private var hideTimer: Timer?
    /// The current connection is only the app's reachability check. Network queue.
    private var isProbe = false
    private static let waiting = "Waiting for a tablet"

    init(
        slot: Int,
        settings: DisplaySettings,
        onTouch: @escaping (CGDirectDisplayID, Float, Float, Int, Int, Float, Float) -> Void,
        onWirelessTablet: @escaping (String) -> Void,
        onStatus: @escaping (String) -> Void
    ) {
        self.slot = slot
        self.settings = settings
        self.onTouch = onTouch
        self.onWirelessTablet = onWirelessTablet
        self.onStatus = onStatus
        manager = VirtualDisplayManager(slot: slot)
    }

    @MainActor
    func start() async {
        do {
            guard let port = UInt16(exactly: Int(settings.port) + slot) else {
                throw StreamingServerStartError.cancelledBeforeReady(port: settings.port)
            }
            let server = StreamingServer(port: port)
            self.server = server
            configure(server)
            try await server.start()
            debugLog("Display \(slot + 1) listening on port \(port)")
            onStatus(Self.waiting)
        } catch {
            debugLog("Display \(slot + 1) failed to start: \(error)")
            stop()
            onStatus("Failed: \(error.localizedDescription)")
        }
    }

    private func configure(_ server: StreamingServer) {
        server.touchEnabled = settings.touchEnabled
        server.expectedAuthToken = WirelessAuth.loadOrCreate()
        server.onWirelessClientPaired = { [weak self] name in
            Task { @MainActor in self?.onWirelessTablet(name) }
        }
        // The tablet app's "is the Mac there?" check opens a connection every
        // two seconds without saying who it is. It must not create a display.
        server.onPrepareForClient = { [weak self] key, _ in
            guard let self = self else { return true }
            self.isProbe = key == nil
            guard key != nil else { return true }
            Task { @MainActor in
                await self.showDisplay()
                self.server?.resumeProtocolStartup()
            }
            return false
        }
        server.onCodecNegotiated = { [weak self, weak server] codec in
            guard let self = self, let server = server, let capture = self.capture else { return }
            capture.negotiate(codec: codec, clientLimit: server.clientDecodeLimits, clientLimitTable: server.clientDecodeLimitTable)
            let encode = capture.encodeSize(for: codec)
            self.setGeometry(on: server, width: encode.width, height: encode.height)
        }
        server.onKeyframeRequested = { [weak self] force in
            self?.capture?.requestKeyframeOrReplayCachedFrame(force: force)
        }
        server.onClientConnected = { [weak self] in
            guard let self = self, !self.isProbe else { return }
            self.capture?.requestKeyframeOrReplayCachedFrame(force: true)
            Task { @MainActor in self.setConnected(true) }
        }
        server.onClientDisconnected = { [weak self] in
            Task { @MainActor in self?.setConnected(false) }
        }
        server.onTouchEvent = { [weak self] x, y, action, pointerCount, x2, y2 in
            guard let self = self, let displayID = self.manager.displayID else { return }
            self.onTouch(displayID, x, y, action, pointerCount, x2, y2)
        }
    }

    @MainActor
    private func showDisplay() async {
        hideTimer?.invalidate()
        guard capture == nil, !stopped, let server = server else { return }
        onStatus("Starting")
        do {
            let others = VirtualDisplayManager.displayFrames()
            let size = settings.resolutionSize
            try manager.createDisplay(
                width: size.width,
                height: size.height,
                refreshRate: settings.refreshRate,
                hiDPI: settings.hiDPI,
                name: "OpenSidePad \(slot + 1)"
            )
            try? manager.disableMirrorMode()
            try await Task.sleep(nanoseconds: 500_000_000)
            guard !stopped, let displayID = manager.displayID else { return }
            manager.placeExtraDisplay(others: others)

            let capture = try await ScreenCapture()
            try await capture.setupForVirtualDisplay(displayID, refreshRate: settings.effectiveRefreshRate)
            guard !stopped else { return }
            self.capture = capture
            let encode = ScreenCapture.physicalSize(for: displayID)
            setGeometry(on: server, width: encode.width, height: encode.height)
            capture.startStreaming(
                to: server,
                bitrateMbps: settings.effectiveBitrate,
                quality: settings.effectiveQuality,
                gamingBoost: settings.gamingBoost,
                frameRate: settings.effectiveRefreshRate
            )
            debugLog("Display \(slot + 1) created")
            // In case the tablet is gone again before it ever connects.
            scheduleHide()
        } catch {
            debugLog("Display \(slot + 1) failed: \(error)")
            hideDisplay()
            onStatus("Failed: \(error.localizedDescription)")
        }
    }

    /// Give a tablet that lost its connection time to come back before its
    /// windows are moved to the Mac.
    private func scheduleHide() {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            guard let self = self, !self.clientConnected else { return }
            self.hideDisplay()
            self.onStatus(Self.waiting)
        }
    }

    private func hideDisplay() {
        hideTimer?.invalidate()
        guard manager.isActive else { return }
        manager.saveDisplayPosition()
        capture?.stopStreaming()
        capture = nil
        manager.destroyDisplay()
        debugLog("Display \(slot + 1) removed")
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        clientConnected = false
        updateAudio(enabled: false)
        hideDisplay()
        server?.stop()
    }

    // MARK: - Live settings

    func updateEncoder(bitrateMbps: Int, quality: String, gamingBoost: Bool) {
        capture?.updateEncoderSettings(bitrateMbps: bitrateMbps, quality: quality, gamingBoost: gamingBoost)
    }

    func updateTransform(rotation: Int, flipHorizontal: Bool, flipVertical: Bool) {
        server?.updateDisplayTransform(rotation: rotation, flipHorizontal: flipHorizontal, flipVertical: flipVertical)
    }

    func updateTouch(enabled: Bool) {
        server?.touchEnabled = enabled
    }

    func updateAudio(enabled: Bool) {
        guard enabled, clientConnected, let server = server, server.clientSupportsAudio else {
            audio?.stop()
            audio = nil
            return
        }
        guard audio == nil else { return }
        audio = TabletAudio(
            displayID: { [weak self] in self?.manager.displayID },
            onPCM: { [weak server] in server?.sendAudio($0) }
        )
        audio?.start()
    }

    // MARK: - Helpers

    private func setConnected(_ connected: Bool) {
        guard !stopped, clientConnected != connected else { return }
        clientConnected = connected
        updateAudio(enabled: settings.audioEnabled)
        if connected { hideTimer?.invalidate() } else { scheduleHide() }
        onStatus(connected ? "Streaming to a tablet" : Self.waiting)
    }

    private func setGeometry(on server: StreamingServer, width: Int, height: Int) {
        let desktop = settings.resolutionSize
        server.setDesktopSize(width: desktop.width, height: desktop.height)
        server.setDisplaySize(width: width, height: height, rotation: settings.rotation, flipHorizontal: settings.flipHorizontal, flipVertical: settings.flipVertical)
    }
}
