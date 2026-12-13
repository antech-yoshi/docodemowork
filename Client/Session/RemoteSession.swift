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
    /// 映像 1 番以降のフレーム数と大きさ（ディスプレイごとにウインドウを分けているとき。0 番は上の値）
    var extraStreams: [Int: StreamStats] = [:]

    struct StreamStats: Equatable {
        var framesPerSecond: Double = 0
        var resolution: CGSize?
    }

    func framesPerSecond(forStream stream: Int) -> Double {
        stream == 0 ? framesPerSecond : extraStreams[stream]?.framesPerSecond ?? 0
    }

    func resolution(forStream stream: Int) -> CGSize? {
        stream == 0 ? resolution : extraStreams[stream]?.resolution
    }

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

/// 映像の番号ごとの表示先。受信のスレッドからも引けるようにしておく。
/// 0 番はいつもの映像。1 番以降は、接続先のディスプレイごとにウインドウを分けて映すとき（Mac 版）に足す。
final class VideoRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var renderers: [Int: VideoRenderer]

    init(primary: VideoRenderer) {
        renderers = [0: primary]
    }

    func renderer(for stream: Int) -> VideoRenderer? {
        lock.lock()
        defer { lock.unlock() }
        return renderers[stream]
    }

    func add(_ renderer: VideoRenderer, for stream: Int) {
        lock.lock()
        renderers[stream] = renderer
        lock.unlock()
    }

    /// 1 番以降の表示先
    var extras: [VideoRenderer] {
        lock.lock()
        defer { lock.unlock() }
        return renderers.filter { $0.key != 0 }.map(\.value)
    }
}

/// 通信路と受信処理。映像・音声はメインスレッドを経由せず直接デコーダーへ渡す。
final class SessionLink: @unchecked Sendable {
    let transport: SecureTransport
    private let router: VideoRouter
    private let audio: AudioPlayer
    private let lock = NSLock()
    private var frameCounts: [Int: UInt64] = [:]

    // いずれもメインスレッドで呼ばれる
    var onControl: ((ControlMessage) -> Void)?
    var onCursor: ((CGPoint) -> Void)?
    var onRoundTrip: ((Double) -> Void)?
    var onClose: ((Error?) -> Void)?

    init(transport: SecureTransport, router: VideoRouter, audio: AudioPlayer) {
        self.transport = transport
        self.router = router
        self.audio = audio
    }

