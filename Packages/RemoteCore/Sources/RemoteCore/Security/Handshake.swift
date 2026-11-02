import CryptoKit
import Foundation

// 接続ごとの認証と鍵交換。
//
//   iPhone → Mac  ClientHello  : 身元公開鍵(Ed25519) + 一時鍵(X25519) + 乱数 + 端末名
//   Mac → iPhone  ServerHello  : 身元公開鍵 + 一時鍵 + 乱数 + ここまでの記録への署名
//   iPhone → Mac  ClientAuth   : 記録への署名（+ ペアリング時はペアリングコードの証明）
//   Mac → iPhone  ServerResult : 結果（ペアリング時は Mac 上の承認待ちを挟む）
//
// 一時鍵の ECDH 共有値と記録のハッシュから方向別の暗号鍵を導出する。
// Tailscale への参加だけでは操作できず、Mac に登録済みの身元鍵で署名できた端末だけが通る。

public enum HandshakeStatus: UInt8, Sendable {
    case ok = 0
    case notPaired = 1
    case badSignature = 2
    case badPairingCode = 3
    case pairingClosed = 4
    case rateLimited = 5
    case rejectedByUser = 6
    case versionMismatch = 7
    case awaitingApproval = 8
    case expired = 9

    public var defaultMessage: String {
        switch self {
        case .ok: "認証しました。"
        case .notPaired: "このiPhoneはMacに登録されていません。Macで「iPhoneを追加」からペアリングしてください。"
        case .badSignature: "認証に失敗しました。"
        case .badPairingCode: "ペアリングコードが違います。"
        case .pairingClosed: "Macのペアリング受付が開いていません。Macで「iPhoneを追加」を開いてください。"
        case .rateLimited: "認証の失敗が続いたため、しばらく接続できません。"
        case .rejectedByUser: "Mac側で登録が拒否されました。"
        case .versionMismatch: "アプリのバージョンが合いません。iPhoneとMacのアプリを更新してください。"
        case .awaitingApproval: "Macで承認を待っています。"
        case .expired: "登録の有効期限が切れました。Macで再度ペアリングしてください。"
        }
    }
}

public enum HandshakeError: Error, Equatable {
    case timeout
    case malformed
    case versionMismatch(UInt16)
    case badServerSignature
    /// 登録時と Mac の鍵が違う（別の Mac / Mac 側の再インストール / なりすまし）
    case hostKeyMismatch
    case badClientSignature
    case rejected(HandshakeStatus, String)
}

public enum PairedDeviceLookup: Sendable {
    case paired
    case notPaired
    case expired
}

public struct PairingApprovalRequest: Sendable {
    public var deviceName: String
    public var deviceModel: String
    public var publicKey: Data
    /// iPhone と Mac に同じ数字が出ていれば、途中で割り込まれていない
    public var verificationCode: String
    public var remoteAddress: String?
}

public struct ServerHandshakePolicy: Sendable {
    /// false を返すと接続を拒否（認証失敗が続いている送信元など）
    public var isAllowed: @Sendable (_ remoteAddress: String?) -> Bool
    public var lookupDevice: @Sendable (_ publicKey: Data) -> PairedDeviceLookup
    /// ペアリング受付中ならそのコード
    public var currentPairingCode: @Sendable () -> String?
    /// Mac 上で利用者に承認を求める。true なら登録してよい（登録処理も呼び出し側で行う）。
    public var approvePairing: @Sendable (PairingApprovalRequest) async -> Bool
    public var recordFailure: @Sendable (_ remoteAddress: String?, _ status: HandshakeStatus) -> Void

    public init(
        isAllowed: @escaping @Sendable (String?) -> Bool,
        lookupDevice: @escaping @Sendable (Data) -> PairedDeviceLookup,
        currentPairingCode: @escaping @Sendable () -> String?,
        approvePairing: @escaping @Sendable (PairingApprovalRequest) async -> Bool,
        recordFailure: @escaping @Sendable (String?, HandshakeStatus) -> Void
    ) {
        self.isAllowed = isAllowed
        self.lookupDevice = lookupDevice
        self.currentPairingCode = currentPairingCode
        self.approvePairing = approvePairing
        self.recordFailure = recordFailure
    }
}

public struct ServerHandshakeOutcome: Sendable {
    public var channel: SecureChannel
    public var clientPublicKey: Data
    public var deviceName: String
    public var deviceModel: String
    public var isNewPairing: Bool
}

public enum ClientHandshakeMode: Sendable {
    case session(pinnedHostKey: Data)
    case pairing(
        code: String,
        expectedHostKeyDigest: Data?,
        onVerificationCode: @Sendable (String) -> Void,
        onAwaitingApproval: @Sendable () -> Void
    )
}

public struct ClientHandshakeOutcome: Sendable {
    public var channel: SecureChannel
    public var hostPublicKey: Data
    public var hostName: String
}

