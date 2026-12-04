import Foundation
import QuartzCore
import RemoteCore

/// 認証済みの 1 台の iPhone との接続。受信したメッセージを入力・映像・制御に振り分ける。
final class ClientSession: StreamSink, @unchecked Sendable {
    let id = UUID()
    /// 認証が完了した順番（後から認証した接続ほど大きい）
    let ticket: UInt64
    let publicKey: Data
    let deviceName: String
    let deviceModel: String
    let remoteAddress: String?
    let connectedAt = Date()

    private let transport: SecureTransport
    private let lock = NSLock()
    private var lastReceived = CACurrentMediaTime()
    private var pingSequence: UInt32 = 0
    private var rttSeconds: Double?
    private var watchdog: DispatchSourceTimer?
    private var lastCursorSent: CFTimeInterval = 0
    private var _endReason: ByeReason?

    /// 制御メッセージ（メインスレッドで呼ばれる）
    var onControl: ((ClientSession, ControlMessage) -> Void)?
    var onInput: ((WireMessage) -> Void)?
    var onInputControl: ((ControlMessage) -> Void)?
    var onAck: ((UInt32) -> Void)?
    /// 切断（メインスレッドで一度だけ呼ばれる）
    var onClose: ((ClientSession, Error?) -> Void)?

    init(transport: SecureTransport, ticket: UInt64, publicKey: Data, deviceName: String, deviceModel: String) {
        self.transport = transport
        self.ticket = ticket
        self.publicKey = publicKey
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        remoteAddress = transport.connection.remoteAddress
    }

    var roundTripTime: Double? {
        lock.lock()
        defer { lock.unlock() }
        return rttSeconds
    }

    var bytesSent: UInt64 { transport.totalBytesSent }

    /// 切断の理由（iPhone から届いたもの、またはこちらから閉じたときのもの）。通信が途切れただけなら nil。
    var endReason: ByeReason? {
        lock.lock()
        defer { lock.unlock() }
        return _endReason
    }

    private func recordEndReason(_ reason: ByeReason?) {
        guard let reason else { return }
        lock.lock()
        if _endReason == nil { _endReason = reason }
        lock.unlock()
    }

    func start() {
        transport.onMessage = { [weak self] message in self?.receive(message) }
        transport.onClose = { [weak self] error in
            guard let self else { return }
            watchdog?.cancel()
            DispatchQueue.main.async { self.onClose?(self, error) }
        }
        transport.start()

        // 1 秒ごとに疎通確認し、15 秒応答がなければ切断する
        let timer = DispatchSource.makeTimerSource(queue: transport.connection.queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        watchdog = timer
        timer.resume()
    }

    func send(_ message: WireMessage) {
        transport.send(message)
    }

    func sendCursor(_ point: CGPoint) {
        let now = CACurrentMediaTime()
        lock.lock()
        let tooSoon = now - lastCursorSent < 1.0 / 30
        if !tooSoon { lastCursorSent = now }
        lock.unlock()
        guard !tooSoon else { return }
        send(.cursor(x: Float(point.x), y: Float(point.y)))
    }

    func close(reason: ByeReason?) {
        recordEndReason(reason)
        watchdog?.cancel()
        transport.close(reason: reason)
    }

    private func tick() {
        lock.lock()
        let silent = CACurrentMediaTime() - lastReceived
        pingSequence &+= 1
        let sequence = pingSequence
        lock.unlock()
        if silent > 15 {
            close(reason: .idleTimeout)
            return
        }
        send(.ping(sequence: sequence, time: MonotonicClock.nanoseconds()))
    }

    private func receive(_ message: WireMessage) {
        lock.lock()
        lastReceived = CACurrentMediaTime()
        lock.unlock()

        switch message {
        case .pointerMove, .pointerAbsolute, .pointerOnDisplay, .mouseButton, .scroll, .key:
            onInput?(message)
        case let .videoAck(frameNumber):
            onAck?(frameNumber)
        case let .ping(sequence, time):
            send(.pong(sequence: sequence, time: time))
        case let .pong(_, time):
            let rtt = Double(MonotonicClock.nanoseconds() &- time) / 1_000_000_000
            lock.lock()
            rttSeconds = rttSeconds.map { $0 * 0.7 + rtt * 0.3 } ?? rtt
            lock.unlock()
        case let .control(control):
            switch control {
            case let .bye(reason):
                recordEndReason(reason)
                transport.close(reason: nil)
            case .text, .keyCombo, .systemAction, .scrollFling, .releaseAll:
                // 入力系はメインスレッドを経由せずに直接流す（遅延を増やさない）
                onInputControl?(control)
            default:
                DispatchQueue.main.async { self.onControl?(self, control) }
            }
        case .cursor, .videoFrame, .audioPacket:
            break
        }
    }
}
