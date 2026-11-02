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
final class ScreenStreamer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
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
    private var stream: SCStream?
    private var testPattern: TestPatternSource?
    private var testTimer: DispatchSourceTimer?
    private var encoder: VideoEncoder?
    private var settings = StreamSettings(preset: .standard, audioEnabled: false)
    private var displayID: CGDirectDisplayID = CGMainDisplayID() {
        didSet { publishDisplayID(displayID) }
    }
    private var latest: CVPixelBuffer?
    private var dirty = false
    private var forceKeyframe = true
    private var nextFrameNumber: UInt32 = 1
    private var lastSent: UInt32 = 0
    private var lastAcked: UInt32 = 0
    private var inEncoder = 0
    private var sendTimes: [UInt32: CFTimeInterval] = [:]
    private var lastParameterSets: [Data] = []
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

    /// 表示中のディスプレイ（どのスレッドからでも読める）
    var activeDisplayID: CGDirectDisplayID {
        sinkLock.lock()
        defer { sinkLock.unlock() }
        return publishedDisplayID
    }

    private func publishDisplayID(_ id: CGDirectDisplayID) {
        sinkLock.lock()
        publishedDisplayID = id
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
                encoder?.setBitrate(currentBitrate)
                let audioBitrate = newSettings.effectiveAudioBitrateKbps * 1000
                audioQueue.async { self.audioEncoder?.setBitrate(audioBitrate) }
            }
        }
    }

    func select(displayID: CGDirectDisplayID) {
        queue.async { [self] in
            guard displayID != self.displayID else { return }
            self.displayID = displayID
            if wantsRunning { restartLocked() }
        }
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
            resetFlowLocked()
            pumpLocked()
        }
    }

    func requestKeyframe() {
        queue.async { [self] in
            forceKeyframe = true
            lastParameterSets = []
            // 静止画面でも最後の 1 枚をキーフレームとして送り直す
            if latest != nil { dirty = true }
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

    /// テスト映像のポインター表示を更新する
    func setTestCursor(_ point: CGPoint) {
        queue.async { [self] in testPattern?.cursor = point }
    }

    func addTestEvent(_ text: String) {
        queue.async { [self] in testPattern?.addEvent(text) }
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
        Task { await self.startCapture(generation: currentGeneration, settings: settings, displayID: displayID) }
    }

    private func teardownLocked() {
        if let stream {
            stream.stopCapture { _ in }
        }
        stream = nil
        testTimer?.cancel()
        testTimer = nil
        testPattern = nil
        adaptTimer?.cancel()
        adaptTimer = nil
        encoder?.invalidate()
        encoder = nil
        latest = nil
        dirty = false
        audioQueue.async { self.audioEncoder = nil }
    }

    private func resetFlowLocked() {
        lastAcked = lastSent
        inEncoder = 0
        sendTimes.removeAll()
        forceKeyframe = true
        lastParameterSets = []
        latencyEMA = 0
        if latest != nil { dirty = true }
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
                self.stream = stream
                self.displayID = display.displayID
                makeEncoderLocked(width: size.width, height: size.height)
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

    private func scheduleRetry(generation retryGeneration: Int) {
        queue.asyncAfter(deadline: .now() + 3) { [self] in
            guard wantsRunning, retryGeneration == generation, stream == nil, !HostSettings.testPattern else { return }
            restartLocked()
        }
    }

    private func startTestPatternLocked() {
        let size = Self.captureSize(width: testPatternSize.width, height: testPatternSize.height, scale: 1, maxLongEdge: settings.effectiveMaxLongEdge)
        let pattern = TestPatternSource(width: size.width, height: size.height)
        testPattern = pattern
        makeEncoderLocked(width: size.width, height: size.height)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / Double(settings.effectiveFPS)
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler { [weak self] in
            guard let self, let frame = testPattern?.nextFrame() else { return }
            latest = frame
            dirty = true
            pumpLocked()
        }
        testTimer = timer
        timer.resume()
        report(.running(displayID: displayID, width: size.width, height: size.height))
    }

    private func makeEncoderLocked(width: Int, height: Int) {
        do {
            encoder = try VideoEncoder(width: width, height: height, fps: settings.effectiveFPS, bitrate: currentBitrate)
            forceKeyframe = true
            lastParameterSets = []
        } catch {
            report(.failed(message: "映像エンコーダを作成できませんでした（\(error)）", permissionDenied: false, noDisplay: false))
        }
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
            latest = pixelBuffer
            dirty = true
            pumpLocked()
        case .audio:
            audioEncoder?.encode(sampleBuffer)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [self] in
            guard stream === self.stream else { return }
            self.stream = nil
            report(.failed(message: HostWarning.screenCaptureFailed.message + "（\(error.localizedDescription)）", permissionDenied: false, noDisplay: false))
            scheduleRetry(generation: generation)
        }
    }

    // MARK: - エンコードと送信

    private func pumpLocked() {
        guard let encoder, dirty, let pixelBuffer = latest, sink != nil else { return }
        let unacked = Int(lastSent &- lastAcked)
        guard unacked + inEncoder < maxFramesInFlight else {
            recoverIfStalledLocked()
            return
        }
        dirty = false
        inEncoder += 1
        let keyframe = forceKeyframe
        forceKeyframe = false
        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        encoder.encode(pixelBuffer, pts: pts, forceKeyframe: keyframe) { [weak self, weak encoder] frame in
            guard let streamer = self else { return }
            streamer.queue.async {
                streamer.inEncoder = max(0, streamer.inEncoder - 1)
                if let frame, let encoder, encoder === streamer.encoder {
                    streamer.sendLocked(frame, encoder: encoder)
                } else {
                    if frame == nil { Self.logger.error("encode failed (keyframe: \(keyframe))") }
                    if keyframe { streamer.forceKeyframe = true }
                }
                streamer.pumpLocked()
            }
        }
    }

    private func sendLocked(_ frame: EncodedFrame, encoder: VideoEncoder) {
        guard let sink else { return }
        if frame.isKeyframe, !frame.parameterSets.isEmpty, frame.parameterSets != lastParameterSets {
            lastParameterSets = frame.parameterSets
            sink.send(.control(.videoConfig(VideoConfig(
                displayID: displayID, width: encoder.width, height: encoder.height, parameterSets: frame.parameterSets
            ))))
        }
        let number = nextFrameNumber
        nextFrameNumber &+= 1
        lastSent = number
        sendTimes[number] = CACurrentMediaTime()
        sink.send(.videoFrame(VideoFrame(frameNumber: number, ptsMicros: frame.ptsMicros, isKeyframe: frame.isKeyframe, data: frame.data)))
    }

    /// 受信確認が長く返ってこない場合は相手が止まっていると見なし、キーフレームから送り直す
    private func recoverIfStalledLocked() {
        guard let oldest = sendTimes.values.min(), CACurrentMediaTime() - oldest > 3 else { return }
        resetFlowLocked()
        currentBitrate = max(minimumBitrate, currentBitrate / 2)
        encoder?.setBitrate(currentBitrate)
    }

    /// 遅延が増えたら画質（ビットレート）を下げ、落ち着いたら目標まで戻す
    private func startAdaptTimerLocked() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self, let encoder else { return }
            if latencyEMA > 0.3 {
                currentBitrate = max(minimumBitrate, Int(Double(currentBitrate) * 0.75))
            } else if latencyEMA > 0, latencyEMA < 0.12, currentBitrate < targetBitrate {
                currentBitrate = min(targetBitrate, Int(Double(currentBitrate) * 1.1))
            }
            encoder.setBitrate(currentBitrate)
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
