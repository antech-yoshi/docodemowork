import CoreGraphics
import Foundation

/// 接続先の映像をビューに収めて表示し、ピンチで拡大・縮小したり、拡大中に表示範囲を動かしたりするときの位置の計算。
/// 座標はビューの座標系のまま扱う（原点が左下でも左上でもよい。向きをそろえて渡すこと）。
public struct ZoomViewport: Equatable, Sendable {
    public static let maximumScale: CGFloat = 5

    /// ビューの範囲
    public var bounds: CGRect
    /// 映像の大きさ（縦横比だけを使う）。nil のあいだは映像をビュー全体に置く
    public var contentSize: CGSize?
    /// 拡大率（1 = ビューに収まる大きさ）
    public private(set) var scale: CGFloat = 1
    /// ビューの中心に来ている映像上の点（映像の幅・高さに対する割合）
    public private(set) var focus = CGPoint(x: 0.5, y: 0.5)

    public init(bounds: CGRect = .zero, contentSize: CGSize? = nil) {
        self.bounds = bounds
        self.contentSize = contentSize
    }

    public var isZoomed: Bool { scale > 1.001 }

    /// ビューに収めたときの映像の範囲（縦横比を保って中央に置く）
    public var fittedRect: CGRect {
        guard let size = contentSize, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let ratio = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * ratio, height: size.height * ratio)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    /// 拡大・移動したあとの映像の範囲。ビューより大きい向きはビューを隙間なく覆い、小さい向きは中央に置く
    public var displayRect: CGRect {
        let fitted = fittedRect
        let size = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        let origin = CGPoint(x: bounds.midX - focus.x * size.width, y: bounds.midY - focus.y * size.height)
        return CGRect(
            x: Self.clamp(origin.x, length: size.width, within: bounds.minX, bounds.width),
            y: Self.clamp(origin.y, length: size.height, within: bounds.minY, bounds.height),
            width: size.width,
            height: size.height
        )
    }

    /// ビュー上の点が、映像のどこにあたるか（割合。映像の外は端に寄せる）
    public func normalized(_ point: CGPoint) -> CGPoint {
        let rect = displayRect
        guard rect.width > 0, rect.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(
            x: min(max((point.x - rect.minX) / rect.width, 0), 1),
            y: min(max((point.y - rect.minY) / rect.height, 0), 1)
        )
    }

    /// anchor（ポインターや指の位置）の下にある映像上の点を動かさずに、拡大率を変える
    public mutating func zoom(to newScale: CGFloat, anchor: CGPoint) {
        let old = displayRect
        guard old.width > 0, old.height > 0 else { return }
        let u = (anchor.x - old.minX) / old.width
        let v = (anchor.y - old.minY) / old.height
        scale = min(max(newScale, 1), Self.maximumScale)
        let fitted = fittedRect
        let size = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        place(origin: CGPoint(x: anchor.x - u * size.width, y: anchor.y - v * size.height), size: size)
    }

    /// 映像を (dx, dy) だけ動かす（ビューからはみ出している範囲だけ動く）
    public mutating func pan(dx: CGFloat, dy: CGFloat) {
        let rect = displayRect
        place(origin: CGPoint(x: rect.minX + dx, y: rect.minY + dy), size: rect.size)
    }

    /// ビューに収まる大きさに戻す
    public mutating func reset() {
        scale = 1
        focus = CGPoint(x: 0.5, y: 0.5)
    }

    /// 拡大中にポインターがビューの端の帯（margin）に入ったとき、表示を動かす速さ（ポイント/秒。映像を動かす向き）。
    /// 端に近いほど速い。その向きに隠れている部分がなければ 0。
    public func edgePanVelocity(at point: CGPoint, margin: CGFloat, maxSpeed: CGFloat) -> CGVector {
        guard isZoomed, margin > 0, bounds.contains(point) else { return .zero }
        let rect = displayRect
        func speed(depth: CGFloat) -> CGFloat { maxSpeed * min(max(depth / margin, 0), 1) }
        var velocity = CGVector.zero
        if point.x < bounds.minX + margin, rect.minX < bounds.minX - 0.5 {
            velocity.dx = speed(depth: bounds.minX + margin - point.x)
        } else if point.x > bounds.maxX - margin, rect.maxX > bounds.maxX + 0.5 {
            velocity.dx = -speed(depth: point.x - (bounds.maxX - margin))
        }
        if point.y < bounds.minY + margin, rect.minY < bounds.minY - 0.5 {
            velocity.dy = speed(depth: bounds.minY + margin - point.y)
        } else if point.y > bounds.maxY - margin, rect.maxY > bounds.maxY + 0.5 {
            velocity.dy = -speed(depth: point.y - (bounds.maxY - margin))
        }
        return velocity
    }

    private mutating func place(origin: CGPoint, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let x = Self.clamp(origin.x, length: size.width, within: bounds.minX, bounds.width)
        let y = Self.clamp(origin.y, length: size.height, within: bounds.minY, bounds.height)
        focus = CGPoint(x: (bounds.midX - x) / size.width, y: (bounds.midY - y) / size.height)
    }

    /// ビューより小さければ中央に、大きければビューを覆う範囲に収める
    private static func clamp(_ origin: CGFloat, length: CGFloat, within lower: CGFloat, _ span: CGFloat) -> CGFloat {
        if length <= span { return lower + (span - length) / 2 }
        return min(max(origin, lower + span - length), lower)
    }
}