    /// 受け取ったフレームの数（映像の番号ごと）
    var framesReceived: [Int: UInt64] {
        lock.lock()
        defer { lock.unlock() }
        return frameCounts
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
            // 表示先のない番号の映像は捨てる。受信確認はどの映像でも返す（Mac 側は通し番号でまとめて数えている）
            let stream = Int(frame.stream)
            router.renderer(for: stream)?.enqueue(frame)
            transport.send(.videoAck(frameNumber: frame.frameNumber))
            lock.lock()
            frameCounts[stream, default: 0] += 1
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
            case let .videoConfig(config): router.renderer(for: config.stream ?? 0)?.configure(config)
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

    @Published private(set) var phase: Phase = .connecting {
        didSet {
            // 接続が終わったら、ディスプレイごとのウインドウも閉じる（つなぎ直しているあいだは開いたままにする）
            switch phase {
            case .failed, .ended: endSeparateDisplays()
            case .connecting, .connected, .reconnecting, .suspended: break
            }
        }
    }
    @Published private(set) var hostStatus: HostStatus?
    @Published private(set) var videoSize: CGSize?
    /// 映像 1 番以降の大きさ（ディスプレイごとにウインドウを分けて映しているとき）
    @Published private(set) var extraVideoSizes: [Int: CGSize] = [:]
    @Published private(set) var stats = SessionStats()
    @Published private(set) var network: NetworkKind = .wifi
    @Published private(set) var quality: QualityPreset = .standard
    @Published private(set) var audioEnabled = false
    @Published private(set) var notices: [SessionNotice] = []
    /// 接続中に使う Mac の解像度（nil なら元のまま）。次の接続でも使う。
    @Published private(set) var preferredResolution: DisplayResolution?
    /// 接続先のディスプレイの映し方。次の接続でも使う（Mac 側は接続が終わると1枚の表示に戻すため、つなぐたびに頼む）。
    /// 端末ごと・Mac ごとに覚える（iPhone で並べても、Mac 版や iPad の表示は変わらない）。
    @Published private(set) var preferredLayout = DisplayLayout.single
    /// ディスプレイごとの映像を受け取っているとき（Mac 版）：映像の番号の順に、映しているディスプレイ。
    /// ウインドウを分けて映すときと、「並べる」で1つのウインドウに並べて映すときに使う。
    /// つなぎ直しているあいだも保つ（ウインドウを開いたままにするため）。ふだんは nil。
    @Published private(set) var separateDisplays: [UInt32]?

    /// ディスプレイごとにウインドウを分けて映しているとき：映像の番号の順に、映しているディスプレイ
    var splitDisplays: [UInt32]? {
        preferredLayout == .separate ? separateDisplays : nil
    }

    /// 「並べる」で、ディスプレイごとの映像を1つのウインドウに並べて映しているとき：映像の番号の順に、映しているディスプレイ
    /// （Mac 版で、接続先の Mac がディスプレイごとの映像を送れるとき。古い Mac 側アプリでは、Mac 側で1枚に並べた映像を映す）
    var composedDisplays: [UInt32]? {
        preferredLayout == .mosaic ? separateDisplays : nil
    }

    /// 接続先の登録内容。接続できたら、Mac が名乗った名前（自分で名前を付けていなければ）と接続先の並びを新しくする。
    @Published private(set) var host: SavedHost
    /// いつもの映像（映像 0 番）の表示先
    let renderer = VideoRenderer()
    private let router: VideoRouter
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
    private var lastSample: (bytes: UInt64, frames: [Int: UInt64], time: CFTimeInterval)?
    /// この接続で解像度を伝えたディスプレイ（表示するディスプレイが変わったら伝え直す）
    private var resolutionSentFor: UInt32?
    /// この接続で、選んである映し方を頼んだときのディスプレイの組（組が変わったら頼み直す）
    private var layoutRequestedFor: [UInt32]?
    /// この接続で最後に送った画質の設定（変わったときだけ送り直す）
    private var sentStreamSettings: StreamSettings?

    init(host: SavedHost, identity: DeviceIdentity, deviceName: String, deviceModel: String) {
        self.host = host
        self.identity = identity
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        router = VideoRouter(primary: renderer)
        network = monitor.current
        quality = ClientPrefs.quality(for: network)
        audioEnabled = ClientPrefs.audioEnabled
        preferredResolution = ClientPrefs.resolution(for: host.id)
        preferredLayout = ClientPrefs.displayLayout(for: host.id)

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
        let newLink = SessionLink(transport: transport, router: router, audio: audio)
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
        layoutRequestedFor = nil
        sentStreamSettings = nil
        newLink.start()
        everConnected = true
        phase = .connected
        renderer.reset()
        // 1 番以降の映像は、頼み直したあとにキーフレームから届く
        router.extras.forEach { $0.reset(requestsKeyframe: false) }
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
            let layout = requestPreferredLayout(status)
            updateSeparateDisplays(status, wanted: usesSeparateStreams(layout, status))
            // ディスプレイの数が変わったとき・並べ方が決まったときは、ディスプレイごとの画質を合わせ直す
            sendStreamSettings()
            // 2枚以上を映すときは解像度を伝えない（Mac 側が元に戻す）
            if layout == .single {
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
            for (stream, count) in frames {
                let rate = Double(count &- (last.frames[stream] ?? 0)) / dt
                if stream == 0 {
                    stats.framesPerSecond = rate
                } else {
                    stats.extraStreams[stream, default: SessionStats.StreamStats()].framesPerSecond = rate
                }
            }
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
        let settings = currentStreamSettings()
        guard link != nil, settings != sentStreamSettings else { return }
        sentStreamSettings = settings
        send(.streamSettings(settings))
    }

    /// 送る画質の設定。「並べる」でディスプレイごとの映像を受け取るときは、ディスプレイごとの大きさと通信量を、
    /// Mac 側で1枚に並べた映像と同じくらいにする（2枚なら、1枚ずつの長い辺と通信量が半分ずつ。合わせて同じ通信量）。
    private func currentStreamSettings() -> StreamSettings {
        var settings = StreamSettings(preset: quality, audioEnabled: audioEnabled)
        guard preferredLayout == .mosaic, let status = hostStatus, composesDisplays(status), status.displays.count > 1 else {
            return settings
        }
        let count = status.displays.count
        // Mac 側で1枚に並べるときの長い辺（ScreenStreamer.mosaicLongEdge と同じ）
        let mosaicLongEdge = min(4096, quality.maxLongEdge * 3 / 2)
        settings.maxLongEdge = max(640, mosaicLongEdge / count)
        settings.videoBitrateKbps = max(300, quality.videoBitrateKbps / count)
        return settings
    }

    func setResolution(_ resolution: DisplayResolution?) {
        preferredResolution = resolution
        ClientPrefs.setResolution(resolution, for: host.id)
        guard hostStatus?.supports(.displayResolution) == true else { return }
        send(.setResolution(resolution))
    }

    /// 1枚のディスプレイを映す（並べる表示・ウインドウを分ける表示をやめる）
    func selectDisplay(_ displayID: UInt32) {
        setPreferredLayout(.single)
        send(.selectDisplay(displayID))
    }

    /// すべてのディスプレイを並べて映す。
    /// Mac 版で接続先がディスプレイごとの映像を送れるときは、それを1つのウインドウに並べる（並べ方を手元で選べる）。
    /// それ以外は、接続先の Mac が配置どおりに1枚に並べた映像を映す。
    func selectAllDisplays() {
        setPreferredLayout(.mosaic)
        if let status = hostStatus, composesDisplays(status), status.displays.count > 1 {
            requestSeparateDisplays(status)
        } else {
            layoutRequestedFor = hostStatus.map(Self.displaySet)
            send(.selectAllDisplays)
        }
        sendStreamSettings()
    }

    /// ディスプレイごとに別の映像にして、ウインドウを分けて映す（Mac 版）。
    /// 元のウインドウ（映像 0 番）には、いま映しているディスプレイを映す。
    func selectSeparateDisplays() {
        guard let status = hostStatus, status.supports(.separateDisplays), status.displays.count > 1 else { return }
        setPreferredLayout(.separate)
        ClientPrefs.setPrimaryDisplay(status.activeDisplayID, for: host.id)
        requestSeparateDisplays(status)
    }

    /// ウインドウを分ける表示をやめて、元のウインドウに映していたディスプレイ1枚に戻す
    func leaveSeparateDisplays() {
        guard preferredLayout == .separate else { return }
        let primary = separateDisplays?.first ?? hostStatus?.separateDisplayIDs?.first ?? hostStatus?.activeDisplayID
        setPreferredLayout(.single)
        if let primary { send(.selectDisplay(primary)) }
    }

    private func setPreferredLayout(_ layout: DisplayLayout) {
        guard preferredLayout != layout else { return }
        preferredLayout = layout
        ClientPrefs.setDisplayLayout(layout, for: host.id)
        // 2枚以上を映しているあいだ Mac は解像度を元に戻すので、1枚に戻ったら選んでおいた解像度を伝え直す
        resolutionSentFor = nil
        layoutRequestedFor = nil
        // ウインドウを分ける表示と、1つのウインドウに並べる表示のあいだの切り替えでは、届いている映像をそのまま使う
        if hostStatus.map({ usesSeparateStreams(layout, $0) }) != true { endSeparateDisplays() }
        sendStreamSettings()
    }

    /// 「並べる」を、ディスプレイごとの映像を受け取って手元で並べて映すか（Mac 版で、接続先が送れるとき）
    private func composesDisplays(_ status: HostStatus) -> Bool {
        #if os(macOS)
        return status.supports(.separateDisplays)
        #else
        return false
        #endif
    }

    /// その映し方で、ディスプレイごとの映像を受け取るか
    private func usesSeparateStreams(_ layout: DisplayLayout, _ status: HostStatus) -> Bool {
        switch layout {
        case .single: false
        case .mosaic: composesDisplays(status)
        case .separate: true
        }
    }

    /// 選んである映し方のうち、この Mac・この端末で使えるもの
    private func effectiveLayout(_ status: HostStatus) -> DisplayLayout {
        guard status.displays.count > 1 else { return .single }
        switch preferredLayout {
        case .single:
            return .single
        case .mosaic:
            return status.supports(.allDisplays) ? .mosaic : .single
        case .separate:
            // ウインドウを分けて映せるのは Mac 版だけ
            #if os(macOS)
            return status.supports(.separateDisplays) ? .separate : .single
            #else
            return .single
            #endif
        }
    }

    /// 並べる・ウインドウを分ける表示を選んでいれば、接続した直後（と、ディスプレイの組が変わったとき）に Mac へ頼む。
    /// 頼んだ（頼んである）映し方を返す。
    private func requestPreferredLayout(_ status: HostStatus) -> DisplayLayout {
        let layout = effectiveLayout(status)
        let displays = Self.displaySet(status)
        let done: Bool
        switch layout {
        case .single:
            // ディスプレイが1枚に減ったあとで増えたときなどに、頼み直せるようにしておく
            layoutRequestedFor = nil
            return .single
        case .mosaic, .separate:
            done = usesSeparateStreams(layout, status)
                ? status.separateDisplayIDs?.sorted() == displays
                : status.showsAllDisplays == true
        }
        if !done, layoutRequestedFor != displays {
            if usesSeparateStreams(layout, status) {
                requestSeparateDisplays(status)
            } else {
                layoutRequestedFor = displays
                send(.selectAllDisplays)
            }
        }
        return layout
    }

    private static func displaySet(_ status: HostStatus) -> [UInt32] {
        status.displays.map(\.id).sorted()
    }

    private func requestSeparateDisplays(_ status: HostStatus) {
        layoutRequestedFor = Self.displaySet(status)
        // 届いた映像をすぐ映せるよう、表示先を先に用意しておく
        ensureRenderers(count: status.displays.count)
        // 元のウインドウに映すディスプレイは、前に分けたときと同じにする（もう無ければ Mac に任せる）
        let primary = ClientPrefs.primaryDisplay(for: host.id).flatMap { id in
            status.displays.contains { $0.id == id } ? id : nil
        }
        send(.selectSeparateDisplays(primary: primary))
    }

    /// Mac がディスプレイごとの映像を送り始めた・やめたのに合わせて、ウインドウを分ける表示を始める・終える
    private func updateSeparateDisplays(_ status: HostStatus, wanted: Bool) {
        guard wanted else { return endSeparateDisplays() }
        // 頼んであるが Mac がまだ切り替えていないあいだ（つなぎ直した直後など）は、いまのままにしておく
        guard let displays = status.separateDisplayIDs, displays.count > 1 else { return }
        // 表示先を用意する前に届いた設定とキーフレームは受け取れていないので、送り直してもらう
        if ensureRenderers(count: displays.count) { send(.requestKeyframe) }
        if separateDisplays != displays { separateDisplays = displays }
    }

    private func endSeparateDisplays() {
        guard separateDisplays != nil || !extraVideoSizes.isEmpty else { return }
        separateDisplays = nil
        extraVideoSizes = [:]
        stats.extraStreams = [:]
        router.extras.forEach { $0.clear() }
    }

    // MARK: - 映像の番号ごとの表示先（ディスプレイごとにウインドウを分けて映すとき）

    /// 映像の番号ごとの表示先。1 番以降は、初めて使うときに作る。
    func renderer(forStream stream: Int) -> VideoRenderer {
        if stream <= 0 { return renderer }
        // すでに Mac がこの番号の映像を送っているのに表示先が無かったときは、設定とキーフレームを送り直してもらう
        if ensureRenderers(count: stream + 1), link != nil,
           hostStatus?.separateDisplayIDs?.indices.contains(stream) == true {
            send(.requestKeyframe)
        }
        return router.renderer(for: stream) ?? renderer
    }

    func videoSize(forStream stream: Int) -> CGSize? {
        stream == 0 ? videoSize : extraVideoSizes[stream]
    }

    /// 映像 0 番から count−1 番までの表示先を用意する。新しく作ったら true。
    @discardableResult
    private func ensureRenderers(count: Int) -> Bool {
        var created = false
        for stream in 1..<max(1, min(count, Int(VideoFrame.maxStream) + 1)) where router.renderer(for: stream) == nil {
            let added = VideoRenderer()
            let linkBox = linkBox
            added.onNeedKeyframe = { @Sendable in linkBox.link?.send(.control(.requestKeyframe)) }
            added.onSizeChange = { [weak self] size in
                guard let self, separateDisplays != nil || preferredLayout != .single else { return }
                extraVideoSizes[stream] = size
                stats.extraStreams[stream, default: SessionStats.StreamStats()].resolution = size
            }
            router.add(added, for: stream)
            created = true
        }
        return created
    }

    /// 接続先のディスプレイ（displayID）の上の位置へ、ポインターを動かす。x・y はディスプレイの幅・高さに対する割合（左上が原点）。
    /// ディスプレイごとの映像を受け取っているときだけ使える（ほかのディスプレイを指した位置は、Mac 側で捨てる）。
    func sendPointer(displayID: UInt32, x: CGFloat, y: CGFloat) {
        send(.pointerOnDisplay(displayID: displayID, x: Float(x), y: Float(y)))
    }

    /// 映像（番号 stream）の上の位置へ、接続先のポインターを動かす。x・y は映像の幅・高さに対する割合（左上が原点）。
    func sendPointer(stream: Int, x: CGFloat, y: CGFloat) {
        if let displays = hostStatus?.separateDisplayIDs, displays.indices.contains(stream) {
            // ディスプレイごとの映像では、そのディスプレイの中の位置として送る
            send(.pointerOnDisplay(displayID: displays[stream], x: Float(x), y: Float(y)))
        } else if stream == 0 {
            send(.pointerAbsolute(x: Float(x), y: Float(y)))
        }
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
