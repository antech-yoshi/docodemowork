import CoreMedia
import Foundation
import OSLog
import VideoToolbox

struct EncodedFrame {
    var data: Data
    var isKeyframe: Bool
    var parameterSets: [Data]
    var ptsMicros: UInt64
}

enum VideoEncoderError: Error {
    case createFailed(OSStatus)
}

/// H.264 の低遅延ハードウェアエンコード（Bフレームなし・リアルタイム）
final class VideoEncoder {
    private static let logger = Logger(subsystem: "technology.ansung.DocodemoWorkHost", category: "encoder")
    let width: Int
    let height: Int
    private(set) var bitrate: Int
    private var session: VTCompressionSession?

    init(width: Int, height: Int, fps: Int, bitrate: Int) throws {
        self.width = width
        self.height = height
        self.bitrate = bitrate

        // 低遅延レート制御が使えなければ通常モードで作り直す
        let specs: [[CFString: Any]?] = [
            [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue as Any],
            [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue as Any],
            nil,
        ]
        var lastStatus: OSStatus = noErr
        for spec in specs {
            var created: VTCompressionSession?
            lastStatus = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: Int32(width),
                height: Int32(height),
                codecType: kCMVideoCodecType_H264,
                encoderSpecification: spec as CFDictionary?,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &created
            )
            if lastStatus == noErr, let created {
                session = created
                break
            }
        }
        guard let session else { throw VideoEncoderError.createFailed(lastStatus) }

        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        if VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_ConstrainedHigh_AutoLevel) != noErr {
            set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        }
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 20 as CFNumber)
        set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue)
        applyBitrate()
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit {
        invalidate()
    }

    func invalidate() {
        guard let session else { return }
        VTCompressionSessionInvalidate(session)
        self.session = nil
    }

    func setBitrate(_ value: Int) {
        guard value != bitrate else { return }
        bitrate = value
        applyBitrate()
    }

    private func applyBitrate() {
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber)
        // 瞬間的な跳ね上がりを抑える（1 秒あたり平均の 1.5 倍まで）
        let limit = [Double(bitrate) / 8 * 1.5, 1.0] as CFArray
        set(kVTCompressionPropertyKey_DataRateLimits, limit)
    }

    @discardableResult
    private func set(_ key: CFString, _ value: CFTypeRef?) -> OSStatus {
        guard let session else { return -1 }
        return VTSessionSetProperty(session, key: key, value: value)
    }

    /// 完了ハンドラはエンコーダ内部のスレッドで呼ばれる。失敗・破棄時は nil。
    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime, forceKeyframe: Bool, completion: @escaping (EncodedFrame?) -> Void) {
        guard let session else { return completion(nil) }
        let properties: CFDictionary? = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: properties,
            infoFlagsOut: nil
        ) { status, flags, sampleBuffer in
            guard status == noErr, !flags.contains(.frameDropped), let sampleBuffer else {
                Self.logger.error("encode callback status=\(status) flags=\(flags.rawValue)")
                return completion(nil)
            }
            completion(Self.extract(sampleBuffer))
        }
        if status != noErr {
            Self.logger.error("VTCompressionSessionEncodeFrame status=\(status)")
            completion(nil)
        }
    }

    private static func extract(_ sampleBuffer: CMSampleBuffer) -> EncodedFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let copyStatus = data.withUnsafeMutableBytes { buffer in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: buffer.baseAddress!)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[String: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool ?? false
        let isKeyframe = !notSync

        var parameterSets: [Data] = []
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
            )
            for index in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                )
                if status == noErr, let pointer { parameterSets.append(Data(bytes: pointer, count: size)) }
            }
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let micros = pts.isValid ? UInt64(max(0, pts.seconds * 1_000_000)) : 0
        return EncodedFrame(data: data, isKeyframe: isKeyframe, parameterSets: parameterSets, ptsMicros: micros)
    }
}
