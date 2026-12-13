import CoreGraphics
import XCTest
@testable import RemoteCore

/// Mac 版の「並べる」表示で、ディスプレイごとの映像を1つのウインドウに並べる置き方
final class DisplayCanvasTests: XCTestCase {
    /// 接続先：同じ大きさのディスプレイを左右に置いた Mac
    private let left = DisplayCanvas.Display(id: 1, size: CGSize(width: 1920, height: 1080), origin: .zero)
    private let right = DisplayCanvas.Display(id: 2, size: CGSize(width: 1920, height: 1080), origin: CGPoint(x: 1920, y: 0))
    /// 手元：13 インチのノートをフルスクリーンにしたときの映す範囲（上の帯と操作の帯を除く）
    private let laptopFullScreen = CGSize(width: 1470, height: 879)
    /// 手元：同じノートで、Dock を出したままウインドウを画面いっぱいに広げたときの映す範囲
    private let laptopWindow = CGSize(width: 1446, height: 773)
    /// 手元：外付けの大きな画面
    private let wideMonitor = CGSize(width: 2560, height: 1340)

    private func layout(
        _ displays: [DisplayCanvas.Display], _ arrangement: DisplayCanvas.Arrangement,
        focus: UInt32? = nil, container: CGSize
    ) throws -> DisplayCanvas {
        try XCTUnwrap(DisplayCanvas.layout(displays, arrangement: arrangement, focus: focus, container: container))
    }

    /// container に収めたときの、そのディスプレイの映る幅
    private func shownWidth(_ canvas: DisplayCanvas, _ id: UInt32, in container: CGSize) throws -> CGFloat {
        try XCTUnwrap(canvas.tiles.first { $0.id == id }).frame.width * canvas.scale(fitting: container)
    }

