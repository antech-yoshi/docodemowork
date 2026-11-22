import CoreGraphics
import XCTest
@testable import RemoteCore

/// Mac 版の表示の拡大（ピンチ）。ビューは 1000×500、映像は2画面を並べた 3840×1080 などを想定。
final class ZoomViewportTests: XCTestCase {
    private let view = CGRect(x: 0, y: 0, width: 1000, height: 500)

    func testFitsKeepingAspectAndCenters() {
        let viewport = ZoomViewport(bounds: view, contentSize: CGSize(width: 2000, height: 500))
        // 横長の映像は幅いっぱい、上下は中央に余白
        XCTAssertEqual(viewport.fittedRect, CGRect(x: 0, y: 125, width: 1000, height: 250))
        XCTAssertEqual(viewport.displayRect, viewport.fittedRect)
        XCTAssertFalse(viewport.isZoomed)
    }

    func testNoContentSizeUsesWholeView() {
        let viewport = ZoomViewport(bounds: view, contentSize: nil)
        XCTAssertEqual(viewport.displayRect, view)
    }

    func testZoomKeepsPointUnderAnchor() {
        var viewport = ZoomViewport(bounds: view, contentSize: CGSize(width: 1000, height: 500))
        let anchor = CGPoint(x: 400, y: 300)
        let before = viewport.normalized(anchor)
        viewport.zoom(to: 2, anchor: anchor)
        XCTAssertEqual(viewport.scale, 2)
        XCTAssertEqual(viewport.displayRect.size, CGSize(width: 2000, height: 1000))
        let after = viewport.normalized(anchor)
        XCTAssertEqual(after.x, before.x, accuracy: 1e-9)
        XCTAssertEqual(after.y, before.y, accuracy: 1e-9)
    }

    func testZoomNearEdgeNeverLeavesGap() {
        var viewport = ZoomViewport(bounds: view, contentSize: CGSize(width: 1000, height: 500))
        // 左下の角で拡大しても、映像はビューを隙間なく覆う
        viewport.zoom(to: 3, anchor: CGPoint(x: 0, y: 0))
        let rect = viewport.displayRect
        XCTAssertLessThanOrEqual(rect.minX, view.minX)
        XCTAssertLessThanOrEqual(rect.minY, view.minY)
        XCTAssertGreaterThanOrEqual(rect.maxX, view.maxX)
        XCTAssertGreaterThanOrEqual(rect.maxY, view.maxY)
        XCTAssertEqual(rect.origin, .zero)
    }

    func testLetterboxedAxisStaysCenteredUntilItFills() {
        // 2画面を並べた横長の映像：拡大しても高さがビューに満たないあいだは上下中央のまま
        var viewport = ZoomViewport(bounds: view, contentSize: CGSize(width: 3840, height: 1080))
        let fittedHeight = viewport.fittedRect.height
        viewport.zoom(to: 1.5, anchor: CGPoint(x: 900, y: 100))
        let rect = viewport.displayRect
        XCTAssertEqual(rect.height, fittedHeight * 1.5, accuracy: 1e-9)
        XCTAssertLessThan(rect.height, view.height)
        XCTAssertEqual(rect.midY, view.midY, accuracy: 1e-9)
    }

    func testScaleIsLimited() {
        var viewport = ZoomViewport(bounds: view, contentSize: CGSize(width: 1000, height: 500))
        viewport.zoom(to: 0.3, anchor: CGPoint(x: 500, y: 250))
        XCTAssertEqual(viewport.scale, 1)
        viewport.zoom(to: 50, anchor: CGPoint(x: 500, y: 250))
        XCTAssertEqual(viewport.scale, ZoomViewport.maximumScale)
        viewport.reset()
        XCTAssertEqual(viewport.scale, 1)
        XCTAssertEqual(viewport.displayRect, viewport.fittedRect)
    }

    func testPanStopsAtContentEdges() {
        var viewport = ZoomViewport(bounds: view, contentSize: CGSize(width: 1000, height: 500))
        viewport.zoom(to: 2, anchor: CGPoint(x: 500, y: 250))
        XCTAssertEqual(viewport.displayRect.origin, CGPoint(x: -500, y: -250))
        viewport.pan(dx: 300, dy: 0)
        XCTAssertEqual(viewport.displayRect.origin, CGPoint(x: -200, y: -250))
        viewport.pan(dx: 10_000, dy: -10_000)
        XCTAssertEqual(viewport.displayRect.origin, CGPoint(x: 0, y: -500))
    }

    func testResizeKeepsFocusAndCoversView() {
        var viewport = ZoomViewport(bounds: view, contentSize: CGSize(width: 1000, height: 500))
        viewport.zoom(to: 2, anchor: CGPoint(x: 250, y: 125))
        let focus = viewport.focus
        viewport.bounds = CGRect(x: 0, y: 0, width: 1200, height: 600)
        XCTAssertEqual(viewport.focus, focus)
        let rect = viewport.displayRect
        XCTAssertEqual(rect.size, CGSize(width: 2400, height: 1200))
        XCTAssertLessThanOrEqual(rect.minX, 0)
        XCTAssertGreaterThanOrEqual(rect.maxX, 1200)
    }

    func testEdgePanVelocity() {
        var viewport = ZoomViewport(bounds: view, contentSize: CGSize(width: 1000, height: 500))
        // 拡大していなければ動かさない
        XCTAssertEqual(viewport.edgePanVelocity(at: CGPoint(x: 1, y: 250), margin: 40, maxSpeed: 1000), .zero)

        viewport.zoom(to: 2, anchor: CGPoint(x: 500, y: 250))
        // 中央では動かさない
        XCTAssertEqual(viewport.edgePanVelocity(at: CGPoint(x: 500, y: 250), margin: 40, maxSpeed: 1000), .zero)
        // 左端の帯の半分の深さ：左に隠れた部分を見せるよう、映像を右へ半分の速さで
        let left = viewport.edgePanVelocity(at: CGPoint(x: 20, y: 250), margin: 40, maxSpeed: 1000)
        XCTAssertEqual(left.dx, 500, accuracy: 1e-9)
        XCTAssertEqual(left.dy, 0)
        // 右上の角：映像を左下へ
        let corner = viewport.edgePanVelocity(at: CGPoint(x: 999.5, y: 499.5), margin: 40, maxSpeed: 1000)
        XCTAssertLessThan(corner.dx, -900)
        XCTAssertLessThan(corner.dy, -900)
        // ビューの外では動かさない
        XCTAssertEqual(viewport.edgePanVelocity(at: CGPoint(x: -5, y: 250), margin: 40, maxSpeed: 1000), .zero)

        // 右端まで動かしきったら、右へはもう動かない（左へは動く）
        viewport.pan(dx: -10_000, dy: 0)
        XCTAssertEqual(viewport.edgePanVelocity(at: CGPoint(x: 990, y: 250), margin: 40, maxSpeed: 1000).dx, 0)
        XCTAssertGreaterThan(viewport.edgePanVelocity(at: CGPoint(x: 10, y: 250), margin: 40, maxSpeed: 1000).dx, 0)
    }
}
