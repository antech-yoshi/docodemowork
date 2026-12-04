import Foundation
import RemoteCore
#if os(macOS)
import SystemConfiguration
#endif

/// 操作する側（iPhone・iPad 版・Mac 版）の設定。画面では同じキーの @AppStorage で読み書きする。
enum ClientPrefs {
    enum Key {
        static let pointerSpeed = "pointerSpeed"
        static let pointerAcceleration = "pointerAcceleration"
        static let scrollSpeed = "scrollSpeed"
        static let naturalScrolling = "naturalScrolling"
        static let tapToClick = "tapToClick"
        static let tapSensitivity = "tapSensitivity"
        static let longPressDrag = "longPressDrag"
        static let threeFingerDrag = "threeFingerDrag"
        static let padPinchZoom = "padPinchZoom"
        static let fourFingerSwipes = "fourFingerSwipes"
        static let swipeFingers = "swipeFingers"
        static let fourFingerDownAction = "fourFingerDownAction"
        static let haptics = "haptics"
        static let followPointer = "followPointer"
        static let quickActionBar = "quickActionBar"
        static let qualityWiFi = "qualityWiFi"
        static let qualityCellular = "qualityCellular"
        static let audioEnabled = "audioEnabled"
        static let requireBiometrics = "requireBiometrics"
        static let deviceName = "deviceName"
        static let shortcutIDs = "shortcutIDs"
        static let textSendMode = "textSendMode"
    }

