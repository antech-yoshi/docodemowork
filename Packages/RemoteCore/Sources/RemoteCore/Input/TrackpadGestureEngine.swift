import Foundation

public struct TouchPoint: Equatable, Sendable {
    public var id: Int
    public var x: Double
    public var y: Double

    public init(id: Int, x: Double, y: Double) {
        self.id = id
        self.x = x
        self.y = y
    }
}

public enum SwipeDirection: String, Codable, Sendable {
    case left
    case right
    case up
    case down
}

public enum HapticKind: Sendable {
    case click
    case dragStart
    case swipe
}

public enum PinchPhase: Sendable {
    case began
    case changed
    case ended
}

public enum TrackpadAction: Equatable, Sendable {
    /// Mac のポイント単位の相対移動（速度・加速度を適用済み）
    case move(dx: Double, dy: Double)
    case buttonDown(MouseButton)
    case buttonUp(MouseButton)
    case click(MouseButton)
    /// 内容を動かす向き（dy > 0 で内容が下へ＝上方向へスクロール）
    case scroll(dx: Double, dy: Double, phase: ScrollPhase)
    /// 指を離したときのスクロール速度（Mac 側で慣性スクロールにする）
    case fling(vx: Double, vy: Double)
    case swipe(fingers: Int, direction: SwipeDirection)
    /// 2本指のピンチ。scale は始めたときの指の間隔に対する比率、center は指の中点（iPhone 側の表示の拡大縮小に使う）
    case pinch(scale: Double, centerX: Double, centerY: Double, phase: PinchPhase)
    case haptic(HapticKind)
}

public struct TrackpadConfiguration: Equatable, Sendable {
    /// ポインター速度の倍率（設定画面の値）
    public var pointerSpeed: Double = 1.0
    public var acceleration: Bool = true
    public var scrollSpeed: Double = 1.0
    /// true: 指の動きに内容が付いてくる（macOS 標準の「ナチュラル」）
    public var naturalScrolling: Bool = true
    public var tapToClick: Bool = true
    public var tapMaxDuration: TimeInterval = 0.25
    public var tapMaxMovement: Double = 10
    /// 1本指の長押しでボタンを押したままにする（そのまま動かすとドラッグ）
    public var longPressDrag: Bool = true
    public var longPressDuration: TimeInterval = 0.5
    public var threeFingerDrag: Bool = true
    /// スワイプ（操作スペースの切り替えなど）に使う指の本数の下限。
    /// 3 にすると3本指の移動もスワイプになり、3本指のドラッグは使えない（macOS の初期設定と同じ分け方）。
    /// iPad は4本指・5本指の操作を iPad 自身のジェスチャーに使うので、3 を使う。
    public var swipeFingers: Int = 4
    /// 3本指をスワイプとドラッグの両方に使うとき（`swipeFingers` が 3 で `threeFingerDrag` もオン）の見分け方。
    /// 触れてからこの時間のうちに払って指を離せばスワイプ、それより長く触れていればドラッグとして扱う。
    public var flickMaxDuration: TimeInterval = 0.3
    public var swipeThreshold: Double = 50
    /// 2本指で指の間隔を変えたらピンチ（表示の拡大縮小）として扱う
    public var pinchToZoom: Bool = true
    /// ピンチと判断する指の間隔の変化（pt）
    public var pinchThreshold: Double = 16
    /// iPhone のポイント → Mac のポイントの基本倍率
    public var basePointerGain: Double = 1.6
    public var baseScrollGain: Double = 1.4
    public var flingMinimumSpeed: Double = 250

    public init() {}
}

/// iPhone のタッチ列を Mac のトラックパッド操作に変換する。UIKit に依存しない純粋なロジック。
///
/// - 1本指: 移動＝ポインター移動 / タップ＝左クリック / 長押し＝ボタン押下（動かすとドラッグ）
/// - 2本指: 移動＝スクロール / 間隔を広げる・狭める＝ピンチ / タップ＝右クリック
/// - 3本指: 移動＝ドラッグ / タップ＝中クリック
/// - 4本指: 上下左右スワイプ（`swipeFingers` が 3 のときは、3本指の移動もスワイプ。
///   3本指のドラッグもオンなら、素早く払って離すとスワイプ、触れたまま動かすとドラッグ）
///
/// 指の本数が途中で変わったジェスチャーではクリックを発火させない。
public final class TrackpadGestureEngine {
    public var configuration: TrackpadConfiguration
    public var onAction: ((TrackpadAction) -> Void)?

