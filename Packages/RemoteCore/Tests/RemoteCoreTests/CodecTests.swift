import CryptoKit
import XCTest
@testable import RemoteCore

final class CodecTests: XCTestCase {
    func testByteReaderHandlesSlices() throws {
        var w = ByteWriter()
        w.u8(0xAA)
        w.u16(0x1234)
        w.u32(0xDEAD_BEEF)
        w.u64(0x0102_0304_0506_0708)
        w.f32(1.5)
        w.f64(-2.25)
        w.string("日本語テキスト")
        w.bytes(Data([1, 2, 3]))
        let padded = Data([9, 9, 9]) + w.data
        let slice = padded[3...]
        var r = ByteReader(slice)
        XCTAssertEqual(try r.u8(), 0xAA)
        XCTAssertEqual(try r.u16(), 0x1234)
        XCTAssertEqual(try r.u32(), 0xDEAD_BEEF)
        XCTAssertEqual(try r.u64(), 0x0102_0304_0506_0708)
        XCTAssertEqual(try r.f32(), 1.5)
        XCTAssertEqual(try r.f64(), -2.25)
        XCTAssertEqual(try r.string(), "日本語テキスト")
        XCTAssertEqual(try r.bytes(), Data([1, 2, 3]))
        XCTAssertTrue(r.isAtEnd)
        XCTAssertThrowsError(try r.u8())
    }

    func testWireMessagesRoundTrip() throws {
        let status = HostStatus(
            hostName: "Mac mini", osVersion: "26.1", screenRecordingGranted: true, accessibilityGranted: false,
            screenLocked: false, displayAsleep: false,
            displays: [DisplayInfo(id: 1, name: "Studio Display", width: 2560, height: 1440, scale: 2, isMain: true)],
            activeDisplayID: 1, clipboardAllowed: true, unlockAllowed: true, warnings: [.spacesShortcutDisabled]
        )
        var newerStatus = status
        newerStatus.features = HostFeature.allCases.map(\.rawValue)
        newerStatus.resolution = ResolutionChoice(
            original: DisplayResolution(width: 1920, height: 1080),
            options: [DisplayResolution(width: 1600, height: 900), DisplayResolution(width: 1280, height: 720)],
            current: DisplayResolution(width: 1280, height: 720)
        )
        newerStatus.showsAllDisplays = true
        // ディスプレイごとに別の映像を送っているとき
        var separateStatus = status
        separateStatus.displays = [
            DisplayInfo(id: 1, name: "Studio Display", width: 2560, height: 1440, scale: 2, isMain: true, x: 0, y: 0),
            DisplayInfo(id: 2, name: "Second", width: 1920, height: 1080, scale: 1, isMain: false, x: -1920, y: 180),
        ]
        separateStatus.features = HostFeature.allCases.map(\.rawValue)
        separateStatus.separateDisplayIDs = [2, 1]
        let messages: [WireMessage] = [
            .pointerMove(dx: 1.25, dy: -3.5),
            .pointerAbsolute(x: 0.5, y: 0.25),
            .pointerOnDisplay(displayID: 4_000_000_001, x: 0.75, y: 0.125),
            .mouseButton(.right, isDown: true, modifiers: [.command, .shift]),
            .scroll(dx: 0, dy: 12.5, phase: .began),
            .key(code: MacKey.c, isDown: false, modifiers: .command),
            .videoAck(frameNumber: 42),
            .ping(sequence: 7, time: 123_456_789),
            .pong(sequence: 7, time: 123_456_789),
            .cursor(x: 0.1, y: 0.9),
            .videoFrame(VideoFrame(frameNumber: 3, ptsMicros: 99, isKeyframe: true, data: Data(repeating: 7, count: 1000))),
            .videoFrame(VideoFrame(frameNumber: 4, ptsMicros: 100, isKeyframe: true, data: Data(repeating: 8, count: 10), stream: 1)),
            .videoFrame(VideoFrame(frameNumber: 5, ptsMicros: 101, isKeyframe: false, data: Data(repeating: 9, count: 10), stream: 5)),
            .audioPacket(AudioPacket(sequence: 5, ptsMicros: 77, data: Data([1, 2, 3]))),
            .control(.text("こんにちは")),
            .control(.keyCombo(KeyCombo(keyCode: MacKey.v, modifiers: .command))),
            .control(.systemAction(.missionControl)),
            .control(.streamSettings(StreamSettings(preset: .saver, audioEnabled: true))),
            .control(.scrollFling(vx: 100, vy: -200)),
            .control(.hostStatus(status)),
            .control(.videoConfig(VideoConfig(displayID: 1, width: 1920, height: 1080, parameterSets: [Data([0x67, 1]), Data([0x68, 2])]))),
            .control(.audioConfig(AudioConfig(sampleRate: 48000, channels: 2, framesPerPacket: 1024, magicCookie: Data([1])))),
            .control(.notice(Notice(.warning, "注意"))),
            .control(.bye(.userDisconnect)),
            .control(.unlock(password: "p@ss")),
            .control(.releaseAll),
            .control(.systemAction(.maximizeWindow)),
            .control(.setResolution(DisplayResolution(width: 1280, height: 720))),
            .control(.setResolution(nil)),
            .control(.selectAllDisplays),
            .control(.hostStatus(newerStatus)),
            .control(.selectSeparateDisplays(primary: nil)),
            .control(.selectSeparateDisplays(primary: 2)),
            .control(.hostStatus(separateStatus)),
            .control(.videoConfig(VideoConfig(displayID: 2, width: 1920, height: 1080, parameterSets: [Data([0x67, 1]), Data([0x68, 2])], stream: 1))),
        ]
        for message in messages {
            let decoded = try WireMessage.decode(try message.encode())
            XCTAssertEqual(decoded, message)
        }
    }

