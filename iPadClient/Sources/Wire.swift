import Foundation

/// The byte protocol shared with the Mac host (MacHost/Sources/StreamingServer.swift).
enum Wire {
    enum FromHost {
        static let video: UInt8 = 0
        static let displayConfig: UInt8 = 1
        static let pong: UInt8 = 5
        static let videoWithMetadata: UInt8 = 6
        static let codecSelected: UInt8 = 10
        static let desktopGeometry: UInt8 = 13
        static let audio: UInt8 = 20
    }

    static let keyframeFlag: UInt8 = 1
    static let ackRequestedFlag: UInt8 = 2

    static let maxFrameSize = 32 * 1024 * 1024
    static let maxAudioSize = 1024 * 1024

    enum TouchAction: Int32 { case down = 0, move = 1, up = 2 }

    /// What this iPad can do. Type 8 comes last: it completes the host's startup.
    static func capabilities(maxWidth: Int, maxHeight: Int, deviceID: UUID, deviceName: String) -> Data {
        var out = Data([11])
        for value in [maxWidth, maxHeight] {
            let clamped = min(max(value, 0), 16383)
            out.append(0x80 | UInt8(clamped >> 7))
            out.append(0x80 | UInt8(clamped & 0x7F))
        }
        out.append(12)
        out.append(18)
        out.append(identity(id: deviceID, name: deviceName))
        out.append(contentsOf: [19, 8])
        return out
    }

    /// Every byte carries 4 bits and has the high bit set, so older hosts can skip it.
    static func identity(id: UUID, name: String) -> Data {
        let nameBytes = Array(name.utf8.prefix(0x7F))
        func nibbles(_ bytes: [UInt8]) -> [UInt8] { bytes.flatMap { [0x80 | ($0 >> 4), 0x80 | ($0 & 0x0F)] } }
        return Data(nibbles(withUnsafeBytes(of: id.uuid) { Array($0) }) + [0x80 | UInt8(nameBytes.count)] + nibbles(nameBytes))
    }

    static func touch(_ points: [CGPoint], action: TouchAction) -> Data {
        var out = Data([2, UInt8(points.count)])
        for point in points {
            for value in [point.x, point.y] {
                withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { out.append(contentsOf: $0) }
            }
        }
        withUnsafeBytes(of: action.rawValue.littleEndian) { out.append(contentsOf: $0) }
        return out
    }

    static func frameAck(_ timestamp: Data) -> Data { Data([21]) + timestamp }

    static let forceKeyframeRequest = Data([7, 1])

    // MARK: Handshake

    static let handshakeResponseMagic = Data("SSWR".utf8)
    static let pairingResponseMagic = Data("SSPR".utf8)

    static func authRequest(token: Data, deviceName: String) -> Data {
        Data("SSWA".utf8) + token + nameField(deviceName)
    }

    static func pairingRequest(code: String, deviceName: String) -> Data {
        let digits = Data(code.utf8)
        return Data("SSPC".utf8) + digits + Data(count: 32 - digits.count) + nameField(deviceName)
    }

    /// The host accepts 1 to 64 bytes of valid UTF-8.
    private static func nameField(_ name: String) -> Data {
        var name = name.isEmpty ? "iPad" : name
        while name.utf8.count > 64 { name.removeLast() }
        return Data([UInt8(name.utf8.count)]) + Data(name.utf8)
    }
}

extension Data {
    func bigEndianInt(at offset: Int) -> Int {
        Int(Int32(bitPattern: self[startIndex + offset ..< startIndex + offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }))
    }
}