    enum Phase: Equatable {
        case idle
        case pending
        case pointing
        case holdDrag
        case scrolling
        case threeFingerDrag
        /// 3本指が動き出したが、スワイプかドラッグかをまだ決めていない（移動はためておく）
        case threeFingerUndecided
        case swipe(fired: Bool)
        case pinching
        /// 指が減ったあとの残り。全部離すまで無視する（スクロール終わりのぶれ防止）
        case residual
    }

    private(set) var phase: Phase = .idle
    private var touches: [Int: (x: Double, y: Double)] = [:]
    private var gestureStart: TimeInterval = 0
    private var maxFingers = 0
    private var travel: Double = 0
    private var pendingDX: Double = 0
    private var pendingDY: Double = 0
    private var tapEligible = true
    private var lastMoveTime: TimeInterval?
    private var velocityX: Double = 0
    private var velocityY: Double = 0
    /// 2本指がそろったときの指の間隔（ピンチ判定の基準）
    private var startSpread: Double?
    /// 判定待ちの間の、指の間隔の変化の最大値（タップかどうかの判定にも使う）
    private var maxSpreadChange: Double = 0
    private var pinchBaseSpread: Double = 1
    private var lastPinch: (scale: Double, x: Double, y: Double) = (1, 0, 0)

    public init(configuration: TrackpadConfiguration = TrackpadConfiguration()) {
        self.configuration = configuration
    }

    public var activeTouchCount: Int { touches.count }
    public var isDragging: Bool { phase == .holdDrag || phase == .threeFingerDrag }

    // MARK: 入力

    public func touchesBegan(_ points: [TouchPoint], at time: TimeInterval) {
        for p in points { touches[p.id] = (p.x, p.y) }
        switch phase {
        case .idle:
            startPending(at: time, tapEligible: true)
        case .pending:
            maxFingers = max(maxFingers, touches.count)
        case .pointing, .residual:
            startPending(at: time, tapEligible: false)
        case .scrolling:
            endScroll(at: time, allowFling: false)
            startPending(at: time, tapEligible: false)
        case .pinching:
            endPinch()
            startPending(at: time, tapEligible: false)
        case .holdDrag, .threeFingerDrag, .threeFingerUndecided, .swipe:
            break
        }
        if phase == .pending {
            // 指がそろった時点の間隔を基準にする（本数が変わったら取り直す）
            startSpread = currentSpread()
            maxSpreadChange = 0
        }
    }

    public func touchesMoved(_ points: [TouchPoint], at time: TimeInterval) {
        guard !touches.isEmpty else { return }
        var sumX = 0.0
        var sumY = 0.0
        var changed = false
        for p in points {
            guard let old = touches[p.id] else { continue }
            if p.x != old.x || p.y != old.y { changed = true }
            sumX += p.x - old.x
            sumY += p.y - old.y
            touches[p.id] = (p.x, p.y)
        }
        guard changed else { return }
        // 重心の移動量（止まっている指は 0 として平均）。左右対称のピンチでは 0 になる。
        let dx = sumX / Double(touches.count)
        let dy = sumY / Double(touches.count)
        let moved = dx != 0 || dy != 0
        if moved { updateVelocity(dx: dx, dy: dy, at: time) }

        switch phase {
        case .idle, .residual:
            break
        case .pending:
            travel += hypot(dx, dy)
            pendingDX += dx
            pendingDY += dy
            let spreadChange = currentSpreadChange()
            maxSpreadChange = max(maxSpreadChange, abs(spreadChange))
            // 指の間隔の変化が重心の移動より十分大きければピンチ、そうでなければ従来どおり
            let pinchLike = configuration.pinchToZoom && touches.count == 2 && abs(spreadChange) > travel * 1.5
            if pinchLike, abs(spreadChange) > configuration.pinchThreshold {
                beginPinch()
            } else if travel > configuration.tapMaxMovement {
                if pinchLike { beginPinch() } else { classify(at: time) }
            }
        case .pinching:
            emitPinch(.changed)
        case .pointing, .holdDrag, .threeFingerDrag:
            emitMove(dx: dx, dy: dy)
        case .scrolling:
            if moved { emitScroll(dx: dx, dy: dy, phase: .changed) }
        case .threeFingerUndecided:
            pendingDX += dx
            pendingDY += dy
            promoteUndecidedIfDue(at: time)
        case let .swipe(fired):
            guard !fired else { break }
            pendingDX += dx
            pendingDY += dy
            checkSwipe()
        }
    }

    public func touchesEnded(_ ids: [Int], at time: TimeInterval) {
        removeTouches(ids, at: time)
    }

    public func touchesCancelled(_ ids: [Int], at time: TimeInterval) {
        tapEligible = false
        removeTouches(ids, at: time)
    }

