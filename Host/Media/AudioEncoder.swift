import AVFoundation
import CoreMedia
import Foundation
import QuartzCore
import RemoteCore

/// ScreenCaptureKit から届く Mac のシステム音声を AAC に圧縮して送る
final class AudioEncoder {
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outputFormat: AVAudioFormat
    private var pending: [AVAudioPCMBuffer] = []
    private var sequence: UInt32 = 0
    private var bitrate: Int
    private var sentConfig = false

    var onConfig: ((AudioConfig) -> Void)?
    var onPacket: ((AudioPacket) -> Void)?

    init(bitrate: Int) {
        self.bitrate = bitrate
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        outputFormat = AVAudioFormat(streamDescription: &description)!
    }

    func setBitrate(_ value: Int) {
        bitrate = value
        converter?.bitRate = value
    }

    func encode(_ sampleBuffer: CMSampleBuffer) {
        guard let pcm = Self.pcmBuffer(from: sampleBuffer) else { return }
        if converter == nil || inputFormat != pcm.format {
            inputFormat = pcm.format
            converter = AVAudioConverter(from: pcm.format, to: outputFormat)
            converter?.bitRate = bitrate
            sentConfig = false
            pending.removeAll()
        }
        guard let converter else { return }
        pending.append(pcm)

        while true {
            let output = AVAudioCompressedBuffer(format: outputFormat, packetCapacity: 8, maximumPacketSize: max(converter.maximumOutputPacketSize, 1536))
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { [weak self] _, inputStatus in
                guard let self, !pending.isEmpty else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                inputStatus.pointee = .haveData
                return pending.removeFirst()
            }
            if output.packetCount > 0 { emit(output, converter: converter) }
            if status != .haveData || output.packetCount == 0 { break }
        }
    }

    private func emit(_ buffer: AVAudioCompressedBuffer, converter: AVAudioConverter) {
        if !sentConfig {
            sentConfig = true
            onConfig?(AudioConfig(sampleRate: 48_000, channels: 2, framesPerPacket: 1024, magicCookie: converter.magicCookie))
        }
        guard let descriptions = buffer.packetDescriptions else { return }
        let base = buffer.data
        let now = UInt64(CACurrentMediaTime() * 1_000_000)
        for index in 0..<Int(buffer.packetCount) {
            let description = descriptions[index]
            let data = Data(bytes: base.advanced(by: Int(description.mStartOffset)), count: Int(description.mDataByteSize))
            sequence &+= 1
            onPacket?(AudioPacket(sequence: sequence, ptsMicros: now, data: data))
        }
    }

    private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)
        else { return nil }
        var description = asbd.pointee
        guard let format = AVAudioFormat(streamDescription: &description) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }
}
