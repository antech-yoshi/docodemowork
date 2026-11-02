import Foundation
import RemoteCore

/// Mac 側の設定。SwiftUI からは同じキーの @AppStorage で読み書きする。
/// UserDefaults はスレッドセーフなので、通信キューからも直接読める。
enum HostSettings {
    enum Key {
        static let listeningEnabled = "listeningEnabled"
        static let port = "port"
        static let preventSleep = "preventSleep"
        static let allowLAN = "allowLAN"
        static let allowLoopback = "allowLoopback"
        static let clipboardAllowed = "clipboardAllowed"
        static let unlockAllowed = "unlockAllowed"
        static let textInputMethod = "textInputMethod"
        static let expiryDays = "deviceExpiryDays"
        static let notifyOnConnect = "notifyOnConnect"
        static let onboardingDone = "onboardingDone"
        // 開発・自動テスト用（起動引数 `-testPattern YES` などで指定する）
        static let testPattern = "testPattern"
        static let autoApprovePairing = "autoApprovePairing"
        static let fixedPairingCode = "fixedPairingCode"
        static let keepPairingOpen = "keepPairingOpen"
        static let loopbackOnly = "loopbackOnly"
        static let isolatedData = "isolatedData"
    }

    enum TextInputMethod: String, CaseIterable, Identifiable {
        case unicode
        case pasteboard

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .unicode: "文字を直接入力（推奨）"
            case .pasteboard: "クリップボード経由で貼り付け"
            }
        }
    }

    private static var defaults: UserDefaults { .standard }

    static func registerDefaults() {
        defaults.register(defaults: [
            Key.listeningEnabled: true,
            Key.port: Int(RemoteProtocol.defaultPort),
            Key.preventSleep: true,
            Key.allowLAN: false,
            Key.allowLoopback: false,
            Key.clipboardAllowed: false,
            Key.unlockAllowed: true,
            Key.textInputMethod: TextInputMethod.unicode.rawValue,
            Key.expiryDays: 180,
            Key.notifyOnConnect: true,
            Key.onboardingDone: false,
        ])
    }

    static var listeningEnabled: Bool { defaults.bool(forKey: Key.listeningEnabled) }
    static var port: UInt16 {
        let value = defaults.integer(forKey: Key.port)
        return (1024...65535).contains(value) ? UInt16(value) : RemoteProtocol.defaultPort
    }
    static var preventSleep: Bool { defaults.bool(forKey: Key.preventSleep) }
    static var allowLAN: Bool { defaults.bool(forKey: Key.allowLAN) }
    static var allowLoopback: Bool { defaults.bool(forKey: Key.allowLoopback) }
    static var clipboardAllowed: Bool { defaults.bool(forKey: Key.clipboardAllowed) }
    static var unlockAllowed: Bool { defaults.bool(forKey: Key.unlockAllowed) }
    static var textInputMethod: TextInputMethod {
        TextInputMethod(rawValue: defaults.string(forKey: Key.textInputMethod) ?? "") ?? .unicode
    }
    static var expiryDays: Int { defaults.integer(forKey: Key.expiryDays) }
    static var notifyOnConnect: Bool { defaults.bool(forKey: Key.notifyOnConnect) }

    #if DEBUG
    static var testPattern: Bool { defaults.bool(forKey: Key.testPattern) }
    static var autoApprovePairing: Bool { defaults.bool(forKey: Key.autoApprovePairing) }
    static var fixedPairingCode: String? { defaults.string(forKey: Key.fixedPairingCode) }
    /// 起動時からペアリングを受け付け、登録後も閉じない（自動テスト用）
    static var keepPairingOpen: Bool { defaults.bool(forKey: Key.keepPairingOpen) }
    /// 127.0.0.1 だけで待ち受ける（本番のアプリと同じ Mac で並べて試すとき）
    static var loopbackOnly: Bool { defaults.bool(forKey: Key.loopbackOnly) }
    /// 登録端末を本番とは別の場所に保存する（本番のペアリング情報に触れない）
    static var isolatedData: Bool { defaults.bool(forKey: Key.isolatedData) }
    #else
    static let testPattern = false
    static let autoApprovePairing = false
    static let fixedPairingCode: String? = nil
    static let keepPairingOpen = false
    static let loopbackOnly = false
    static let isolatedData = false
    #endif
}