    enum TapSensitivity: String, CaseIterable, Identifiable {
        case low
        case standard
        case high

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .low: "低（ゆっくりでも反応しない）"
            case .standard: "標準"
            case .high: "高（軽く触れても反応）"
            }
        }

        var maxDuration: TimeInterval {
            switch self {
            case .low: 0.18
            case .standard: 0.25
            case .high: 0.35
            }
        }

        var maxMovement: Double {
            switch self {
            case .low: 7
            case .standard: 10
            case .high: 15
            }
        }
    }

    enum FourFingerDownAction: String, CaseIterable, Identifiable {
        case closeMissionControl
        case appExpose
        case showDesktop
        case none

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .closeMissionControl: "Mission Controlを閉じる"
            case .appExpose: "アプリケーションウインドウ"
            case .showDesktop: "デスクトップを表示"
            case .none: "何もしない"
            }
        }

        var systemAction: SystemAction? {
            switch self {
            case .closeMissionControl: .closeMissionControl
            case .appExpose: .appExpose
            case .showDesktop: .showDesktop
            case .none: nil
            }
        }
    }

    enum TextSendMode: String, CaseIterable, Identifiable {
        /// 確定した文字をすぐ送る
        case immediate
        /// 入力欄にためて「送信」で送る（音声入力・長文向け）
        case buffered

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .immediate: "確定したらすぐ送る"
            case .buffered: "まとめて送る"
            }
        }
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.pointerSpeed: 1.0,
            Key.pointerAcceleration: true,
            Key.scrollSpeed: 1.0,
            Key.naturalScrolling: true,
            Key.tapToClick: true,
            Key.tapSensitivity: TapSensitivity.standard.rawValue,
            Key.longPressDrag: true,
            Key.threeFingerDrag: true,
            Key.padPinchZoom: true,
            Key.fourFingerSwipes: true,
            // iPad は4本指・5本指の操作を iPad 自身のジェスチャー（アプリの切り替えなど）に使い、アプリからは止められないので、3本指にする
            Key.swipeFingers: ThisDevice.isPad ? 3 : 4,
            Key.fourFingerDownAction: FourFingerDownAction.closeMissionControl.rawValue,
            Key.haptics: true,
            Key.followPointer: true,
            Key.quickActionBar: true,
            Key.qualityWiFi: QualityPreset.standard.rawValue,
            Key.qualityCellular: QualityPreset.saver.rawValue,
            Key.audioEnabled: false,
            Key.requireBiometrics: false,
            Key.deviceName: defaultDeviceName,
            Key.shortcutIDs: ShortcutCatalog.defaultIDs.joined(separator: ","),
            Key.textSendMode: TextSendMode.immediate.rawValue,
        ])
    }

    private static var d: UserDefaults { .standard }

    static var haptics: Bool { d.bool(forKey: Key.haptics) }
    static var followPointer: Bool { d.bool(forKey: Key.followPointer) }
    static var fourFingerSwipes: Bool { d.bool(forKey: Key.fourFingerSwipes) }
    static var audioEnabled: Bool { d.bool(forKey: Key.audioEnabled) }
    static var requireBiometrics: Bool { d.bool(forKey: Key.requireBiometrics) }
    static var deviceName: String {
        let name = d.string(forKey: Key.deviceName)?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? defaultDeviceName : name
    }

    /// Mac 側の「登録済み」一覧に出る名前の初期値
    private static var defaultDeviceName: String {
        #if os(macOS)
        // システム設定の「共有」にあるコンピュータ名
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        #else
        // 「iPhone」または「iPad」
        ThisDevice.name
        #endif
    }
    static var fourFingerDownAction: FourFingerDownAction {
        FourFingerDownAction(rawValue: d.string(forKey: Key.fourFingerDownAction) ?? "") ?? .closeMissionControl
    }
    static var textSendMode: TextSendMode {
        TextSendMode(rawValue: d.string(forKey: Key.textSendMode) ?? "") ?? .immediate
    }

    static func quality(for network: NetworkKind) -> QualityPreset {
        let key = network == .cellular ? Key.qualityCellular : Key.qualityWiFi
        return QualityPreset(rawValue: d.string(forKey: key) ?? "") ?? (network == .cellular ? .saver : .standard)
    }

    static func setQuality(_ preset: QualityPreset, for network: NetworkKind) {
        d.set(preset.rawValue, forKey: network == .cellular ? Key.qualityCellular : Key.qualityWiFi)
    }

    /// 接続中に使う Mac の解像度（Mac ごと。nil なら元のまま）
    static func resolution(for hostID: UUID) -> DisplayResolution? {
        guard let parts = d.string(forKey: resolutionKey(hostID))?.split(separator: "x"), parts.count == 2,
              let width = Int(parts[0]), let height = Int(parts[1])
        else { return nil }
        return DisplayResolution(width: width, height: height)
    }

    static func setResolution(_ resolution: DisplayResolution?, for hostID: UUID) {
        if let resolution {
            d.set("\(resolution.width)x\(resolution.height)", forKey: resolutionKey(hostID))
        } else {
            d.removeObject(forKey: resolutionKey(hostID))
        }
    }

    private static func resolutionKey(_ hostID: UUID) -> String { "resolution.\(hostID.uuidString)" }

    /// 接続先のディスプレイの映し方（Mac ごと。この端末で最後に選んだ表示を、次の接続でも使う）
    static func displayLayout(for hostID: UUID) -> DisplayLayout {
        if let layout = d.string(forKey: displayLayoutKey(hostID)).flatMap(DisplayLayout.init(rawValue:)) { return layout }
        // 以前の版は「並べるかどうか」だけを覚えていた
        return d.bool(forKey: allDisplaysKey(hostID)) ? .mosaic : .single
    }

    static func setDisplayLayout(_ layout: DisplayLayout, for hostID: UUID) {
        if layout == .single {
            d.removeObject(forKey: displayLayoutKey(hostID))
        } else {
            d.set(layout.rawValue, forKey: displayLayoutKey(hostID))
        }
        d.removeObject(forKey: allDisplaysKey(hostID))
    }

    private static func displayLayoutKey(_ hostID: UUID) -> String { "displayLayout.\(hostID.uuidString)" }
    private static func allDisplaysKey(_ hostID: UUID) -> String { "allDisplays.\(hostID.uuidString)" }

    /// ディスプレイごとにウインドウを分けるとき、元のウインドウに映すディスプレイ（Mac ごと。つなぐたびに同じ割り当てにする）
    static func primaryDisplay(for hostID: UUID) -> UInt32? {
        (d.object(forKey: primaryDisplayKey(hostID)) as? Int).flatMap(UInt32.init(exactly:))
    }

    static func setPrimaryDisplay(_ displayID: UInt32?, for hostID: UUID) {
        if let displayID {
            d.set(Int(displayID), forKey: primaryDisplayKey(hostID))
        } else {
            d.removeObject(forKey: primaryDisplayKey(hostID))
        }
    }

    private static func primaryDisplayKey(_ hostID: UUID) -> String { "primaryDisplay.\(hostID.uuidString)" }

    static var shortcutIDs: [String] {
        (d.string(forKey: Key.shortcutIDs) ?? "").split(separator: ",").map(String.init)
    }

    static var trackpadConfiguration: TrackpadConfiguration {
        var c = TrackpadConfiguration()
        c.pointerSpeed = d.double(forKey: Key.pointerSpeed)
        c.acceleration = d.bool(forKey: Key.pointerAcceleration)
        c.scrollSpeed = d.double(forKey: Key.scrollSpeed)
        c.naturalScrolling = d.bool(forKey: Key.naturalScrolling)
        c.tapToClick = d.bool(forKey: Key.tapToClick)
        let sensitivity = TapSensitivity(rawValue: d.string(forKey: Key.tapSensitivity) ?? "") ?? .standard
        c.tapMaxDuration = sensitivity.maxDuration
        c.tapMaxMovement = sensitivity.maxMovement
        c.longPressDrag = d.bool(forKey: Key.longPressDrag)
        c.threeFingerDrag = d.bool(forKey: Key.threeFingerDrag)
        // スワイプを使わない設定のときは、3本指をスワイプに取られないようにする
        c.swipeFingers = fourFingerSwipes && d.integer(forKey: Key.swipeFingers) == 3 ? 3 : 4
        c.pinchToZoom = d.bool(forKey: Key.padPinchZoom)
        return c
    }
}

