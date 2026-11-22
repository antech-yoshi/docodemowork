import AVFoundation
import Foundation
import RemoteCore

/// Mac から届く AAC を復号して再生する。遅延をためないよう、再生待ちが一定量を超えたら古い分を捨てる。
final class AudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "client.audio", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outputFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private var enabled = false
    private var queuedFrames: AVAudioFramePosition = 0

    /// 再生待ちの上限（これを超えたら捨てて追いつく）
    private let maxLatency = 0.25
    /// 再生を始めるまでにためる量
    private let startLatency = 0.06

    func setEnabled(_ on: Bool) {
        queue.async { [self] in
            guard on != enabled else { return }
            enabled = on
            if on { startEngine() } else { stopEngine() }
        }
    }

    func configure(_ config: AudioConfig) {
        queue.async { [self] in
            var description = AudioStreamBasicDescription(
                mSampleRate: config.sampleRate,
                mFormatID: kAudioFormatMPEG4AAC,
                mFormatFlags: 0,
                mBytesPerPacket: 0,
                mFramesPerPacket: UInt32(config.framesPerPacket),
                mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(config.channels),
                mBitsPerChannel: 0,
                mReserved: 0
            )
            guard let format = AVAudioFormat(streamDescription: &description),
                  let newConverter = AVAudioConverter(from: format, to: outputFormat)
            else { return }
            if let cookie = config.magicCookie { newConverter.magicCookie = cookie }
            inputFormat = format
            converter = newConverter
        }
    }

    func enqueue(_ packet: AudioPacket) {
        queue.async { [self] in
            guard enabled, let converter, let inputFormat, let player, let engine else { return }
            if !engine.isRunning { try? engine.start() }
            if Double(queuedFrames) / outputFormat.sampleRate > maxLatency { return }

            let compressed = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: 1, maximumPacketSize: packet.data.count)
            packet.data.withUnsafeBytes { raw in
                compressed.data.copyMemory(from: raw.baseAddress!, byteCount: packet.data.count)
            }
            compressed.byteLength = UInt32(packet.data.count)
            compressed.packetCount = 1
            compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(
                mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.data.count)
            )

            guard let pcm = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 4096) else { return }
            var provided = false
            var error: NSError?
            converter.convert(to: pcm, error: &error) { _, status in
                if provided {
                    status.pointee = .noDataNow
                    return nil
                }
                provided = true
                status.pointee = .haveData
                return compressed
            }
            guard pcm.frameLength > 0 else { return }

            let frames = AVAudioFramePosition(pcm.frameLength)
            queuedFrames += frames
            player.scheduleBuffer(pcm) { [weak self] in
                self?.queue.async {
                    guard let player = self else { return }
                    player.queuedFrames = max(0, player.queuedFrames - frames)
                }
            }
            if !player.isPlaying, Double(queuedFrames) / outputFormat.sampleRate >= startLatency {
                player.play()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            enabled = false
            stopEngine()
        }
    }

    private func startEngine() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        #endif
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        engine.prepare()
        try? engine.start()
        self.engine = engine
        self.player = player
        queuedFrames = 0
    }

    private func stopEngine() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        queuedFrames = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
