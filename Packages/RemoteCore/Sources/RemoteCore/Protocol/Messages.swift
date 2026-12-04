import Foundation

/// 低頻度の制御メッセージ。JSON でエンコードする（暗号化された通信路の中だけを流れる）。
public enum ControlMessage: Codable, Equatable, Sendable {
    // iPhone → Mac
    case text(String)
    case keyCombo(KeyCombo)
    case systemAction(SystemAction)
    /// 押下中のボタン・キーをすべて離す（モード切替・中断時に必ず送る）
    case releaseAll
    case streamSettings(StreamSettings)
    case selectDisplay(UInt32)
    /// 接続先のディスプレイをすべて、並び順どおりに1枚の映像にする（HostFeature.allDisplays に対応した Mac だけに送る）
    case selectAllDisplays
    /// 接続先のディスプレイを、1枚ずつ別の映像にして同時に送る（HostFeature.separateDisplays に対応した Mac だけに送る）。
    /// primary は映像 0 番にするディスプレイ（nil なら、いま映しているディスプレイ）。残りは 1 番から順に並ぶ。
    case selectSeparateDisplays(primary: UInt32?)
    case requestKeyframe
    /// 2本指スクロールを離したときの速度（pt/秒）。Mac 側で慣性スクロールを生成する。
    case scrollFling(vx: Double, vy: Double)
    case clipboardPush(String)
    case clipboardPull
    /// ロック画面にパスワードを入力して解除を試みる（端末側で生体認証済みのときのみ送る）
    case unlock(password: String)
    case wakeDisplay
    /// 接続中だけ表示中ディスプレイの解像度を切り替える（nil で元に戻す）
    case setResolution(DisplayResolution?)

    // Mac → iPhone
    case hostStatus(HostStatus)
    case videoConfig(VideoConfig)
    case audioConfig(AudioConfig)
    case clipboardContent(String)
    case notice(Notice)

    // 双方向
    case bye(ByeReason)
}

public enum WireMessageError: Error, Equatable {
    case unknownType(UInt8)
    case invalidPayload
}

/// 暗号化された通信路の中を流れるメッセージ。先頭 1 バイトが種別。
public enum WireMessage: Equatable, Sendable {
    case control(ControlMessage)
    /// 相対移動（Mac のポイント単位、端末側で速度・加速度を適用済み）
    case pointerMove(dx: Float, dy: Float)
    /// 表示中ディスプレイ内の正規化座標（0...1）
    case pointerAbsolute(x: Float, y: Float)
    /// ディスプレイを指定した正規化座標（0...1）。ディスプレイごとに別の映像を送っているあいだだけ使う
    /// （HostStatus.separateDisplayIDs に載っているディスプレイだけ。それ以外は Mac 側で捨てる）。
    case pointerOnDisplay(displayID: UInt32, x: Float, y: Float)
    case mouseButton(MouseButton, isDown: Bool, modifiers: KeyModifiers)
    case scroll(dx: Float, dy: Float, phase: ScrollPhase)
    /// macOS の仮想キーコード
    case key(code: UInt16, isDown: Bool, modifiers: KeyModifiers)
    case videoAck(frameNumber: UInt32)
    case ping(sequence: UInt32, time: UInt64)
    case pong(sequence: UInt32, time: UInt64)
    /// Mac のポインター位置（表示中ディスプレイ内の正規化座標）。拡大表示時の追従に使う。
    case cursor(x: Float, y: Float)
    case videoFrame(VideoFrame)
    case audioPacket(AudioPacket)

    enum TypeCode: UInt8 {
        case control = 0x01
        case pointerMove = 0x10
        case pointerAbsolute = 0x11
        case mouseButton = 0x12
        case scroll = 0x13
        case key = 0x14
        case videoAck = 0x15
        case ping = 0x16
        case pong = 0x17
        case cursor = 0x18
        case pointerOnDisplay = 0x19
        case videoFrame = 0x20
        case audioPacket = 0x21
    }

