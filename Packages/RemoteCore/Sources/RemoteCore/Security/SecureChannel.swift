import CryptoKit
import Foundation

public enum SecureChannelError: Error, Equatable {
    case frameTooShort
    case authenticationFailed
}

/// ハンドシェイクで得た鍵で各フレームを ChaCha20-Poly1305 で暗号化する。
/// ノンスは方向ごとの連番。TCP 上で順序が保証されるので、順番が狂ったり改ざんされたフレームは復号に失敗する。
public final class SecureChannel: @unchecked Sendable {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0
    private let sendLock = NSLock()
    private let receiveLock = NSLock()

    static let tagSize = 16

    public init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    /// 呼び出し側は送信順にこのメソッドを呼ぶこと（連番がそのまま順序になる）
    public func seal(_ plaintext: Data) throws -> Data {
        sendLock.lock()
        let counter = sendCounter
        sendCounter &+= 1
        sendLock.unlock()
        let box = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: Self.nonce(counter))
        var out = Data(capacity: box.ciphertext.count + Self.tagSize)
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    public func open(_ frame: Data) throws -> Data {
        guard frame.count >= Self.tagSize else { throw SecureChannelError.frameTooShort }
        receiveLock.lock()
        defer { receiveLock.unlock() }
        let split = frame.endIndex - Self.tagSize
        do {
            let box = try ChaChaPoly.SealedBox(
                nonce: Self.nonce(receiveCounter),
                ciphertext: frame[frame.startIndex..<split],
                tag: frame[split..<frame.endIndex]
            )
            let plaintext = try ChaChaPoly.open(box, using: receiveKey)
            receiveCounter &+= 1
            return plaintext
        } catch {
            throw SecureChannelError.authenticationFailed
        }
    }

    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.littleEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }
}
