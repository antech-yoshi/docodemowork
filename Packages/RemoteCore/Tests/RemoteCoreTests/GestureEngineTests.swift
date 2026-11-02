import XCTest
@testable import RemoteCore

final class GestureEngineTests: XCTestCase {
    private var engine: TrackpadGestureEngine!
    private var actions: [TrackpadAction] = []

    override func setUp() {
        engine = TrackpadGestureEngine()
        actions = []
        engine.onAction = { [unowned self] action in
            if case .haptic = action { return }
            actions.append(action)
        }
    }

    private func p(_ id: Int, _ x: Double, _ y: Double) -> TouchPoint { TouchPoint(id: id, x: x, y: y) }

    /// 複数の指を同じだけ動かす
    private func drag(_ ids: [Int], from start: [(Double, Double)], by delta: (Double, Double), steps: Int, startTime: TimeInterval, interval: TimeInterval = 1.0 / 120) -> TimeInterval {
        var t = startTime
        for step in 1...steps {
            t += interval
            let f = Double(step) / Double(steps)
            let points = ids.enumerated().map { i, id in
                p(id, start[i].0 + delta.0 * f, start[i].1 + delta.1 * f)
            }
            engine.touchesMoved(points, at: t)
        }
        return t
    }

    private var moves: [(Double, Double)] {
        actions.compactMap { if case let .move(dx, dy) = $0 { return (dx, dy) } else { return nil } }
    }

    func testSingleTapClicksLeft() {
        engine.touchesBegan([p(1, 100, 100)], at: 0)
        engine.touchesEnded([1], at: 0.1)
        XCTAssertEqual(actions, [.click(.left)])
    }

    func testSlowTapIsNotAClick() {
        engine.configuration.longPressDrag = false
        engine.touchesBegan([p(1, 100, 100)], at: 0)
        engine.tick(at: 0.4)
        engine.touchesEnded([1], at: 0.4)
        XCTAssertEqual(actions, [])
    }

    func testTwoFingerTapClicksRight() {
        engine.touchesBegan([p(1, 100, 100)], at: 0)
        engine.touchesBegan([p(2, 140, 100)], at: 0.03)
        engine.touchesEnded([1], at: 0.12)
        engine.touchesEnded([2], at: 0.14)
        XCTAssertEqual(actions, [.click(.right)])
    }

    func testOneFingerMovesPointerWithoutClicking() {
        engine.touchesBegan([p(1, 100, 100)], at: 0)
        let t = drag([1], from: [(100, 100)], by: (60, 0), steps: 12, startTime: 0)
        engine.touchesEnded([1], at: t + 0.01)
        XCTAssertFalse(actions.contains(.click(.left)))
        let total = moves.reduce(0) { $0 + $1.0 }
        // 加速なしの基本倍率 1.6 以上は動いている（しきい値までの移動も失わない）
        XCTAssertGreaterThanOrEqual(total, 60 * 1.6 - 0.001)
        XCTAssertTrue(moves.allSatisfy { $0.1 == 0 })
    }

    func testTwoFingerScrollWithFling() {
        engine.touchesBegan([p(1, 100, 300), p(2, 150, 300)], at: 0)
        let t = drag([1, 2], from: [(100, 300), (150, 300)], by: (0, -150), steps: 10, startTime: 0)
        engine.touchesEnded([1, 2], at: t + 0.01)

        let phases = actions.compactMap { action -> ScrollPhase? in
            if case let .scroll(_, _, phase) = action { return phase }
            return nil
        }
        XCTAssertEqual(phases.first, .began)
        XCTAssertEqual(phases.last, .ended)
        XCTAssertTrue(phases.dropFirst().dropLast().allSatisfy { $0 == .changed })
        // ナチュラル: 指を上に動かす → 内容も上へ（dy < 0）
        let totalDY = actions.reduce(0.0) { sum, a in
            if case let .scroll(_, dy, _) = a { return sum + dy }
            return sum
        }
        XCTAssertLessThan(totalDY, 0)
        guard case let .fling(_, vy)? = actions.last else { return XCTFail("慣性スクロールがない") }
        XCTAssertLessThan(vy, 0)
        XCTAssertFalse(actions.contains { if case .click = $0 { return true } else { return false } })
    }

