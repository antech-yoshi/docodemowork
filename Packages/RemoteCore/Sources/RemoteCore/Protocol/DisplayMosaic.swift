import CoreGraphics
import Foundation

/// 複数のディスプレイを、Mac の配置どおりに1枚の映像へ並べるときの大きさと位置（「両方のディスプレイ」表示）。
/// ポインターの位置は、映像全体に対する割合で bounds（すべてのディスプレイを囲む範囲）に当てはめる。
public struct DisplayMosaic: Equatable, Sendable {
    public struct Tile: Equatable, Sendable {
        public var displayID: UInt32
        /// 1枚の映像の中での位置と大きさ（ピクセル、左上が原点）
        public var frame: CGRect
    }

    /// すべてのディスプレイを囲む範囲（Mac のグローバル座標のポイント、左上が原点）
    public var bounds: CGRect
    /// 映像の大きさ（ピクセル）
    public var width: Int
    public var height: Int
    public var tiles: [Tile]

    /// displays はディスプレイの ID とグローバル座標での範囲。映像の長辺が maxLongEdge を超えないように縮める（拡大はしない）。
    public static func layout(_ displays: [(id: UInt32, bounds: CGRect)], maxLongEdge: Int) -> DisplayMosaic? {
        let usable = displays.filter { !$0.bounds.isEmpty }
        guard !usable.isEmpty else { return nil }
        let union = usable.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
        let scale = min(1, Double(max(maxLongEdge, 2)) / Double(max(union.width, union.height)))
        let width = even(union.width * scale)
        let height = even(union.height * scale)
        let tiles = usable.map { display -> Tile in
            let x = ((display.bounds.minX - union.minX) * scale).rounded()
            let y = ((display.bounds.minY - union.minY) * scale).rounded()
            let w = min(Double(even(display.bounds.width * scale)), Double(width) - x)
            let h = min(Double(even(display.bounds.height * scale)), Double(height) - y)
            return Tile(displayID: display.id, frame: CGRect(x: x, y: y, width: w, height: h))
        }
        return DisplayMosaic(bounds: union, width: width, height: height, tiles: tiles)
    }

    /// エンコーダーに渡せるよう、偶数のピクセル数にする
    private static func even(_ value: Double) -> Int {
        max(2, Int(value.rounded()) & ~1)
    }
}
