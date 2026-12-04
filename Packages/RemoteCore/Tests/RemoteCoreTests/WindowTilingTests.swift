import CoreGraphics
import XCTest
@testable import RemoteCore

/// 接続先のディスプレイごとに開いたウインドウの置き方（Mac 版）
final class WindowTilingTests: XCTestCase {
    private let wide: CGFloat = 16.0 / 9
    /// タイトルバーとツールバーの分
    private let chrome = CGSize(width: 0, height: 52)
    /// ノートの画面（メニューバーと Dock を除いた範囲）
    private let laptop = CGRect(x: 0, y: 70, width: 1470, height: 860)
    /// 外付けの大きな画面
    private let desktop = CGRect(x: 0, y: 70, width: 2560, height: 1340)

    private func contentAspect(_ frame: CGRect) -> CGFloat {
        (frame.width - chrome.width) / (frame.height - chrome.height)
    }

    func testSingleWindowFillsTheScreen() {
        let frames = WindowTiling.frames(aspects: [wide], visible: laptop, chrome: chrome)
        XCTAssertEqual(frames.count, 1)
        // 高さいっぱい（余白 12 ずつ）で、左右の中央
        XCTAssertEqual(frames[0].height, laptop.height - 24, accuracy: 1)
        XCTAssertEqual(frames[0].midX, laptop.midX, accuracy: 1)
        XCTAssertEqual(contentAspect(frames[0]), wide, accuracy: 0.01)
    }

    func testLaptopOverlapsWindowsKeepingThemLarge() {
        let single = WindowTiling.frames(aspects: [wide], visible: laptop, chrome: chrome)[0]
        let frames = WindowTiling.frames(aspects: [wide, wide], visible: laptop, chrome: chrome)
        XCTAssertEqual(frames.count, 2)
        for frame in frames {
            XCTAssertTrue(laptop.contains(frame), "\(frame) は画面からはみ出している")
            XCTAssertEqual(contentAspect(frame), wide, accuracy: 0.01)
            // 1枚だけで開いたときの 9 割以上の大きさを保つ（横に半分ずつ並べると 5 割になる）
            XCTAssertGreaterThan(frame.width, single.width * 0.9)
        }
        XCTAssertEqual(frames[0].size, frames[1].size)
        // 左のウインドウは左端、右のウインドウは右端に寄り、どちらが前でも相手の端が 140 以上見える
        XCTAssertEqual(frames[0].minX, laptop.minX + 12, accuracy: 1)
        XCTAssertEqual(frames[1].maxX, laptop.maxX - 12, accuracy: 1)
        XCTAssertGreaterThanOrEqual(frames[1].minX - frames[0].minX, 139)
        XCTAssertGreaterThanOrEqual(frames[1].maxX - frames[0].maxX, 139)
        XCTAssertTrue(frames[0].intersects(frames[1]))
    }

    func testThreeWindowsOnLaptopKeepOrderAndPeek() {
        let frames = WindowTiling.frames(aspects: [wide, wide, wide], visible: laptop, chrome: chrome)
        XCTAssertEqual(frames.count, 3)
        for frame in frames { XCTAssertTrue(laptop.contains(frame)) }
        XCTAssertGreaterThanOrEqual(frames[1].minX - frames[0].minX, 139)
        XCTAssertGreaterThanOrEqual(frames[2].minX - frames[1].minX, 139)
        XCTAssertEqual(frames[2].maxX, laptop.maxX - 12, accuracy: 1)
    }

    func testLargeScreenPlacesWindowsSideBySide() {
        let frames = WindowTiling.frames(aspects: [wide, wide], visible: desktop, chrome: chrome)
        XCTAssertEqual(frames.count, 2)
        for frame in frames {
            XCTAssertTrue(desktop.contains(frame))
            XCTAssertEqual(contentAspect(frame), wide, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(frame.width, 1200)
        }
        // 重ならず、左から順に並ぶ
        XCTAssertFalse(frames[0].intersects(frames[1]))
        XCTAssertLessThan(frames[0].maxX, frames[1].minX)
        XCTAssertEqual(frames[1].minX - frames[0].maxX, 12, accuracy: 1)
        // 全体が左右の中央
        XCTAssertEqual((frames[0].minX + frames[1].maxX) / 2, desktop.midX, accuracy: 1)
    }

    func testWindowsThatFitAtFullSizeAreNotShrunk() {
        // 縦長のディスプレイ2枚は、1枚だけで開いたときの大きさのまま横に並ぶ
        let tall: CGFloat = 9.0 / 16
        let single = WindowTiling.frames(aspects: [tall], visible: laptop, chrome: chrome)[0]
        let frames = WindowTiling.frames(aspects: [tall, tall], visible: laptop, chrome: chrome)
        XCTAssertEqual(frames[0].size, single.size)
        XCTAssertEqual(frames[1].size, single.size)
        XCTAssertFalse(frames[0].intersects(frames[1]))
    }

    func testDifferentAspectsKeepTheirShape() {
        let studio: CGFloat = 3024.0 / 1964
        let frames = WindowTiling.frames(aspects: [studio, wide], visible: laptop, chrome: chrome)
        XCTAssertEqual(contentAspect(frames[0]), studio, accuracy: 0.01)
        XCTAssertEqual(contentAspect(frames[1]), wide, accuracy: 0.01)
        for frame in frames { XCTAssertTrue(laptop.contains(frame)) }
    }

    func testDegenerateInputs() {
        XCTAssertEqual(WindowTiling.frames(aspects: [], visible: laptop, chrome: chrome), [])
        XCTAssertEqual(WindowTiling.frames(aspects: [wide, wide], visible: .zero, chrome: chrome), [])
        // 縦横比が分からない（0）ときは 16:9 として扱う
        let frames = WindowTiling.frames(aspects: [0, wide], visible: laptop, chrome: chrome)
        XCTAssertEqual(frames[0].size, frames[1].size)
        // とても小さな画面でも、大きさが負になったり画面の外へ出たりしない
        let tiny = CGRect(x: 0, y: 0, width: 400, height: 300)
        for frame in WindowTiling.frames(aspects: [wide, wide, wide], visible: tiny, chrome: chrome) {
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertGreaterThan(frame.height, 0)
            XCTAssertTrue(tiny.contains(frame), "\(frame)")
        }
    }
}