    /// 長押しと、3本指のスワイプ／ドラッグの判定用。タッチ中は画面更新ごとに呼ぶ。
    public func tick(at time: TimeInterval) {
        promoteUndecidedIfDue(at: time)
        guard phase == .pending,
              configuration.longPressDrag,
              touches.count == 1, maxFingers == 1,
              travel <= configuration.tapMaxMovement,
              time - gestureStart >= configuration.longPressDuration
        else { return }
        phase = .holdDrag
        onAction?(.buttonDown(.left))
        onAction?(.haptic(.dragStart))
    }

    /// モード切替・通信断・バックグラウンド化のとき。押下中の状態を必ず解除する。
    public func reset(at time: TimeInterval = 0) {
        switch phase {
        case .holdDrag, .threeFingerDrag:
            onAction?(.buttonUp(.left))
        case .scrolling:
            emitScroll(dx: 0, dy: 0, phase: .ended)
        case .pinching:
            endPinch()
        default:
            break
        }
        touches.removeAll()
        phase = .idle
        lastMoveTime = nil
        velocityX = 0
        velocityY = 0
    }

    // MARK: 内部

    private func startPending(at time: TimeInterval, tapEligible: Bool) {
        phase = .pending
        gestureStart = time
        maxFingers = touches.count
        travel = 0
        pendingDX = 0
        pendingDY = 0
        self.tapEligible = tapEligible
    }

    private func classify(at time: TimeInterval) {
        let count = touches.count
        let dx = pendingDX
        let dy = pendingDY
        pendingDX = 0
        pendingDY = 0
        switch count {
        case 1:
            phase = .pointing
            emitMove(dx: dx, dy: dy)
        case 2:
            phase = .scrolling
            emitScroll(dx: dx, dy: dy, phase: .began)
        case 3 where configuration.swipeFingers <= 3 && configuration.threeFingerDrag:
            // スワイプもドラッグも3本指。指を置いてしばらくたってから動かしたなら、すぐドラッグにする
            if time - gestureStart >= configuration.flickMaxDuration {
                beginThreeFingerDrag(dx: dx, dy: dy)
            } else {
                phase = .threeFingerUndecided
                pendingDX = dx
                pendingDY = dy
            }
        case 3 where configuration.swipeFingers <= 3:
            beginSwipe(dx: dx, dy: dy)
        case 3 where configuration.threeFingerDrag:
            beginThreeFingerDrag(dx: dx, dy: dy)
        case 3:
            phase = .pointing
            emitMove(dx: dx, dy: dy)
        default:
            beginSwipe(dx: dx, dy: dy)
        }
    }

    private func beginThreeFingerDrag(dx: Double, dy: Double) {
        phase = .threeFingerDrag
        onAction?(.buttonDown(.left))
        onAction?(.haptic(.dragStart))
        emitMove(dx: dx, dy: dy)
    }

    /// 3本指で触れたまま一定の時間がたったら、スワイプではなくドラッグとして始める。
    /// ボタンを押すのは動き出した場所でなければならないので、それまでの移動は押したあとにまとめて送る。
    private func promoteUndecidedIfDue(at time: TimeInterval) {
        guard phase == .threeFingerUndecided, time - gestureStart >= configuration.flickMaxDuration else { return }
        let dx = pendingDX
        let dy = pendingDY
        pendingDX = 0
        pendingDY = 0
        beginThreeFingerDrag(dx: dx, dy: dy)
    }

    private func beginSwipe(dx: Double, dy: Double) {
        phase = .swipe(fired: false)
        pendingDX = dx
        pendingDY = dy
        checkSwipe()
    }

    private func checkSwipe() {
        let threshold = configuration.swipeThreshold
        guard abs(pendingDX) > threshold || abs(pendingDY) > threshold else { return }
        let direction: SwipeDirection
        if abs(pendingDX) >= abs(pendingDY) {
            direction = pendingDX > 0 ? .right : .left
        } else {
            direction = pendingDY > 0 ? .down : .up
        }
        phase = .swipe(fired: true)
        onAction?(.swipe(fingers: max(min(configuration.swipeFingers, 4), maxFingers), direction: direction))
        onAction?(.haptic(.swipe))
    }

    private func removeTouches(_ ids: [Int], at time: TimeInterval) {
        for id in ids { touches.removeValue(forKey: id) }
        if touches.isEmpty {
            finish(at: time)
            return
        }
        switch phase {
        case .scrolling:
            endScroll(at: time, allowFling: true)
            phase = .residual
        case .pinching:
            endPinch()
            phase = .residual
        case .pending:
            // 本数が変わったので間隔の基準を取り直す
            startSpread = currentSpread()
        default:
            break
        }
    }

