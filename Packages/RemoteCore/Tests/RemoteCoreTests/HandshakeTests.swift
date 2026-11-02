import Network
import XCTest
@testable import RemoteCore

/// 127.0.0.1 上で実際の TCP 接続を張ってハンドシェイクと暗号化通信路を確認する
final class HandshakeTests: XCTestCase {
    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    final class LoopbackServer: @unchecked Sendable {
        let listener: NWListener
        let queue = DispatchQueue(label: "test.server")
        var onConnection: ((FramedConnection) -> Void)?

        init() throws {
            let params = FramedConnection.tcpParameters()
            params.requiredInterfaceType = .loopback
            listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                let framed = FramedConnection(connection: conn, queue: self.queue)
                framed.start()
                self.onConnection?(framed)
            }
        }

        func start() async throws -> UInt16 {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
                var resumed = false
                listener.stateUpdateHandler = { [weak self] state in
                    guard !resumed else { return }
                    switch state {
                    case .ready:
                        resumed = true
                        cont.resume(returning: self?.listener.port?.rawValue ?? 0)
                    case let .failed(error):
                        resumed = true
                        cont.resume(throwing: error)
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
        }

        func stop() { listener.cancel() }
    }

    struct Scenario {
        var paired: Set<Data> = []
        var expired: Set<Data> = []
        var pairingCode: String?
        var approve = true
    }

    private func runHandshake(
        scenario: Scenario,
        clientIdentity: DeviceIdentity,
        hostIdentity: DeviceIdentity,
        mode: ClientHandshakeMode
    ) async throws -> (client: Result<ClientHandshakeOutcome, Error>, server: Result<ServerHandshakeOutcome, Error>, approvals: [PairingApprovalRequest]) {
        let server = try LoopbackServer()
        let port = try await server.start()
        defer { server.stop() }

        let approvals = Box<[PairingApprovalRequest]>([])
        let policy = ServerHandshakePolicy(
            isAllowed: { _ in true },
            lookupDevice: { key in
                if scenario.expired.contains(key) { return .expired }
                return scenario.paired.contains(key) ? .paired : .notPaired
            },
            currentPairingCode: { scenario.pairingCode },
            approvePairing: { request in
                approvals.value.append(request)
                return scenario.approve
            },
            recordFailure: { _, _ in }
        )

        let serverResult = Box<Result<ServerHandshakeOutcome, Error>?>(nil)
        let serverDone = expectation(description: "server")
        server.onConnection = { conn in
            Task {
                do {
                    let outcome = try await ServerHandshake.run(connection: conn, identity: hostIdentity, hostName: "Test Mac", policy: policy)
                    serverResult.value = .success(outcome)
                } catch {
                    serverResult.value = .failure(error)
                }
                serverDone.fulfill()
            }
        }

        let client = FramedConnection(host: "127.0.0.1", port: port, queue: DispatchQueue(label: "test.client"))
        client.start()
        try await client.waitUntilReady(timeout: 5)
        let clientResult: Result<ClientHandshakeOutcome, Error>
        do {
            clientResult = .success(try await ClientHandshake.run(
                connection: client, identity: clientIdentity, deviceName: "Test iPhone", deviceModel: "iPhone18,1", mode: mode
            ))
        } catch {
            clientResult = .failure(error)
            // サーバー側の待ちを早く終わらせる
            client.cancel()
        }
        await fulfillment(of: [serverDone], timeout: 10)
        client.cancel()
        return (clientResult, try XCTUnwrap(serverResult.value), approvals.value)
    }

    func testPairedSessionEstablishesEncryptedChannel() async throws {
        let clientID = DeviceIdentity.generate()
        let hostID = DeviceIdentity.generate()
        let server = try LoopbackServer()
        let port = try await server.start()
        defer { server.stop() }

        let policy = ServerHandshakePolicy(
            isAllowed: { _ in true },
            lookupDevice: { $0 == clientID.publicKey ? .paired : .notPaired },
            currentPairingCode: { nil },
            approvePairing: { _ in false },
            recordFailure: { _, _ in }
        )

        let received = expectation(description: "server received text")
        let echoed = expectation(description: "client received echo")
        let serverTransport = Box<SecureTransport?>(nil)
        server.onConnection = { conn in
            Task {
                let outcome = try await ServerHandshake.run(connection: conn, identity: hostID, hostName: "Test Mac", policy: policy)
                XCTAssertEqual(outcome.clientPublicKey, clientID.publicKey)
                XCTAssertEqual(outcome.deviceName, "Test iPhone")
                let transport = SecureTransport(connection: conn, channel: outcome.channel)
                serverTransport.value = transport
                transport.onMessage = { message in
                    if case .control(.text("こんにちは")) = message {
                        received.fulfill()
                        transport.send(.videoFrame(VideoFrame(frameNumber: 1, ptsMicros: 2, isKeyframe: true, data: Data(repeating: 0xAB, count: 300_000))))
                    }
                }
                transport.start()
            }
        }

        let client = FramedConnection(host: "127.0.0.1", port: port, queue: DispatchQueue(label: "test.client"))
        client.start()
        try await client.waitUntilReady(timeout: 5)
        let outcome = try await ClientHandshake.run(
            connection: client, identity: clientID, deviceName: "Test iPhone", deviceModel: "iPhone18,1",
            mode: .session(pinnedHostKey: hostID.publicKey)
        )
        XCTAssertEqual(outcome.hostName, "Test Mac")
        let transport = SecureTransport(connection: client, channel: outcome.channel)
        transport.onMessage = { message in
            if case let .videoFrame(frame) = message, frame.data.count == 300_000, frame.isKeyframe {
                echoed.fulfill()
            }
        }
        transport.start()
        transport.send(.control(.text("こんにちは")))
        await fulfillment(of: [received, echoed], timeout: 10)
        transport.close(reason: .userDisconnect)
        serverTransport.value?.close(reason: nil)
    }

    func testUnpairedDeviceIsRejected() async throws {
        let hostID = DeviceIdentity.generate()
        let result = try await runHandshake(
            scenario: Scenario(),
            clientIdentity: .generate(),
            hostIdentity: hostID,
            mode: .session(pinnedHostKey: hostID.publicKey)
        )
        guard case let .failure(error) = result.client, case .rejected(.notPaired, _)? = error as? HandshakeError else {
            return XCTFail("未登録端末が拒否されていない: \(result.client)")
        }
        XCTAssertThrowsError(try result.server.get())
    }

    func testExpiredDeviceIsRejected() async throws {
        let clientID = DeviceIdentity.generate()
        let hostID = DeviceIdentity.generate()
        let result = try await runHandshake(
            scenario: Scenario(expired: [clientID.publicKey]),
            clientIdentity: clientID,
            hostIdentity: hostID,
            mode: .session(pinnedHostKey: hostID.publicKey)
        )
        guard case let .failure(error) = result.client, case .rejected(.expired, _)? = error as? HandshakeError else {
            return XCTFail("期限切れが拒否されていない: \(result.client)")
        }
    }

    func testHostKeyMismatchIsDetected() async throws {
        let clientID = DeviceIdentity.generate()
        let result = try await runHandshake(
            scenario: Scenario(paired: [clientID.publicKey]),
            clientIdentity: clientID,
            hostIdentity: .generate(),
            mode: .session(pinnedHostKey: DeviceIdentity.generate().publicKey)
        )
        guard case let .failure(error) = result.client else { return XCTFail("別の Mac に接続できてしまった") }
        XCTAssertEqual(error as? HandshakeError, .hostKeyMismatch)
    }

    func testPairingWithCodeAndApproval() async throws {
        let hostID = DeviceIdentity.generate()
        let shownCode = Box<String?>(nil)
        let waited = Box(false)
        let result = try await runHandshake(
            scenario: Scenario(pairingCode: "482913"),
            clientIdentity: .generate(),
            hostIdentity: hostID,
            mode: .pairing(
                code: "482 913",
                expectedHostKeyDigest: hostID.publicKeyDigest,
                onVerificationCode: { shownCode.value = $0 },
                onAwaitingApproval: { waited.value = true }
            )
        )
        let client = try result.client.get()
        let server = try result.server.get()
        XCTAssertEqual(client.hostPublicKey, hostID.publicKey)
        XCTAssertTrue(server.isNewPairing)
        XCTAssertTrue(waited.value)
        XCTAssertEqual(result.approvals.count, 1)
        XCTAssertEqual(result.approvals.first?.verificationCode, shownCode.value)
    }

    func testPairingWithWrongCodeFails() async throws {
        let hostID = DeviceIdentity.generate()
        let result = try await runHandshake(
            scenario: Scenario(pairingCode: "482913"),
            clientIdentity: .generate(),
            hostIdentity: hostID,
            mode: .pairing(code: "000000", expectedHostKeyDigest: nil, onVerificationCode: { _ in }, onAwaitingApproval: {})
        )
        guard case let .failure(error) = result.client, case .rejected(.badPairingCode, _)? = error as? HandshakeError else {
            return XCTFail("誤ったコードで登録できてしまった")
        }
        XCTAssertTrue(result.approvals.isEmpty)
    }

    func testPairingRejectedOnMac() async throws {
        let hostID = DeviceIdentity.generate()
        let result = try await runHandshake(
            scenario: Scenario(pairingCode: "111111", approve: false),
            clientIdentity: .generate(),
            hostIdentity: hostID,
            mode: .pairing(code: "111111", expectedHostKeyDigest: nil, onVerificationCode: { _ in }, onAwaitingApproval: {})
        )
        guard case let .failure(error) = result.client, case .rejected(.rejectedByUser, _)? = error as? HandshakeError else {
            return XCTFail("拒否が伝わっていない")
        }
    }

    func testPairingClosedOnMac() async throws {
        let hostID = DeviceIdentity.generate()
        let result = try await runHandshake(
            scenario: Scenario(pairingCode: nil),
            clientIdentity: .generate(),
            hostIdentity: hostID,
            mode: .pairing(code: "111111", expectedHostKeyDigest: nil, onVerificationCode: { _ in }, onAwaitingApproval: {})
        )
        guard case let .failure(error) = result.client, case .rejected(.pairingClosed, _)? = error as? HandshakeError else {
            return XCTFail("受付停止中に登録できてしまった")
        }
    }

    func testPairingDetectsUnexpectedHostKey() async throws {
        let result = try await runHandshake(
            scenario: Scenario(pairingCode: "111111"),
            clientIdentity: .generate(),
            hostIdentity: .generate(),
            mode: .pairing(code: "111111", expectedHostKeyDigest: DeviceIdentity.generate().publicKeyDigest, onVerificationCode: { _ in }, onAwaitingApproval: {})
        )
        guard case let .failure(error) = result.client else { return XCTFail("QR と違う Mac に登録できてしまった") }
        XCTAssertEqual(error as? HandshakeError, .hostKeyMismatch)
    }
}