/// 接続先のディスプレイ（2枚以上あるとき）の映し方
enum DisplayLayout: String {
    /// 1枚のディスプレイだけを映す
    case single
    /// すべてのディスプレイを、配置どおりに1枚の映像へ並べる
    case mosaic
    /// ディスプレイごとに別の映像にして、ウインドウを分けて映す（Mac 版だけ）
    case separate
}

enum NetworkKind: Equatable {
    case wifi
    case cellular
    case other
    case offline

    var displayName: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .cellular: Self.cellularName
        case .other: "その他の回線"
        case .offline: "オフライン"
        }
    }

    // Mac で .cellular にあたるのは、iPhone のインターネット共有などの従量制の回線
    #if os(macOS)
    private static let cellularName = "テザリング"
    #else
    private static let cellularName = "モバイル通信"
    #endif
}

/// ショートカットバーに並べられるキー
struct ShortcutDefinition: Identifiable, Hashable {
    var id: String
    var title: String
    var combo: KeyCombo
}

enum ShortcutCatalog {
    static let all: [ShortcutDefinition] = [
        ShortcutDefinition(id: "copy", title: "コピー", combo: KeyCombo(keyCode: MacKey.c, modifiers: .command)),
        ShortcutDefinition(id: "paste", title: "貼り付け", combo: KeyCombo(keyCode: MacKey.v, modifiers: .command)),
        ShortcutDefinition(id: "cut", title: "カット", combo: KeyCombo(keyCode: MacKey.x, modifiers: .command)),
        ShortcutDefinition(id: "undo", title: "取り消す", combo: KeyCombo(keyCode: MacKey.z, modifiers: .command)),
        ShortcutDefinition(id: "redo", title: "やり直す", combo: KeyCombo(keyCode: MacKey.z, modifiers: [.command, .shift])),
        ShortcutDefinition(id: "selectAll", title: "すべて選択", combo: KeyCombo(keyCode: MacKey.a, modifiers: .command)),
        ShortcutDefinition(id: "save", title: "保存", combo: KeyCombo(keyCode: MacKey.s, modifiers: .command)),
        ShortcutDefinition(id: "find", title: "検索", combo: KeyCombo(keyCode: MacKey.f, modifiers: .command)),
        ShortcutDefinition(id: "spotlight", title: "Spotlight", combo: KeyCombo(keyCode: MacKey.space, modifiers: .command)),
        ShortcutDefinition(id: "appSwitch", title: "アプリ切替", combo: KeyCombo(keyCode: MacKey.tab, modifiers: .command)),
        ShortcutDefinition(id: "newTab", title: "新規タブ", combo: KeyCombo(keyCode: MacKey.t, modifiers: .command)),
        ShortcutDefinition(id: "closeWindow", title: "閉じる", combo: KeyCombo(keyCode: MacKey.w, modifiers: .command)),
        ShortcutDefinition(id: "quit", title: "終了", combo: KeyCombo(keyCode: MacKey.q, modifiers: .command)),
        ShortcutDefinition(id: "forceQuit", title: "強制終了", combo: KeyCombo(keyCode: MacKey.escape, modifiers: [.command, .option])),
        ShortcutDefinition(id: "screenshot", title: "スクショ", combo: KeyCombo(keyCode: MacKey.n4, modifiers: [.command, .shift])),
        ShortcutDefinition(id: "fwdDelete", title: "⌦", combo: KeyCombo(keyCode: MacKey.forwardDelete)),
        ShortcutDefinition(id: "home", title: "Home", combo: KeyCombo(keyCode: MacKey.home)),
        ShortcutDefinition(id: "end", title: "End", combo: KeyCombo(keyCode: MacKey.end)),
        ShortcutDefinition(id: "pageUp", title: "PgUp", combo: KeyCombo(keyCode: MacKey.pageUp)),
        ShortcutDefinition(id: "pageDown", title: "PgDn", combo: KeyCombo(keyCode: MacKey.pageDown)),
        ShortcutDefinition(id: "eisu", title: "英数", combo: KeyCombo(keyCode: MacKey.jisEisu)),
        ShortcutDefinition(id: "kana", title: "かな", combo: KeyCombo(keyCode: MacKey.jisKana)),
    ] + (1...12).map { n in
        ShortcutDefinition(id: "f\(n)", title: "F\(n)", combo: KeyCombo(keyCode: MacKey.functionKeys[n - 1]))
    }

    static let defaultIDs = ["copy", "paste", "undo", "selectAll", "save", "find", "spotlight", "appSwitch"]

    static func definitions(for ids: [String]) -> [ShortcutDefinition] {
        ids.compactMap { id in all.first { $0.id == id } }
    }
}
