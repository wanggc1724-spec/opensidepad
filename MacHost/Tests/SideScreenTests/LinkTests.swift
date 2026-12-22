import Network
import XCTest
@testable import SideScreen

final class FrameAckTests: XCTestCase {
    func testUnacknowledgedFramesMeanCongestionOnlyForClientsThatAck() async throws {
        let server = StreamingServer(port: 0)
        let connected = expectation(description: "connected")
        let cleared = expectation(description: "cleared")
        server.onClientConnected = { connected.fulfill() }
        server.onLinkCleared = { cleared.fulfill() }
        try await server.start()
        defer { server.stop() }
        let port = try XCTUnwrap(server.boundPort.flatMap(NWEndpoint.Port.init(rawValue:)))
        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { client.cancel() }
        client.start(queue: .global())
        client.send(content: Data([8]), completion: .contentProcessed { _ in })
        await fulfillment(of: [connected], timeout: 5)

        func ack(_ timestamp: UInt64) {
            var message = Data([21])
            withUnsafeBytes(of: timestamp.bigEndian) { message.append(contentsOf: $0) }
            client.send(content: message, completion: .contentProcessed { _ in })
        }
        let first = DispatchTime.now().uptimeNanoseconds
        server.sendFrame(Data([1]), timestamp: first, isKeyframe: true)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(server.isCongested, "a client that never acknowledged is not held back")

        ack(first)
        try await Task.sleep(nanoseconds: 50_000_000)
        let second = DispatchTime.now().uptimeNanoseconds
        server.sendFrame(Data([2]), timestamp: second)
        XCTAssertFalse(server.isCongested)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(server.isCongested)
        ack(second)
        await fulfillment(of: [cleared], timeout: 5)
        XCTAssertFalse(server.isCongested)
    }
}
