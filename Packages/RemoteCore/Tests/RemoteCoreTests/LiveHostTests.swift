import Network
import XCTest
@testable import RemoteCore

/// 起動中の Mac ホストに実際に接続する結合テスト（通常はスキップ）。
///
///   DCDW_LIVE_HOST=127.0.0.1 DCDW_LIVE_CODE=123456 swift test --filter LiveHostTests
///
/// ホストは開発用の起動引数（-testPattern YES -allowLoopback YES -autoApprovePairing YES -fixedPairingCode 123456）で起動しておく。
final class LiveHostTests: XCTestCase {
    final class Collector: @unchecked Sendable {
        let lock = NSLock()
        var messages: [WireMessage] = []
        func add(_ m: WireMessage) { lock.lock(); messages.append(m); lock.unlock() }
        var snapshot: [WireMessage] { lock.lock(); defer { lock.unlock() }; return messages }
    }

    func testPairConnectAndStream() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["DCDW_LIVE_HOST"], let code = env["DCDW_LIVE_CODE"] else {
            throw XCTSkip("DCDW_LIVE_HOST / DCDW_LIVE_CODE が未設定")
        }
        let port = UInt16(env["DCDW_LIVE_PORT"] ?? "") ?? RemoteProtocol.defaultPort
        let identity = DeviceIdentity.generate()
        let queue = DispatchQueue(label: "live")

        // 1. ペアリング
        let pairConnection = FramedConnection(host: host, port: port, queue: queue)
        pairConnection.start()
        try await pairConnection.waitUntilReady(timeout: 5)
        let paired = try await ClientHandshake.run(
            connection: pairConnection, identity: identity, deviceName: "結合テスト", deviceModel: "XCTest",
            mode: .pairing(code: code, expectedHostKeyDigest: nil, onVerificationCode: { print("確認コード:", $0) }, onAwaitingApproval: { print("承認待ち") })
        )
        SecureTransport(connection: pairConnection, channel: paired.channel).close(reason: .userDisconnect)
        print("ペアリング成功:", paired.hostName)

        // 2. 登録済み端末として接続
        let connection = FramedConnection(host: host, port: port, queue: queue)
        connection.start()
        try await connection.waitUntilReady(timeout: 5)
        let session = try await ClientHandshake.run(
            connection: connection, identity: identity, deviceName: "結合テスト", deviceModel: "XCTest",
            mode: .session(pinnedHostKey: paired.hostPublicKey)
        )
        let transport = SecureTransport(connection: connection, channel: session.channel)
        let collector = Collector()
        transport.onMessage = { message in
            collector.add(message)
            if case let .videoFrame(frame) = message {
                transport.send(.videoAck(frameNumber: frame.frameNumber))
            }
        }
        transport.start()
        transport.send(.control(.streamSettings(StreamSettings(preset: .saver, audioEnabled: false))))

        // 3. 映像が届くか
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            let frames = collector.snapshot.filter { if case .videoFrame = $0 { return true } else { return false } }
            if frames.count >= 10 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let messages = collector.snapshot
        let configs = messages.compactMap { m -> VideoConfig? in
            if case let .control(.videoConfig(c)) = m { return c }
            return nil
        }
        let frames = messages.compactMap { m -> VideoFrame? in
            if case let .videoFrame(f) = m { return f }
            return nil
        }
        let status = messages.compactMap { m -> HostStatus? in
            if case let .control(.hostStatus(s)) = m { return s }
            return nil
        }
        print("hostStatus:", status.last.map { "\($0.hostName) 画面収録=\($0.screenRecordingGranted) 操作=\($0.accessibilityGranted) ロック=\($0.screenLocked) 警告=\($0.warnings)" } ?? "なし")
        print("videoConfig:", configs.map { "\($0.width)x\($0.height) sets=\($0.parameterSets.count)" })
        print("フレーム数:", frames.count, "先頭キーフレーム:", frames.first?.isKeyframe ?? false, "平均サイズ:", frames.isEmpty ? 0 : frames.map(\.data.count).reduce(0, +) / frames.count)
        XCTAssertFalse(status.isEmpty, "hostStatus が届かない")
        XCTAssertFalse(configs.isEmpty, "videoConfig が届かない")
        XCTAssertGreaterThanOrEqual(frames.count, 10, "映像フレームが十分に届かない")
        XCTAssertEqual(frames.first?.isKeyframe, true, "最初のフレームがキーフレームではない")
        XCTAssertEqual(configs.first?.width, 1280)

        // 4. 入力を送るとポインター位置が返ってくるか（アクセシビリティ未許可でも位置の通知は返る）
        transport.send(.pointerMove(dx: 5, dy: 5))
        transport.send(.pointerAbsolute(x: 0.25, y: 0.75))
        try await Task.sleep(for: .milliseconds(500))
        let cursors = collector.snapshot.compactMap { m -> (Float, Float)? in
            if case let .cursor(x, y) = m { return (x, y) }
            return nil
        }
        print("ポインター位置の通知:", cursors.suffix(2))
        XCTAssertFalse(cursors.isEmpty, "ポインター位置が返ってこない")

        // 5. 画質を変えると新しい設定で送り直されるか
        transport.send(.control(.streamSettings(StreamSettings(preset: .standard, audioEnabled: false))))
        try await Task.sleep(for: .seconds(2))
        let newConfigs = collector.snapshot.compactMap { m -> VideoConfig? in
            if case let .control(.videoConfig(c)) = m { return c }
            return nil
        }
        print("画質変更後:", newConfigs.last.map { "\($0.width)x\($0.height)" } ?? "-")
        XCTAssertEqual(newConfigs.last?.width, 1920)

        // 6. 未登録の鍵では拒否されるか
        let stranger = FramedConnection(host: host, port: port, queue: queue)
        stranger.start()
        try await stranger.waitUntilReady(timeout: 5)
        do {
            _ = try await ClientHandshake.run(
                connection: stranger, identity: .generate(), deviceName: "未登録", deviceModel: "XCTest",
                mode: .session(pinnedHostKey: paired.hostPublicKey)
            )
            XCTFail("未登録端末が接続できてしまった")
        } catch let error as HandshakeError {
            print("未登録端末:", error)
            guard case .rejected(.notPaired, _) = error else { return XCTFail("想定外のエラー \(error)") }
        }
        stranger.cancel()
        transport.close(reason: .userDisconnect)
        try await Task.sleep(for: .milliseconds(300))
    }
}
