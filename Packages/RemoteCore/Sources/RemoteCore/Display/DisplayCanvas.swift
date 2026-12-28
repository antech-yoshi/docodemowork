import CoreGraphics
import Foundation

/// Mac 版の「並べる」表示で、接続先のディスプレイごとの映像を1つのウインドウの中に並べるときの置き方。
///
/// 位置と大きさは「キャンバス」の座標（接続先のディスプレイのポイント。左上が原点）で表す。
/// 映す側はキャンバス全体を縦横比を保ってウインドウに収め、ポインターの位置はキャンバスの上の位置から、
/// いちばん近いディスプレイの中の位置に直して送る。
public struct DisplayCanvas: Equatable, Sendable {
    /// 並べ方（利用者が選ぶ）
    public enum Arrangement: String, CaseIterable, Identifiable, Sendable {
        /// 左右と上下のうち、手元の画面で1枚ずつが大きく映る方
        case automatic
        /// 左右に並べる（接続先の配置の左から）
        case row
        /// 上下に並べる（接続先の配置の左のディスプレイを上に）
        case column
        /// 左右に並べて、1枚を大きく、ほかを小さく映す（並ぶ順は row と同じ）
        case focusRow
        /// 上下に並べて、1枚を大きく、ほかを小さく映す（並ぶ順は column と同じ）。
        /// 保存する値は、左右と上下に分ける前の「大小に並べる」と同じにして、選んでいた設定を引き継ぐ
        case focusColumn = "focus"

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .automatic: "自動（大きく映る向き）"
            case .row: "左右に並べる"
            case .column: "上下に並べる"
            case .focusRow: "大小に並べる（左右）"
            case .focusColumn: "大小に並べる（上下）"
            }
        }

        /// 決まっている置き方（自動は、映す範囲を見て決めるので nil）
        public var placement: Placement? {
            switch self {
            case .automatic: nil
            case .row: .row
            case .column: .column
            case .focusRow: .focusRow
            case .focusColumn: .focusColumn
            }
        }
    }

    /// 実際の置き方
    public enum Placement: String, Equatable, Sendable {
        case row
        case column
        /// 左右に並べて、1枚だけ大きい
        case focusRow
        /// 上下に並べて、1枚だけ大きい
        case focusColumn
    }

    public struct Display: Equatable, Sendable {
        public var id: UInt32
        /// ディスプレイの大きさ（ポイント）
        public var size: CGSize
        /// 接続先での配置（左上の位置）。並べる順に使う
        public var origin: CGPoint

        public init(id: UInt32, size: CGSize, origin: CGPoint) {
            self.id = id
            self.size = size
            self.origin = origin
        }
    }

    public struct Tile: Equatable, Sendable {
        public var id: UInt32
        /// キャンバスの中での範囲
        public var frame: CGRect
    }

    /// キャンバス全体の大きさ
    public var size: CGSize
    /// ディスプレイごとの範囲（左上のものから）
    public var tiles: [Tile]
    public var placement: Placement
    /// 大小に並べたときの、大きく映すディスプレイ
    public var focus: UInt32?

    /// ディスプレイとディスプレイのあいだ（キャンバスの座標で）
    public static let gap: CGFloat = 16
    /// 大小に並べたときの、小さいディスプレイの大きさ（大きいディスプレイと同じ大きさのディスプレイなら、幅・高さが半分）
    public static let smallScale: CGFloat = 0.5

    /// - Parameters:
    ///   - displays: 並べるディスプレイ
    ///   - arrangement: 並べ方
    ///   - focus: 大小に並べるときに大きく映すディスプレイ（nil や見つからないときは、いちばん左のディスプレイ）
    ///   - container: 映す範囲の大きさ。自動のときは左右と上下のうち、この範囲に収めたときに大きく映る方にする
    public static func layout(
        _ displays: [Display], arrangement: Arrangement, focus: UInt32? = nil, container: CGSize
    ) -> DisplayCanvas? {
        let ordered = displays
            .filter { $0.size.width > 0 && $0.size.height > 0 }
            .sorted { a, b in
                if a.origin.x != b.origin.x { return a.origin.x < b.origin.x }
                if a.origin.y != b.origin.y { return a.origin.y < b.origin.y }
                return a.id < b.id
            }
        guard !ordered.isEmpty else { return nil }
        switch arrangement {
        case .row:
            return row(ordered)
        case .column:
            return column(ordered)
        case .automatic:
            // ほとんど変わらなければ左右（接続先の配置と同じ向き）
            let sideBySide = row(ordered)
            let stacked = column(ordered)
            return stacked.scale(fitting: container) > sideBySide.scale(fitting: container) * 1.01 ? stacked : sideBySide
        case .focusRow, .focusColumn:
            // 1枚だけなら、大小の区別がない
            guard ordered.count > 1 else { return row(ordered) }
            let main = (ordered.first { $0.id == focus } ?? ordered[0]).id
            return arrangement == .focusRow ? row(ordered, focus: main) : column(ordered, focus: main)
        }
    }

    /// 左右に並べる（高さの違うディスプレイは上下の中央にそろえる）。
    /// focus があれば、そのディスプレイだけを大きく、ほかを小さくする（並ぶ順は変えない）
    private static func row(_ displays: [Display], focus: UInt32? = nil) -> DisplayCanvas {
        let sizes = displays.map { shownSize($0, focus: focus) }
        let height = sizes.map(\.height).max() ?? 0
        var x: CGFloat = 0
        let tiles = zip(displays, sizes).map { display, size -> Tile in
            defer { x += size.width + gap }
            return Tile(id: display.id, frame: CGRect(origin: CGPoint(x: x, y: (height - size.height) / 2), size: size))
        }
        return DisplayCanvas(
            size: CGSize(width: x - gap, height: height), tiles: tiles, placement: focus == nil ? .row : .focusRow, focus: focus
        )
    }

    /// 上下に並べる（幅の違うディスプレイは左右の中央にそろえる）。focus の扱いは row と同じ
    private static func column(_ displays: [Display], focus: UInt32? = nil) -> DisplayCanvas {
        let sizes = displays.map { shownSize($0, focus: focus) }
        let width = sizes.map(\.width).max() ?? 0
        var y: CGFloat = 0
        let tiles = zip(displays, sizes).map { display, size -> Tile in
            defer { y += size.height + gap }
            return Tile(id: display.id, frame: CGRect(origin: CGPoint(x: (width - size.width) / 2, y: y), size: size))
        }
        return DisplayCanvas(
            size: CGSize(width: width, height: y - gap), tiles: tiles, placement: focus == nil ? .column : .focusColumn, focus: focus
        )
    }

    /// キャンバスの中での大きさ（大小に並べるとき、大きく映すディスプレイのほかは smallScale 倍）
    private static func shownSize(_ display: Display, focus: UInt32?) -> CGSize {
        let scale = focus == nil || display.id == focus ? 1 : smallScale
        return CGSize(width: display.size.width * scale, height: display.size.height * scale)
    }

    /// container に縦横比を保って収めたときの縮尺（キャンバスの 1 が何ポイントになるか）
    public func scale(fitting container: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, container.width > 0, container.height > 0 else { return 0 }
        return min(container.width / size.width, container.height / size.height)
    }

    /// 点がどれかのディスプレイの上にあれば、そのディスプレイ
    public func tile(at point: CGPoint) -> Tile? {
        tiles.first { $0.frame.contains(point) }
    }

    /// キャンバスの上の点にいちばん近いディスプレイと、その中の位置（幅・高さに対する割合。左上が原点。外の点は端に寄せる）。
    /// ディスプレイのあいだや外にある点は、いちばん近いディスプレイの端にあるものとして扱う
    /// （ドラッグでディスプレイをまたぐあいだも、位置が途切れないように）。
    public func locate(_ point: CGPoint) -> (id: UInt32, position: CGPoint)? {
        var nearest: (tile: Tile, distance: CGFloat)?
        for tile in tiles where tile.frame.width > 0 && tile.frame.height > 0 {
            let dx = max(tile.frame.minX - point.x, 0, point.x - tile.frame.maxX)
            let dy = max(tile.frame.minY - point.y, 0, point.y - tile.frame.maxY)
            let distance = dx * dx + dy * dy
            if nearest.map({ distance < $0.distance }) ?? true { nearest = (tile, distance) }
        }
        guard let tile = nearest?.tile else { return nil }
        return (tile.id, CGPoint(
            x: min(max((point.x - tile.frame.minX) / tile.frame.width, 0), 1),
            y: min(max((point.y - tile.frame.minY) / tile.frame.height, 0), 1)
        ))
    }
}