    /// 追加機能を知らない古い Mac 側アプリの状態も読める（その場合は追加機能を使わない）
    func testHostStatusFromOlderHostDecodes() throws {
        let json = """
        {"hostName":"Mac mini","osVersion":"26.1","screenRecordingGranted":true,"accessibilityGranted":true,
         "screenLocked":false,"displayAsleep":false,"displays":[],"activeDisplayID":1,
         "clipboardAllowed":false,"unlockAllowed":true,"warnings":[]}
        """
        let status = try JSONDecoder().decode(HostStatus.self, from: Data(json.utf8))
        XCTAssertNil(status.features)
        XCTAssertNil(status.resolution)
        XCTAssertNil(status.showsAllDisplays)
        XCTAssertNil(status.separateDisplayIDs)
        XCTAssertFalse(status.supports(.separateDisplays))
        XCTAssertFalse(status.supports(.maximizeWindow))
        XCTAssertFalse(status.supports(.displayResolution))
        XCTAssertFalse(status.supports(.allDisplays))
    }

    /// 映像の番号は、フレームの種別のバイトの空いていたビットに入れる。番号を知らない版とも読み書きできる。
    func testVideoStreamIndexSharesTheFlagsByte() throws {
        let payload = Data([0xAA, 0xBB])
        // 以前の版が送るフレーム（種別のバイトは 0 か 1）は、映像 0 番として読める
        var old = ByteWriter(capacity: 16)
        old.u8(0x20)
        old.u32(9)
        old.u64(1234)
        old.u8(1)
        old.raw(payload)
        XCTAssertEqual(
            try WireMessage.decode(old.data),
            .videoFrame(VideoFrame(frameNumber: 9, ptsMicros: 1234, isKeyframe: true, data: payload, stream: 0))
        )
        // 映像 0 番のフレームは、以前の版と同じバイト列になる
        XCTAssertEqual(try WireMessage.videoFrame(VideoFrame(frameNumber: 9, ptsMicros: 1234, isKeyframe: true, data: payload)).encode(), old.data)
        // 番号つきのフレームでも、以前の版が見るビット（キーフレームかどうか）はそのまま
        for (stream, keyframe) in [(UInt8(1), true), (1, false), (3, true), (127, false)] {
            let encoded = try WireMessage.videoFrame(VideoFrame(frameNumber: 1, ptsMicros: 2, isKeyframe: keyframe, data: payload, stream: stream)).encode()
            let flags = encoded[encoded.startIndex + 13]
            XCTAssertEqual(flags & 1 == 1, keyframe)
            XCTAssertEqual(flags >> 1, stream)
        }
        // 入りきらない番号は上限に丸める（キーフレームのビットを壊さない）
        let clamped = try WireMessage.decode(try WireMessage.videoFrame(VideoFrame(frameNumber: 1, ptsMicros: 2, isKeyframe: false, data: payload, stream: 200)).encode())
        XCTAssertEqual(clamped, .videoFrame(VideoFrame(frameNumber: 1, ptsMicros: 2, isKeyframe: false, data: payload, stream: 127)))
    }

