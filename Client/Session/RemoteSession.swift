import Combine
import Foundation
import Network
import RemoteCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

struct SessionStats: Equatable {
    var rttMilliseconds: Int?
    var framesPerSecond: Double = 0
    var kilobitsPerSecond: Double = 0
    var totalBytes: UInt64 = 0
    var resolution: CGSize?

    /// 今の通信速度が 1 時間続いた場合の通信量（MB）
    var megabytesPerHour: Double { kilobitsPerSecond * 3600 / 8 / 1000 }

    enum Quality {
        case good
        case fair
        case poor
        case unknown
    }

    var quality: Quality {
        guard let rtt = rttMilliseconds else { return .unknown }
        if rtt < 80 { return .good }
        if rtt < 200 { return .fair }
        return .poor
    }
}

struct SessionNotice: Identifiable, Equatable {
    let id = UUID()
    var notice: Notice
}

/// 回線の種類（Wi-Fi かモバイル通信か）。Tailscale の VPN 越しでも下の回線で判断する。
final class NetworkMonitor: @unchecked Sendable {
    private let wifi = NWPathMonitor(requiredInterfaceType: .wifi)
    private let cellular = NWPathMonitor(requiredInterfaceType: .cellular)
    private let general = NWPathMonitor()
    private let queue = DispatchQueue(label: "client.network-monitor")
    private var last: NetworkKind?

    /// 変化したとき（メインスレッドで呼ばれる）
    var onChange: ((NetworkKind) -> Void)?

    var current: NetworkKind {
        if wifi.currentPath.status == .satisfied {
            #if os(macOS)
            // Mac では iPhone のインターネット共有などのテザリングを従量制の回線として知らせてくる
            if wifi.currentPath.isExpensive { return .cellular }
            #endif
            return .wifi
        }
        if cellular.currentPath.status == .satisfied { return .cellular }
        if general.currentPath.status == .satisfied { return .other }
        return .offline
    }

    func start() {
        for monitor in [wifi, cellular, general] {
            monitor.pathUpdateHandler = { @Sendable [weak self] _ in self?.evaluate() }
            monitor.start(queue: queue)
        }
    }

    func stop() {
        [wifi, cellular, general].forEach { $0.cancel() }
    }

    private func evaluate() {
        let kind = current
        guard kind != last else { return }
        last = kind
        DispatchQueue.main.async { self.onChange?(kind) }
    }
}

/// 通信路と受信処理。映像・音声はメインスレッドを経由せず直接デコーダーへ渡す。
final class SessionLink: @unchecked Sendable {
    let transport: SecureTransport
    private let renderer: VideoRenderer
    private let audio: AudioPlayer
    private let lock = NSLock()
    private var frameCount: UInt64 = 0

    // いずれもメインスレッドで呼ばれる
    var onControl: ((ControlMessage) -> Void)?
    var onCursor: ((CGPoint) -> Void)?
    var onRoundTrip: ((Double) -> Void)?
    var onClose: ((Error?) -> Void)?

    init(transport: SecureTransport, renderer: VideoRenderer, audio: AudioPlayer) {
        self.transport = transport
        self.renderer = renderer
        self.audio = audio
    }

