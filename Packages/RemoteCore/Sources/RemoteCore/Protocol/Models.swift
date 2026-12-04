import Foundation

public enum RemoteProtocol {
    /// ハンドシェイクで交換するプロトコル版。互換性のない変更をしたら上げる。
    public static let version: UInt16 = 1
    public static let defaultPort: UInt16 = 47800
    public static let magic = Data("DCDW".utf8)
    /// 1 フレームの上限（4K のキーフレームでも十分な大きさ）
    public static let maxFrameSize = 32 * 1024 * 1024
    public static let urlScheme = "docodemowork"
}

// MARK: - 入力

public enum MouseButton: UInt8, Codable, Sendable {
    case left = 0
    case right = 1
    case middle = 2
}

/// macOS のスクロールフェーズに対応（トラックパッドらしい慣性スクロールのため）
public enum ScrollPhase: UInt8, Codable, Sendable {
    /// フェーズなしの単発スクロール
    case none = 0
    case began = 1
    case changed = 2
    case ended = 3
    case momentumBegan = 4
    case momentumChanged = 5
    case momentumEnded = 6
}

/// 修飾キー。ビット配置は CGEventFlags / UIKeyModifierFlags / NSEvent.ModifierFlags と同一。
public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let capsLock = KeyModifiers(rawValue: 1 << 16)
    public static let shift = KeyModifiers(rawValue: 1 << 17)
    public static let control = KeyModifiers(rawValue: 1 << 18)
    public static let option = KeyModifiers(rawValue: 1 << 19)
    public static let command = KeyModifiers(rawValue: 1 << 20)
    public static let numericPad = KeyModifiers(rawValue: 1 << 21)
    public static let function = KeyModifiers(rawValue: 1 << 23)

    /// ショートカット表示用の記号（⌃⌥⇧⌘ の macOS 標準順）
    public var symbols: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }
}

public struct KeyCombo: Codable, Hashable, Sendable {
    public var keyCode: UInt16
    public var modifiers: KeyModifiers

    public init(keyCode: UInt16, modifiers: KeyModifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// Mac 側で実行するシステム操作（4本指ジェスチャーやメニューから呼ぶ）
public enum SystemAction: String, Codable, CaseIterable, Sendable {
    case missionControl
    case closeMissionControl
    case appExpose
    case showDesktop
    case spaceLeft
    case spaceRight
    case lockScreen
    /// 前面のウインドウを表示中ディスプレイの画面いっぱい（メニューバーと Dock を除く）に広げる
    case maximizeWindow

    public var displayName: String {
        switch self {
        case .missionControl: "Mission Control"
        case .closeMissionControl: "Mission Controlを閉じる"
        case .appExpose: "アプリケーションウインドウ"
        case .showDesktop: "デスクトップを表示"
        case .spaceLeft: "左の操作スペースへ"
        case .spaceRight: "右の操作スペースへ"
        case .lockScreen: "Macをロック"
        case .maximizeWindow: "ウインドウを最大化"
        }
    }
}

// MARK: - 映像・音声

public enum QualityPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case high
    case standard
    case saver

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .high: "高画質"
        case .standard: "標準"
        case .saver: "通信量節約"
        }
    }

    /// 長辺の最大ピクセル数（Mac の画面がこれより小さければ等倍）
    public var maxLongEdge: Int {
        switch self {
        case .high: 2560
        case .standard: 1920
        case .saver: 1280
        }
    }

    public var fps: Int {
        switch self {
        case .high: 60
        case .standard: 30
        case .saver: 15
        }
    }

    public var videoBitrateKbps: Int {
        switch self {
        case .high: 12_000
        case .standard: 5_000
        case .saver: 1_200
        }
    }

    public var audioBitrateKbps: Int {
        switch self {
        case .high: 128
        case .standard: 96
        case .saver: 48
        }
    }
}

public struct StreamSettings: Codable, Equatable, Sendable {
    public var preset: QualityPreset
    public var audioEnabled: Bool
    /// 詳細設定で上書きする場合のみ指定（nil ならプリセット値）
    public var maxLongEdge: Int?
    public var fps: Int?
    public var videoBitrateKbps: Int?

    public init(preset: QualityPreset, audioEnabled: Bool, maxLongEdge: Int? = nil, fps: Int? = nil, videoBitrateKbps: Int? = nil) {
        self.preset = preset
        self.audioEnabled = audioEnabled
        self.maxLongEdge = maxLongEdge
        self.fps = fps
        self.videoBitrateKbps = videoBitrateKbps
    }

