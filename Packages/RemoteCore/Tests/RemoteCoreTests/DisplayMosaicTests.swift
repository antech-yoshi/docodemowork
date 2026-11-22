import XCTest
@testable import RemoteCore

/// 「両方のディスプレイ」表示での並べ方。配置は Mac mini（DELL と BenQ、どちらも 1920×1080）などを想定。
final class DisplayMosaicTests: XCTestCase {
    func testSideBySideAtFullSize() throws {
        let mosaic = try XCTUnwrap(DisplayMosaic.layout([
            (id: 1, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
            (id: 2, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080)),
        ], maxLongEdge: 3840))
        XCTAssertEqual(mosaic.bounds, CGRect(x: 0, y: 0, width: 3840, height: 1080))
        XCTAssertEqual(mosaic.width, 3840)
        XCTAssertEqual(mosaic.height, 1080)
        XCTAssertEqual(mosaic.tiles.map(\.frame), [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: 1920, y: 0, width: 1920, height: 1080),
        ])
    }

    func testShrinksToLongEdge() throws {
        let mosaic = try XCTUnwrap(DisplayMosaic.layout([
            (id: 1, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
            (id: 2, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080)),
        ], maxLongEdge: 2560))
        XCTAssertEqual(mosaic.width, 2560)
        XCTAssertEqual(mosaic.height, 720)
        XCTAssertEqual(mosaic.tiles.map(\.frame), [
            CGRect(x: 0, y: 0, width: 1280, height: 720),
            CGRect(x: 1280, y: 0, width: 1280, height: 720),
        ])
    }

    /// 左にあるディスプレイ（座標が負）や、大きさ・高さの違うディスプレイも、配置どおりに置く
    func testOffsetAndDifferentSizes() throws {
        let mosaic = try XCTUnwrap(DisplayMosaic.layout([
            (id: 1, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
            (id: 2, bounds: CGRect(x: -1470, y: 200, width: 1470, height: 956)),
        ], maxLongEdge: 4096))
        XCTAssertEqual(mosaic.bounds, CGRect(x: -1470, y: 0, width: 3390, height: 1156))
        XCTAssertEqual(mosaic.width, 3390)
        XCTAssertEqual(mosaic.height, 1156)
        XCTAssertEqual(mosaic.tiles[0].frame, CGRect(x: 1470, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(mosaic.tiles[1].frame, CGRect(x: 0, y: 200, width: 1470, height: 956))
    }

    func testStackedVertically() throws {
        let mosaic = try XCTUnwrap(DisplayMosaic.layout([
            (id: 1, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
            (id: 2, bounds: CGRect(x: 0, y: -1080, width: 1920, height: 1080)),
        ], maxLongEdge: 2160))
        XCTAssertEqual(mosaic.width, 1920)
        XCTAssertEqual(mosaic.height, 2160)
        XCTAssertEqual(mosaic.tiles[0].frame, CGRect(x: 0, y: 1080, width: 1920, height: 1080))
        XCTAssertEqual(mosaic.tiles[1].frame, CGRect(x: 0, y: 0, width: 1920, height: 1080))
    }

    func testNoDisplays() {
        XCTAssertNil(DisplayMosaic.layout([], maxLongEdge: 1920))
        XCTAssertNil(DisplayMosaic.layout([(id: 1, bounds: .zero)], maxLongEdge: 1920))
    }
}