    var framesReceived: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return frameCount
    }

    func start() {
        transport.onMessage = { [weak self] message in self?.receive(message) }
        transport.onClose = { [weak self] error in
            DispatchQueue.main.async { self?.onClose?(error) }
        }
        transport.start()
    }

    func send(_ message: WireMessage) {
        transport.send(message)
    }

    private func receive(_ message: WireMessage) {
        switch message {
        case let .videoFrame(frame):
            renderer.enqueue(frame)
            transport.send(.videoAck(frameNumber: frame.frameNumber))
            lock.lock()
            frameCount += 1
            lock.unlock()
        case let .audioPacket(packet):
            audio.enqueue(packet)
        case let .ping(sequence, time):
            transport.send(.pong(sequence: sequence, time: time))
        case let .pong(_, time):
            let rtt = Double(MonotonicClock.nanoseconds() &- time) / 1_000_000_000
            DispatchQueue.main.async { self.onRoundTrip?(rtt) }
        case let .cursor(x, y):
            DispatchQueue.main.async { self.onCursor?(CGPoint(x: CGFloat(x), y: CGFloat(y))) }
        case let .control(control):
            // 映像・音声の設定はフレームと同じ順序で処理する必要がある
            switch control {
            case let .videoConfig(config): renderer.configure(config)
            case let .audioConfig(config): audio.configure(config)
            default: break
            }
            DispatchQueue.main.async { self.onControl?(control) }
        default:
            break
        }
    }
}

/// デコーダー側のスレッドからも今の通信路へ送れるようにするための箱
private final class LinkBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var _link: SessionLink?

    var link: SessionLink? {
        get { lock.lock(); defer { lock.unlock() }; return _link }
        set { lock.lock(); _link = newValue; lock.unlock() }
    }
}

/// 1 台の Mac への接続。接続・認証・自動再接続・画質と音声の切替・統計を受け持つ。
@MainActor
final class RemoteSession: ObservableObject {
    enum Phase: Equatable {
        case connecting
        case connected
        case reconnecting(attempt: Int, reason: String)
        case suspended
        case failed(SessionFailure)
        case ended(String)
    }

    @Published private(set) var phase: Phase = .connecting
    @Published private(set) var hostStatus: HostStatus?
    @Published private(set) var videoSize: CGSize?
    @Published private(set) var stats = SessionStats()
    @Published private(set) var network: NetworkKind = .wifi
    @Published private(set) var quality: QualityPreset = .standard
    @Published private(set) var audioEnabled = false
    @Published private(set) var notices: [SessionNotice] = []
    /// 接続中に使う Mac の解像度（nil なら元のまま）。次の接続でも使う。
    @Published private(set) var preferredResolution: DisplayResolution?
    /// ディスプレイをすべて並べて映すか。次の接続でも使う（Mac 側は接続が終わると1枚の表示に戻すため、つなぐたびに頼む）。
    /// 端末ごと・Mac ごとに覚える（iPhone で並べても、Mac 版や iPad の表示は変わらない）。
    @Published private(set) var prefersAllDisplays = false

    /// 接続先の登録内容。接続できたら、Mac が名乗った名前（自分で名前を付けていなければ）と接続先の並びを新しくする。
    @Published private(set) var host: SavedHost
    let renderer = VideoRenderer()
    let audio = AudioPlayer()
    var onConnected: (() -> Void)?
    /// 接続できたとき：Mac が名乗った名前と、その前に試して名前が引けなかった接続先（登録内容に書き戻すために知らせる）
    var onHandshake: ((_ reportedName: String, _ unresolvedAddresses: [String]) -> Void)?
    /// Mac のポインター位置（正規化座標）
    var onCursor: ((CGPoint) -> Void)?

    private let identity: DeviceIdentity
    private let deviceName: String
    private let deviceModel: String
    private let networkQueue = DispatchQueue(label: "client.network", qos: .userInteractive)
    private let linkBox = LinkBox()
    private var link: SessionLink?
    private var connectTask: Task<Void, Never>?
    private var everConnected = false
    private var userEnded = false
    private var suspended = false
    private var byeReason: ByeReason?
    private var lastFailure: SessionFailure?
    private let monitor = NetworkMonitor()
    private var timer: Timer?
    private var pingSequence: UInt32 = 0
    private var lastSample: (bytes: UInt64, frames: UInt64, time: CFTimeInterval)?
    /// この接続で解像度を伝えたディスプレイ（表示するディスプレイが変わったら伝え直す）
    private var resolutionSentFor: UInt32?
    /// この接続で、並べて映すよう頼んだか
    private var allDisplaysRequested = false