    public var effectiveMaxLongEdge: Int { max(320, min(maxLongEdge ?? preset.maxLongEdge, 5120)) }
    public var effectiveFPS: Int { max(1, min(fps ?? preset.fps, 120)) }
    public var effectiveVideoBitrateKbps: Int { max(200, min(videoBitrateKbps ?? preset.videoBitrateKbps, 80_000)) }
    public var effectiveAudioBitrateKbps: Int { preset.audioBitrateKbps }
}

public struct DisplayInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: UInt32
    public var name: String
    /// ポイント単位の大きさ
    public var width: Int
    public var height: Int
    /// ピクセル / ポイント
    public var scale: Double
    public var isMain: Bool
    /// Mac のディスプレイの配置での左上の位置（ポイント。メインディスプレイの左上が原点。古い Mac 側アプリでは nil）。
    /// ディスプレイごとのウインドウを、配置と同じ順に並べるのに使う。
    public var x: Int?
    public var y: Int?

    public init(id: UInt32, name: String, width: Int, height: Int, scale: Double, isMain: Bool, x: Int? = nil, y: Int? = nil) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.scale = scale
        self.isMain = isMain
        self.x = x
        self.y = y
    }
}

public enum HostWarning: String, Codable, CaseIterable, Sendable {
    /// 「左右の操作スペースに移動」のキーボードショートカットが無効
    case spacesShortcutDisabled
    /// 画面に接続されたディスプレイがない（ヘッドレス）
    case noDisplay
    /// 画面収録は許可済みだが取得に失敗（アプリの再起動が必要なことが多い）
    case screenCaptureFailed
    /// 自動スリープ防止がオフ
    case sleepNotPrevented

    public var message: String {
        switch self {
        case .spacesShortcutDisabled:
            "Macのキーボードショートカット「左/右の操作スペースに移動」が無効のため、4本指の左右スワイプが効きません（システム設定 > キーボード > キーボードショートカット > Mission Control）。"
        case .noDisplay:
            "Macにディスプレイが接続されていないため画面を表示できません。HDMIダミープラグ等を接続してください。"
        case .screenCaptureFailed:
            "Macの画面を取得できませんでした。画面収録を許可した直後の場合は、Mac側のアプリを再起動してください。"
        case .sleepNotPrevented:
            "Macがスリープすると外出先から接続できなくなります。Mac側の設定で「スリープを防ぐ」をオンにしてください。"
        }
    }
}

public struct HostStatus: Codable, Equatable, Sendable {
    public var hostName: String
    public var osVersion: String
    public var screenRecordingGranted: Bool
    public var accessibilityGranted: Bool
    public var screenLocked: Bool
    public var displayAsleep: Bool
    public var displays: [DisplayInfo]
    public var activeDisplayID: UInt32?
    public var clipboardAllowed: Bool
    public var unlockAllowed: Bool
    public var warnings: [HostWarning]
    /// 対応している追加機能（HostFeature の rawValue。古い Mac 側アプリでは nil）
    public var features: [String]?
    /// 接続中だけ下げられる解像度（表示中ディスプレイについて。古い Mac 側アプリでは nil）
    public var resolution: ResolutionChoice?
    /// ディスプレイをすべて並べて映しているか（古い Mac 側アプリでは nil）
    public var showsAllDisplays: Bool?
    /// ディスプレイごとに別の映像を送っているとき：映像の番号（0 から）の順に、映しているディスプレイ。
    /// 送り始めてから載る（ふだんと、古い Mac 側アプリでは nil）。
    public var separateDisplayIDs: [UInt32]?

    public init(hostName: String, osVersion: String, screenRecordingGranted: Bool, accessibilityGranted: Bool, screenLocked: Bool, displayAsleep: Bool, displays: [DisplayInfo], activeDisplayID: UInt32?, clipboardAllowed: Bool, unlockAllowed: Bool, warnings: [HostWarning], features: [String]? = nil, resolution: ResolutionChoice? = nil, showsAllDisplays: Bool? = nil, separateDisplayIDs: [UInt32]? = nil) {
        self.hostName = hostName
        self.osVersion = osVersion
        self.screenRecordingGranted = screenRecordingGranted
        self.accessibilityGranted = accessibilityGranted
        self.screenLocked = screenLocked
        self.displayAsleep = displayAsleep
        self.displays = displays
        self.activeDisplayID = activeDisplayID
        self.clipboardAllowed = clipboardAllowed
        self.unlockAllowed = unlockAllowed
        self.warnings = warnings
        self.features = features
        self.resolution = resolution
        self.showsAllDisplays = showsAllDisplays
        self.separateDisplayIDs = separateDisplayIDs
    }

