import XCTest
@testable import RemoteCore

/// Mac 版の4本指スワイプの判定（トラックパッドの正規化座標、左下が原点）
final class FourFingerSwipeTests: XCTestCase {
    private typealias P = FourFingerSwipeRecognizer.Point

    /// 4本の指を (x, y) を中心に横に並べる
    private func four(_ x: Double, _ y: Double) -> [P] {
        [P(x: x - 0.09, y: y), P(x: x - 0.03, y: y + 0.02), P(x: x + 0.03, y: y + 0.02), P(x: x + 0.09, y: y)]
    }

    func testSwipeUpOpensOnce() {
        var r = FourFingerSwipeRecognizer()
        XCTAssertNil(r.update(four(0.5, 0.30)))
        XCTAssertNil(r.update(four(0.5, 0.34)))
        XCTAssertEqual(r.update(four(0.5, 0.40)), .up)
        // 同じスワイプの続きでは出さない
        XCTAssertNil(r.update(four(0.5, 0.55)))
        XCTAssertNil(r.update([]))
    }

    func testDirections() {
        for (end, expected) in [((0.5, 0.38), SwipeDirection.down), ((0.38, 0.5), .left), ((0.62, 0.5), .right)] {
            var r = FourFingerSwipeRecognizer()
            _ = r.update(four(0.5, 0.5))
            XCTAssertEqual(r.update(four(end.0, end.1)), expected)
        }
    }

    func testSmallMovementIsNotASwipe() {
        var r = FourFingerSwipeRecognizer()
        _ = r.update(four(0.5, 0.5))
        XCTAssertNil(r.update(four(0.53, 0.55)))
        XCTAssertNil(r.update([]))
    }

    func testOtherFingerCountsAreIgnored() {
        var r = FourFingerSwipeRecognizer()
        let three = Array(four(0.5, 0.3).prefix(3))
        XCTAssertNil(r.update(three))
        XCTAssertNil(r.update(three.map { P(x: $0.x, y: $0.y + 0.3) }))
    }

    /// 4本目の指を置いた・離したときの重心のずれは、スワイプと見なさない
    func testFingerCountChangeRestartsMeasuring() {
        var r = FourFingerSwipeRecognizer()
        let start = four(0.5, 0.3)
        _ = r.update(start)
        XCTAssertNil(r.update(Array(start.prefix(3))))
        // 離した指を大きくずれた位置に置き直しても、そこから測り直す
        XCTAssertNil(r.update(Array(start.prefix(3)) + [P(x: 0.9, y: 0.6)]))
        XCTAssertNil(r.update(Array(start.prefix(3)) + [P(x: 0.9, y: 0.62)]))
    }

    func testNextSwipeAfterLiftingAllFingers() {
        var r = FourFingerSwipeRecognizer()
        _ = r.update(four(0.5, 0.3))
        XCTAssertEqual(r.update(four(0.5, 0.45)), .up)
        XCTAssertNil(r.update([]))
        _ = r.update(four(0.5, 0.6))
        XCTAssertEqual(r.update(four(0.5, 0.45)), .down)
    }
}
