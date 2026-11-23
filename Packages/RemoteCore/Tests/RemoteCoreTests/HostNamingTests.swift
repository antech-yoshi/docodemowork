import Network
import XCTest
@testable import RemoteCore

/// 一覧に出す Mac の名前（製品名だけにする）と、接続先の並べ替え
final class HostNamingTests: XCTestCase {
    func testMarketingNameDropsParentheses() {
        XCTAssertEqual(HostNaming.simplified("Mac mini (M6)"), "Mac mini")
        XCTAssertEqual(HostNaming.simplified("MacBook Air (13-inch, M2, 2022)"), "MacBook Air")
        XCTAssertEqual(HostNaming.simplified("MacBook Pro (14-inch, 2021)"), "MacBook Pro")
        XCTAssertEqual(HostNaming.simplified("Mac Studio"), "Mac Studio")
        XCTAssertEqual(HostNaming.simplified("iMac（24インチ, M4）"), "iMac")
        XCTAssertNil(HostNaming.simplified(""))
        XCTAssertNil(HostNaming.simplified("  (M6)"))
    }

    func testModelIdentifierOfOlderMacs() {
        XCTAssertEqual(HostNaming.productName(forModelIdentifier: "Macmini9,1"), "Mac mini")
        XCTAssertEqual(HostNaming.productName(forModelIdentifier: "MacBookAir10,1"), "MacBook Air")
        XCTAssertEqual(HostNaming.productName(forModelIdentifier: "MacBookPro18,3"), "MacBook Pro")
        XCTAssertEqual(HostNaming.productName(forModelIdentifier: "MacBook10,1"), "MacBook")
        XCTAssertEqual(HostNaming.productName(forModelIdentifier: "iMacPro1,1"), "iMac Pro")
        XCTAssertEqual(HostNaming.productName(forModelIdentifier: "iMac21,1"), "iMac")
        XCTAssertEqual(HostNaming.productName(forModelIdentifier: "MacPro7,1"), "Mac Pro")
        // 新しい Mac の ID は製品を表さない
        XCTAssertNil(HostNaming.productName(forModelIdentifier: "Mac18,5"))
        XCTAssertNil(HostNaming.productName(forModelIdentifier: ""))
    }

    func testProductNamePrefersMarketingName() {
        XCTAssertEqual(
            HostNaming.productName(marketingName: "Mac mini (M6)", modelIdentifier: "Mac18,5", computerName: "太郎のノートブックコンピュータ"),
            "Mac mini"
        )
    }

    func testProductNameFallsBackToModelIdentifierThenComputerName() {
        XCTAssertEqual(HostNaming.productName(marketingName: nil, modelIdentifier: "MacBookAir8,1", computerName: "仕事用"), "MacBook Air")
        XCTAssertEqual(HostNaming.productName(marketingName: "", modelIdentifier: "Mac18,5", computerName: " 仕事用 "), "仕事用")
        XCTAssertEqual(HostNaming.productName(marketingName: nil, modelIdentifier: nil, computerName: nil), "Mac")
        XCTAssertEqual(HostNaming.productName(marketingName: nil, modelIdentifier: nil, computerName: "  "), "Mac")
        let long = String(repeating: "あ", count: 100)
        XCTAssertEqual(HostNaming.productName(marketingName: nil, modelIdentifier: nil, computerName: long).count, HostNaming.maxLength)
    }

    /// 古い MagicDNS 名が先頭に残っていた iPhone の登録（MacBook Air のころに登録し、Mac mini に移したあと）
    func testDemotingMovesUnresolvedNameToEnd() {
        let saved = ["old-name.example.ts.net", "100.64.0.10", "fd7a:115c:a1e0::10"]
        XCTAssertEqual(
            ConnectAddresses.demoting(["old-name.example.ts.net"], in: saved),
            ["100.64.0.10", "fd7a:115c:a1e0::10", "old-name.example.ts.net"]
        )
        // 途中にあっても同じ。ほかの順は変えない
        XCTAssertEqual(
            ConnectAddresses.demoting(["old-name.example.ts.net"], in: ["100.64.0.10", "old-name.example.ts.net", "fd7a:115c:a1e0::10"]),
            ["100.64.0.10", "fd7a:115c:a1e0::10", "old-name.example.ts.net"]
        )
    }

    func testDemotingKeepsOrderWhenNothingToMove() {
        let saved = ["100.64.0.10", "fd7a:115c:a1e0::10"]
        XCTAssertEqual(ConnectAddresses.demoting([], in: saved), saved)
        XCTAssertEqual(ConnectAddresses.demoting(["old.example.ts.net"], in: saved), saved)
        XCTAssertEqual(ConnectAddresses.demoting(["a.ts.net"], in: []), [])
        // すでに後ろにある
        XCTAssertEqual(ConnectAddresses.demoting(["b.ts.net"], in: ["100.64.0.10", "b.ts.net"]), ["100.64.0.10", "b.ts.net"])
        // すべて引けなかったことになるなら変えない
        XCTAssertEqual(ConnectAddresses.demoting(["a.ts.net", "b.ts.net"], in: ["a.ts.net", "b.ts.net"]), ["a.ts.net", "b.ts.net"])
    }

    func testNameResolutionFailureIsDetected() {
        XCTAssertTrue(FramedConnectionError.timedOut(.dns(-65554)).isNameResolutionFailure)
        XCTAssertTrue(FramedConnectionError.failed(.dns(-65554)).isNameResolutionFailure)
        // 断られた・届かない・理由なしの時間切れは、接続先そのものは正しいかもしれないので対象にしない
        XCTAssertFalse(FramedConnectionError.timedOut(.posix(.ECONNREFUSED)).isNameResolutionFailure)
        XCTAssertFalse(FramedConnectionError.failed(.posix(.ENETUNREACH)).isNameResolutionFailure)
        XCTAssertFalse(FramedConnectionError.timedOut(nil).isNameResolutionFailure)
        XCTAssertFalse(FramedConnectionError.closed.isNameResolutionFailure)
    }
}
