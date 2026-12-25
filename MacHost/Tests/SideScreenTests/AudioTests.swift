import AVFoundation
import Network
import XCTest
import CoreAudio
@testable import SideScreen

final class AudioTests: XCTestCase {
    private let mac = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let tablet = CGRect(x: 1512, y: 0, width: 1920, height: 1200)

    func testAppFollowsItsLargestWindow() {
        let onMac = CGRect(x: 100, y: 100, width: 400, height: 300)
        let onTablet = CGRect(x: 1700, y: 100, width: 800, height: 600)
        let apps = TabletAudio.appsOnDisplay(tablet, windows: [(1, onMac), (2, onTablet), (3, onMac), (3, onTablet)], previous: [])
        XCTAssertEqual(apps, [2, 3])
    }

    func testAppLeavesWhenItsWindowMovesBack() {
        let apps = TabletAudio.appsOnDisplay(tablet, windows: [(1, mac)], previous: [1])
        XCTAssertEqual(apps, [])
    }

    func testAppWithoutVisibleWindowStays() {
        XCTAssertEqual(TabletAudio.appsOnDisplay(tablet, windows: [], previous: [1]), [1])
    }

    func testAppWithAMovingWindowIsLeftOut() {
        let here = CGRect(x: 0, y: 0, width: 100, height: 100)
        let windows: [(id: CGWindowID, pid: pid_t, frame: CGRect)] = [(10, 1, here), (11, 1, here), (20, 2, here), (30, 3, here)]
        let settled = TabletAudio.settled(windows, last: [10: here, 11: here.offsetBy(dx: 50, dy: 0), 20: here])
        XCTAssertEqual(settled.map(\.pid), [2])
    }

    func testConvertsFloatToWireFormat() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        buffer.frameLength = 512
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for i in 0..<512 {
            samples[2 * i] = 0.5
            samples[2 * i + 1] = -0.5
        }
        let output = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
        let converter = try XCTUnwrap(AVAudioConverter(from: format, to: output))
        let data = try XCTUnwrap(TabletAudio.convert(buffer.audioBufferList, format: format, with: converter))
        XCTAssertEqual(data.count, 512 * 4)
        let first = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self).prefix(2)) }
        XCTAssertEqual(Double(first[0]), 16384, accuracy: 2)
        XCTAssertEqual(Double(first[1]), -16384, accuracy: 2)
    }

    func testAudioReachesClientThatOptedIn() async throws {
        let received = try await bytesReceived(hello: [19, 8])
        // 13-byte display config, then the audio message.
        XCTAssertEqual(Array(received.dropFirst(13)), [20, 0, 0, 0, 4, 1, 2, 3, 4])
    }

    func testAudioIsNotSentToOlderClient() async throws {
        let received = try await bytesReceived(hello: [8])
        XCTAssertEqual(received.count, 13)
        XCTAssertEqual(received.first, 1)
    }

    /// Connects over loopback, sends `hello`, has the server send 4 bytes of
    /// audio, and returns everything the client got.
    private func bytesReceived(hello: [UInt8]) async throws -> Data {
        let server = StreamingServer(port: 0)
        let connected = expectation(description: "client connected")
        server.onClientConnected = { connected.fulfill() }
        try await server.start()
        defer { server.stop() }

        let port = try XCTUnwrap(server.boundPort.flatMap(NWEndpoint.Port.init(rawValue:)))
        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { client.cancel() }
        client.start(queue: .global())
        client.send(content: Data(hello), completion: .contentProcessed { _ in })
        await fulfillment(of: [connected], timeout: 5)

        server.sendAudio(Data([1, 2, 3, 4]))
        // A display config sent afterwards marks the end.
        let end = 13
        try await Task.sleep(nanoseconds: 300_000_000)
        server.sendDisplaySize()

        var data = Data()
        let expected = 2 * end + (hello.contains(19) ? 9 : 0)
        while data.count < expected {
            data += try await withCheckedThrowingContinuation { continuation in
                client.receive(minimumIncompleteLength: 1, maximumLength: 1024) { chunk, _, _, error in
                    if let chunk { continuation.resume(returning: chunk) } else {
                        continuation.resume(throwing: error ?? CancellationError())
                    }
                }
            }
        }
        return data.dropLast(end)
    }

    func testAppOwnFullScreenWindowCounts() {
        let mac = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let tablet = CGRect(x: 1728, y: 0, width: 1920, height: 1200)
        XCTAssertTrue(TabletAudio.counts(layer: 101, frame: tablet, displays: [mac, tablet]))
        XCTAssertTrue(TabletAudio.counts(layer: 0, frame: CGRect(x: 10, y: 10, width: 300, height: 200), displays: [mac, tablet]))
        XCTAssertTrue(TabletAudio.counts(layer: 101, frame: CGRect(x: 1728, y: 0, width: 1728, height: 1117), displays: [mac, tablet]))
        XCTAssertFalse(TabletAudio.counts(layer: 101, frame: CGRect(x: 1728, y: -32, width: 1920, height: 32), displays: [mac, tablet]))
    }

    func testHeadphonesKeepTheSound() {
        XCTAssertTrue(TabletAudio.isHeadphones(transport: kAudioDeviceTransportTypeBluetooth, source: nil))
        XCTAssertTrue(TabletAudio.isHeadphones(transport: kAudioDeviceTransportTypeBuiltIn, source: 0x6864_706E))
        XCTAssertFalse(TabletAudio.isHeadphones(transport: kAudioDeviceTransportTypeBuiltIn, source: 0x6973_706B)) // 'ispk'
        XCTAssertFalse(TabletAudio.isHeadphones(transport: kAudioDeviceTransportTypeHDMI, source: nil))
    }
}
