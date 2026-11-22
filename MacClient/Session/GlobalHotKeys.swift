import Darwin
import os

/// このMac全体のショートカット（⌘Tab・⌘スペースの Alfred・⌃↑ など）を、接続ウインドウが前面のあいだだけ止める。
/// 止めているあいだは、それらのキーが普通のキー入力としてこのアプリに届くので、そのまま接続先へ送れる。
/// 画面共有・リモートデスクトップのアプリが使う非公開の関数（CGSSetGlobalHotKeyOperatingMode）を、実行時に探して呼ぶ。
/// 独自にキーを見張るアプリ（イベントタップを使うもの）のショートカットは止められない。
@MainActor
enum GlobalHotKeys {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetMode = @convention(c) (Int32, Int32) -> Int32

    private static let functions: (connection: MainConnection, setMode: SetMode)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let connection = dlsym(handle, "CGSMainConnectionID"),
              let setMode = dlsym(handle, "CGSSetGlobalHotKeyOperatingMode")
        else { return nil }
        return (unsafeBitCast(connection, to: MainConnection.self), unsafeBitCast(setMode, to: SetMode.self))
    }()

    private static let enableMode: Int32 = 0 // kCGSGlobalHotKeyEnable
    private static let disableMode: Int32 = 1 // kCGSGlobalHotKeyDisable
    private static let logger = Logger(subsystem: "technology.ansung.DocodemoWorkMac", category: "shortcuts")

    /// 止めているウインドウ（接続ウインドウが複数あるとき、止めた本人だけが戻せるようにする）
    private static var owner: ObjectIdentifier?

    static var isAvailable: Bool { functions != nil }

    /// owner のウインドウが前面のあいだは止め、前面でなくなったら元に戻す
    static func set(disabled: Bool, by owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        if disabled {
            guard self.owner != id else { return }
            self.owner = id
            apply(disableMode)
        } else {
            guard self.owner == id else { return }
            self.owner = nil
            apply(enableMode)
        }
    }

    /// アプリの終了時など、必ず元に戻す
    static func restore() {
        guard owner != nil else { return }
        owner = nil
        apply(enableMode)
    }

    private static func apply(_ mode: Int32) {
        guard let functions else { return }
        let result = functions.setMode(functions.connection(), mode)
        logger.notice("このMac全体のショートカット: \(mode == disableMode ? "止めた" : "戻した", privacy: .public)（結果 \(result)）")
    }
}
