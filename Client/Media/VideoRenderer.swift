import AVFoundation
import CoreMedia
import Foundation
import QuartzCore
import RemoteCore

/// 受信した H.264 を AVSampleBufferDisplayLayer に流して表示する（届いたらすぐ表示）。
/// 設定（SPS/PPS）とフレームは受信順のまま専用キューで処理する。
final class VideoRenderer: @unchecked Sendable {
    let displayLayer = AVSampleBufferDisplayLayer()

    private let queue = DispatchQueue(label: "client.video", qos: .userInteractive)
    private var format: CMVideoFormatDescription?
    private var waitingForKeyframe = true
    private var lastKeyframeRequest: CFTimeInterval = 0

    /// キーフレームが必要になったとき（どのスレッドから呼ばれてもよい処理を渡す）
    var onNeedKeyframe: (() -> Void)?
    /// 映像のサイズが変わったとき（メインスレッドで呼ばれる）
    var onSizeChange: ((CGSize) -> Void)?
    /// 1 フレーム表示に回したとき（統計用、video キュー上）
    var onFrameDisplayed: (() -> Void)?

    init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
    }

    func configure(_ config: VideoConfig) {
        queue.async { [self] in
            guard let newFormat = Self.makeFormat(config.parameterSets) else { return requestKeyframe() }
            let changed = format.map { !CMFormatDescriptionEqual($0, otherFormatDescription: newFormat) } ?? true
            format = newFormat
            if changed {
                displayLayer.sampleBufferRenderer.flush()
                waitingForKeyframe = true
                let size = CGSize(width: config.width, height: config.height)
                DispatchQueue.main.async { self.onSizeChange?(size) }
            }
        }
    }

    func enqueue(_ frame: VideoFrame) {
        queue.async { [self] in
            guard let format else { return requestKeyframe() }
            let renderer = displayLayer.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
                waitingForKeyframe = true
            }
            if waitingForKeyframe {
                guard frame.isKeyframe else { return requestKeyframe() }
                waitingForKeyframe = false
            }
            guard let sample = Self.makeSampleBuffer(frame.data, format: format) else { return }
            renderer.enqueue(sample)
            onFrameDisplayed?()
        }
    }

    /// アプリ復帰時など、デコーダーの状態が失われたとき。
    /// requestsKeyframe が false のときは頼まずに、次のキーフレームが届くのを待つ（新しい映像が始まると分かっているとき）。
    func reset(requestsKeyframe: Bool = true) {
        queue.async { [self] in
            displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
            waitingForKeyframe = true
            if requestsKeyframe { requestKeyframe(force: true) }
        }
    }

    /// 映さなくなった映像の最後の画面を消し、次の設定が届くまで何も映さない
    /// （次に映すとき、古い画面が一瞬出ないように。大きさも次の設定で知らせ直す）
    func clear() {
        queue.async { [self] in
            displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            format = nil
            waitingForKeyframe = true
            // 切り替えの途中で届く残りのフレームのために、キーフレームを頼み直さない
            lastKeyframeRequest = CACurrentMediaTime() + 2
        }
    }

    private func requestKeyframe(force: Bool = false) {
        let now = CACurrentMediaTime()
        guard force || now - lastKeyframeRequest > 0.5 else { return }
        lastKeyframeRequest = now
        onNeedKeyframe?()
    }

    // MARK: - CoreMedia

    private static func makeFormat(_ parameterSets: [Data]) -> CMVideoFormatDescription? {
        guard parameterSets.count >= 2 else { return nil }
        let pointers = parameterSets.map { data -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
            data.copyBytes(to: pointer, count: data.count)
            return pointer
        }
        defer { pointers.forEach { $0.deallocate() } }
        let constPointers = pointers.map { UnsafePointer($0) }
        let sizes = parameterSets.map(\.count)
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: constPointers.count,
            parameterSetPointers: constPointers,
            parameterSetSizes: sizes,
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &format
        )
        return status == noErr ? format : nil
    }

    private static func makeSampleBuffer(_ data: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        let length = data.count
        guard length > 0 else { return nil }
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard status == kCMBlockBufferNoErr, let block else { return nil }
        status = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard status == kCMBlockBufferNoErr else { return nil }

        var sample: CMSampleBuffer?
        var sampleSize = length
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample
        )
        guard status == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}
