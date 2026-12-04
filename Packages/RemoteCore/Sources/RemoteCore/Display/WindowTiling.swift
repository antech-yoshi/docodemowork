import CoreGraphics
import Foundation

/// 接続先のディスプレイごとに開いたウインドウを、手元の画面に置くときの位置と大きさ。
///
/// どのウインドウも、1枚だけで開いたときと（ほぼ）同じ大きさにする。画面が広くて横に並べても十分大きいときは
/// 重ねずに並べ、そうでなければ重ねて置く。重ねるときは、後ろになったウインドウも端が見えていて、
/// 押せば前に出せるようにする（そのぶんだけ幅を少し詰める）。
public enum WindowTiling {
    /// - Parameters:
    ///   - aspects: それぞれの映像の縦横比（幅÷高さ）。左に置きたいものから順に
    ///   - visible: 画面のうちウインドウを置ける範囲（メニューバーと Dock を除く）
    ///   - chrome: ウインドウの枠（タイトルバーとツールバー）の分
    ///   - margin: 画面の端との間隔
    ///   - gap: 重ねずに並べるときのウインドウどうしの間隔
    ///   - peek: 重ねるとき、後ろのウインドウを最低これだけ見せる
    ///   - sideBySideMinimumWidth: 重ねずに並べるのは、映像の幅がこれ以上取れるときだけ
    /// - Returns: aspects と同じ順のウインドウの範囲（visible と同じ座標系）
    public static func frames(
        aspects: [CGFloat],
        visible: CGRect,
        chrome: CGSize,
        margin: CGFloat = 12,
        gap: CGFloat = 12,
        peek: CGFloat = 140,
        sideBySideMinimumWidth: CGFloat = 1200
    ) -> [CGRect] {
        let count = aspects.count
        guard count > 0, visible.width > 0, visible.height > 0 else { return [] }
        let area = visible.insetBy(dx: min(margin, visible.width / 4), dy: min(margin, visible.height / 4))
        let heightLimit = max(area.height - chrome.height, 1)

        /// 縦横比を保って、幅 maxWidth・高さ heightLimit に収まる映像の大きさ
        func content(_ aspect: CGFloat, maxWidth: CGFloat) -> CGSize {
            let aspect = aspect > 0 ? aspect : 16.0 / 9
            let width = max(min(maxWidth, heightLimit * aspect), 1)
            return CGSize(width: width, height: width / aspect)
        }
        func frameSize(_ content: CGSize) -> CGSize {
            CGSize(width: content.width + chrome.width, height: content.height + chrome.height)
        }
        /// 左から重ねずに置く（全体を左右の中央に）
        func row(_ sizes: [CGSize]) -> [CGRect] {
            let total = sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(count - 1)
            var x = area.midX - total / 2
            return sizes.map { size in
                defer { x += size.width + gap }
                return CGRect(x: x, y: visible.midY - size.height / 2, width: size.width, height: size.height).rounded
            }
        }

        // 1枚だけで開いたときの大きさ
        let full = aspects.map { frameSize(content($0, maxWidth: area.width - chrome.width)) }
        if count == 1 { return row(full) }

        // その大きさのまま横に並ぶなら、そのまま並べる
        if full.reduce(0, { $0 + $1.width }) + gap * CGFloat(count - 1) <= area.width {
            return row(full)
        }
        // 画面が広ければ、同じ幅ずつに分けて並べる
        let slot = (area.width - gap * CGFloat(count - 1)) / CGFloat(count) - chrome.width
        if slot >= sideBySideMinimumWidth {
            return row(aspects.map { frameSize(content($0, maxWidth: slot)) })
        }
        // 重ねて置く：いちばん左は画面の左端、いちばん右は右端に寄せ、あいだは等間隔にずらす
        let widthLimit = max(area.width - peek * CGFloat(count - 1) - chrome.width, min(area.width - chrome.width, 320))
        return aspects.enumerated().map { index, aspect in
            let size = frameSize(content(aspect, maxWidth: widthLimit))
            let x = area.minX + (area.width - size.width) * CGFloat(index) / CGFloat(count - 1)
            return CGRect(x: x, y: visible.midY - size.height / 2, width: size.width, height: size.height).rounded
        }
    }
}

private extension CGRect {
    /// ウインドウの範囲に使えるよう、端数を落とす
    var rounded: CGRect {
        CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: size.width.rounded(), height: size.height.rounded())
    }
}
