import XCTest
@testable import RemoteCore

/// 解像度の候補選び。モードの一覧は実際の Mac（外部ディスプレイと MacBook の内蔵ディスプレイ）から取ったもの。
final class ResolutionTests: XCTestCase {
    private func m(_ id: Int32, _ width: Int, _ height: Int, _ pixelWidth: Int, _ hz: Double, gui: Bool = true) -> DisplayModeSummary {
        DisplayModeSummary(id: id, width: width, height: height, pixelWidth: pixelWidth, refreshRate: hz, usableForDesktop: gui)
    }

    func testExternalFullHDDisplay() {
        let original = m(31, 1920, 1080, 1920, 60)
        let modes = [
            original, m(32, 1920, 1080, 1920, 50), m(30, 1680, 1050, 1680, 60),
            m(26, 1600, 900, 1600, 60), m(27, 1600, 900, 1600, 50), m(82, 1600, 900, 1600, 60, gui: false),
            m(22, 1344, 756, 1344, 60), m(23, 1344, 756, 1344, 50), m(24, 1344, 1008, 1344, 60),
            m(17, 1280, 720, 1280, 50), m(16, 1280, 720, 1280, 60), m(80, 1280, 720, 1280, 60, gui: false), m(18, 1280, 800, 1280, 60),
            m(11, 1024, 576, 1024, 60), m(10, 1024, 576, 2048, 60), m(12, 1024, 576, 2048, 50), m(14, 1024, 768, 1024, 60),
            m(6, 960, 540, 1920, 60), m(0, 800, 600, 800, 75),
        ]
        let selected = ResolutionCandidates.select(from: modes, original: original)
        // 16:9 で 1024 以上のものだけ。1024×576 は Retina（2048 ピクセル）の方を、同じ大きさは元と同じ 60Hz を使う
        XCTAssertEqual(selected.map(\.id), [26, 22, 16, 10])
        XCTAssertEqual(selected.map(\.resolution.label), ["1600×900", "1344×756", "1280×720", "1024×576"])
    }

    func testBuiltInRetinaDisplay() {
        let original = m(6, 1470, 956, 2940, 60)
        let modes = [
            m(12, 2560, 1600, 2560, 60), m(8, 1710, 1112, 3420, 60), m(5, 1470, 918, 2940, 60), original,
            m(3, 1280, 800, 2560, 60), m(4, 1280, 832, 2560, 60), m(1, 1024, 640, 2048, 60), m(2, 1024, 666, 2048, 60),
            m(0, 960, 600, 1920, 60),
        ]
        // ノッチを避ける 16:10 のモードは縦横比が違うので選ばない
        XCTAssertEqual(ResolutionCandidates.select(from: modes, original: original).map(\.id), [4, 2])
    }

    func testNothingSmallerToOffer() {
        let original = m(1, 1024, 640, 2048, 60)
        XCTAssertTrue(ResolutionCandidates.select(from: [original, m(0, 960, 600, 1920, 60)], original: original).isEmpty)
    }
}
