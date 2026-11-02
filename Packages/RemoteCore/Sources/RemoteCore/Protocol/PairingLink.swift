import Foundation

/// Mac のペアリング画面に表示する QR コードの中身。
/// iPhone の標準カメラで読み取ってもアプリが開くよう、カスタム URL スキームにしている。
public struct PairingLink: Equatable, Sendable {
    public var hostName: String
    /// 接続先候補。MagicDNS 名を先頭に、Tailscale IP を続ける。
    public var addresses: [String]
    public var port: UInt16
    public var code: String
    /// Mac の公開鍵の SHA-256（ペアリング時に中間者がいないことの確認に使う）
    public var hostKeyDigest: Data?

    public init(hostName: String, addresses: [String], port: UInt16, code: String, hostKeyDigest: Data?) {
        self.hostName = hostName
        self.addresses = addresses
        self.port = port
        self.code = code
        self.hostKeyDigest = hostKeyDigest
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = RemoteProtocol.urlScheme
        c.host = "pair"
        var items = [
            URLQueryItem(name: "name", value: hostName),
            URLQueryItem(name: "addr", value: addresses.joined(separator: ",")),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "code", value: code),
        ]
        if let hostKeyDigest {
            items.append(URLQueryItem(name: "fp", value: hostKeyDigest.base64URLEncodedString()))
        }
        c.queryItems = items
        return c.url!
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == RemoteProtocol.urlScheme,
              url.host?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let addresses = (value("addr") ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !addresses.isEmpty,
              let code = value("code"), !code.isEmpty,
              let port = UInt16(value("port") ?? "")
        else { return nil }
        self.hostName = value("name") ?? "Mac"
        self.addresses = addresses
        self.port = port
        self.code = code
        self.hostKeyDigest = value("fp").flatMap { Data(base64URLEncoded: $0) }
    }
}

public extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded string: String) {
        var s = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }

    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
