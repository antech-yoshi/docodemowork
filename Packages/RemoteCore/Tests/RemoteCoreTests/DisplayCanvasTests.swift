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

    func testFocusColumnShowsOneDisplayLargeAndTheOtherSmallBelow() throws {
        let canvas = try layout([left, right], .focusColumn, container: laptopFullScreen)
        XCTAssertEqual(canvas.placement, .focusColumn)
        XCTAssertEqual(canvas.focus, 1, "選んでいなければ左のディスプレイを大きく映す")
        XCTAssertEqual(canvas.tiles[0], DisplayCanvas.Tile(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
        XCTAssertEqual(canvas.tiles[1], DisplayCanvas.Tile(id: 2, frame: CGRect(
            x: 480, y: 1080 + DisplayCanvas.gap, width: 960, height: 540
        )), "小さいディスプレイは左右の中央")
        XCTAssertEqual(canvas.size, CGSize(width: 1920, height: 1080 + DisplayCanvas.gap + 540))
        // 大きく映すディスプレイは、左右に並べたときより 4 割以上大きい
        let row = try layout([left, right], .row, container: laptopFullScreen)
        XCTAssertGreaterThan(try shownWidth(canvas, 1, in: laptopFullScreen), try shownWidth(row, 1, in: laptopFullScreen) * 1.4)
    }

    func testFocusRowShowsOneDisplayLargeAndTheOtherSmallBeside() throws {
        let canvas = try layout([left, right], .focusRow, container: laptopFullScreen)
        XCTAssertEqual(canvas.placement, .focusRow, "縦に余裕のある画面でも、選んだとおり左右に並べる")
        XCTAssertEqual(canvas.focus, 1)
        XCTAssertEqual(canvas.tiles[0], DisplayCanvas.Tile(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
        XCTAssertEqual(canvas.tiles[1], DisplayCanvas.Tile(id: 2, frame: CGRect(
            x: 1920 + DisplayCanvas.gap, y: 270, width: 960, height: 540
        )), "小さいディスプレイは上下の中央")
        XCTAssertEqual(canvas.size, CGSize(width: 1920 + DisplayCanvas.gap + 960, height: 1080))
        // 大きく映すディスプレイは、左右に同じ大きさで並べたときより 3 割以上大きい
        let row = try layout([left, right], .row, container: laptopFullScreen)
        XCTAssertGreaterThan(try shownWidth(canvas, 1, in: laptopFullScreen), try shownWidth(row, 1, in: laptopFullScreen) * 1.3)
    }

    func testChoosingAnotherDisplayEnlargesItWithoutChangingPlaces() throws {
        // 左右：右のディスプレイは右のまま大きくなる
        let row = try layout([left, right], .focusRow, focus: 2, container: laptopFullScreen)
        XCTAssertEqual(row.focus, 2)
        XCTAssertEqual(row.tiles, [
            DisplayCanvas.Tile(id: 1, frame: CGRect(x: 0, y: 270, width: 960, height: 540)),
            DisplayCanvas.Tile(id: 2, frame: CGRect(x: 960 + DisplayCanvas.gap, y: 0, width: 1920, height: 1080)),
        ])
        // 上下：下のディスプレイは下のまま大きくなる
        let column = try layout([left, right], .focusColumn, focus: 2, container: laptopFullScreen)
        XCTAssertEqual(column.focus, 2)
        XCTAssertEqual(column.tiles, [
            DisplayCanvas.Tile(id: 1, frame: CGRect(x: 480, y: 0, width: 960, height: 540)),
            DisplayCanvas.Tile(id: 2, frame: CGRect(x: 0, y: 540 + DisplayCanvas.gap, width: 1920, height: 1080)),
        ])
        for arrangement in [DisplayCanvas.Arrangement.focusRow, .focusColumn] {
            let before = try layout([left, right], arrangement, focus: 1, container: laptopFullScreen)
            let after = try layout([left, right], arrangement, focus: 2, container: laptopFullScreen)
            XCTAssertEqual(before.size, after.size, "同じ大きさのディスプレイなら、全体の大きさ（ウインドウの形）も変わらない")
            // 押したところ（小さかったときの範囲）は、大きくなったあともそのディスプレイの上にある
            let pressed = try XCTUnwrap(before.tiles.first { $0.id == 2 }).frame
            let enlarged = try XCTUnwrap(after.tiles.first { $0.id == 2 }).frame
            XCTAssertTrue(enlarged.contains(pressed))
            // 見つからないディスプレイを選んでいたら、左のディスプレイ
            XCTAssertEqual(try layout([left, right], arrangement, focus: 99, container: laptopFullScreen).focus, 1)
        }
    }

    func testFocusWithThreeDisplaysKeepsTheirOrder() throws {
        let third = DisplayCanvas.Display(id: 3, size: CGSize(width: 1920, height: 1080), origin: CGPoint(x: 3840, y: 0))
        let row = try layout([third, left, right], .focusRow, focus: 2, container: laptopFullScreen)
        XCTAssertEqual(row.tiles.map(\.id), [1, 2, 3])
        XCTAssertEqual(row.tiles.map(\.frame.minX), [0, 960 + DisplayCanvas.gap, 960 + 1920 + DisplayCanvas.gap * 2])
        XCTAssertEqual(row.tiles.map(\.frame.width), [960, 1920, 960])
        XCTAssertEqual(row.size, CGSize(width: 3840 + DisplayCanvas.gap * 2, height: 1080))
        let column = try layout([third, left, right], .focusColumn, focus: 3, container: laptopFullScreen)
        XCTAssertEqual(column.tiles.map(\.id), [1, 2, 3])
        XCTAssertEqual(column.tiles.map(\.frame.height), [540, 540, 1080])
        XCTAssertEqual(column.size, CGSize(width: 1920, height: 2160 + DisplayCanvas.gap * 2))
    }

    func testTheOldFocusSettingBecomesTheVerticalOne() {
        // 左右と上下に分ける前に「大小に並べる」を選んでいた設定は、上下の大小として読む
        XCTAssertEqual(DisplayCanvas.Arrangement(rawValue: "focus"), .focusColumn)
        XCTAssertEqual(DisplayCanvas.Arrangement(rawValue: "focusRow"), .focusRow)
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
        for arrangement in DisplayCanvas.Arrangement.allCases {
            let single = try layout([left], arrangement, container: laptopFullScreen)
            XCTAssertEqual(single.tiles, [DisplayCanvas.Tile(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))])
            XCTAssertEqual(single.size, CGSize(width: 1920, height: 1080))
            XCTAssertNil(single.focus)
        }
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
        let focus = try layout([left, right], .focusColumn, container: laptopFullScreen)
        let beside = try XCTUnwrap(focus.locate(CGPoint(x: 1500, y: 1080 + DisplayCanvas.gap + 270)))
        XCTAssertEqual(beside.id, 2)
        XCTAssertEqual(beside.position.x, 1)
        XCTAssertEqual(beside.position.y, 0.5, accuracy: 0.0001)
    }
}
