import CryptoKit
import Foundation

/// 端末ごとの長期的な身元鍵（Ed25519）。ペアリング時に公開鍵を交換し、以後の接続で署名検証する。
public struct DeviceIdentity: @unchecked Sendable {
    public let signingKey: Curve25519.Signing.PrivateKey

    public init(signingKey: Curve25519.Signing.PrivateKey) {
        self.signingKey = signingKey
    }

    public static func generate() -> DeviceIdentity {
        DeviceIdentity(signingKey: Curve25519.Signing.PrivateKey())
    }

    public var publicKey: Data { signingKey.publicKey.rawRepresentation }
    public var publicKeyDigest: Data { Self.digest(of: publicKey) }
    public var fingerprint: String { Self.fingerprint(of: publicKey) }

    public func sign(_ data: Data) throws -> Data {
        try signingKey.signature(for: data)
    }

    public static func verify(signature: Data, for data: Data, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: data)
    }

    public static func digest(of publicKey: Data) -> Data {
        Data(SHA256.hash(data: publicKey))
    }

    /// 人が見比べるための短い指紋（例: "3f9a 12c0 7be4 d551"）
    public static func fingerprint(of publicKey: Data) -> String {
        let hex = digest(of: publicKey).prefix(8).hexString
        return stride(from: 0, to: hex.count, by: 4).map { i -> String in
            let start = hex.index(hex.startIndex, offsetBy: i)
            let end = hex.index(start, offsetBy: 4)
            return String(hex[start..<end])
        }.joined(separator: " ")
    }

    /// キーチェーンから読み込み、なければ生成して保存する。
    public static func loadOrCreate(keychain: KeychainStore, account: String = "device-identity") throws -> DeviceIdentity {
        if let raw = try keychain.load(account),
           let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            return DeviceIdentity(signingKey: key)
        }
        let identity = DeviceIdentity.generate()
        try keychain.save(identity.signingKey.rawRepresentation, for: account)
        return identity
    }
}
