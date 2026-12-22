import AVFoundation
@testable import OpenSidePad
import XCTest

final class ClientTests: XCTestCase {
    func testPairingLinkFromTheMac() throws {
        let token = Data((0..<32).map { UInt8($0 * 8 % 256) ^ 0xFB })
        let base64 = token.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let link = "sidescreen://192.168.1.5:54322?t=\(base64)&name=My%20Mac&alt=100.64.0.2,192.168.1.5"
        let pairing = try XCTUnwrap(Pairing(url: XCTUnwrap(URL(string: link))))
        XCTAssertEqual(pairing, Pairing(host: "192.168.1.5", port: 54322, token: token, name: "My Mac", altHosts: ["100.64.0.2"]))
        for bad in ["https://192.168.1.5:54322?t=\(base64)", "sidescreen://192.168.1.5?t=\(base64)", "sidescreen://192.168.1.5:54322?t=AAAA"] {
            XCTAssertNil(Pairing(url: try XCTUnwrap(URL(string: bad))), bad)
        }
    }

    func testTouchBytes() {
        let two = Wire.touch([CGPoint(x: 0.5, y: 1), CGPoint(x: 0, y: 0.25)], action: .up)
        XCTAssertEqual([UInt8](two), [2, 2, 0, 0, 0, 0x3F, 0, 0, 0x80, 0x3F, 0, 0, 0, 0, 0, 0, 0x80, 0x3E, 2, 0, 0, 0])
        XCTAssertEqual(Wire.touch([.zero], action: .down).count, 14)
    }

    func testCapabilitiesEndWithTheMessageThatStartsTheStream() {
        let id = UUID(uuidString: "0F000000-0000-0000-0000-0000000000A1")!
        let bytes = [UInt8](Wire.capabilities(maxWidth: 2732, maxHeight: 2048, deviceID: id, deviceName: "A"))
        XCTAssertEqual(Array(bytes[0..<7]), [11, 0x80 | 21, 0x80 | 44, 0x80 | 16, 0x80, 12, 18])
        XCTAssertEqual(Array(bytes[7..<9]), [0x80, 0x8F])
        XCTAssertEqual(Array(bytes.suffix(7)), [0x8A, 0x81, 0x81, 0x84, 0x81, 19, 8])
    }

    func testHandshakeNamesFitTheHostsLimit() {
        let request = Wire.authRequest(token: Data(count: 32), deviceName: String(repeating: "平", count: 40))
        XCTAssertEqual(request[36], 63)
        XCTAssertEqual(request.count, 37 + 63)
        XCTAssertEqual(Wire.pairingRequest(code: "12345678", deviceName: "").count, 37 + 4)
    }

    func testTouchOutsideThePictureIsClampedToItsEdge() {
        let picture = CGRect(x: 0, y: 100, width: 1000, height: 500)
        XCTAssertEqual(DisplayUIView.position(CGPoint(x: 250, y: 350), in: picture), CGPoint(x: 0.25, y: 0.5))
        XCTAssertEqual(DisplayUIView.position(CGPoint(x: 1000, y: 20), in: picture), CGPoint(x: 1, y: 0))
    }

    func testNalUnitsWithBothStartCodeLengths() {
        let frame = Data([9, 0, 0, 0, 1, 0x40, 1, 7, 0, 0, 1, 0x26, 0, 0, 3, 5]).dropFirst()
        XCTAssertEqual(FrameConverter.nalUnits(in: frame).map { [UInt8](frame[$0]) }, [[0x40, 1, 7], [0x26, 0, 0, 3, 5]])
        XCTAssertTrue(FrameConverter.nalUnits(in: Data([0, 0])).isEmpty)
    }

    func testRealVideoBecomesSampleBuffers() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "demo", withExtension: "h264"))
        let video = try Data(contentsOf: url)
        var converter = FrameConverter()
        converter.codec = .h264
        XCTAssertNotNil(converter.sampleBuffer(from: video))
        XCTAssertGreaterThan(try XCTUnwrap(converter.format).dimensions.width, 0)
    }
}