// MARK: - メッセージ

enum HandshakeMessageType: UInt8 {
    case clientHello = 0x01
    case serverHello = 0x02
    case clientAuth = 0x03
    case serverResult = 0x04
}

struct ClientHello {
    var version: UInt16
    var isPairing: Bool
    var identityKey: Data
    var ephemeralKey: Data
    var nonce: Data
    var deviceName: String
    var deviceModel: String

    func encode() -> Data {
        var w = ByteWriter(capacity: 160)
        w.u8(HandshakeMessageType.clientHello.rawValue)
        w.raw(RemoteProtocol.magic)
        w.u16(version)
        w.bool(isPairing)
        w.raw(identityKey)
        w.raw(ephemeralKey)
        w.raw(nonce)
        w.string(String(deviceName.prefix(64)))
        w.string(String(deviceModel.prefix(64)))
        return w.data
    }

    static func decode(_ data: Data) throws -> ClientHello {
        var r = ByteReader(data)
        guard try r.u8() == HandshakeMessageType.clientHello.rawValue,
              try r.raw(count: 4) == RemoteProtocol.magic
        else { throw HandshakeError.malformed }
        return ClientHello(
            version: try r.u16(),
            isPairing: try r.bool(),
            identityKey: try r.raw(count: 32),
            ephemeralKey: try r.raw(count: 32),
            nonce: try r.raw(count: 32),
            deviceName: String(try r.string().prefix(64)),
            deviceModel: String(try r.string().prefix(64))
        )
    }
}

struct ServerHello {
    var version: UInt16
    var identityKey: Data
    var ephemeralKey: Data
    var nonce: Data
    var hostName: String
    var signature: Data

    /// 署名対象（署名フィールドを除いた部分）
    func unsignedBytes() -> Data {
        var w = ByteWriter(capacity: 160)
        w.u8(HandshakeMessageType.serverHello.rawValue)
        w.raw(RemoteProtocol.magic)
        w.u16(version)
        w.raw(identityKey)
        w.raw(ephemeralKey)
        w.raw(nonce)
        w.string(String(hostName.prefix(64)))
        return w.data
    }

    func encode() -> Data {
        var w = ByteWriter(capacity: 240)
        w.raw(unsignedBytes())
        w.bytes(signature)
        return w.data
    }

    static func decode(_ data: Data) throws -> ServerHello {
        var r = ByteReader(data)
        guard try r.u8() == HandshakeMessageType.serverHello.rawValue,
              try r.raw(count: 4) == RemoteProtocol.magic
        else { throw HandshakeError.malformed }
        return ServerHello(
            version: try r.u16(),
            identityKey: try r.raw(count: 32),
            ephemeralKey: try r.raw(count: 32),
            nonce: try r.raw(count: 32),
            hostName: String(try r.string().prefix(64)),
            signature: try r.bytes()
        )
    }
}

struct ClientAuth {
    var signature: Data
    var pairingProof: Data

    func encode() -> Data {
        var w = ByteWriter(capacity: 120)
        w.u8(HandshakeMessageType.clientAuth.rawValue)
        w.bytes(signature)
        w.bytes(pairingProof)
        return w.data
    }

    static func decode(_ data: Data) throws -> ClientAuth {
        var r = ByteReader(data)
        guard try r.u8() == HandshakeMessageType.clientAuth.rawValue else { throw HandshakeError.malformed }
        return ClientAuth(signature: try r.bytes(), pairingProof: try r.bytes())
    }
}

struct ServerResult {
    var status: HandshakeStatus
    var message: String

    func encode() -> Data {
        var w = ByteWriter(capacity: 64)
        w.u8(HandshakeMessageType.serverResult.rawValue)
        w.u8(status.rawValue)
        w.string(message)
        return w.data
    }

    static func decode(_ data: Data) throws -> ServerResult {
        var r = ByteReader(data)
        guard try r.u8() == HandshakeMessageType.serverResult.rawValue,
              let status = HandshakeStatus(rawValue: try r.u8())
        else { throw HandshakeError.malformed }
        return ServerResult(status: status, message: try r.string())
    }
}

// MARK: - 鍵導出

