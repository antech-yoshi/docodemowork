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
        /// 1枚を大きく、ほかを小さく並べる
        case focus

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .automatic: "自動（大きく映る向き）"
            case .row: "左右に並べる"
            case .column: "上下に並べる"
            case .focus: "大小に並べる"
            }
        }
    }

    /// 実際の置き方
    public enum Placement: String, Equatable, Sendable {
        case row
        case column
        /// 大きいディスプレイの下に、小さいディスプレイを横に並べる
        case focusBelow
        /// 大きいディスプレイの右に、小さいディスプレイを縦に並べる
        case focusRight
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
    ///   - container: 映す範囲の大きさ。自動のときは左右と上下のうち、大小のときは小さいディスプレイを下と右のどちらに置くかを、
    ///     この範囲に収めたときに大きく映る方で決める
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
        case .focus:
            let main = ordered.first { $0.id == focus } ?? ordered[0]
            let others = ordered.filter { $0.id != main.id }
            guard !others.isEmpty else { return row(ordered) }
            let below = focused(main, others, below: true)
            let right = focused(main, others, below: false)
            // 大きく映すディスプレイは、どちらの置き方でもキャンバスの中で同じ大きさなので、キャンバスの縮み方で比べればよい
            return right.scale(fitting: container) > below.scale(fitting: container) * 1.01 ? right : below
        }
    }

    /// 左右に並べる（高さの違うディスプレイは上下の中央にそろえる）
    private static func row(_ displays: [Display]) -> DisplayCanvas {
        let height = displays.map(\.size.height).max() ?? 0
        var x: CGFloat = 0
        let tiles = displays.map { display -> Tile in
            defer { x += display.size.width + gap }
            return Tile(id: display.id, frame: CGRect(
                x: x, y: (height - display.size.height) / 2, width: display.size.width, height: display.size.height
            ))
        }
        return DisplayCanvas(size: CGSize(width: x - gap, height: height), tiles: tiles, placement: .row, focus: nil)
    }

    /// 上下に並べる（幅の違うディスプレイは左右の中央にそろえる）
    private static func column(_ displays: [Display]) -> DisplayCanvas {
        let width = displays.map(\.size.width).max() ?? 0
        var y: CGFloat = 0
        let tiles = displays.map { display -> Tile in
            defer { y += display.size.height + gap }
            return Tile(id: display.id, frame: CGRect(
                x: (width - display.size.width) / 2, y: y, width: display.size.width, height: display.size.height
            ))
        }
        return DisplayCanvas(size: CGSize(width: width, height: y - gap), tiles: tiles, placement: .column, focus: nil)
    }

    /// 1枚（main）を大きく、残りを小さくして、下（below）か右に並べる
    private static func focused(_ main: Display, _ others: [Display], below: Bool) -> DisplayCanvas {
        let small = others.map { CGSize(width: $0.size.width * smallScale, height: $0.size.height * smallScale) }
        var tiles: [Tile] = []
        let size: CGSize
        if below {
            let stripWidth = small.reduce(0) { $0 + $1.width } + gap * CGFloat(small.count - 1)
            let stripHeight = small.map(\.height).max() ?? 0
            let width = max(main.size.width, stripWidth)
            tiles.append(Tile(id: main.id, frame: CGRect(
                x: (width - main.size.width) / 2, y: 0, width: main.size.width, height: main.size.height
            )))
            let top = main.size.height + gap
            var x = (width - stripWidth) / 2
            for (display, smallSize) in zip(others, small) {
                tiles.append(Tile(id: display.id, frame: CGRect(
                    x: x, y: top + (stripHeight - smallSize.height) / 2, width: smallSize.width, height: smallSize.height
                )))
                x += smallSize.width + gap
            }
            size = CGSize(width: width, height: top + stripHeight)
        } else {
            let stripHeight = small.reduce(0) { $0 + $1.height } + gap * CGFloat(small.count - 1)
            let stripWidth = small.map(\.width).max() ?? 0
            let height = max(main.size.height, stripHeight)
            tiles.append(Tile(id: main.id, frame: CGRect(
                x: 0, y: (height - main.size.height) / 2, width: main.size.width, height: main.size.height
            )))
            let left = main.size.width + gap
            var y = (height - stripHeight) / 2
            for (display, smallSize) in zip(others, small) {
                tiles.append(Tile(id: display.id, frame: CGRect(
                    x: left + (stripWidth - smallSize.width) / 2, y: y, width: smallSize.width, height: smallSize.height
                )))
                y += smallSize.height + gap
            }
            size = CGSize(width: left + stripWidth, height: height)
        }
        return DisplayCanvas(size: size, tiles: tiles, placement: below ? .focusBelow : .focusRight, focus: main.id)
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
