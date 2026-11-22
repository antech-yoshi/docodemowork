import Foundation

/// Mac のトラックパッドでの4本指スワイプの判定（Mac 版で、手元の指の動きから接続先のシステム操作を選ぶ）。
/// 位置はトラックパッド上の正規化座標（0...1、左下が原点）。1回のスワイプにつき向きを一度だけ返す。
public struct FourFingerSwipeRecognizer: Sendable {
    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// 指の重心がトラックパッドの幅・高さに対してこれだけ動いたらスワイプとみなす
    public var threshold: Double
    private var start: Point?
    private var fired = false

    public init(threshold: Double = 0.08) {
        self.threshold = threshold
    }

    /// いまトラックパッドに触れている指の位置を渡す（指が動くたび・離れるたび）。スワイプが決まった瞬間にその向きを返す。
    public mutating func update(_ touches: [Point]) -> SwipeDirection? {
        if touches.isEmpty {
            reset()
            return nil
        }
        // 4本以外になったら測り直す（指を足し引きしたときの重心のずれをスワイプと見誤らない）。
        // 決まったあとは、指を全部離すまで次を出さない。
        guard touches.count == 4 else {
            start = nil
            return nil
        }
        let center = Point(
            x: touches.map(\.x).reduce(0, +) / Double(touches.count),
            y: touches.map(\.y).reduce(0, +) / Double(touches.count)
        )
        guard let start else {
            self.start = center
            return nil
        }
        guard !fired else { return nil }
        let dx = center.x - start.x
        let dy = center.y - start.y
        guard max(abs(dx), abs(dy)) >= threshold else { return nil }
        fired = true
        if abs(dx) > abs(dy) { return dx > 0 ? .right : .left }
        return dy > 0 ? .up : .down
    }

    public mutating func reset() {
        start = nil
        fired = false
    }
}