    func testRowPlacesDisplaysLeftToRightWithAGap() throws {
        let canvas = try layout([right, left], .row, container: laptopFullScreen)
        XCTAssertEqual(canvas.placement, .row)
        XCTAssertEqual(canvas.tiles.map(\.id), [1, 2], "接続先の配置の左から並ぶ")
        XCTAssertEqual(canvas.tiles[0].frame, CGRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(canvas.tiles[1].frame, CGRect(x: 1920 + DisplayCanvas.gap, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(canvas.size, CGSize(width: 3840 + DisplayCanvas.gap, height: 1080))
    }

    func testColumnPutsTheLeftDisplayOnTop() throws {
        let canvas = try layout([right, left], .column, container: laptopFullScreen)
        XCTAssertEqual(canvas.placement, .column)
        XCTAssertEqual(canvas.tiles.map(\.id), [1, 2])
        XCTAssertEqual(canvas.tiles[0].frame, CGRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(canvas.tiles[1].frame, CGRect(x: 0, y: 1080 + DisplayCanvas.gap, width: 1920, height: 1080))
        XCTAssertEqual(canvas.size, CGSize(width: 1920, height: 2160 + DisplayCanvas.gap))
    }

    func testColumnShowsDisplaysLargerOnALaptopInFullScreen() throws {
        let row = try layout([left, right], .row, container: laptopFullScreen)
        let column = try layout([left, right], .column, container: laptopFullScreen)
        // 左右だと 1枚が幅 730 ほど、上下だと 775 ほど
        XCTAssertGreaterThan(try shownWidth(column, 1, in: laptopFullScreen), try shownWidth(row, 1, in: laptopFullScreen) * 1.05)
    }

    func testAutomaticPicksTheDirectionThatShowsDisplaysLarger() throws {
        // フルスクリーンのノート：上下の方が大きい
        XCTAssertEqual(try layout([left, right], .automatic, container: laptopFullScreen).placement, .column)
        // Dock を出したウインドウ：左右の方が大きい
        XCTAssertEqual(try layout([left, right], .automatic, container: laptopWindow).placement, .row)
        // 外付けの横長の画面：左右
        XCTAssertEqual(try layout([left, right], .automatic, container: wideMonitor).placement, .row)
        // 映す範囲がまだ決まっていない：接続先の配置と同じ左右
        XCTAssertEqual(try layout([left, right], .automatic, container: .zero).placement, .row)
    }

    func testFocusShowsOneDisplayLargeAndTheOtherSmallBelow() throws {
        let canvas = try layout([left, right], .focus, container: laptopFullScreen)
        XCTAssertEqual(canvas.placement, .focusBelow)
        XCTAssertEqual(canvas.focus, 1, "選んでいなければ左のディスプレイを大きく映す")
        XCTAssertEqual(canvas.tiles[0], DisplayCanvas.Tile(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
        XCTAssertEqual(canvas.tiles[1].id, 2)
        XCTAssertEqual(canvas.tiles[1].frame.size, CGSize(width: 960, height: 540))
        XCTAssertEqual(canvas.tiles[1].frame.minY, 1080 + DisplayCanvas.gap)
        XCTAssertEqual(canvas.tiles[1].frame.midX, 960, "小さいディスプレイは左右の中央")
        // 大きく映すディスプレイは、左右に並べたときより 4 割以上大きい
        let row = try layout([left, right], .row, container: laptopFullScreen)
        XCTAssertGreaterThan(try shownWidth(canvas, 1, in: laptopFullScreen), try shownWidth(row, 1, in: laptopFullScreen) * 1.4)
    }

    func testFocusFollowsTheChosenDisplay() throws {
        let canvas = try layout([left, right], .focus, focus: 2, container: laptopFullScreen)
        XCTAssertEqual(canvas.focus, 2)
        XCTAssertEqual(canvas.tiles[0].id, 2)
        XCTAssertEqual(canvas.tiles[0].frame.size, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(canvas.tiles[1].id, 1)
        // 見つからないディスプレイを選んでいたら、左のディスプレイ
        XCTAssertEqual(try layout([left, right], .focus, focus: 99, container: laptopFullScreen).focus, 1)
    }

    func testFocusPutsSmallDisplaysOnTheRightOfAVeryWideScreen() throws {
        let canvas = try layout([left, right], .focus, container: CGSize(width: 3000, height: 1000))
        XCTAssertEqual(canvas.placement, .focusRight)
        XCTAssertEqual(canvas.tiles[1].frame.minX, 1920 + DisplayCanvas.gap)
        XCTAssertEqual(canvas.tiles[1].frame.midY, 540, "小さいディスプレイは上下の中央")
    }

    func testFocusWithThreeDisplaysCentersTheMainDisplayOverTheStrip() throws {
        let third = DisplayCanvas.Display(id: 3, size: CGSize(width: 1920, height: 1080), origin: CGPoint(x: 3840, y: 0))
        let canvas = try layout([left, right, third], .focus, container: laptopFullScreen)
        XCTAssertEqual(canvas.placement, .focusBelow)
        XCTAssertEqual(canvas.tiles.map(\.id), [1, 2, 3])
        // 小さい2枚の列（960 + 16 + 960）の方が大きいディスプレイより広い
        XCTAssertEqual(canvas.size.width, 1936)
        XCTAssertEqual(canvas.tiles[0].frame.minX, 8)
        XCTAssertEqual(canvas.tiles[1].frame.minX, 0)
        XCTAssertEqual(canvas.tiles[2].frame.minX, 960 + DisplayCanvas.gap)
    }

    func testDisplaysOfDifferentSizesAreCenteredAndOrderedByPosition() throws {
        // ノートの内蔵画面の左に、大きな外付けの画面を置いた Mac
        let builtIn = DisplayCanvas.Display(id: 1, size: CGSize(width: 1512, height: 982), origin: .zero)
        let external = DisplayCanvas.Display(id: 2, size: CGSize(width: 2560, height: 1440), origin: CGPoint(x: -2560, y: -300))
        let row = try layout([builtIn, external], .row, container: wideMonitor)
        XCTAssertEqual(row.tiles.map(\.id), [2, 1])
        XCTAssertEqual(row.size, CGSize(width: 2560 + DisplayCanvas.gap + 1512, height: 1440))
        XCTAssertEqual(row.tiles[1].frame.midY, 720)
        let column = try layout([builtIn, external], .column, container: wideMonitor)
        XCTAssertEqual(column.size.width, 2560)
        XCTAssertEqual(column.tiles[1].frame.midX, 1280)
    }

    func testSingleAndNoDisplays() throws {
        let single = try layout([left], .focus, container: laptopFullScreen)
        XCTAssertEqual(single.tiles, [DisplayCanvas.Tile(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))])
        XCTAssertEqual(single.size, CGSize(width: 1920, height: 1080))
        XCTAssertNil(DisplayCanvas.layout([], arrangement: .row, container: laptopFullScreen))
        let empty = DisplayCanvas.Display(id: 5, size: .zero, origin: .zero)
        XCTAssertNil(DisplayCanvas.layout([empty], arrangement: .column, container: laptopFullScreen))
    }

    func testLocateFindsTheDisplayAndThePositionInIt() throws {
        let canvas = try layout([left, right], .column, container: laptopFullScreen)
        let top = try XCTUnwrap(canvas.locate(CGPoint(x: 480, y: 270)))
        XCTAssertEqual(top.id, 1)
        XCTAssertEqual(top.position.x, 0.25, accuracy: 0.0001)
        XCTAssertEqual(top.position.y, 0.25, accuracy: 0.0001)
        let bottom = try XCTUnwrap(canvas.locate(CGPoint(x: 1920, y: 1080 + DisplayCanvas.gap + 1080)))
        XCTAssertEqual(bottom.id, 2)
        XCTAssertEqual(bottom.position, CGPoint(x: 1, y: 1))
        XCTAssertEqual(canvas.tile(at: CGPoint(x: 10, y: 1080 + DisplayCanvas.gap + 10))?.id, 2)
    }

    func testLocateTreatsTheGapAndTheOutsideAsTheNearestEdge() throws {
        let canvas = try layout([left, right], .column, container: laptopFullScreen)
        // あいだの上寄り：上のディスプレイの下端
        let upper = try XCTUnwrap(canvas.locate(CGPoint(x: 960, y: 1080 + 4)))
        XCTAssertEqual(upper.id, 1)
        XCTAssertEqual(upper.position, CGPoint(x: 0.5, y: 1))
        XCTAssertNil(canvas.tile(at: CGPoint(x: 960, y: 1080 + 4)))
        // あいだの下寄り：下のディスプレイの上端
        let lower = try XCTUnwrap(canvas.locate(CGPoint(x: 960, y: 1080 + DisplayCanvas.gap - 4)))
        XCTAssertEqual(lower.id, 2)
        XCTAssertEqual(lower.position, CGPoint(x: 0.5, y: 0))
        // キャンバスの外：いちばん近いディスプレイの端
        let outside = try XCTUnwrap(canvas.locate(CGPoint(x: -100, y: -100)))
        XCTAssertEqual(outside.id, 1)
        XCTAssertEqual(outside.position, .zero)
        // 大小の並べ方で、小さいディスプレイの横の空いたところ：小さいディスプレイの端
        let focus = try layout([left, right], .focus, container: laptopFullScreen)
        let beside = try XCTUnwrap(focus.locate(CGPoint(x: 1500, y: 1080 + DisplayCanvas.gap + 270)))
        XCTAssertEqual(beside.id, 2)
        XCTAssertEqual(beside.position.x, 1)
        XCTAssertEqual(beside.position.y, 0.5, accuracy: 0.0001)
    }
}
