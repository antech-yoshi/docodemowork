import AppKit
import Foundation
import Network
import OSLog
import RemoteCore
import UserNotifications

/// Mac 側アプリの中心。待ち受け・認証・接続中セッション・映像と入力の配線をまとめる。
@MainActor
final class HostController: ObservableObject {
    static let shared = HostController()

    struct SessionSummary: Equatable {
        var deviceName: String
        var deviceModel: String
        var remoteAddress: String?
        var connectedAt: Date
        var rttMilliseconds: Int?
    }

    struct HostEvent: Identifiable, Equatable {
        let id = UUID()
        var date: Date
        var message: String
        var isWarning: Bool
    }

    @Published private(set) var listening: [HostServer.Endpoint] = []
    @Published private(set) var listenerErrors: [String] = []
    @Published private(set) var tailscale = TailscaleSnapshot(addresses: [], dnsName: nil)
    /// Tailscale で受信接続を拒否する設定（Shields Up）がオンか
    @Published private(set) var tailscaleShieldsUp = false
    @Published private(set) var screenRecordingGranted = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var screenLocked = false
    @Published private(set) var spacesShortcutsEnabled = true
    @Published private(set) var streamerStatus: StreamerStatus = .idle
    @Published private(set) var activeSession: SessionSummary?
    @Published private(set) var pairedDevices: [PairedDevice] = []
    @Published private(set) var events: [HostEvent] = []
    @Published var listeningEnabled: Bool {
        didSet {
            UserDefaults.standard.set(listeningEnabled, forKey: HostSettings.Key.listeningEnabled)
            if !listeningEnabled { session?.close(reason: .listenerStopped) }
            settingsChanged()
        }
    }

    nonisolated let pairing: PairingManager
    nonisolated let identity: DeviceIdentity
    /// 操作する側に名乗る名前（製品名）。接続のたびに送り、操作する側は登録してある名前をこれに合わせる。
    nonisolated let hostName: String
    nonisolated let devices = PairedDeviceStore()
    nonisolated let streamer = ScreenStreamer()
    nonisolated let injector = InputInjector()
    private nonisolated let rateLimiter = AuthRateLimiter()
    private let unlockLimiter = UnlockLimiter()
    private let server = HostServer()
    private let power = PowerManager()
    private let resolutions = ResolutionManager()

    private var session: ClientSession? {
        didSet { setSessionRef(session) }
    }
    nonisolated private let sessionLock = NSLock()
    nonisolated(unsafe) private var lastTicket: UInt64 = 0
    nonisolated(unsafe) private var sessionRef: ClientSession?
    private var streaming = false
    private var lastSentStatus: HostStatus?
    private var statusTimer: Timer?
    private var tailscalePrefsTimer: Timer?
    private var pathMonitor: NWPathMonitor?
    private var lockObservers: [NSObjectProtocol] = []
    private var started = false
    /// メニューバー常駐アプリは App Nap で処理が間引かれるため、待ち受け中は止めないよう宣言する
    private var listeningActivity: NSObjectProtocol?
    private var sessionActivity: NSObjectProtocol?

    private init() {
        HostSettings.registerDefaults()
        pairing = PairingManager()
        listeningEnabled = HostSettings.listeningEnabled
        // 操作する側の一覧に出る名前。コンピュータ名ではなく製品名（「Mac mini」など）を名乗る
        hostName = MacModel.productName()
        do {
            identity = try DeviceIdentity.loadOrCreate(keychain: KeychainStore(service: "technology.ansung.DocodemoWorkHost"), account: "host-identity")
        } catch {
            // キーチェーンが使えない環境でも起動はできるようにする（その場合は起動ごとに鍵が変わる）
            identity = DeviceIdentity.generate()
        }
    }

    // MARK: - 起動

