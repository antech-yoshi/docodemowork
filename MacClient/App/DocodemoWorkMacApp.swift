import AppKit
import RemoteCore
import SwiftUI

/// Mac 版「どこでもワーク」。別の Mac（自宅の Mac mini など）の画面を窓に映し、
/// この Mac のマウス・トラックパッド・キーボードで操作する。
@main
struct DocodemoWorkMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var model: AppModel

    init() {
        MacPrefs.registerDefaults()
        _model = StateObject(wrappedValue: AppModel())
    }

    var body: some Scene {
        Window("どこでもワーク", id: WindowID.hosts) {
            HostsWindow()
                .environmentObject(model)
                .onOpenURL { model.handle(url: $0) }
        }
        .defaultSize(width: 480, height: 420)
        .commands {
            // 接続ウインドウは一覧から開く（「新規ウインドウ」で空の接続ウインドウを作らせない）
            CommandGroup(replacing: .newItem) {}
            SessionCommands()
        }

        WindowGroup("接続", id: WindowID.session, for: UUID.self) { $hostID in
            SessionWindow(hostID: hostID)
                .environmentObject(model)
                // 全画面表示ではツールバーを隠し、画面の上端にポインターを寄せたときだけ出す
                .windowToolbarFullScreenVisibility(.onHover)
        }
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        // 前回開いていた接続ウインドウを起動時に勝手に開いて接続しない
        .restorationBehavior(.disabled)

        // 接続先のディスプレイごとにウインドウを分けて映すときの、2枚目以降のウインドウ（接続は元のウインドウのものを使う）
        WindowGroup("接続", id: WindowID.display, for: DisplayWindowKey.self) { $key in
            DisplayWindow(key: key)
                .environmentObject(model)
                .windowToolbarFullScreenVisibility(.onHover)
        }
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .restorationBehavior(.disabled)

        Settings {
            MacSettingsView()
        }
    }
}

enum WindowID {
    static let hosts = "hosts"
    static let session = "session"
    static let display = "display"
}

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// 終了の途中か（終了でウインドウが閉じるのを、利用者が閉じたものと取り違えないために見る）
    @MainActor private(set) static var isTerminating = false

    #if DEBUG
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { MacTestHooks.keepWindowsOnTestScreen() }
    }
    #endif

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { Self.isTerminating = true }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 接続ウインドウが前面のまま終了しても、このMac全体のショートカットを止めたままにしない
        MainActor.assumeIsolated { GlobalHotKeys.restore() }
    }
}
