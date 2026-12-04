import CoreMedia
import CoreVideo
import Foundation
import OSLog
import QuartzCore
import RemoteCore
@preconcurrency import ScreenCaptureKit

protocol StreamSink: AnyObject {
    func send(_ message: WireMessage)
}

enum StreamerStatus: Equatable {
    case idle
    case running(displayID: UInt32, width: Int, height: Int)
    case failed(message: String, permissionDenied: Bool, noDisplay: Bool)
}

/// 画面（と音声）を取得して H.264 / AAC で送る。
///
/// 送信制御: iPhone から届く受信確認（videoAck）を数え、未確認のフレームが一定数を超えたら新しいフレームを
/// エンコードせずに待つ。待っている間に画面が変わった場合は最新の 1 枚だけを後で送る（古い画面を溜めない）。
/// 画面に変化がなければ ScreenCaptureKit がフレームを出さないので、静止中の通信量はほぼゼロになる。
///
/// ふだん送る映像は1本。「ディスプレイごとに別の映像」では、ディスプレイごとに1本ずつ（どれも1枚だけ映すときと同じ大きさ）を
/// 同じ通信路で送る。フレームの通し番号と受信確認は全部の映像で共通にして、送信制御もまとめて行う。
final class ScreenStreamer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// ディスプレイの映し方
    private enum Layout: Equatable {
        /// 1枚のディスプレイ
        case single
        /// すべてのディスプレイを、配置どおりに1枚の映像へ並べる
        case mosaic
        /// ディスプレイごとに別の映像にする（操作する側が、ディスプレイごとにウインドウを開く）
        case separate
    }

    /// 送る映像1本ぶん
    private final class Channel {
        /// 映像の番号（VideoFrame.stream）
        let index: Int
        let displayID: CGDirectDisplayID
        var encoder: VideoEncoder?
        /// 取り込んだ最新の画面
        var latest: CVPixelBuffer?
        /// まだ送っていない新しい画面があるか
        var dirty = false
        var forceKeyframe = true
        var lastParameterSets: [Data] = []
        var testPattern: TestPatternSource?

        init(index: Int, displayID: CGDirectDisplayID) {
            self.index = index
            self.displayID = displayID
        }
    }

    /// ディスプレイごとに別の映像を送っているときの1枚ぶん
    private struct SeparateDisplay {
        var id: CGDirectDisplayID
        /// テスト映像の仮のディスプレイの範囲（本物のディスプレイでは nil で、使うときに CGDisplayBounds を読む）
        var simulatedFrame: CGRect?
    }

    private let queue = DispatchQueue(label: "host.streamer", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "host.audio", qos: .userInitiated)

    private let sinkLock = NSLock()
    private weak var _sink: StreamSink?
    var sink: StreamSink? {
        get { sinkLock.lock(); defer { sinkLock.unlock() }; return _sink }
        set { sinkLock.lock(); _sink = newValue; sinkLock.unlock() }
    }

    /// 状態の変化（メインスレッドで呼ばれる）
    var onStatus: ((StreamerStatus) -> Void)?

    // 以下は queue 上でのみ触る
    /// 取り込み中のストリーム（ふだんは1本。2枚以上を映すときはディスプレイごとに1本）
    private var streams: [SCStream] = []
    /// 送っている映像（ふだんは1本。「ディスプレイごとに別の映像」ではディスプレイごとに1本）
    private var channels: [Channel] = []
    /// ストリームの画面を入れる先の映像（「並べる」表示のときは使わず、下の置き場所に入れる）
    private var channelOfStream: [ObjectIdentifier: Channel] = [:]
    /// 次に送る映像（変わった画面が複数あるとき、順番に送る）
    private var nextChannel = 0
    /// 準備が終わる前に届いた画面。静止した画面は取り込み直されないので、捨てずに取っておく
    /// （ストリームをつかんでおくのは、同じ番地に作り直された別のストリームと取り違えないため）
    private var earlyFrames: [(stream: SCStream, buffer: CVPixelBuffer)] = []
    /// 「並べる」表示のとき：ストリームごとの置き場所と、ディスプレイごとの最新の画面
    private var tileOfStream: [ObjectIdentifier: DisplayMosaic.Tile] = [:]
    private var tileFrames: [UInt32: CVPixelBuffer] = [:]
    private var mosaic: DisplayMosaic?
    private var compositor: FrameCompositor?
    private var layout = Layout.single {
        didSet { publishShowsAll(layout == .mosaic) }
    }
    private var testTimer: DispatchSourceTimer?
    /// テスト映像で、仮のポインターがいる仮のディスプレイ（受け取った操作を、その映像に描く）
    private var testCursorDisplayID: CGDirectDisplayID?
    private var settings = StreamSettings(preset: .standard, audioEnabled: false)
    /// 映しているディスプレイ（2枚以上を映しているときは、映像 0 番・1枚に戻したときに映すディスプレイ）
    private var displayID: CGDirectDisplayID = CGMainDisplayID() {
        didSet { publishDisplayID(displayID) }
    }
    private var nextFrameNumber: UInt32 = 1
    private var lastSent: UInt32 = 0
    private var lastAcked: UInt32 = 0
    private var inEncoder = 0
    private var sendTimes: [UInt32: CFTimeInterval] = [:]
    private var targetBitrate = 0
    private var currentBitrate = 0
    private var latencyEMA = 0.0
    private var adaptTimer: DispatchSourceTimer?
    private var generation = 0
    private var wantsRunning = false
    private var testPatternSize = DisplayResolution(width: 1920, height: 1080)

    // audioQueue 上でのみ触る
    private var audioEncoder: AudioEncoder?

    private let maxFramesInFlight = 3
    private let minimumBitrate = 300_000

    private var publishedDisplayID: CGDirectDisplayID = CGMainDisplayID()
    private var publishedShowsAll = false
    private var publishedCombinedBounds: CGRect?
    private var publishedSeparate: [SeparateDisplay]?

    /// 表示中のディスプレイ（どのスレッドからでも読める）
    var activeDisplayID: CGDirectDisplayID {
        sinkLock.lock()
        defer { sinkLock.unlock() }
        return publishedDisplayID
    }

    /// ディスプレイをすべて並べて映すよう選ばれているか（どのスレッドからでも読める）
    var showsAllDisplays: Bool {
        sinkLock.lock()
        defer { sinkLock.unlock() }
        return publishedShowsAll
    }

    /// 2枚以上を映しているとき（並べる・ディスプレイごとに別の映像）の、映しているディスプレイ全部を囲む範囲
    /// （グローバル座標。ポインターが動ける範囲と、割合で届く位置の基準）
    var combinedBounds: CGRect? {
        sinkLock.lock()
        defer { sinkLock.unlock() }
        return publishedCombinedBounds
    }

    /// ディスプレイごとに別の映像を送っているとき：映像の番号の順に、映しているディスプレイ（送り始めてから入る。ふだんは nil）
    var separateDisplayIDs: [CGDirectDisplayID]? {
        sinkLock.lock()
        defer { sinkLock.unlock() }
        return publishedSeparate?.map(\.id)
    }

    /// ディスプレイごとに別の映像を送っているときの、そのディスプレイの範囲（グローバル座標）。送っていないディスプレイなら nil
    func separateFrame(of displayID: CGDirectDisplayID) -> CGRect? {
        sinkLock.lock()
        let display = publishedSeparate?.first { $0.id == displayID }
        sinkLock.unlock()
        guard let display else { return nil }
        return display.simulatedFrame ?? CGDisplayBounds(displayID)
    }

    /// テスト映像モードの仮のディスプレイ（切り替え・並べる・ディスプレイごとの映像を試せるよう、2枚が横に並んでいることにする）
    static var testDisplayIDs: [CGDirectDisplayID] { [CGMainDisplayID(), CGMainDisplayID() &+ 1000] }

    static func testDisplayFrame(index: Int) -> CGRect {
        let main = CGDisplayBounds(CGMainDisplayID())
        return CGRect(x: main.minX + main.width * CGFloat(index), y: main.minY, width: main.width, height: main.height)
    }

    private func publishDisplayID(_ id: CGDirectDisplayID) {
        sinkLock.lock()
        publishedDisplayID = id
        sinkLock.unlock()
    }

    private func publishShowsAll(_ value: Bool) {
        sinkLock.lock()
        publishedShowsAll = value
        sinkLock.unlock()
    }

    private func publishCombinedBounds(_ bounds: CGRect?) {
        sinkLock.lock()
        publishedCombinedBounds = bounds
        sinkLock.unlock()
    }

    private func publishSeparate(_ displays: [SeparateDisplay]?) {
        sinkLock.lock()
        publishedSeparate = displays
        sinkLock.unlock()
    }

    // MARK: - 操作

    func start(settings: StreamSettings, displayID: CGDirectDisplayID?) {
        Self.logger.log("start requested \(settings.preset.rawValue, privacy: .public)")
        queue.async { [self] in
            Self.logger.log("start on queue (testPattern=\(HostSettings.testPattern))")
            wantsRunning = true
            self.settings = settings
            if let displayID { self.displayID = displayID }
            restartLocked()
        }
    }

    func stop() {
        queue.async { [self] in
            wantsRunning = false
            generation += 1
            teardownLocked()
            // 2枚以上を映すのは、選んだ端末の接続のあいだだけ（次の接続は1枚の表示で始める。Mac 版は自分で頼み直す）
            layout = .single
            report(.idle)
        }
    }

    func update(settings newSettings: StreamSettings) {
        queue.async { [self] in
            let old = settings
            settings = newSettings
            guard wantsRunning else { return }
            if old.effectiveMaxLongEdge != newSettings.effectiveMaxLongEdge
                || old.effectiveFPS != newSettings.effectiveFPS
                || old.audioEnabled != newSettings.audioEnabled {
                restartLocked()
            } else if old.effectiveVideoBitrateKbps != newSettings.effectiveVideoBitrateKbps {
                targetBitrate = newSettings.effectiveVideoBitrateKbps * 1000
                currentBitrate = targetBitrate
                applyBitrateLocked()
                let audioBitrate = newSettings.effectiveAudioBitrateKbps * 1000
                audioQueue.async { self.audioEncoder?.setBitrate(audioBitrate) }
            }
        }
    }

    func select(displayID: CGDirectDisplayID) {
        queue.async { [self] in
            guard displayID != self.displayID || layout != .single else { return }
            layout = .single
            self.displayID = displayID
            if wantsRunning { restartLocked() }
        }
    }

    /// ディスプレイをすべて、Mac の配置どおりに並べて映す
    func selectAll() {
        queue.async { [self] in
            guard layout != .mosaic else { return }
            layout = .mosaic
            if wantsRunning { restartLocked() }
        }
    }

    /// ディスプレイごとに別の映像にして、すべて同時に送る。
    /// primary は映像 0 番にするディスプレイ（nil なら、いま映しているディスプレイ）。
    func selectSeparate(primary: CGDirectDisplayID?) {
        queue.async { [self] in
            let first = primary ?? displayID
            // すでにその並びで送っていれば何もしない（ディスプレイを抜き差ししたあとは取り込み直す）
            if layout == .separate, first == displayID, !separateDisplaysChangedLocked() { return }
            layout = .separate
            displayID = first
            if wantsRunning { restartLocked() }
        }
    }

    /// 送っているディスプレイの組が、いまつながっているディスプレイと違うか
    private func separateDisplaysChangedLocked() -> Bool {
        guard !HostSettings.testPattern, !channels.isEmpty else { return false }
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return false }
        return Set(ids.prefix(Int(count))) != Set(channels.map(\.displayID))
    }

    /// 解像度が変わったとき（新しい大きさで取り込み直す）
    func restartForDisplayChange() {
        queue.async { [self] in
            if wantsRunning { restartLocked() }
        }
    }

    /// テスト映像の大きさ（解像度の切り替えを再現する）
    func setTestPatternSize(_ size: DisplayResolution) {
        queue.async { [self] in testPatternSize = size }
    }

    /// 新しい接続先に切り替わったとき（未確認数を捨ててキーフレームから送り直す）
    func resetForNewClient() {
        queue.async { [self] in
            // 別の端末が接続を引き継いだときも、2枚以上を映す表示は引き継がない（iPhone の小さな画面に並ぶのを避ける）
            if layout != .single {
                layout = .single
                if wantsRunning {
                    restartLocked()
                    return
                }
            }
            resetFlowLocked()
            pumpLocked()
        }
    }

    func requestKeyframe() {
        queue.async { [self] in
            // 静止画面でも最後の 1 枚をキーフレームとして送り直す
            channels.forEach(resendFromKeyframeLocked)
            pumpLocked()
        }
    }

    func handleAck(_ frameNumber: UInt32) {
        queue.async { [self] in
            if Int32(bitPattern: frameNumber &- lastAcked) > 0, Int32(bitPattern: lastSent &- frameNumber) >= 0 {
                lastAcked = frameNumber
            }
            if let sentAt = sendTimes.removeValue(forKey: frameNumber) {
                let latency = CACurrentMediaTime() - sentAt
                latencyEMA = latencyEMA == 0 ? latency : latencyEMA * 0.8 + latency * 0.2
            }
            sendTimes = sendTimes.filter { Int32(bitPattern: $0.key &- frameNumber) > 0 }
            pumpLocked()
        }
    }

    /// テスト映像のポインター表示を更新する（point は、ポインターが動ける範囲に対する割合）
    func setTestCursor(_ point: CGPoint) {
        queue.async { [self] in
            guard layout == .separate, channels.count > 1 else {
                channels.first?.testPattern?.cursor = point
                return
            }
            // 仮のディスプレイが横に並んだ範囲のどこかなので、どのディスプレイの上かを求めて、その映像にだけ描く
            let ids = Self.testDisplayIDs
            let position = min(max(point.x, 0), 0.999_999) * CGFloat(ids.count)
            let displayID = ids[Int(position)]
            testCursorDisplayID = displayID
            for channel in channels {
                channel.testPattern?.cursor = channel.displayID == displayID
                    ? CGPoint(x: position - position.rounded(.down), y: point.y)
                    : nil
            }
        }
    }

    /// 受け取った操作をテスト映像に描く（ディスプレイごとの映像では、仮のポインターがいるディスプレイの映像に描く）
    func addTestEvent(_ text: String) {
        queue.async { [self] in
            let channel = channels.first { $0.displayID == testCursorDisplayID } ?? channels.first
            channel?.testPattern?.addEvent(text)
        }
    }

    // MARK: - 開始・停止

    private func restartLocked() {
        generation += 1
        let currentGeneration = generation
        teardownLocked()
        resetFlowLocked()
        targetBitrate = settings.effectiveVideoBitrateKbps * 1000
        currentBitrate = targetBitrate
        startAdaptTimerLocked()
        if HostSettings.testPattern {
            startTestPatternLocked()
            return
        }
        let settings = settings
        let displayID = displayID
        switch layout {
        case .single:
            Task { await self.startCapture(generation: currentGeneration, settings: settings, displayID: displayID) }
        case .mosaic:
            Task { await self.startMosaicCapture(generation: currentGeneration, settings: settings) }
        case .separate:
            Task { await self.startSeparateCapture(generation: currentGeneration, settings: settings, primary: displayID) }
        }
    }

    private func teardownLocked() {
        streams.forEach { $0.stopCapture { _ in } }
        streams = []
        channelOfStream = [:]
        earlyFrames = []
        tileOfStream = [:]
        tileFrames = [:]
        mosaic = nil
        compositor = nil
        publishCombinedBounds(nil)
        publishSeparate(nil)
        testTimer?.cancel()
        testTimer = nil
        testCursorDisplayID = nil
        adaptTimer?.cancel()
        adaptTimer = nil
        channels.forEach { $0.encoder?.invalidate() }
        channels = []
        nextChannel = 0
        audioQueue.async { self.audioEncoder = nil }
    }

    private func resetFlowLocked() {
        lastAcked = lastSent
        inEncoder = 0
        sendTimes.removeAll()
        latencyEMA = 0
        channels.forEach(resendFromKeyframeLocked)
    }

    /// 次のフレームを、設定（SPS/PPS）つきのキーフレームとして送り直す
    private func resendFromKeyframeLocked(_ channel: Channel) {
        channel.forceKeyframe = true
        channel.lastParameterSets = []
        if hasFrameLocked(channel) { channel.dirty = true }
    }

    private func hasFrameLocked(_ channel: Channel) -> Bool {
        channel.latest != nil || (mosaic != nil && channel.index == 0 && !tileFrames.isEmpty)
    }

    /// 準備が終わる前にそのストリームから届いていた画面を返す
    private func takeEarlyFrameLocked(of stream: SCStream) -> CVPixelBuffer? {
        earlyFrames.last { $0.stream === stream }?.buffer
    }

    private func startCapture(generation startGeneration: Int, settings: StreamSettings, displayID: CGDirectDisplayID) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID })
                ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first
            else {
                report(.failed(message: HostWarning.noDisplay.message, permissionDenied: false, noDisplay: true))
                return
            }
            let scale = DisplayCatalog.activeDisplays().first { $0.id == display.displayID }?.scale ?? 1
            let size = Self.captureSize(width: display.width, height: display.height, scale: scale, maxLongEdge: settings.effectiveMaxLongEdge)

            let config = SCStreamConfiguration()
            config.width = size.width
            config.height = size.height
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.effectiveFPS))
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.queueDepth = 6
            config.showsCursor = true
            config.capturesAudio = settings.audioEnabled
            config.sampleRate = 48_000
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true

            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if settings.audioEnabled {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            }
            try await stream.startCapture()

            queue.async { [self] in
                guard startGeneration == generation else {
                    stream.stopCapture { _ in }
                    return
                }
                streams = [stream]
                self.displayID = display.displayID
                let channel = Channel(index: 0, displayID: display.displayID)
                channel.latest = takeEarlyFrameLocked(of: stream)
                channel.dirty = channel.latest != nil
                channels = [channel]
                channelOfStream = [ObjectIdentifier(stream): channel]
                earlyFrames = []
                makeEncoderLocked(channel, width: size.width, height: size.height)
                if settings.audioEnabled { makeAudioEncoder(bitrate: settings.effectiveAudioBitrateKbps * 1000) }
                report(.running(displayID: display.displayID, width: size.width, height: size.height))
                pumpLocked()
            }
        } catch {
            let nsError = error as NSError
            let denied = nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.userDeclined.rawValue
            let message = denied
                ? "画面収録が許可されていません。"
                : HostWarning.screenCaptureFailed.message + "（\(nsError.localizedDescription)）"
            report(.failed(message: message, permissionDenied: denied, noDisplay: false))
            scheduleRetry(generation: startGeneration)
        }
    }

    /// 「並べる」表示：ディスプレイごとに、映像の中の置き場所の大きさで取り込み、1枚に貼り合わせて送る
    private func startMosaicCapture(generation startGeneration: Int, settings: StreamSettings) async {
        var started: [(stream: SCStream, tile: DisplayMosaic.Tile)] = []
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let displays = content.displays.filter { !CGDisplayBounds($0.displayID).isEmpty }
            guard displays.count >= 2,
                  let mosaic = DisplayMosaic.layout(
                      displays.map { (id: $0.displayID, bounds: CGDisplayBounds($0.displayID)) },
                      maxLongEdge: Self.mosaicLongEdge(settings)
                  )
            else {
                // ディスプレイが1枚しかなければ、ふだんどおり映す
                queue.async { [self] in
                    guard startGeneration == generation else { return }
                    layout = .single
                    restartLocked()
                }
                return
            }
            for (index, display) in displays.enumerated() {
                guard let tile = mosaic.tiles.first(where: { $0.displayID == display.displayID }) else { continue }
                let withAudio = settings.audioEnabled && index == 0
                let config = SCStreamConfiguration()
                config.width = Int(tile.frame.width)
                config.height = Int(tile.frame.height)
                config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.effectiveFPS))
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                config.queueDepth = 6
                config.showsCursor = true
                config.capturesAudio = withAudio
                config.sampleRate = 48_000
                config.channelCount = 2
                config.excludesCurrentProcessAudio = true

                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                // 音は1本目のストリームからだけ取る（同じ音が重ならないように）
                if withAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue) }
                try await stream.startCapture()
                started.append((stream, tile))
            }

            queue.async { [self] in
                guard startGeneration == generation else {
                    started.forEach { $0.stream.stopCapture { _ in } }
                    return
                }
                streams = started.map(\.stream)
                tileOfStream = Dictionary(uniqueKeysWithValues: started.map { (ObjectIdentifier($0.stream), $0.tile) })
                let channel = Channel(index: 0, displayID: displayID)
                for item in started {
                    guard let early = takeEarlyFrameLocked(of: item.stream) else { continue }
                    tileFrames[item.tile.displayID] = early
                    channel.dirty = true
                }
                channels = [channel]
                earlyFrames = []
                self.mosaic = mosaic
                compositor = FrameCompositor(width: mosaic.width, height: mosaic.height)
                publishCombinedBounds(mosaic.bounds)
                makeEncoderLocked(channel, width: mosaic.width, height: mosaic.height)
                if settings.audioEnabled { makeAudioEncoder(bitrate: settings.effectiveAudioBitrateKbps * 1000) }
                report(.running(displayID: displayID, width: mosaic.width, height: mosaic.height))
                pumpLocked()
            }
        } catch {
            started.forEach { $0.stream.stopCapture { _ in } }
            let nsError = error as NSError
            let denied = nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.userDeclined.rawValue
            let message = denied
                ? "画面収録が許可されていません。"
                : HostWarning.screenCaptureFailed.message + "（\(nsError.localizedDescription)）"
            report(.failed(message: message, permissionDenied: denied, noDisplay: false))
            scheduleRetry(generation: startGeneration)
        }
    }

    /// 「ディスプレイごとに別の映像」：どのディスプレイも、1枚だけ映すときと同じ大きさで取り込み、別々の映像として送る。
    /// 映像 0 番は primary（いま映しているディスプレイ）、残りは Mac のディスプレイの並び順。
    private func startSeparateCapture(generation startGeneration: Int, settings: StreamSettings, primary: CGDirectDisplayID) async {
        var started: [(stream: SCStream, displayID: CGDirectDisplayID, width: Int, height: Int)] = []
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let available = content.displays.filter { !CGDisplayBounds($0.displayID).isEmpty }
            guard available.count >= 2 else {
                // ディスプレイが1枚しかなければ、ふだんどおり映す
                queue.async { [self] in
                    guard startGeneration == generation else { return }
                    layout = .single
                    restartLocked()
                }
                return
            }
            let catalog = DisplayCatalog.activeDisplays()
            func position(_ display: SCDisplay) -> Int {
                catalog.firstIndex { $0.id == display.displayID } ?? Int.max
            }
            let first = available.first { $0.displayID == primary }
                ?? available.first { $0.displayID == CGMainDisplayID() }
                ?? available[0]
            let ordered = [first] + available
                .filter { $0.displayID != first.displayID }
                .sorted { position($0) < position($1) }

            for (index, display) in ordered.enumerated() {
                let info = catalog.first { $0.id == display.displayID }
                let size = Self.captureSize(
                    width: info?.width ?? display.width, height: info?.height ?? display.height,
                    scale: info?.scale ?? 1, maxLongEdge: settings.effectiveMaxLongEdge
                )
                let withAudio = settings.audioEnabled && index == 0
                let config = SCStreamConfiguration()
                config.width = size.width
                config.height = size.height
                config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.effectiveFPS))
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                config.queueDepth = 6
                config.showsCursor = true
                config.capturesAudio = withAudio
                config.sampleRate = 48_000
                config.channelCount = 2
                config.excludesCurrentProcessAudio = true

                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                // 音は1本目のストリームからだけ取る（同じ音が重ならないように）
                if withAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue) }
                try await stream.startCapture()
                started.append((stream, display.displayID, size.width, size.height))
            }

            queue.async { [self] in
                guard startGeneration == generation else {
                    started.forEach { $0.stream.stopCapture { _ in } }
                    return
                }
                streams = started.map(\.stream)
                channels = started.enumerated().map { index, item in
                    let channel = Channel(index: index, displayID: item.displayID)
                    channel.latest = takeEarlyFrameLocked(of: item.stream)
                    channel.dirty = channel.latest != nil
                    channelOfStream[ObjectIdentifier(item.stream)] = channel
                    makeEncoderLocked(channel, width: item.width, height: item.height)
                    return channel
                }
                earlyFrames = []
                displayID = started[0].displayID
                publishCombinedBounds(started.reduce(CGRect.null) { $0.union(CGDisplayBounds($1.displayID)) })
                publishSeparate(started.map { SeparateDisplay(id: $0.displayID, simulatedFrame: nil) })
                if settings.audioEnabled { makeAudioEncoder(bitrate: settings.effectiveAudioBitrateKbps * 1000) }
                report(.running(displayID: started[0].displayID, width: started[0].width, height: started[0].height))
                pumpLocked()
            }
        } catch {
            started.forEach { $0.stream.stopCapture { _ in } }
            let nsError = error as NSError
            let denied = nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.userDeclined.rawValue
            let message = denied
                ? "画面収録が許可されていません。"
                : HostWarning.screenCaptureFailed.message + "（\(nsError.localizedDescription)）"
            report(.failed(message: message, permissionDenied: denied, noDisplay: false))
            scheduleRetry(generation: startGeneration)
        }
    }

    /// 2枚を並べると横に長くなるので、画質設定の長辺の上限を 1.5 倍まで広げる（高画質なら 1920×1080 を2枚そのままの大きさ）
    static func mosaicLongEdge(_ settings: StreamSettings) -> Int {
        min(4096, settings.effectiveMaxLongEdge * 3 / 2)
    }

    private func scheduleRetry(generation retryGeneration: Int) {
        queue.asyncAfter(deadline: .now() + 3) { [self] in
            guard wantsRunning, retryGeneration == generation, streams.isEmpty, !HostSettings.testPattern else { return }
            restartLocked()
        }
    }

    private func startTestPatternLocked() {
        let ids = Self.testDisplayIDs
        let allFrames = ids.indices.map(Self.testDisplayFrame(index:)).reduce(CGRect.null) { $0.union($1) }
        let size: (width: Int, height: Int)
        switch layout {
        case .single, .mosaic:
            // 「並べる」表示は、テスト映像を横に2枚並べた大きさで再現する
            let columns = layout == .mosaic ? ids.count : 1
            let maxLongEdge = layout == .mosaic ? Self.mosaicLongEdge(settings) : settings.effectiveMaxLongEdge
            size = Self.captureSize(width: testPatternSize.width * columns, height: testPatternSize.height, scale: 1, maxLongEdge: maxLongEdge)
            publishCombinedBounds(layout == .mosaic ? allFrames : nil)
            let channel = Channel(index: 0, displayID: displayID)
            channel.testPattern = TestPatternSource(width: size.width, height: size.height, columns: columns)
            channels = [channel]
        case .separate:
            // 「ディスプレイごとに別の映像」は、仮のディスプレイごとにテスト映像を1本ずつ送る
            size = Self.captureSize(width: testPatternSize.width, height: testPatternSize.height, scale: 1, maxLongEdge: settings.effectiveMaxLongEdge)
            let first = ids.contains(displayID) ? displayID : ids[0]
            let ordered = [first] + ids.filter { $0 != first }
            channels = ordered.enumerated().map { index, id in
                let channel = Channel(index: index, displayID: id)
                let pattern = TestPatternSource(width: size.width, height: size.height, label: "ディスプレイ \((ids.firstIndex(of: id) ?? index) + 1)")
                // 仮のポインターは、どちらかのディスプレイへ動かされるまで描かない
                pattern.cursor = nil
                channel.testPattern = pattern
                return channel
            }
            displayID = first
            publishCombinedBounds(allFrames)
            publishSeparate(ordered.map { id in
                SeparateDisplay(id: id, simulatedFrame: Self.testDisplayFrame(index: ids.firstIndex(of: id) ?? 0))
            })
        }
        channels.forEach { makeEncoderLocked($0, width: size.width, height: size.height) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / Double(settings.effectiveFPS)
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            for channel in channels {
                guard let frame = channel.testPattern?.nextFrame() else { continue }
                channel.latest = frame
                channel.dirty = true
            }
            pumpLocked()
        }
        testTimer = timer
        timer.resume()
        report(.running(displayID: displayID, width: size.width, height: size.height))
    }

    private func makeEncoderLocked(_ channel: Channel, width: Int, height: Int) {
        do {
            channel.encoder = try VideoEncoder(width: width, height: height, fps: settings.effectiveFPS, bitrate: currentBitrate)
            channel.forceKeyframe = true
            channel.lastParameterSets = []
        } catch {
            report(.failed(message: "映像エンコーダを作成できませんでした（\(error)）", permissionDenied: false, noDisplay: false))
        }
    }

    private func applyBitrateLocked() {
        channels.forEach { $0.encoder?.setBitrate(currentBitrate) }
    }

    private func makeAudioEncoder(bitrate: Int) {
        audioQueue.async { [self] in
            let encoder = AudioEncoder(bitrate: bitrate)
            encoder.onConfig = { [weak self] config in self?.sink?.send(.control(.audioConfig(config))) }
            encoder.onPacket = { [weak self] packet in self?.sink?.send(.audioPacket(packet)) }
            audioEncoder = encoder
        }
    }

    // MARK: - 受信（SCStreamOutput）

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            guard sampleBuffer.isValid,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let rawStatus = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus),
                  status == .complete,
                  let pixelBuffer = sampleBuffer.imageBuffer
            else { return }
            if let tile = tileOfStream[ObjectIdentifier(stream)] {
                tileFrames[tile.displayID] = pixelBuffer
                channels.first?.dirty = true
            } else if let channel = channelOfStream[ObjectIdentifier(stream)] {
                channel.latest = pixelBuffer
                channel.dirty = true
            } else {
                // 取り込みは始まったが、送る準備がまだ終わっていない
                earlyFrames.removeAll { $0.stream === stream }
                earlyFrames.append((stream, pixelBuffer))
                return
            }
            pumpLocked()
        case .audio:
            audioEncoder?.encode(sampleBuffer)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [self] in
            guard streams.contains(where: { $0 === stream }) else { return }
            // 1本でも止まったら全部止めて取り込み直す（2枚以上を映しているときに片方だけ映るのを避ける）
            streams.forEach { $0.stopCapture { _ in } }
            streams = []
            report(.failed(message: HostWarning.screenCaptureFailed.message + "（\(error.localizedDescription)）", permissionDenied: false, noDisplay: false))
            scheduleRetry(generation: generation)
        }
    }

    // MARK: - エンコードと送信

    /// 画面が変わった映像を、未確認のフレームの数が上限に届くまで順番にエンコードへ回す
    private func pumpLocked() {
        guard sink != nil, !channels.isEmpty else { return }
        // 映像が複数あるときは、1本ぶんずつ余分に送ってよいことにする（片方が続けて変わっても、もう片方が待たされないように）
        let limit = maxFramesInFlight + channels.count - 1
        for _ in channels.indices {
            guard let channel = nextReadyChannelLocked() else { return }
            guard Int(lastSent &- lastAcked) + inEncoder < limit else {
                recoverIfStalledLocked()
                return
            }
            encodeLocked(channel)
        }
    }

    /// 送る画面がある映像を、前回の続きの順番で探す
    private func nextReadyChannelLocked() -> Channel? {
        for offset in channels.indices {
            let position = (nextChannel + offset) % channels.count
            let channel = channels[position]
            if channel.dirty, channel.encoder != nil, hasFrameLocked(channel) {
                nextChannel = (position + 1) % channels.count
                return channel
            }
        }
        return nil
    }

    private func encodeLocked(_ channel: Channel) {
        // 送れることが決まってから貼り合わせる（送らない画面を合成しない）
        guard let encoder = channel.encoder, let pixelBuffer = frameToEncodeLocked(channel) else { return }
        channel.dirty = false
        inEncoder += 1
        let keyframe = channel.forceKeyframe
        channel.forceKeyframe = false
        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        encoder.encode(pixelBuffer, pts: pts, forceKeyframe: keyframe) { [weak self, weak channel, weak encoder] frame in
            guard let streamer = self else { return }
            streamer.queue.async {
                streamer.inEncoder = max(0, streamer.inEncoder - 1)
                // 取り込み直しで入れ替わった映像・エンコーダの結果は送らない
                if let frame, let channel, let encoder, encoder === channel.encoder,
                   streamer.channels.contains(where: { $0 === channel }) {
                    streamer.sendLocked(frame, channel: channel, encoder: encoder)
                } else {
                    if frame == nil { Self.logger.error("encode failed (keyframe: \(keyframe))") }
                    if keyframe { channel?.forceKeyframe = true }
                }
                streamer.pumpLocked()
            }
        }
    }

    private func frameToEncodeLocked(_ channel: Channel) -> CVPixelBuffer? {
        guard channel.index == 0, let mosaic, let compositor else { return channel.latest }
        let parts = mosaic.tiles.compactMap { tile in tileFrames[tile.displayID].map { (buffer: $0, frame: tile.frame) } }
        return parts.isEmpty ? nil : compositor.compose(parts)
    }

    private func sendLocked(_ frame: EncodedFrame, channel: Channel, encoder: VideoEncoder) {
        guard let sink else { return }
        if frame.isKeyframe, !frame.parameterSets.isEmpty, frame.parameterSets != channel.lastParameterSets {
            channel.lastParameterSets = frame.parameterSets
            sink.send(.control(.videoConfig(VideoConfig(
                displayID: channel.displayID, width: encoder.width, height: encoder.height,
                parameterSets: frame.parameterSets, stream: channel.index == 0 ? nil : channel.index
            ))))
        }
        // 通し番号は全部の映像で共通（受信確認をまとめて数えるため）
        let number = nextFrameNumber
        nextFrameNumber &+= 1
        lastSent = number
        sendTimes[number] = CACurrentMediaTime()
        sink.send(.videoFrame(VideoFrame(
            frameNumber: number, ptsMicros: frame.ptsMicros, isKeyframe: frame.isKeyframe, data: frame.data,
            stream: UInt8(clamping: channel.index)
        )))
    }

    /// 受信確認が長く返ってこない場合は相手が止まっていると見なし、キーフレームから送り直す
    private func recoverIfStalledLocked() {
        guard let oldest = sendTimes.values.min(), CACurrentMediaTime() - oldest > 3 else { return }
        resetFlowLocked()
        currentBitrate = max(minimumBitrate, currentBitrate / 2)
        applyBitrateLocked()
    }

    /// 遅延が増えたら画質（ビットレート）を下げ、落ち着いたら目標まで戻す
    private func startAdaptTimerLocked() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self, !channels.isEmpty else { return }
            if latencyEMA > 0.3 {
                currentBitrate = max(minimumBitrate, Int(Double(currentBitrate) * 0.75))
            } else if latencyEMA > 0, latencyEMA < 0.12, currentBitrate < targetBitrate {
                currentBitrate = min(targetBitrate, Int(Double(currentBitrate) * 1.1))
            }
            applyBitrateLocked()
        }
        adaptTimer = timer
        timer.resume()
    }

    private static let logger = Logger(subsystem: "technology.ansung.DocodemoWorkHost", category: "streamer")

    private func report(_ status: StreamerStatus) {
        Self.logger.log("status: \(String(describing: status), privacy: .public)")
        DispatchQueue.main.async { self.onStatus?(status) }
    }

    static func captureSize(width: Int, height: Int, scale: Double, maxLongEdge: Int) -> (width: Int, height: Int) {
        let pixelWidth = Double(width) * scale
        let pixelHeight = Double(height) * scale
        let longEdge = max(pixelWidth, pixelHeight, 1)
        let factor = min(1, Double(min(maxLongEdge, 4096)) / longEdge)
        var w = Int((pixelWidth * factor).rounded())
        var h = Int((pixelHeight * factor).rounded())
        w = max(2, w - w % 2)
        h = max(2, h - h % 2)
        return (w, h)
    }
}