    init(host: SavedHost, identity: DeviceIdentity, deviceName: String, deviceModel: String) {
        self.host = host
        self.identity = identity
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        network = monitor.current
        quality = ClientPrefs.quality(for: network)
        audioEnabled = ClientPrefs.audioEnabled
        preferredResolution = ClientPrefs.resolution(for: host.id)
        prefersAllDisplays = ClientPrefs.showsAllDisplays(for: host.id)

        let linkBox = linkBox
        renderer.onNeedKeyframe = { @Sendable in linkBox.link?.send(.control(.requestKeyframe)) }
        renderer.onSizeChange = { [weak self] size in
            self?.videoSize = size
            self?.stats.resolution = size
        }
        monitor.onChange = { [weak self] kind in self?.networkChanged(kind) }
        monitor.start()
        audio.setEnabled(audioEnabled)
    }

    deinit {
        monitor.stop()
    }

    var isConnected: Bool { phase == .connected }

    // MARK: - 接続

    func connect() {
        connectTask?.cancel()
        userEnded = false
        connectTask = Task { [weak self] in await self?.runConnectLoop() }
    }

    func retry() {
        lastFailure = nil
        connect()
    }

    func disconnect() {
        userEnded = true
        connectTask?.cancel()
        link?.send(.control(.releaseAll))
        link?.transport.close(reason: .userDisconnect)
        detach()
        audio.stop()
        monitor.stop()
        phase = .ended("切断しました。")
    }

    /// アプリがバックグラウンドへ移るとき。押下中の状態を解除して一旦切る。
    func suspend() {
        guard !userEnded, !suspended else { return }
        suspended = true
        connectTask?.cancel()
        link?.send(.control(.releaseAll))
        link?.transport.close(reason: nil)
        detach()
        audio.setEnabled(false)
        phase = .suspended
    }

    func resume() {
        guard suspended, !userEnded else { return }
        suspended = false
        audio.setEnabled(audioEnabled)
        renderer.reset()
        connect()
    }

