import Foundation
import Network

/// 認証後の暗号化された通信路。送信は専用キューで直列化し、暗号の連番と送信順を一致させる。
public final class SecureTransport: @unchecked Sendable {
    public let connection: FramedConnection
    private let channel: SecureChannel
    private let sendQueue: DispatchQueue

    /// 受信メッセージ（`connection.queue` 上で呼ばれる）
    public var onMessage: ((WireMessage) -> Void)?
    /// 切断（一度だけ呼ばれる。正常終了なら nil）
    public var onClose: ((Error?) -> Void)?

    private let lock = NSLock()
    private var closed = false
    private var sentBytes: UInt64 = 0
    private var receivedBytes: UInt64 = 0

    public init(connection: FramedConnection, channel: SecureChannel, label: String = "transport") {
        self.connection = connection
        self.channel = channel
        sendQueue = DispatchQueue(label: "\(label).send", qos: .userInteractive)
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    public var totalBytesSent: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return sentBytes
    }

    public var totalBytesReceived: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return receivedBytes
    }

    public var pendingSendBytes: Int { connection.pendingSendBytes }

    public func start() {
        connection.onStateChange = { [weak self] state in
            switch state {
            case let .failed(error): self?.finish(FramedConnectionError.failed(error))
            case .cancelled: self?.finish(nil)
            default: break
            }
        }
        receiveNext()
    }

    public func send(_ message: WireMessage, completion: ((Error?) -> Void)? = nil) {
        sendQueue.async { [self] in
            guard !isClosed else {
                completion?(FramedConnectionError.closed)
                return
            }
            do {
                let sealed = try channel.seal(try message.encode())
                lock.lock()
                sentBytes += UInt64(sealed.count + 4)
                lock.unlock()
                connection.send(frame: sealed) { [weak self] error in
                    completion?(error)
                    if let error { self?.finish(FramedConnectionError.failed(error)) }
                }
            } catch {
                completion?(error)
            }
        }
    }

    /// 相手に理由を伝えてから閉じる
    public func close(reason: ByeReason?) {
        guard let reason else {
            connection.cancel()
            return
        }
        let once = DispatchWorkItem { [weak self] in self?.connection.cancel() }
        send(.control(.bye(reason))) { _ in once.perform() }
        // 送れない状態でも確実に閉じる
        connection.queue.asyncAfter(deadline: .now() + 0.5, execute: once)
    }

    private func receiveNext() {
        connection.receiveFrame { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(frame):
                lock.lock()
                receivedBytes += UInt64(frame.count + 4)
                lock.unlock()
                do {
                    let message = try WireMessage.decode(try channel.open(frame))
                    onMessage?(message)
                } catch {
                    finish(error)
                    connection.cancel()
                    return
                }
                receiveNext()
            case let .failure(error):
                finish(error)
            }
        }
    }

    private func finish(_ error: Error?) {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        let handler = onClose
        onClose = nil
        onMessage = nil
        handler?(error)
    }
}