    func start() {
        guard !started else { return }
        started = true
        pairedDevices = devices.all
        devices.onChange = { [weak self] devices in self?.pairedDevices = devices }

        server.onConnection = { @Sendable [weak self] connection in self?.accept(connection) }
        server.onStateChange = { [weak self] listening, errors in
            self?.listening = listening
            self?.listenerErrors = errors
        }
        streamer.onStatus = { [weak self] status in
            self?.streamerStatus = status
            self?.refreshStatus()
        }
        injector.displayIDProvider = { @Sendable [streamer] in streamer.activeDisplayID }
        injector.combinedBoundsProvider = { @Sendable [streamer] in streamer.combinedBounds }
        injector.displayFrameProvider = { @Sendable [streamer] displayID in streamer.separateFrame(of: displayID) }
        injector.onCursorMoved = { @Sendable [weak self] point in
            guard let self else { return }
            currentSession()?.sendCursor(point)
            if HostSettings.testPattern { streamer.setTestCursor(point) }
        }
        injector.onSimulatedEvent = { @Sendable [streamer] text in streamer.addTestEvent(text) }

        startPathMonitor()
        refreshTailscale()
        refreshStatus()
        settingsChanged()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        // Shields Up はいつでも切り替えられるので定期的に確かめる
        refreshTailscalePrefs()
        tailscalePrefsTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshTailscalePrefs() }
        }
        lockObservers = LockMonitor.observe { [weak self] in
            Task { @MainActor in self?.refreshStatus() }
        }
        if HostSettings.notifyOnConnect {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in }
        }
        // VideoToolbox は初回にアプリの置き場所を調べる。確認ダイアログが出る場合でも、
        // iPhone から接続されたときではなく、起動直後（Mac の前にいるとき）に出るようにする。
        DispatchQueue.global(qos: .utility).async {
            _ = try? VideoEncoder(width: 128, height: 128, fps: 1, bitrate: 100_000)
        }
        if isInProtectedFolder {
            log("アプリを「アプリケーション」フォルダへ移動してください（\(Bundle.main.bundlePath)）", warning: true)
        }
        log("待ち受けを開始しました（ポート \(HostSettings.port)）")
    }

    func shutdown() {
        session?.close(reason: .hostShutdown)
        server.stopAll()
        streamer.stop()
        resolutions.restore()
        injector.releaseAll()
        power.setPreventSystemSleep(false)
        power.setSessionActive(false)
    }

    /// 設定画面で値が変わったとき
    func settingsChanged() {
        reconcileListeners()
        power.setPreventSystemSleep(listeningEnabled && HostSettings.preventSleep)
        if listeningEnabled, listeningActivity == nil {
            listeningActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "iPhoneからの接続を待ち受けています"
            )
        } else if !listeningEnabled, let activity = listeningActivity {
            ProcessInfo.processInfo.endActivity(activity)
            listeningActivity = nil
        }
        lastSentStatus = nil
        refreshStatus()
    }

    // MARK: - 状態

    var menuBarSymbol: String {
        if activeSession != nil { return "macmini.fill" }
        if needsAttention { return "exclamationmark.triangle" }
        return "macmini"
    }

    /// デスクトップ・書類・ダウンロードに置かれていると、macOS のフォルダ保護の確認で映像の開始が止まることがある
    var isInProtectedFolder: Bool {
        let path = Bundle.main.bundlePath
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["Desktop", "Documents", "Downloads"].contains { path.hasPrefix("\(home)/\($0)/") }
    }

    var needsAttention: Bool {
        listeningEnabled && (!tailscale.isConnected && !HostSettings.allowLoopback || tailscaleShieldsUp || !screenRecordingGranted || !accessibilityGranted)
    }

    var pairingLink: PairingLink? {
        guard pairing.isOpen else { return nil }
        var addresses = tailscale.connectAddresses
        if HostSettings.allowLoopback { addresses.append("127.0.0.1") }
        guard !addresses.isEmpty else { return nil }
        return PairingLink(hostName: hostName, addresses: addresses, port: HostSettings.port, code: pairing.code, hostKeyDigest: identity.publicKeyDigest)
    }

    func refreshPermissions() {
        screenRecordingGranted = Permissions.screenRecording || HostSettings.testPattern
        accessibilityGranted = Permissions.accessibility
    }

    func refreshStatus() {
        refreshPermissions()
        screenLocked = LockMonitor.isScreenLocked()
        spacesShortcutsEnabled = SymbolicHotKey.moveLeftSpace.combo != nil && SymbolicHotKey.moveRightSpace.combo != nil
        let addresses = TailscaleAddress.localAddresses()
        if addresses != tailscale.addresses { refreshTailscale() }
        if let session, var summary = activeSession {
            summary.rttMilliseconds = session.roundTripTime.map { Int($0 * 1000) }
            if summary != activeSession { activeSession = summary }
        }
        guard let session else { return }
        let status = makeHostStatus()
        if status != lastSentStatus {
            lastSentStatus = status
            session.send(.control(.hostStatus(status)))
        }
    }

    private func makeHostStatus() -> HostStatus {
        let testSize = resolutions.testPatternSize
        // テスト映像モードでは、ディスプレイの切り替え・並べる表示・ディスプレイごとの映像を試せるよう、2枚が横に並んでいることにする
        let displays = HostSettings.testPattern
            ? ScreenStreamer.testDisplayIDs.enumerated().map { index, id in
                DisplayInfo(
                    id: id, name: index == 0 ? "テスト映像" : "テスト映像\(index + 1)",
                    width: testSize.width, height: testSize.height, scale: 1, isMain: index == 0,
                    x: testSize.width * index, y: 0
                )
            }
            : DisplayCatalog.activeDisplays()
        let showsAll = streamer.showsAllDisplays
        let separate = streamer.separateDisplayIDs
        var warnings: [HostWarning] = []
        if !spacesShortcutsEnabled { warnings.append(.spacesShortcutDisabled) }
        if displays.isEmpty { warnings.append(.noDisplay) }
        if case let .failed(_, denied, noDisplay) = streamerStatus {
            if noDisplay, !warnings.contains(.noDisplay) { warnings.append(.noDisplay) }
            if !denied, !noDisplay, screenRecordingGranted { warnings.append(.screenCaptureFailed) }
        }
        if !HostSettings.preventSleep { warnings.append(.sleepNotPrevented) }
        return HostStatus(
            hostName: hostName,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            screenRecordingGranted: screenRecordingGranted,
            accessibilityGranted: accessibilityGranted,
            screenLocked: screenLocked,
            displayAsleep: LockMonitor.isMainDisplayAsleep(),
            displays: displays,
            activeDisplayID: streamer.activeDisplayID,
            clipboardAllowed: HostSettings.clipboardAllowed,
            unlockAllowed: HostSettings.unlockAllowed,
            warnings: warnings,
            features: HostFeature.allCases.map(\.rawValue),
            // 2枚以上を映しているあいだは解像度の切り替えを出さない（どのディスプレイの話か分からなくなるため）
            resolution: showsAll || separate != nil ? nil : resolutions.choice(for: streamer.activeDisplayID),
            showsAllDisplays: showsAll,
            separateDisplayIDs: separate
        )
    }

    // MARK: - 待ち受け

    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { @Sendable [weak self] _ in
            Task { @MainActor in self?.refreshTailscale() }
        }
        monitor.start(queue: DispatchQueue(label: "host.path"))
        pathMonitor = monitor
    }

    private func refreshTailscale() {
        let addresses = TailscaleAddress.localAddresses()
        let changed = addresses != tailscale.addresses
        tailscale.addresses = addresses
        if addresses.isEmpty { tailscale.dnsName = nil }
        if changed {
            reconcileListeners()
            if !addresses.isEmpty {
                Task { [weak self] in
                    let name = await TailscaleInfo.fetchDNSName()
                    self?.tailscale.dnsName = name
                }
            }
            refreshTailscalePrefs()
        }
    }

    private func refreshTailscalePrefs() {
        guard tailscale.isConnected else {
            tailscaleShieldsUp = false
            return
        }
        Task { [weak self] in
            let shieldsUp = await TailscaleInfo.fetchShieldsUp() ?? false
            guard let self, shieldsUp != tailscaleShieldsUp else { return }
            tailscaleShieldsUp = shieldsUp
            if shieldsUp {
                log("Tailscaleの Shields Up（受信接続の拒否）がオンのため、iPhoneから接続できません", warning: true)
            }
        }
    }

    private func reconcileListeners() {
        guard listeningEnabled else {
            server.stopAll()
            return
        }
        let port = HostSettings.port
        var endpoints = Set<HostServer.Endpoint>()
        if HostSettings.loopbackOnly {
            server.update([.init(address: "127.0.0.1", port: port)])
            return
        }
        if HostSettings.allowLAN {
            endpoints.insert(.init(address: nil, port: port))
        } else {
            for address in tailscale.addresses {
                endpoints.insert(.init(address: address.address, port: port))
            }
            if HostSettings.allowLoopback {
                endpoints.insert(.init(address: "127.0.0.1", port: port))
            }
        }
        server.update(endpoints)
    }

    // MARK: - 接続と認証

    nonisolated private func accept(_ connection: NWConnection) {
        let framed = FramedConnection(connection: connection, queue: DispatchQueue(label: "host.connection", qos: .userInteractive))
        let remote = framed.remoteAddress ?? ""
        let allowed = HostSettings.allowLAN
            || TailscaleAddress.isTailscale(remote)
            || ((HostSettings.allowLoopback || HostSettings.loopbackOnly) && TailscaleAddress.isLoopback(remote))
        guard allowed else {
            connection.cancel()
            Task { @MainActor in self.log("Tailscale以外（\(remote)）からの接続を拒否しました", warning: true) }
            return
        }
        framed.start()
        Task { await self.authenticate(framed) }
    }

    nonisolated private func authenticate(_ framed: FramedConnection) async {
        let rateLimiter = rateLimiter
        let devices = devices
        let pairing = pairing
        let policy = ServerHandshakePolicy(
            isAllowed: { rateLimiter.isAllowed($0) },
            lookupDevice: { devices.lookup($0) },
            currentPairingCode: { pairing.currentCode() },
            approvePairing: { request in
                let approved = await pairing.requestApproval(request)
                if approved {
                    devices.add(publicKey: request.publicKey, name: request.deviceName, model: request.deviceModel)
                }
                return approved
            },
            recordFailure: { [weak self] address, status in
                switch status {
                case .badPairingCode, .notPaired, .badSignature, .expired:
                    let blocked = rateLimiter.recordFailure(address)
                    Task { @MainActor in
                        if status == .badPairingCode { pairing.recordFailure() }
                        self?.log("認証に失敗しました（\(address ?? "不明")・\(status.defaultMessage)）", warning: true)
                        if blocked { self?.log("\(address ?? "不明") からの接続を10分間拒否します", warning: true) }
                    }
                default:
                    Task { @MainActor in self?.log("接続を拒否しました（\(address ?? "不明")・\(status.defaultMessage)）", warning: true) }
                }
            }
        )
        do {
            try await framed.waitUntilReady(timeout: 10)
            let outcome = try await ServerHandshake.run(connection: framed, identity: identity, hostName: hostName, policy: policy)
            rateLimiter.reset(framed.remoteAddress)
            await activate(framed, outcome: outcome, ticket: nextTicket())
        } catch {
            framed.cancel()
        }
    }

    private func activate(_ framed: FramedConnection, outcome: ServerHandshakeOutcome, ticket: UInt64) {
        let transport = SecureTransport(connection: framed, channel: outcome.channel, label: "host.session")
        let newSession = ClientSession(transport: transport, ticket: ticket, publicKey: outcome.clientPublicKey, deviceName: outcome.deviceName, deviceModel: outcome.deviceModel)
        if outcome.isNewPairing {
            pairing.didPair(name: outcome.deviceName)
            log("「\(outcome.deviceName)」を登録しました")
        }
        devices.touch(publicKey: outcome.clientPublicKey, name: outcome.deviceName)

        // メインスレッドへの切り替えが前後して、先に認証した古い接続が後から届いた場合は採用しない
        if let current = session, current.ticket > ticket {
            transport.close(reason: .replacedByNewSession)
            return
        }

        if let old = session {
            old.onClose = nil
            old.close(reason: .replacedByNewSession)
            injector.releaseAll()
        }

        let injector = injector
        let streamer = streamer
        newSession.onInput = { @Sendable in injector.handle($0) }
        newSession.onInputControl = { @Sendable [weak newSession] control in
            let target = newSession
            injector.handle(control) { @Sendable notice in target?.send(.control(.notice(notice))) }
        }
        newSession.onAck = { @Sendable in streamer.handleAck($0) }
        newSession.onControl = { [weak self] session, control in self?.handleControl(control, from: session) }
        newSession.onClose = { [weak self] session, _ in self?.sessionClosed(session) }
        session = newSession
        newSession.start()

        streamer.sink = newSession
        streamer.resetForNewClient()
        power.setSessionActive(true)
        if sessionActivity == nil {
            sessionActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "iPhoneから操作中"
            )
        }
        activeSession = SessionSummary(
            deviceName: outcome.deviceName, deviceModel: outcome.deviceModel,
            remoteAddress: newSession.remoteAddress, connectedAt: Date(), rttMilliseconds: nil
        )
        lastSentStatus = nil
        refreshStatus()
        log("「\(outcome.deviceName)」から接続されました（\(newSession.remoteAddress ?? "不明")）")
        notify(title: "iPhoneから接続されました", body: "「\(outcome.deviceName)」がこのMacを操作しています。")
    }

    private func sessionClosed(_ closed: ClientSession) {
        guard closed === session else { return }
        session = nil
        streamer.sink = nil
        streamer.stop()
        streaming = false
        injector.releaseAll()
        power.setSessionActive(false)
        if let activity = sessionActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sessionActivity = nil
        }
        activeSession = nil
        log("「\(closed.deviceName)」との接続が終了しました")
        // アプリの切り替えや電波の途切れで切れただけなら、再接続を待ってから元に戻す
        if let reason = closed.endReason, reason != .idleTimeout {
            restoreResolution()
        } else {
            resolutions.scheduleRestore(after: 60) { [weak self] in
                self?.resolutionDidChange()
                self?.log("Macの解像度を元に戻しました")
            }
        }
    }

    private func handleControl(_ control: ControlMessage, from source: ClientSession) {
        Self.logger.debug("control \(String(describing: control).prefix(80), privacy: .public) current=\(source === self.session)")
        guard source === session else { return }
        switch control {
        case let .streamSettings(settings):
            if streaming {
                streamer.update(settings: settings)
            } else {
                streaming = true
                streamer.start(settings: settings, displayID: nil)
            }
        case let .selectDisplay(id):
            // 解像度を切り替えていたディスプレイから離れるときは元に戻す
            if let changed = resolutions.changedDisplayID, changed != id, resolutions.restore() {
                log("Macの解像度を元に戻しました")
            }
            streamer.select(displayID: id)
            lastSentStatus = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshStatus() }
        case .selectAllDisplays:
            // 解像度を下げていたディスプレイがあれば元に戻してから並べる
            restoreResolutionForAllDisplays()
            streamer.selectAll()
            lastSentStatus = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshStatus() }
        case let .selectSeparateDisplays(primary):
            // こちらも、どのディスプレイも元の解像度で映す
            restoreResolutionForAllDisplays()
            streamer.selectSeparate(primary: primary)
            lastSentStatus = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshStatus() }
        case .requestKeyframe:
            streamer.requestKeyframe()
        case let .clipboardPush(text):
            guard HostSettings.clipboardAllowed else {
                return source.send(.control(.notice(Notice(.warning, "Mac側の設定でクリップボード共有が許可されていません。"))))
            }
            PasteboardBridge.writeString(text)
            source.send(.control(.notice(Notice(.success, "Macのクリップボードに送りました（\(text.count)文字）。"))))
        case .clipboardPull:
            guard HostSettings.clipboardAllowed else {
                return source.send(.control(.notice(Notice(.warning, "Mac側の設定でクリップボード共有が許可されていません。"))))
            }
            guard let text = PasteboardBridge.readString(), !text.isEmpty else {
                return source.send(.control(.notice(Notice(.info, "Macのクリップボードに文字がありません。"))))
            }
            source.send(.control(.clipboardContent(text)))
        case let .unlock(password):
            attemptUnlock(password, for: source)
        case .wakeDisplay:
            PowerManager.wakeDisplay()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshStatus() }
        case let .setResolution(resolution):
            changeResolution(to: resolution, for: source)
        default:
            break
        }
    }

    // MARK: - 解像度（接続中だけ下げる）

    private func changeResolution(to target: DisplayResolution?, for source: ClientSession) {
        do {
            guard try resolutions.change(to: target, displayID: streamer.activeDisplayID) else { return }
        } catch {
            source.send(.control(.notice(Notice(.warning, "Macの解像度を切り替えられませんでした。"))))
            log("Macの解像度を切り替えられませんでした（\(error)）", warning: true)
            return
        }
        resolutionDidChange()
        log(target.map { "接続中のため、Macの解像度を\($0.label)に切り替えました" } ?? "Macの解像度を元に戻しました")
    }

    private func restoreResolution() {
        guard resolutions.restore() else { return }
        resolutionDidChange()
        log("Macの解像度を元に戻しました")
    }

    /// 2枚以上を映す表示に切り替える前に、下げていた解像度を元に戻す（このあとすぐ取り込み直すので、ここでは取り込み直さない）
    private func restoreResolutionForAllDisplays() {
        guard resolutions.changedDisplayID != nil, resolutions.restore() else { return }
        if HostSettings.testPattern { streamer.setTestPatternSize(resolutions.testPatternSize) }
        log("Macの解像度を元に戻しました")
    }

    /// 解像度が変わったら、新しい大きさで画面を取り込み直す
    private func resolutionDidChange() {
        if HostSettings.testPattern { streamer.setTestPatternSize(resolutions.testPatternSize) }
        // 切り替えた直後は画面収録側のディスプレイ情報が古いことがあるので、少し待ってから取り込み直す
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            streamer.restartForDisplayChange()
            lastSentStatus = nil
            refreshStatus()
        }
    }

    private func attemptUnlock(_ password: String, for source: ClientSession) {
        guard HostSettings.unlockAllowed else {
            return source.send(.control(.notice(Notice(.warning, "Mac側の設定でロック解除の操作が許可されていません。"))))
        }
        guard LockMonitor.isScreenLocked() else {
            return source.send(.control(.notice(Notice(.info, "Macはロックされていません。"))))
        }
        guard unlockLimiter.tryAcquire() else {
            return source.send(.control(.notice(Notice(.warning, "ロック解除の試行が続いたため、5分ほど待ってからやり直してください。"))))
        }
        log("「\(source.deviceName)」がロック解除を試みています", warning: true)
        injector.attemptUnlock(password: password) { @Sendable [weak self, weak source] success in
            DispatchQueue.main.async {
                if success {
                    source?.send(.control(.notice(Notice(.success, "Macのロックを解除しました。"))))
                    self?.log("ロックが解除されました")
                } else {
                    source?.send(.control(.notice(Notice(.error, "ロックを解除できませんでした。パスワードの誤り、またはmacOSがロック画面への入力を受け付けていない可能性があります。"))))
                    self?.log("ロック解除に失敗しました", warning: true)
                }
                self?.refreshStatus()
            }
        }
    }

    // MARK: - 操作（メニューから）

    func disconnectActiveSession() {
        session?.close(reason: .disconnectedByHost)
    }

    func revoke(_ device: PairedDevice) {
        devices.remove(publicKey: device.publicKey)
        if session?.publicKey == device.publicKey {
            session?.close(reason: .revoked)
        }
        log("「\(device.name)」の登録を解除しました")
    }

    // MARK: - スレッド間で共有するセッション参照

    private func setSessionRef(_ value: ClientSession?) {
        sessionLock.lock()
        sessionRef = value
        sessionLock.unlock()
    }

    nonisolated private func nextTicket() -> UInt64 {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        lastTicket += 1
        return lastTicket
    }

    nonisolated private func currentSession() -> ClientSession? {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return sessionRef
    }

    // MARK: - 記録・通知

    private static let logger = Logger(subsystem: "technology.ansung.DocodemoWorkHost", category: "host")

    func log(_ message: String, warning: Bool = false) {
        Self.logger.log("\(message, privacy: .public)")
        events.insert(HostEvent(date: Date(), message: message, isWarning: warning), at: 0)
        if events.count > 50 { events.removeLast(events.count - 50) }
    }

    private func notify(title: String, body: String) {
        guard HostSettings.notifyOnConnect else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
