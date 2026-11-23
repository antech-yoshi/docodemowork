import Foundation
import Network

public enum FramedConnectionError: Error {
    case closed
    case timedOut(NWError?)
    case frameTooLarge(Int)
    case failed(NWError)
}

public extension FramedConnectionError {
    /// 接続先の名前（MagicDNS 名など）が引けなかったための失敗か
    var isNameResolutionFailure: Bool {
        switch self {
        case let .timedOut(error?), let .failed(error):
            if case .dns = error { return true }
            return false
        default:
            return false
        }
    }
}

/// TCP 上に「4 バイト長（ビッグエンディアン）+ 本体」のフレームを載せる薄いラッパー。
/// 状態はすべて `queue` 上で扱う。
public final class FramedConnection: @unchecked Sendable {
    public let connection: NWConnection
    public let queue: DispatchQueue

    /// 状態変化の通知（`queue` 上で呼ばれる）
    public var onStateChange: ((NWConnection.State) -> Void)?

    private var isReady = false
    private var failure: FramedConnectionError?
    private var lastWaitingError: NWError?
    private var readyContinuation: CheckedContinuation<Void, Error>?

    private let pendingLock = NSLock()
    private var pendingBytes = 0

    public init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
        connection.stateUpdateHandler = { [weak self] state in
            self?.handle(state)
        }
    }

    /// クライアント側の接続を作る
    public convenience init(host: String, port: UInt16, queue: DispatchQueue) {
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(rawValue: RemoteProtocol.defaultPort)!,
            using: Self.tcpParameters()
        )
        self.init(connection: connection, queue: queue)
    }

    public static func tcpParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 10
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .interactiveVideo
        return params
    }

    /// 相手の IP アドレス（IPv6 のスコープ "%utun3" などは除く）
    public var remoteAddress: String? {
        guard case let .hostPort(host, _) = connection.endpoint else { return nil }
        return Self.describe(host)
    }

    public static func describe(_ host: NWEndpoint.Host) -> String {
        let raw: String
        switch host {
        case let .ipv4(a): raw = "\(a)"
        case let .ipv6(a): raw = "\(a)"
        case let .name(n, _): raw = n
        @unknown default: raw = "\(host)"
        }
        return raw.split(separator: "%").first.map(String.init) ?? raw
    }

    /// 送信済みだがネットワークスタックにまだ渡っていないバイト数（映像の送信制御に使う）
    public var pendingSendBytes: Int {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        return pendingBytes
    }

    public func start() {
        connection.start(queue: queue)
    }

    public func cancel() {
        connection.cancel()
    }

    public func waitUntilReady(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                if self.isReady { return cont.resume() }
                if let failure = self.failure { return cont.resume(throwing: failure) }
                self.readyContinuation = cont
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    guard let pending = self.readyContinuation else { return }
                    self.readyContinuation = nil
                    pending.resume(throwing: FramedConnectionError.timedOut(self.lastWaitingError))
                    self.connection.cancel()
                }
            }
        }
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            isReady = true
            resumeReady(with: nil)
        case let .waiting(error):
            lastWaitingError = error
        case let .failed(error):
            failure = .failed(error)
            resumeReady(with: failure)
        case .cancelled:
            if failure == nil { failure = .closed }
            resumeReady(with: failure)
        default:
            break
        }
        onStateChange?(state)
    }

    private func resumeReady(with error: Error?) {
        guard let cont = readyContinuation else { return }
        readyContinuation = nil
        if let error { cont.resume(throwing: error) } else { cont.resume() }
    }

    // MARK: 送信

    public func send(frame body: Data, completion: ((NWError?) -> Void)? = nil) {
        var packet = Data(capacity: body.count + 4)
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { packet.append(contentsOf: $0) }
        packet.append(body)
        let size = packet.count
        adjustPending(size)
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            self?.adjustPending(-size)
            completion?(error)
        })
    }

    public func send(frame body: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            send(frame: body) { error in
                if let error { cont.resume(throwing: FramedConnectionError.failed(error)) } else { cont.resume() }
            }
        }
    }

    private func adjustPending(_ delta: Int) {
        pendingLock.lock()
        pendingBytes += delta
        pendingLock.unlock()
    }

    // MARK: 受信

    public func receiveFrame(completion: @escaping (Result<Data, Error>) -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] header, _, _, error in
            guard let self else { return completion(.failure(FramedConnectionError.closed)) }
            if let error { return completion(.failure(FramedConnectionError.failed(error))) }
            guard let header, header.count == 4 else { return completion(.failure(FramedConnectionError.closed)) }
            let length = Int(header.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
            guard length <= RemoteProtocol.maxFrameSize else {
                return completion(.failure(FramedConnectionError.frameTooLarge(length)))
            }
            if length == 0 { return completion(.success(Data())) }
            self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                if let error { return completion(.failure(FramedConnectionError.failed(error))) }
                guard let body, body.count == length else { return completion(.failure(FramedConnectionError.closed)) }
                completion(.success(body))
            }
        }
    }

    public func receiveFrame() async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            receiveFrame { cont.resume(with: $0) }
        }
    }
}
