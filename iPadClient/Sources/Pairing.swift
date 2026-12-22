import Foundation
import Security

/// A computer this iPad is paired with.
struct Pairing: Codable, Equatable {
    var host: String
    var port: UInt16
    var token: Data
    var name: String
    /// Other addresses of the same computer, tried after `host`.
    var altHosts: [String] = []

    init(host: String, port: UInt16, token: Data, name: String, altHosts: [String] = []) {
        self.host = host
        self.port = port
        self.token = token
        self.name = name
        self.altHosts = altHosts
    }

    /// Parses the QR code's `sidescreen://host:port?t=token&name=…&alt=…`.
    init?(url: URL) {
        guard url.scheme == "sidescreen",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, !host.isEmpty,
              let port = parts.port.flatMap(UInt16.init(exactly:)), port > 0 else { return nil }
        func query(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        var base64 = (query("t") ?? "").replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let token = Data(base64Encoded: base64), token.count == 32 else { return nil }
        let alt = (query("alt") ?? "").split(separator: ",").map(String.init).filter { $0 != host }
        self.init(host: host, port: port, token: token, name: query("name") ?? "Computer", altHosts: Array(alt.prefix(4)))
    }

    // MARK: Storage. The token gives access to the screen, so it belongs in the keychain.

    private static let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "OpenSidePad", kSecAttrAccount: "pairing",
    ]

    static func load() -> Pairing? {
        var result: CFTypeRef?
        let query = item.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        SecItemDelete(Self.item as CFDictionary)
        SecItemAdd(Self.item.merging([kSecValueData: data]) { $1 } as CFDictionary, nil)
    }
}