    public func supports(_ feature: HostFeature) -> Bool {
        features?.contains(feature.rawValue) ?? false
    }
}

/// 後から追加した機能。古い Mac 側アプリは知らないメッセージを受け取ると通信を切るため、
/// iPhone 側は HostStatus.features で対応を確かめてから送る。
public enum HostFeature: String, CaseIterable, Sendable {
    case maximizeWindow
    case displayResolution
    /// ディスプレイをすべて並べて映す（ControlMessage.selectAllDisplays）
    case allDisplays
    /// ディスプレイごとに別の映像を送る（ControlMessage.selectSeparateDisplays と WireMessage.pointerOnDisplay）
    case separateDisplays
}

public struct VideoConfig: Codable, Equatable, Sendable {
    public var displayID: UInt32
    /// エンコード後のピクセルサイズ
    public var width: Int
    public var height: Int
    public var codec: String
    /// H.264 の SPS / PPS（NAL ヘッダ長 4 の AVCC 形式で送る）
    public var parameterSets: [Data]
    /// 映像の番号。ディスプレイごとに別の映像を送っているときの 1 番以降だけ入る（0 番は nil）
    public var stream: Int?

    public init(displayID: UInt32, width: Int, height: Int, codec: String = "h264", parameterSets: [Data], stream: Int? = nil) {
        self.displayID = displayID
        self.width = width
        self.height = height
        self.codec = codec
        self.parameterSets = parameterSets
        self.stream = stream
    }
}

public struct AudioConfig: Codable, Equatable, Sendable {
    public var codec: String
    public var sampleRate: Double
    public var channels: Int
    public var framesPerPacket: Int
    public var magicCookie: Data?

    public init(codec: String = "aac", sampleRate: Double, channels: Int, framesPerPacket: Int, magicCookie: Data?) {
        self.codec = codec
        self.sampleRate = sampleRate
        self.channels = channels
        self.framesPerPacket = framesPerPacket
        self.magicCookie = magicCookie
    }
}

public struct VideoFrame: Equatable, Sendable {
    public var frameNumber: UInt32
    public var ptsMicros: UInt64
    public var isKeyframe: Bool
    /// AVCC（4 バイト長プレフィクス）の NAL ユニット列
    public var data: Data
    /// 映像の番号（ふだんは 0。ディスプレイごとに別の映像を送っているときは、ディスプレイごとに 0, 1, …）。
    /// frameNumber は番号をまたいだ通し番号で、受信確認（videoAck）もまとめて数える。
    public var stream: UInt8

    /// 映像の番号の上限（フレームの種別のバイトの残り 7 ビットに入れる）
    public static let maxStream: UInt8 = 127

    public init(frameNumber: UInt32, ptsMicros: UInt64, isKeyframe: Bool, data: Data, stream: UInt8 = 0) {
        self.frameNumber = frameNumber
        self.ptsMicros = ptsMicros
        self.isKeyframe = isKeyframe
        self.data = data
        self.stream = stream
    }
}

public struct AudioPacket: Equatable, Sendable {
    public var sequence: UInt32
    public var ptsMicros: UInt64
    public var data: Data

    public init(sequence: UInt32, ptsMicros: UInt64, data: Data) {
        self.sequence = sequence
        self.ptsMicros = ptsMicros
        self.data = data
    }
}

// MARK: - 通知・切断

public struct Notice: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case info
        case success
        case warning
        case error
    }

    public var kind: Kind
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

public enum ByeReason: String, Codable, Sendable {
    case userDisconnect
    case hostShutdown
    case replacedByNewSession
    case revoked
    case listenerStopped
    case disconnectedByHost
    case idleTimeout
    case protocolError

    public var message: String {
        switch self {
        case .userDisconnect: "切断しました。"
        case .hostShutdown: "Mac側のアプリが終了しました。"
        case .replacedByNewSession: "別の接続に切り替わったため切断されました。"
        case .revoked: "この端末の登録がMac側で解除されました。"
        case .listenerStopped: "Mac側で接続の受付が停止されました。"
        case .disconnectedByHost: "Mac側で切断されました。"
        case .idleTimeout: "応答がないため切断されました。"
        case .protocolError: "通信エラーのため切断されました。"
        }
    }
}