    private func runConnectLoop() async {
        var attempt = 0
        while !Task.isCancelled, !userEnded, !suspended {
            attempt += 1
            if everConnected || attempt > 1 {
                phase = .reconnecting(attempt: attempt, reason: lastFailure?.title ?? "接続が切れました")
            } else {
                phase = .connecting
            }
            do {
                let (framed, outcome, unresolved) = try await establish()
                guard !Task.isCancelled, !userEnded, !suspended else {
                    framed.cancel()
                    return
                }
                attach(framed, channel: outcome.channel)
                // 名前を Mac が名乗ったものに合わせ、名前が引けなかった接続先は次から後回しにする
                host.noteConnection(reportedName: outcome.hostName, unresolvedAddresses: unresolved)
                onHandshake?(outcome.hostName, unresolved)
                return
            } catch {
                if Task.isCancelled { return }
                let failure = SessionFailure.from(error, tailscaleUp: TailscaleAddress.primaryLocalAddress() != nil)
                lastFailure = failure
                // 初回は早めに諦めて理由を見せる。接続済みからの切断は粘って再接続する。
                let limit = everConnected ? 12 : 2
                if !failure.isRetryable || attempt >= limit {
                    phase = .failed(failure)
                    return
                }
                let delay = min(15.0, 0.5 * pow(2.0, Double(attempt - 1)))
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    /// 登録してある接続先を上から順に試す。つながるまでに、名前が引けなかった接続先も返す。
    private func establish() async throws -> (FramedConnection, ClientHandshakeOutcome, [String]) {
        var lastError: Error = SessionFailure.unreachable
        var unresolved: [String] = []
        let addresses = host.addresses
        let port = host.port
        let pinnedHostKey = host.hostPublicKey
        for address in addresses {
            let framed = FramedConnection(host: address, port: port, queue: networkQueue)
            framed.start()
            do {
                try await framed.waitUntilReady(timeout: 8)
                let outcome = try await ClientHandshake.run(
                    connection: framed,
                    identity: identity,
                    deviceName: deviceName,
                    deviceModel: deviceModel,
                    mode: .session(pinnedHostKey: pinnedHostKey)
                )
                return (framed, outcome, unresolved)
            } catch {
                framed.cancel()
                // 認証の失敗は別のアドレスでも同じなので打ち切る
                if error is HandshakeError { throw error }
                if (error as? FramedConnectionError)?.isNameResolutionFailure == true { unresolved.append(address) }
                lastError = error
            }
        }
        throw lastError
    }

    private func attach(_ framed: FramedConnection, channel: SecureChannel) {
        let transport = SecureTransport(connection: framed, channel: channel, label: "client.session")
        let newLink = SessionLink(transport: transport, renderer: renderer, audio: audio)
        newLink.onControl = { [weak self] control in self?.handleControl(control) }
        newLink.onCursor = { [weak self] point in self?.onCursor?(point) }
        newLink.onRoundTrip = { [weak self] rtt in self?.updateRoundTrip(rtt) }
        newLink.onClose = { [weak self, weak newLink] error in
            guard let self, let newLink, newLink === link else { return }
            linkClosed(error)
        }
        link = newLink
        linkBox.link = newLink
        byeReason = nil
        lastFailure = nil
        lastSample = nil
        resolutionSentFor = nil
        allDisplaysRequested = false
        newLink.start()
        everConnected = true
        phase = .connected
        renderer.reset()
        sendStreamSettings()
        startTimer()
        onConnected?()
    }

    private func detach() {
        timer?.invalidate()
        timer = nil
        link = nil
        linkBox.link = nil
    }

    private func linkClosed(_ error: Error?) {
        detach()
        if userEnded || suspended { return }
        if let reason = byeReason {
            switch reason {
            case .revoked:
                phase = .failed(.byHost(reason))
                return
            case .replacedByNewSession, .disconnectedByHost, .listenerStopped, .userDisconnect:
                phase = .ended(reason.message)
                return
            case .hostShutdown, .idleTimeout, .protocolError:
                lastFailure = SessionFailure(kind: .closedByHost, title: reason.message, message: "")
            }
        }
        connect()
    }

    private func networkChanged(_ kind: NetworkKind) {
        let previous = network
        network = kind
        let preset = ClientPrefs.quality(for: kind)
        if preset != quality, kind != .offline {
            quality = preset
            sendStreamSettings()
            post(Notice(.info, "\(kind.displayName)に切り替わったため、画質を「\(preset.displayName)」にしました。"))
        }
        // 再接続待ちなら、回線が変わった時点ですぐ試す
        if case .reconnecting = phase, kind != .offline, kind != previous {
            connect()
        }
    }

    // MARK: - 受信

    private func handleControl(_ control: ControlMessage) {
        switch control {
        case let .hostStatus(status):
            hostStatus = status
            // 並べて映すときは解像度を伝えない（Mac 側が元に戻す）
            if !requestAllDisplaysIfPreferred(status) {
                sendPreferredResolution(status)
            }
        case let .clipboardContent(text):
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            post(Notice(.success, "接続先のクリップボードを取り込みました（\(text.count)文字）。"))
            #else
            UIPasteboard.general.string = text
            post(Notice(.success, "Macのクリップボードを取り込みました（\(text.count)文字）。"))
            #endif
        case let .notice(notice):
            post(notice)
        case let .bye(reason):
            byeReason = reason
        default:
            break
        }
    }

    private func updateRoundTrip(_ rtt: Double) {
        let ms = Int(rtt * 1000)
        stats.rttMilliseconds = stats.rttMilliseconds.map { Int(Double($0) * 0.7 + Double(ms) * 0.3) } ?? ms
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let link else { return }
        pingSequence &+= 1
        link.send(.ping(sequence: pingSequence, time: MonotonicClock.nanoseconds()))
        let now = CACurrentMediaTime()
        let bytes = link.transport.totalBytesReceived
        let frames = link.framesReceived
        if let last = lastSample {
            let dt = max(0.001, now - last.time)
            stats.kilobitsPerSecond = Double(bytes &- last.bytes) * 8 / 1000 / dt
            stats.framesPerSecond = Double(frames &- last.frames) / dt
        }
        stats.totalBytes = bytes
        lastSample = (bytes, frames, now)
    }

    // MARK: - 送信

    func send(_ message: WireMessage) {
        link?.send(message)
    }

    func send(_ control: ControlMessage) {
        link?.send(.control(control))
    }

    func setQuality(_ preset: QualityPreset) {
        quality = preset
        ClientPrefs.setQuality(preset, for: network)
        sendStreamSettings()
    }

    func setAudioEnabled(_ enabled: Bool) {
        audioEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: ClientPrefs.Key.audioEnabled)
        audio.setEnabled(enabled)
        sendStreamSettings()
    }

    private func sendStreamSettings() {
        send(.streamSettings(StreamSettings(preset: quality, audioEnabled: audioEnabled)))
    }

    func setResolution(_ resolution: DisplayResolution?) {
        preferredResolution = resolution
        ClientPrefs.setResolution(resolution, for: host.id)
        guard hostStatus?.supports(.displayResolution) == true else { return }
        send(.setResolution(resolution))
    }

    /// 1枚のディスプレイを映す（並べる表示をやめる）
    func selectDisplay(_ displayID: UInt32) {
        setPrefersAllDisplays(false)
        send(.selectDisplay(displayID))
    }

    /// すべてのディスプレイを Mac の配置どおりに並べて映す
    func selectAllDisplays() {
        setPrefersAllDisplays(true)
        allDisplaysRequested = true
        send(.selectAllDisplays)
    }

    private func setPrefersAllDisplays(_ value: Bool) {
        guard prefersAllDisplays != value else { return }
        prefersAllDisplays = value
        ClientPrefs.setShowsAllDisplays(value, for: host.id)
        // 並べる表示のあいだ Mac は解像度を元に戻すので、1枚に戻ったら選んでおいた解像度を伝え直す
        resolutionSentFor = nil
    }

    /// 並べて映すのを選んでいれば、接続した直後に Mac へ頼む。並べて映す（頼んだ）ときは true。
    private func requestAllDisplaysIfPreferred(_ status: HostStatus) -> Bool {
        guard prefersAllDisplays, status.supports(.allDisplays), status.displays.count > 1 else { return false }
        if status.showsAllDisplays != true, !allDisplaysRequested {
            allDisplaysRequested = true
            send(.selectAllDisplays)
        }
        return true
    }

    /// 接続した直後と表示するディスプレイが変わったときに、選んでおいた解像度を Mac に伝える。
    /// 元のままでも伝える（前の接続で下げたままになっている解像度を、Mac がすぐ元に戻せるように）。
    private func sendPreferredResolution(_ status: HostStatus) {
        guard status.supports(.displayResolution), let choice = status.resolution,
              let displayID = status.activeDisplayID, displayID != resolutionSentFor
        else { return }
        resolutionSentFor = displayID
        send(.setResolution(preferredResolution.flatMap { choice.options.contains($0) ? $0 : nil }))
    }

    // MARK: - お知らせ

    func post(_ notice: Notice) {
        let item = SessionNotice(notice: notice)
        notices.append(item)
        if notices.count > 3 { notices.removeFirst(notices.count - 3) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(notice.kind == .error ? 7 : 4))
            self?.notices.removeAll { $0.id == item.id }
        }
    }

    func dismissNotice(_ id: UUID) {
        notices.removeAll { $0.id == id }
    }
}
