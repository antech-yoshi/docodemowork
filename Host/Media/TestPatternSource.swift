import CoreGraphics
import CoreText
import CoreVideo
import Foundation

/// 画面収録の許可がなくても映像経路（エンコード → 送信 → iPhone で表示）を確かめるためのテスト映像。
/// 開発用の起動引数 `-testPattern YES` のときだけ使う。
final class TestPatternSource {
    let width: Int
    let height: Int
    /// 横に並べる画面の数（「並べる」表示の再現では 2）
    let columns: Int
    /// 画面の右上に出す名前（「ディスプレイごとに別の映像」の再現で、どのディスプレイの映像かを見分ける）
    let label: String?
    private var pool: CVPixelBufferPool?
    private var frameIndex = 0
    /// 正規化座標のポインター位置（入力の確認用に描く）。この映像の上にポインターがいないときは nil
    var cursor: CGPoint? = CGPoint(x: 0.5, y: 0.5)
    /// 最近受け取った操作（新しい順）
    private(set) var events: [String] = []

    func addEvent(_ text: String) {
        events.insert(text, at: 0)
        if events.count > 6 { events.removeLast(events.count - 6) }
    }

    init(width: Int, height: Int, columns: Int = 1, label: String? = nil) {
        self.width = width
        self.height = height
        self.columns = max(1, columns)
        self.label = label
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
    }

    func nextFrame() -> CVPixelBuffer? {
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        frameIndex += 1
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return buffer }

        let w = CGFloat(width)
        let h = CGFloat(height)
        context.setFillColor(CGColor(red: 0.09, green: 0.14, blue: 0.22, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // 格子（拡大表示の確認用）
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
        context.setLineWidth(1)
        for x in stride(from: 0, to: w, by: 80) {
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x, y: h))
        }
        for y in stride(from: 0, to: h, by: 80) {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: w, y: y))
        }
        context.strokePath()

        // 並べた画面の境目と番号
        if columns > 1 {
            let columnWidth = w / CGFloat(columns)
            context.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.2, alpha: 0.9))
            for column in 1..<columns {
                context.fill(CGRect(x: columnWidth * CGFloat(column) - 2, y: 0, width: 4, height: h))
            }
            for column in 0..<columns {
                draw("ディスプレイ \(column + 1)", at: CGPoint(x: columnWidth * CGFloat(column) + columnWidth - 340, y: 40), size: 40, in: context)
            }
        }

        if let label {
            context.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.2, alpha: 0.9))
            context.fill(CGRect(x: 0, y: h - 8, width: w, height: 8))
            draw(label, at: CGPoint(x: w - 340, y: 40), size: 40, in: context)
        }

        // 動くバー（フレームが届いているかの確認用）
        let barX = CGFloat(frameIndex * 8 % max(width, 1))
        context.setFillColor(CGColor(red: 0.15, green: 0.39, blue: 0.92, alpha: 1))
        context.fill(CGRect(x: barX, y: h * 0.1, width: 40, height: h * 0.05))

        // ポインター位置（CG の座標は下が原点）
        if let cursor {
            let px = cursor.x * w
            let py = (1 - cursor.y) * h
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.move(to: CGPoint(x: px, y: py))
            context.addLine(to: CGPoint(x: px, y: py - 28))
            context.addLine(to: CGPoint(x: px + 20, y: py - 20))
            context.closePath()
            context.fillPath()
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        draw("DocodemoWork テスト映像", at: CGPoint(x: 60, y: h - 120), size: 56, in: context)
        draw("\(formatter.string(from: Date()))  frame \(frameIndex)", at: CGPoint(x: 60, y: h - 200), size: 40, in: context)
        draw(cursor.map { "pointer \(String(format: "%.3f, %.3f", $0.x, $0.y))" } ?? "pointer —（ほかのディスプレイ）", at: CGPoint(x: 60, y: h - 260), size: 32, in: context)
        for (index, event) in events.enumerated() {
            draw(event, at: CGPoint(x: 60, y: h - 340 - CGFloat(index) * 52), size: 36, in: context)
        }
        return buffer
    }

    private func draw(_ text: String, at point: CGPoint, size: CGFloat, in context: CGContext) {
        let font = CTFontCreateWithName("HiraginoSans-W6" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 0.92),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = point
        CTLineDraw(line, context)
    }
}
