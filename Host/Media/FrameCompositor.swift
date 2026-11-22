import CoreGraphics
import CoreImage
import CoreVideo

/// 複数のディスプレイの画面を、DisplayMosaic の配置どおりに1枚へ貼り合わせる（「両方のディスプレイ」表示）。
/// 画面の取り込みの段階で各ディスプレイを決まった大きさにしてあるので、ここでは置くだけ（GPU で合成する）。
final class FrameCompositor {
    let width: Int
    let height: Int
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let background: CIImage
    private var pool: CVPixelBufferPool?

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        background = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
    }

    /// parts は各ディスプレイの最新の画面と、1枚の中での位置（ピクセル、左上が原点）
    func compose(_ parts: [(buffer: CVPixelBuffer, frame: CGRect)]) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess, let output else { return nil }
        var image = background
        for part in parts {
            let source = CIImage(cvPixelBuffer: part.buffer)
            guard source.extent.width > 0, source.extent.height > 0 else { continue }
            // Core Image は左下が原点なので、上下を反転した位置に置く
            let placed = source
                .transformed(by: CGAffineTransform(scaleX: part.frame.width / source.extent.width, y: part.frame.height / source.extent.height))
                .transformed(by: CGAffineTransform(translationX: part.frame.minX, y: CGFloat(height) - part.frame.maxY))
            image = placed.composited(over: image)
        }
        context.render(image, to: output, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return output
    }
}