    private func finish(at time: TimeInterval) {
        switch phase {
        case .pending:
            let quick = time - gestureStart <= configuration.tapMaxDuration
            let still = travel <= configuration.tapMaxMovement && maxSpreadChange <= configuration.tapMaxMovement
            if tapEligible, configuration.tapToClick, quick, still {
                let button: MouseButton? = switch maxFingers {
                case 1: .left
                case 2: .right
                case 3: .middle
                default: nil
                }
                if let button {
                    onAction?(.click(button))
                    onAction?(.haptic(.click))
                }
            }
        case .holdDrag, .threeFingerDrag:
            onAction?(.buttonUp(.left))
        case .threeFingerUndecided:
            // 短い時間で払って離した → スワイプ（動きが小さければ何もしない）
            if time - gestureStart < configuration.flickMaxDuration { checkSwipe() }
        case .scrolling:
            endScroll(at: time, allowFling: true)
        case .pinching:
            endPinch()
        default:
            break
        }
        phase = .idle
        lastMoveTime = nil
        velocityX = 0
        velocityY = 0
    }

    private func currentSpread() -> Double? {
        guard touches.count == 2 else { return nil }
        let points = Array(touches.values)
        return hypot(points[0].x - points[1].x, points[0].y - points[1].y)
    }

    private func currentSpreadChange() -> Double {
        guard let start = startSpread, let spread = currentSpread() else { return 0 }
        return spread - start
    }

    private func centroid() -> (x: Double, y: Double) {
        let count = Double(max(touches.count, 1))
        let sum = touches.values.reduce((x: 0.0, y: 0.0)) { ($0.x + $1.x, $0.y + $1.y) }
        return (sum.x / count, sum.y / count)
    }

    private func beginPinch() {
        guard let start = startSpread, start > 1 else { return }
        phase = .pinching
        pinchBaseSpread = start
        emitPinch(.began)
    }

    private func emitPinch(_ pinchPhase: PinchPhase) {
        guard let spread = currentSpread() else { return }
        let center = centroid()
        lastPinch = (spread / pinchBaseSpread, center.x, center.y)
        onAction?(.pinch(scale: lastPinch.scale, centerX: center.x, centerY: center.y, phase: pinchPhase))
    }

    /// 指が離れたあとは間隔を測れないので、最後の値で終わりを知らせる
    private func endPinch() {
        onAction?(.pinch(scale: lastPinch.scale, centerX: lastPinch.x, centerY: lastPinch.y, phase: .ended))
    }

    private func endScroll(at time: TimeInterval, allowFling: Bool) {
        emitScroll(dx: 0, dy: 0, phase: .ended)
        guard allowFling, let last = lastMoveTime, time - last < 0.08 else { return }
        let speed = hypot(velocityX, velocityY)
        guard speed >= configuration.flingMinimumSpeed else { return }
        let gain = scrollGain
        onAction?(.fling(vx: velocityX * gain, vy: velocityY * gain))
    }

    private func updateVelocity(dx: Double, dy: Double, at time: TimeInterval) {
        defer { lastMoveTime = time }
        guard let last = lastMoveTime else { return }
        let dt = time - last
        guard dt > 0.0005 else { return }
        let vx = dx / dt
        let vy = dy / dt
        if dt > 0.1 {
            velocityX = vx
            velocityY = vy
        } else {
            velocityX = 0.6 * vx + 0.4 * velocityX
            velocityY = 0.6 * vy + 0.4 * velocityY
        }
    }

    private var scrollGain: Double {
        configuration.baseScrollGain * configuration.scrollSpeed * (configuration.naturalScrolling ? 1 : -1)
    }

    private func emitScroll(dx: Double, dy: Double, phase: ScrollPhase) {
        onAction?(.scroll(dx: dx * scrollGain, dy: dy * scrollGain, phase: phase))
    }

    private func emitMove(dx: Double, dy: Double) {
        guard dx != 0 || dy != 0 else { return }
        let speed = hypot(velocityX, velocityY)
        let gain = configuration.basePointerGain * configuration.pointerSpeed * accelerationFactor(speed)
        onAction?(.move(dx: dx * gain, dy: dy * gain))
    }

    /// ゆっくり動かすと精密に、速く動かすと遠くまで動く加速カーブ
    func accelerationFactor(_ speed: Double) -> Double {
        guard configuration.acceleration else { return 1 }
        let low = 120.0
        let high = 1400.0
        let maxBoost = 2.6
        let t = min(max((speed - low) / (high - low), 0), 1)
        let smooth = t * t * (3 - 2 * t)
        return 1 + (maxBoost - 1) * smooth
    }
}