    func testReverseScrollDirection() {
        engine.configuration.naturalScrolling = false
        engine.touchesBegan([p(1, 100, 300), p(2, 150, 300)], at: 0)
        _ = drag([1, 2], from: [(100, 300), (150, 300)], by: (0, -100), steps: 5, startTime: 0)
        let totalDY = actions.reduce(0.0) { sum, a in
            if case let .scroll(_, dy, _) = a { return sum + dy }
            return sum
        }
        XCTAssertGreaterThan(totalDY, 0)
    }

    func testThreeFingerDragHoldsButton() {
        let starts = [(100.0, 300.0), (140.0, 300.0), (180.0, 300.0)]
        engine.touchesBegan([p(1, 100, 300), p(2, 140, 300), p(3, 180, 300)], at: 0)
        let t = drag([1, 2, 3], from: starts, by: (80, 40), steps: 8, startTime: 0)
        // 指を少しずつ離しても、全部離すまでドラッグを続ける
        engine.touchesEnded([3], at: t + 0.01)
        engine.touchesMoved([p(1, 190, 345), p(2, 230, 345)], at: t + 0.02)
        engine.touchesEnded([1, 2], at: t + 0.03)

        XCTAssertEqual(actions.first, .buttonDown(.left))
        XCTAssertEqual(actions.last, .buttonUp(.left))
        XCTAssertEqual(actions.filter { $0 == .buttonDown(.left) }.count, 1)
        XCTAssertGreaterThan(moves.count, 3)
    }

    func testFourFingerSwipes() {
        let starts = [(50.0, 300.0), (90.0, 300.0), (130.0, 300.0), (170.0, 300.0)]
        engine.touchesBegan((1...4).map { p($0, starts[$0 - 1].0, starts[$0 - 1].1) }, at: 0)
        let t = drag([1, 2, 3, 4], from: starts, by: (-120, 5), steps: 8, startTime: 0)
        engine.touchesEnded([1, 2, 3, 4], at: t + 0.01)
        XCTAssertEqual(actions, [.swipe(fingers: 4, direction: .left)])

        actions = []
        engine.touchesBegan((1...4).map { p($0, starts[$0 - 1].0, starts[$0 - 1].1) }, at: 1)
        let t2 = drag([1, 2, 3, 4], from: starts, by: (0, -150), steps: 8, startTime: 1)
        engine.touchesEnded([1, 2, 3, 4], at: t2 + 0.01)
        XCTAssertEqual(actions, [.swipe(fingers: 4, direction: .up)])
    }

    func testLongPressStartsDrag() {
        engine.touchesBegan([p(1, 100, 100)], at: 0)
        engine.tick(at: 0.3)
        XCTAssertEqual(actions, [])
        engine.tick(at: 0.55)
        XCTAssertEqual(actions, [.buttonDown(.left)])
        let t = drag([1], from: [(100, 100)], by: (50, 0), steps: 5, startTime: 0.55)
        engine.touchesEnded([1], at: t + 0.01)
        XCTAssertEqual(actions.last, .buttonUp(.left))
        XCTAssertFalse(actions.contains(.click(.left)))
    }

    func testFingerCountChangeDoesNotClick() {
        // 1本指で動かしてから2本目を置いてすぐ離す → クリックしない
        engine.touchesBegan([p(1, 100, 100)], at: 0)
        _ = drag([1], from: [(100, 100)], by: (30, 0), steps: 4, startTime: 0)
        engine.touchesBegan([p(2, 200, 100)], at: 0.1)
        engine.touchesEnded([2], at: 0.15)
        engine.touchesEnded([1], at: 0.18)
        XCTAssertFalse(actions.contains { if case .click = $0 { return true } else { return false } })
    }

    func testCancelledTouchesNeverClick() {
        engine.touchesBegan([p(1, 100, 100)], at: 0)
        engine.touchesCancelled([1], at: 0.05)
        XCTAssertEqual(actions, [])
    }

    func testResetReleasesHeldButton() {
        engine.touchesBegan([p(1, 100, 100)], at: 0)
        engine.tick(at: 0.6)
        engine.reset()
        XCTAssertEqual(actions, [.buttonDown(.left), .buttonUp(.left)])
        XCTAssertEqual(engine.activeTouchCount, 0)
    }

    func testAccelerationIncreasesWithSpeed() {
        XCTAssertEqual(engine.accelerationFactor(50), 1, accuracy: 0.0001)
        XCTAssertGreaterThan(engine.accelerationFactor(800), 1.5)
        XCTAssertEqual(engine.accelerationFactor(5000), 2.6, accuracy: 0.0001)
        engine.configuration.acceleration = false
        XCTAssertEqual(engine.accelerationFactor(5000), 1)
    }
}
