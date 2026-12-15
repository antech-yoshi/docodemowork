import XCTest
@testable import RemoteCore

/// Mac 版の「アップデートを確認」で、GitHub の Release から新しい版を選ぶところ
final class ReleaseFeedTests: XCTestCase {
    // MARK: - 版の番号

    func testBuildFromCommitDateComparesByDateAndTime() throws {
        let morning = try XCTUnwrap(AppBuild("20261214.063012"))
        let evening = try XCTUnwrap(AppBuild("20261214.130000"))
        let nextDay = try XCTUnwrap(AppBuild("20261215.000001"))
        XCTAssertLessThan(morning, evening)
        XCTAssertLessThan(evening, nextDay)
        XCTAssertEqual(morning, AppBuild("20261214.063012"))
        // 時刻の先頭の 0 で桁が減っても、数として比べる（063012 < 130000）
        XCTAssertEqual(morning.components, [20261214, 63012])
    }

    func testDevelopmentBuildIsOlderThanAnyRelease() throws {
        let development = try XCTUnwrap(AppBuild("1"))
        XCTAssertLessThan(development, try XCTUnwrap(AppBuild("20261214.063012")))
        XCTAssertNil(development.date)
        // 足りない桁は 0 とみなす
        XCTAssertEqual(AppBuild("1"), AppBuild("1.0"))
    }

    func testBuildRejectsTextThatIsNotNumbers() {
        for text in ["", "abc", "1..2", "1.2.3.4", ".1", "1.", "1.a", "-1", "１２", "1 .2", "1234567890123"] {
            XCTAssertNil(AppBuild(text), text)
        }
    }

