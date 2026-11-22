// swift-tools-version: 5.10
// iPhone 版・Mac 版のクライアントと Mac ホストで共有する通信・暗号・入力処理。
// プラットフォーム依存の UI / 画面取得 / 入力注入は各アプリ側に置く。
import PackageDescription

let package = Package(
    name: "RemoteCore",
    platforms: [.iOS("26.0"), .macOS(.v14)],
    products: [
        .library(name: "RemoteCore", targets: ["RemoteCore"]),
    ],
    targets: [
        .target(name: "RemoteCore"),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
    ]
)