enum HandshakeCrypto {
    static func randomBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "乱数の生成に失敗しました")
        return data
    }

    static func transcript1(clientHello: Data, serverHelloUnsigned: Data) -> Data {
        var h = SHA256()
        h.update(data: Data("DCDW-v1 transcript".utf8))
        h.update(data: clientHello)
        h.update(data: serverHelloUnsigned)
        return Data(h.finalize())
    }

    static func serverSignedData(_ th1: Data) -> Data { Data("DCDW-v1 server".utf8) + th1 }
    static func clientSignedData(_ th1: Data) -> Data { Data("DCDW-v1 client".utf8) + th1 }

    static func transcript2(_ th1: Data, clientAuth: Data) -> Data {
        var h = SHA256()
        h.update(data: th1)
        h.update(data: clientAuth)
        return Data(h.finalize())
    }

    static func sharedSecret(privateKey: Curve25519.KeyAgreement.PrivateKey, peerPublicKey: Data) throws -> SharedSecret {
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicKey)
        return try privateKey.sharedSecretFromKeyAgreement(with: peer)
    }

    static func sessionKeys(_ shared: SharedSecret, th2: Data) -> (clientToServer: SymmetricKey, serverToClient: SymmetricKey) {
        let c2s = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: th2, sharedInfo: Data("DCDW c2s".utf8), outputByteCount: 32)
        let s2c = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: th2, sharedInfo: Data("DCDW s2c".utf8), outputByteCount: 32)
        return (c2s, s2c)
    }

    /// 両画面に表示して見比べる 6 桁の確認コード
    static func verificationCode(_ shared: SharedSecret, th1: Data) -> String {
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: th1, sharedInfo: Data("DCDW sas".utf8), outputByteCount: 4)
        let value = key.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let n = UInt32(bigEndian: value) % 1_000_000
        let s = String(format: "%06u", n)
        return "\(s.prefix(3)) \(s.suffix(3))"
    }

    static func normalizePairingCode(_ code: String) -> String {
        code.filter(\.isNumber)
    }

    static func pairingProof(_ shared: SharedSecret, th1: Data, code: String) -> Data {
        let info = Data("DCDW code:\(normalizePairingCode(code))".utf8)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: th1, sharedInfo: info, outputByteCount: 32)
        return Data(HMAC<SHA256>.authenticationCode(for: th1, using: key))
    }

    static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}

// MARK: - 手順

public enum ClientHandshake {
    public static func run(
        connection: FramedConnection,
        identity: DeviceIdentity,
        deviceName: String,
        deviceModel: String,
        mode: ClientHandshakeMode,
        stepTimeout: TimeInterval = 10,
        approvalTimeout: TimeInterval = 180
    ) async throws -> ClientHandshakeOutcome {
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        var isPairing = false
        if case .pairing = mode { isPairing = true }

        let hello = ClientHello(
            version: RemoteProtocol.version,
            isPairing: isPairing,
            identityKey: identity.publicKey,
            ephemeralKey: ephemeral.publicKey.rawRepresentation,
            nonce: HandshakeCrypto.randomBytes(32),
            deviceName: deviceName,
            deviceModel: deviceModel
        )
        let helloBytes = hello.encode()
        try await connection.send(frame: helloBytes)

        let replyData = try await connection.receiveFrame(timeout: stepTimeout)
        if replyData.first == HandshakeMessageType.serverResult.rawValue {
            let result = try ServerResult.decode(replyData)
            throw HandshakeError.rejected(result.status, result.message)
        }
        let serverHello = try ServerHello.decode(replyData)
        guard serverHello.version == RemoteProtocol.version else {
            throw HandshakeError.versionMismatch(serverHello.version)
        }

        let th1 = HandshakeCrypto.transcript1(clientHello: helloBytes, serverHelloUnsigned: serverHello.unsignedBytes())
        guard DeviceIdentity.verify(
            signature: serverHello.signature,
            for: HandshakeCrypto.serverSignedData(th1),
            publicKey: serverHello.identityKey
        ) else { throw HandshakeError.badServerSignature }

        switch mode {
        case let .session(pinnedHostKey):
            guard HandshakeCrypto.constantTimeEquals(pinnedHostKey, serverHello.identityKey) else {
                throw HandshakeError.hostKeyMismatch
            }
        case let .pairing(_, expectedDigest, _, _):
            if let expectedDigest,
               !HandshakeCrypto.constantTimeEquals(expectedDigest, DeviceIdentity.digest(of: serverHello.identityKey)) {
                throw HandshakeError.hostKeyMismatch
            }
        }

        let shared = try HandshakeCrypto.sharedSecret(privateKey: ephemeral, peerPublicKey: serverHello.ephemeralKey)
        var proof = Data()
        if case let .pairing(code, _, onVerificationCode, _) = mode {
            onVerificationCode(HandshakeCrypto.verificationCode(shared, th1: th1))
            proof = HandshakeCrypto.pairingProof(shared, th1: th1, code: code)
        }

        let auth = ClientAuth(signature: try identity.sign(HandshakeCrypto.clientSignedData(th1)), pairingProof: proof)
        let authBytes = auth.encode()
        try await connection.send(frame: authBytes)

        var result = try ServerResult.decode(try await connection.receiveFrame(timeout: stepTimeout))
        if result.status == .awaitingApproval {
            if case let .pairing(_, _, _, onAwaitingApproval) = mode { onAwaitingApproval() }
            result = try ServerResult.decode(try await connection.receiveFrame(timeout: approvalTimeout))
        }
        guard result.status == .ok else { throw HandshakeError.rejected(result.status, result.message) }

        let keys = HandshakeCrypto.sessionKeys(shared, th2: HandshakeCrypto.transcript2(th1, clientAuth: authBytes))
        return ClientHandshakeOutcome(
            channel: SecureChannel(sendKey: keys.clientToServer, receiveKey: keys.serverToClient),
            hostPublicKey: serverHello.identityKey,
            hostName: serverHello.hostName
        )
    }
}