    /// 映像 0 番の設定と、位置を持たないディスプレイの情報は、以前の版と同じ JSON になる（増えた項目は nil のとき書き出さない）
    func testAddedFieldsAreOmittedWhenUnused() throws {
        let encoder = JSONEncoder()
        let config = String(decoding: try encoder.encode(VideoConfig(displayID: 1, width: 2, height: 2, parameterSets: [])), as: UTF8.self)
        XCTAssertFalse(config.contains("stream"))
        let display = String(decoding: try encoder.encode(DisplayInfo(id: 1, name: "A", width: 2, height: 2, scale: 1, isMain: true)), as: UTF8.self)
        XCTAssertFalse(display.contains("\"x\""))
        XCTAssertFalse(display.contains("\"y\""))
        // 以前の版が送る設定・ディスプレイの情報も読める
        let oldConfig = try JSONDecoder().decode(VideoConfig.self, from: Data(#"{"displayID":1,"width":2,"height":2,"codec":"h264","parameterSets":[]}"#.utf8))
        XCTAssertNil(oldConfig.stream)
        let oldDisplay = try JSONDecoder().decode(DisplayInfo.self, from: Data(#"{"id":1,"name":"A","width":2,"height":2,"scale":1,"isMain":true}"#.utf8))
        XCTAssertNil(oldDisplay.x)
        XCTAssertNil(oldDisplay.y)
    }

    func testUnknownTypeIsRejected() {
        XCTAssertThrowsError(try WireMessage.decode(Data([0xFF, 0, 0])))
    }

    func testPairingLinkRoundTrip() throws {
        let digest = DeviceIdentity.generate().publicKeyDigest
        let link = PairingLink(hostName: "Yoshi の Mac mini", addresses: ["mac-mini.tail1234.ts.net", "100.101.102.103"], port: 47800, code: "123456", hostKeyDigest: digest)
        let parsed = try XCTUnwrap(PairingLink(url: link.url))
        XCTAssertEqual(parsed, link)
        XCTAssertNil(PairingLink(url: URL(string: "https://example.com/pair?code=1")!))
    }

    func testTailscaleRanges() {
        XCTAssertTrue(TailscaleAddress.isTailscale("100.64.0.1"))
        XCTAssertTrue(TailscaleAddress.isTailscale("100.127.255.254"))
        XCTAssertFalse(TailscaleAddress.isTailscale("100.128.0.1"))
        XCTAssertFalse(TailscaleAddress.isTailscale("192.168.1.10"))
        XCTAssertTrue(TailscaleAddress.isTailscale("fd7a:115c:a1e0:ab12::1"))
        XCTAssertTrue(TailscaleAddress.isTailscale("fd7a:115c:a1e0::5%utun4"))
        XCTAssertFalse(TailscaleAddress.isTailscale("fd00::1"))
        XCTAssertTrue(TailscaleAddress.isLoopback("127.0.0.1"))
    }

    func testKeyMapping() {
        XCTAssertEqual(MacKey.fromHIDUsage(0x04), MacKey.a)
        XCTAssertEqual(MacKey.fromHIDUsage(0x50), MacKey.leftArrow)
        XCTAssertEqual(MacKey.fromHIDUsage(0xE3), MacKey.command)
        XCTAssertEqual(MacKey.fromHIDUsage(0x90), MacKey.jisKana)
        XCTAssertEqual(MacKey.fromCharacter("c")?.code, MacKey.c)
        XCTAssertEqual(MacKey.fromCharacter("C")?.shift, true)
        XCTAssertEqual(MacKey.fromCharacter("?")?.code, MacKey.slash)
        XCTAssertEqual(MacKey.fromCharacter("?")?.shift, true)
        XCTAssertNil(MacKey.fromCharacter("あ"))
        XCTAssertTrue(MacKey.carriesFunctionFlag(MacKey.upArrow))
        XCTAssertEqual(MacKey.modifierFlag(for: MacKey.rightCommand), .command)
    }

    /// Mac 版の修飾キー判定。値は実機の flagsChanged の modifierFlags（左右のビット + 修飾フラグ + 0x100）。
    func testModifierKeyStateFromMacEvents() {
        // 左 ⌘ を押す → 離す
        XCTAssertEqual(MacKey.isModifierKeyDown(MacKey.command, eventFlags: 0x0010_0108), true)
        XCTAssertEqual(MacKey.isModifierKeyDown(MacKey.command, eventFlags: 0x0000_0100), false)
        // 左 Shift を押したまま右 Shift を離す（Shift のフラグは残るが、右は離れている）
        XCTAssertEqual(MacKey.isModifierKeyDown(MacKey.rightShift, eventFlags: 0x0002_0102), false)
        XCTAssertEqual(MacKey.isModifierKeyDown(MacKey.shift, eventFlags: 0x0002_0102), true)
        XCTAssertEqual(MacKey.isModifierKeyDown(MacKey.rightControl, eventFlags: 0x0004_2100), true)
        XCTAssertEqual(MacKey.isModifierKeyDown(MacKey.rightOption, eventFlags: 0x0008_0140), true)
        // 押下状態を持たないキーと、修飾キー以外は送らない
        XCTAssertNil(MacKey.isModifierKeyDown(MacKey.capsLock, eventFlags: 0x0001_0100))
        XCTAssertNil(MacKey.isModifierKeyDown(MacKey.function, eventFlags: 0x0080_0100))
        XCTAssertNil(MacKey.isModifierKeyDown(MacKey.a, eventFlags: 0x0010_0108))
    }

    func testSecureChannelRejectsTamperingAndReordering() throws {
        let k1 = SymmetricKey(size: .bits256)
        let k2 = SymmetricKey(size: .bits256)
        let sender = SecureChannel(sendKey: k1, receiveKey: k2)
        let receiver = SecureChannel(sendKey: k2, receiveKey: k1)

        let a = try sender.seal(Data("first".utf8))
        let b = try sender.seal(Data("second".utf8))
        XCTAssertEqual(try receiver.open(a), Data("first".utf8))
        XCTAssertEqual(try receiver.open(b), Data("second".utf8))

        let c = try sender.seal(Data("third".utf8))
        let d = try sender.seal(Data("fourth".utf8))
        // 順番を飛ばしたフレームは開けない
        XCTAssertThrowsError(try receiver.open(d))

        var tampered = c
        tampered[tampered.startIndex] ^= 0x01
        XCTAssertThrowsError(try receiver.open(tampered))
        XCTAssertEqual(try receiver.open(c), Data("third".utf8))
    }

    func testVerificationCodeFormat() throws {
        let a = Curve25519.KeyAgreement.PrivateKey()
        let b = Curve25519.KeyAgreement.PrivateKey()
        let s1 = try HandshakeCrypto.sharedSecret(privateKey: a, peerPublicKey: b.publicKey.rawRepresentation)
        let s2 = try HandshakeCrypto.sharedSecret(privateKey: b, peerPublicKey: a.publicKey.rawRepresentation)
        let th = Data(repeating: 1, count: 32)
        let code1 = HandshakeCrypto.verificationCode(s1, th1: th)
        XCTAssertEqual(code1, HandshakeCrypto.verificationCode(s2, th1: th))
        XCTAssertEqual(code1.count, 7)
        XCTAssertEqual(HandshakeCrypto.normalizePairingCode("12 34-56"), "123456")
    }
}