    private static let jsonEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dataEncodingStrategy = .base64
        return e
    }()

    private static let jsonDecoder = JSONDecoder()

    public func encode() throws -> Data {
        var w = ByteWriter(capacity: 24)
        switch self {
        case let .control(message):
            w.u8(TypeCode.control.rawValue)
            w.raw(try Self.jsonEncoder.encode(message))
        case let .pointerMove(dx, dy):
            w.u8(TypeCode.pointerMove.rawValue)
            w.f32(dx)
            w.f32(dy)
        case let .pointerAbsolute(x, y):
            w.u8(TypeCode.pointerAbsolute.rawValue)
            w.f32(x)
            w.f32(y)
        case let .pointerOnDisplay(displayID, x, y):
            w.u8(TypeCode.pointerOnDisplay.rawValue)
            w.u32(displayID)
            w.f32(x)
            w.f32(y)
        case let .mouseButton(button, isDown, modifiers):
            w.u8(TypeCode.mouseButton.rawValue)
            w.u8(button.rawValue)
            w.bool(isDown)
            w.u32(modifiers.rawValue)
        case let .scroll(dx, dy, phase):
            w.u8(TypeCode.scroll.rawValue)
            w.f32(dx)
            w.f32(dy)
            w.u8(phase.rawValue)
        case let .key(code, isDown, modifiers):
            w.u8(TypeCode.key.rawValue)
            w.u16(code)
            w.bool(isDown)
            w.u32(modifiers.rawValue)
        case let .videoAck(frameNumber):
            w.u8(TypeCode.videoAck.rawValue)
            w.u32(frameNumber)
        case let .ping(sequence, time):
            w.u8(TypeCode.ping.rawValue)
            w.u32(sequence)
            w.u64(time)
        case let .pong(sequence, time):
            w.u8(TypeCode.pong.rawValue)
            w.u32(sequence)
            w.u64(time)
        case let .cursor(x, y):
            w.u8(TypeCode.cursor.rawValue)
            w.f32(x)
            w.f32(y)
        case let .videoFrame(frame):
            w = ByteWriter(capacity: frame.data.count + 16)
            w.u8(TypeCode.videoFrame.rawValue)
            w.u32(frame.frameNumber)
            w.u64(frame.ptsMicros)
            // ビット 0 がキーフレーム、ビット 1〜7 が映像の番号（以前の版はビット 0 だけを読む）
            w.u8((frame.isKeyframe ? 1 : 0) | (min(frame.stream, VideoFrame.maxStream) << 1))
            w.raw(frame.data)
        case let .audioPacket(packet):
            w = ByteWriter(capacity: packet.data.count + 16)
            w.u8(TypeCode.audioPacket.rawValue)
            w.u32(packet.sequence)
            w.u64(packet.ptsMicros)
            w.raw(packet.data)
        }
        return w.data
    }

    public static func decode(_ data: Data) throws -> WireMessage {
        var r = ByteReader(data)
        let rawType = try r.u8()
        guard let type = TypeCode(rawValue: rawType) else { throw WireMessageError.unknownType(rawType) }
        switch type {
        case .control:
            return .control(try jsonDecoder.decode(ControlMessage.self, from: r.rest()))
        case .pointerMove:
            return .pointerMove(dx: try r.f32(), dy: try r.f32())
        case .pointerAbsolute:
            return .pointerAbsolute(x: try r.f32(), y: try r.f32())
        case .pointerOnDisplay:
            return .pointerOnDisplay(displayID: try r.u32(), x: try r.f32(), y: try r.f32())
        case .mouseButton:
            guard let button = MouseButton(rawValue: try r.u8()) else { throw WireMessageError.invalidPayload }
            return .mouseButton(button, isDown: try r.bool(), modifiers: KeyModifiers(rawValue: try r.u32()))
        case .scroll:
            let dx = try r.f32()
            let dy = try r.f32()
            guard let phase = ScrollPhase(rawValue: try r.u8()) else { throw WireMessageError.invalidPayload }
            return .scroll(dx: dx, dy: dy, phase: phase)
        case .key:
            return .key(code: try r.u16(), isDown: try r.bool(), modifiers: KeyModifiers(rawValue: try r.u32()))
        case .videoAck:
            return .videoAck(frameNumber: try r.u32())
        case .ping:
            return .ping(sequence: try r.u32(), time: try r.u64())
        case .pong:
            return .pong(sequence: try r.u32(), time: try r.u64())
        case .cursor:
            return .cursor(x: try r.f32(), y: try r.f32())
        case .videoFrame:
            let number = try r.u32()
            let pts = try r.u64()
            let flags = try r.u8()
            return .videoFrame(VideoFrame(frameNumber: number, ptsMicros: pts, isKeyframe: flags & 1 == 1, data: r.rest(), stream: flags >> 1))
        case .audioPacket:
            let seq = try r.u32()
            let pts = try r.u64()
            return .audioPacket(AudioPacket(sequence: seq, ptsMicros: pts, data: r.rest()))
        }
    }
}

public enum MonotonicClock {
    /// プロセス内で単調増加するナノ秒（RTT 計測用）
    public static func nanoseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }
}