public enum ServerHandshake {
    public static func run(
        connection: FramedConnection,
        identity: DeviceIdentity,
        hostName: String,
        policy: ServerHandshakePolicy,
        stepTimeout: TimeInterval = 10
    ) async throws -> ServerHandshakeOutcome {
        let remote = connection.remoteAddress

        func reject(_ status: HandshakeStatus, _ message: String? = nil) async throws -> Never {
            policy.recordFailure(remote, status)
            try? await connection.send(frame: ServerResult(status: status, message: message ?? status.defaultMessage).encode())
            throw HandshakeError.rejected(status, message ?? status.defaultMessage)
        }

        let helloBytes = try await connection.receiveFrame(timeout: stepTimeout)
        guard policy.isAllowed(remote) else { try await reject(.rateLimited) }
        let hello: ClientHello
        do {
            hello = try ClientHello.decode(helloBytes)
        } catch {
            try await reject(.versionMismatch)
        }
        guard hello.version == RemoteProtocol.version else { try await reject(.versionMismatch) }

        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        var serverHello = ServerHello(
            version: RemoteProtocol.version,
            identityKey: identity.publicKey,
            ephemeralKey: ephemeral.publicKey.rawRepresentation,
            nonce: HandshakeCrypto.randomBytes(32),
            hostName: hostName,
            signature: Data()
        )
        let th1 = HandshakeCrypto.transcript1(clientHello: helloBytes, serverHelloUnsigned: serverHello.unsignedBytes())
        serverHello.signature = try identity.sign(HandshakeCrypto.serverSignedData(th1))
        try await connection.send(frame: serverHello.encode())

        let authBytes = try await connection.receiveFrame(timeout: stepTimeout)
        guard let auth = try? ClientAuth.decode(authBytes) else { try await reject(.badSignature) }
        guard DeviceIdentity.verify(
            signature: auth.signature,
            for: HandshakeCrypto.clientSignedData(th1),
            publicKey: hello.identityKey
        ) else { try await reject(.badSignature) }

        let shared = try HandshakeCrypto.sharedSecret(privateKey: ephemeral, peerPublicKey: hello.ephemeralKey)

        if hello.isPairing {
            guard let code = policy.currentPairingCode() else { try await reject(.pairingClosed) }
            let expected = HandshakeCrypto.pairingProof(shared, th1: th1, code: code)
            guard HandshakeCrypto.constantTimeEquals(expected, auth.pairingProof) else { try await reject(.badPairingCode) }

            try await connection.send(frame: ServerResult(status: .awaitingApproval, message: HandshakeStatus.awaitingApproval.defaultMessage).encode())
            let request = PairingApprovalRequest(
                deviceName: hello.deviceName,
                deviceModel: hello.deviceModel,
                publicKey: hello.identityKey,
                verificationCode: HandshakeCrypto.verificationCode(shared, th1: th1),
                remoteAddress: remote
            )
            guard await policy.approvePairing(request) else { try await reject(.rejectedByUser) }
        } else {
            switch policy.lookupDevice(hello.identityKey) {
            case .paired: break
            case .notPaired: try await reject(.notPaired)
            case .expired: try await reject(.expired)
            }
        }

        try await connection.send(frame: ServerResult(status: .ok, message: HandshakeStatus.ok.defaultMessage).encode())
        let keys = HandshakeCrypto.sessionKeys(shared, th2: HandshakeCrypto.transcript2(th1, clientAuth: authBytes))
        return ServerHandshakeOutcome(
            channel: SecureChannel(sendKey: keys.serverToClient, receiveKey: keys.clientToServer),
            clientPublicKey: hello.identityKey,
            deviceName: hello.deviceName,
            deviceModel: hello.deviceModel,
            isNewPairing: hello.isPairing
        )
    }
}

// MARK: - タイムアウト付き受信

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    func fire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

public extension FramedConnection {
    /// 期限内にフレームが届かなければ接続を閉じて `HandshakeError.timeout` を投げる
    func receiveFrame(timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            let once = OnceFlag()
            receiveFrame { result in
                if once.fire() { cont.resume(with: result) }
            }
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                if once.fire() {
                    cont.resume(throwing: HandshakeError.timeout)
                    self?.cancel()
                }
            }
        }
    }
}
