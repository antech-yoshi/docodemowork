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
    public var swipeThreshold: Double = 50
    /// iPhone のポイント → Mac のポイントの基本倍率
    public var basePointerGain: Double = 1.6
    public var baseScrollGain: Double = 1.4
    public var flingMinimumSpeed: Double = 250

    public init() {}
}

/// iPhone のタッチ列を Mac のトラックパッド操作に変換する。UIKit に依存しない純粋なロジック。
///
/// - 1本指: 移動＝ポインター移動 / タップ＝左クリック / 長押し＝ボタン押下（動かすとドラッグ）
/// - 2本指: 移動＝スクロール / タップ＝右クリック
/// - 3本指: 移動＝ドラッグ / タップ＝中クリック
/// - 4本指: 上下左右スワイプ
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
        case swipe(fired: Bool)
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
        case .holdDrag, .threeFingerDrag, .swipe:
            break
        }
    }

    public func touchesMoved(_ points: [TouchPoint], at time: TimeInterval) {
        guard !touches.isEmpty else { return }
        var sumX = 0.0
        var sumY = 0.0
        for p in points {
            guard let old = touches[p.id] else { continue }
            sumX += p.x - old.x
            sumY += p.y - old.y
            touches[p.id] = (p.x, p.y)
        }
        // 重心の移動量（止まっている指は 0 として平均）
        let dx = sumX / Double(touches.count)
        let dy = sumY / Double(touches.count)
        guard dx != 0 || dy != 0 else { return }
        updateVelocity(dx: dx, dy: dy, at: time)

        switch phase {
        case .idle, .residual:
            break
        case .pending:
            travel += hypot(dx, dy)
            pendingDX += dx
            pendingDY += dy
            if travel > configuration.tapMaxMovement {
                classify(at: time)
            }
        case .pointing, .holdDrag, .threeFingerDrag:
            emitMove(dx: dx, dy: dy)
        case .scrolling:
            emitScroll(dx: dx, dy: dy, phase: .changed)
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

    /// 長押しの判定用。タッチ中は画面更新ごとに呼ぶ。
    public func tick(at time: TimeInterval) {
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
        case 3 where configuration.threeFingerDrag:
            phase = .threeFingerDrag
            onAction?(.buttonDown(.left))
            onAction?(.haptic(.dragStart))
            emitMove(dx: dx, dy: dy)
        case 3:
            phase = .pointing
            emitMove(dx: dx, dy: dy)
        default:
            phase = .swipe(fired: false)
            pendingDX = dx
            pendingDY = dy
            checkSwipe()
        }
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
        onAction?(.swipe(fingers: max(4, maxFingers), direction: direction))
        onAction?(.haptic(.swipe))
    }

    private func removeTouches(_ ids: [Int], at time: TimeInterval) {
        for id in ids { touches.removeValue(forKey: id) }
        if touches.isEmpty {
            finish(at: time)
            return
        }
        if phase == .scrolling {
            endScroll(at: time, allowFling: true)
            phase = .residual
        }
    }

    private func finish(at time: TimeInterval) {
        switch phase {
        case .pending:
            let quick = time - gestureStart <= configuration.tapMaxDuration
            if tapEligible, configuration.tapToClick, quick, travel <= configuration.tapMaxMovement {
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
        case .scrolling:
            endScroll(at: time, allowFling: true)
        default:
            break
        }
        phase = .idle
        lastMoveTime = nil
        velocityX = 0
        velocityY = 0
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
