@testable import RemoteCore
import XCTest

final class LanguageKeyGuardTests: XCTestCase {
    /// 単独で押して離した修飾キーだけ、「離す」を待つ
    func testHoldsReleaseOfLoneModifier() {
        var guardian = LanguageKeyGuard()
        guardian.modifierPressed(MacKey.rightCommand)
        XCTAssertNil(guardian.pendingRelease)
        XCTAssertTrue(guardian.modifierReleased(MacKey.rightCommand, othersHeld: false))
        XCTAssertEqual(guardian.pendingRelease, MacKey.rightCommand)
        XCTAssertEqual(guardian.takePendingRelease(), MacKey.rightCommand)
        XCTAssertNil(guardian.takePendingRelease(), "2回は送らない")
    }

    /// ⌘C や ⌘クリックのように、ほかの操作に使った修飾キーは待たずに離す
    func testDoesNotHoldReleaseAfterShortcut() {
        var guardian = LanguageKeyGuard()
        guardian.modifierPressed(MacKey.command)
        guardian.interrupted()
        XCTAssertFalse(guardian.modifierReleased(MacKey.command, othersHeld: false))
        XCTAssertNil(guardian.pendingRelease)
    }

    /// 修飾キーを2つ使ったときは、どちらの「離す」も待たない
    func testDoesNotHoldReleaseWithOtherModifiers() {
        var guardian = LanguageKeyGuard()
        guardian.modifierPressed(MacKey.command)
        guardian.modifierPressed(MacKey.shift)
        XCTAssertFalse(guardian.modifierReleased(MacKey.shift, othersHeld: true))
        XCTAssertFalse(guardian.modifierReleased(MacKey.command, othersHeld: false))
        XCTAssertNil(guardian.pendingRelease)
    }

    /// 英数・かなを押したままのあいだの繰り返しは捨て、押し直した分は通す（2度押しでの再変換は使える）
    func testDropsRepeatedLanguageKey() {
        var guardian = LanguageKeyGuard()
        XCTAssertTrue(guardian.acceptsKeyDown(MacKey.jisKana, at: 10))
        XCTAssertFalse(guardian.acceptsKeyDown(MacKey.jisKana, at: 10.25))
        XCTAssertFalse(guardian.acceptsKeyDown(MacKey.jisKana, at: 10.28))
        XCTAssertTrue(guardian.acceptsKeyDown(MacKey.jisEisu, at: 10.29), "別のキーは別に数える")
        guardian.keyReleased(MacKey.jisKana)
        XCTAssertTrue(guardian.acceptsKeyDown(MacKey.jisKana, at: 10.4))
    }

    /// 離したことが届かなくても、そのキーが効かないままにならない
    func testLanguageKeyRecoversFromLostRelease() {
        var guardian = LanguageKeyGuard()
        XCTAssertTrue(guardian.acceptsKeyDown(MacKey.jisKana, at: 10))
        XCTAssertTrue(guardian.acceptsKeyDown(MacKey.jisKana, at: 13))
    }

    /// ほかのキーの繰り返しは、今までどおり通す
    func testOtherKeysRepeat() {
        var guardian = LanguageKeyGuard()
        XCTAssertTrue(guardian.acceptsKeyDown(MacKey.delete, at: 10))
        XCTAssertTrue(guardian.acceptsKeyDown(MacKey.delete, at: 10.03))
    }
}