    func testBuildDateIsTheCommitTimeInUTC() throws {
        let build = try XCTUnwrap(AppBuild("20261214.063012"))
        let date = try XCTUnwrap(build.date)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second], [2026, 12, 14, 15, 30, 12])
    }

    // MARK: - Release の一覧から選ぶ

    private func release(
        tag: String, name: String? = nil, body: String? = "- 変わったこと", draft: Bool = false, prerelease: Bool = false,
        asset: String? = ReleaseFeed.assetName, state: String = "uploaded", id: Int = 1
    ) -> [String: Any] {
        var assets: [[String: Any]] = []
        if let asset {
            assets.append([
                "id": id, "name": asset, "size": 2_280_367, "state": state,
                "url": "https://api.github.com/repos/example/docodemowork/releases/assets/\(id)",
                "browser_download_url": "https://github.com/example/docodemowork/releases/download/\(tag)/\(asset)",
            ])
        }
        var release: [String: Any] = [
            "tag_name": tag, "draft": draft, "prerelease": prerelease, "assets": assets,
            "published_at": "2026-12-14T06:40:00Z",
            "html_url": "https://github.com/example/docodemowork/releases/tag/\(tag)",
        ]
        release["name"] = name
        release["body"] = body
        return release
    }

    private func response(_ releases: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: releases)
    }

    func testPicksTheNewestMacReleaseWithTheZip() throws {
        let data = try response([
            release(tag: "mac-20261213.131539", id: 1),
            release(tag: "mac-20261214.063012", name: "Mac 版 12月14日", body: "- アップデートを確認\n- 並べ方", id: 2),
            release(tag: "host-20261215.000000", id: 3),
            release(tag: "mac-20261216.000000", draft: true, id: 4),
            release(tag: "mac-20261217.000000", prerelease: true, id: 5),
            release(tag: "mac-20261218.000000", asset: "other.zip", id: 6),
            release(tag: "mac-20261219.000000", state: "starter", id: 7),
            release(tag: "mac-latest", id: 8),
        ])
        let newest = try XCTUnwrap(ReleaseFeed.newestRelease(inGitHubResponse: data))
        XCTAssertEqual(newest.tag, "mac-20261214.063012")
        XCTAssertEqual(newest.build, AppBuild("20261214.063012"))
        XCTAssertEqual(newest.title, "Mac 版 12月14日")
        XCTAssertEqual(newest.notes, "- アップデートを確認\n- 並べ方")
        XCTAssertEqual(newest.assetURL.absoluteString, "https://api.github.com/repos/example/docodemowork/releases/assets/2")
        XCTAssertEqual(newest.assetSize, 2_280_367)
        XCTAssertEqual(newest.pageURL?.absoluteString, "https://github.com/example/docodemowork/releases/tag/mac-20261214.063012")
        XCTAssertNotNil(newest.publishedAt)
    }

    func testOffersOnlyAReleaseNewerThanTheRunningApp() throws {
        let data = try response([release(tag: "mac-20261214.063012")])
        XCTAssertNotNil(try ReleaseFeed.update(inGitHubResponse: data, current: AppBuild("20261213.131539")))
        XCTAssertNil(try ReleaseFeed.update(inGitHubResponse: data, current: AppBuild("20261214.063012")))
        XCTAssertNil(try ReleaseFeed.update(inGitHubResponse: data, current: AppBuild("20261215.000000")))
        // 版の番号が読めない開発版には、いちばん新しい版を出す
        XCTAssertNotNil(try ReleaseFeed.update(inGitHubResponse: data, current: nil))
    }

    func testEmptyTitleFallsBackToTheTag() throws {
        let data = try response([release(tag: "mac-20261214.063012", name: "  ", body: nil)])
        let newest = try XCTUnwrap(ReleaseFeed.newestRelease(inGitHubResponse: data))
        XCTAssertEqual(newest.title, "mac-20261214.063012")
        XCTAssertEqual(newest.notes, "")
    }

    func testNoMacReleaseMeansNoUpdate() throws {
        XCTAssertNil(try ReleaseFeed.newestRelease(inGitHubResponse: response([])))
        XCTAssertNil(try ReleaseFeed.newestRelease(inGitHubResponse: response([release(tag: "v1.0")])))
    }

    func testAnErrorResponseIsNotAList() {
        // 権限のないトークンなどで返ってくる形
        let error = Data(#"{"message":"Not Found","documentation_url":"https://docs.github.com/rest"}"#.utf8)
        XCTAssertThrowsError(try ReleaseFeed.newestRelease(inGitHubResponse: error)) {
            XCTAssertEqual($0 as? ReleaseFeed.FeedError, .invalidResponse)
        }
    }

    // MARK: - リポジトリと URL

    func testRepositoryMustBeOwnerSlashName() {
        XCTAssertTrue(ReleaseFeed.isValidRepository("example/docodemowork"))
        XCTAssertTrue(ReleaseFeed.isValidRepository("ex-ample_1/docodemo.work"))
        for text in ["", "docodemowork", "example/", "/docodemowork", "a/b/c", "example/..", "ex ample/x", "例/x", "a/b?c=1"] {
            XCTAssertFalse(ReleaseFeed.isValidRepository(text), text)
        }
    }

    func testReleasesURL() throws {
        let url = try XCTUnwrap(ReleaseFeed.releasesURL(repository: "example/docodemowork"))
        XCTAssertEqual(url.absoluteString, "https://api.github.com/repos/example/docodemowork/releases?per_page=30")
        let local = try XCTUnwrap(ReleaseFeed.releasesURL(repository: "example/docodemowork", api: URL(string: "http://127.0.0.1:47811")!))
        XCTAssertEqual(local.absoluteString, "http://127.0.0.1:47811/repos/example/docodemowork/releases?per_page=30")
        XCTAssertNil(ReleaseFeed.releasesURL(repository: "example"))
    }

    // MARK: - zip の中身

    func testArchiveMayContainOnlyTheApp() {
        for path in ["DocodemoWork.app/", "DocodemoWork.app/Contents/Info.plist", "DocodemoWork.app/Contents/MacOS/DocodemoWork"] {
            XCTAssertTrue(ReleaseFeed.isAcceptableArchiveEntry(path), path)
        }
        for path in [
            "", "/DocodemoWork.app/Contents/Info.plist", "DocodemoWork.app/../evil", "DocodemoWork.app/Contents/../../evil",
            "../DocodemoWork.app/Contents", "Other.app/Contents/Info.plist", "__MACOSX/DocodemoWork.app/._Info.plist",
            "DocodemoWork.app\\..\\evil", "DocodemoWork.app/./Contents",
        ] {
            XCTAssertFalse(ReleaseFeed.isAcceptableArchiveEntry(path), path)
        }
    }
}
