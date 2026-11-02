import AppKit
import SwiftUI

@main
struct DocodemoWorkHostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = HostController.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(controller)
                .environmentObject(controller.pairing)
        } label: {
            Image(systemName: controller.menuBarSymbol)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            HostController.shared.start()
            if HostSettings.keepPairingOpen { HostController.shared.pairing.open() }
            #if DEBUG
            // 動作確認用：起動引数 -openWindow pairing|onboarding|settings
            switch UserDefaults.standard.string(forKey: "openWindow") {
            case "pairing": WindowPresenter.shared.showPairing()
            case "onboarding": WindowPresenter.shared.showOnboarding()
            case "settings": WindowPresenter.shared.showSettings()
            default: break
            }
            #endif
            if !UserDefaults.standard.bool(forKey: HostSettings.Key.onboardingDone) {
                WindowPresenter.shared.showOnboarding()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { HostController.shared.shutdown() }
        // iPhone に切断を伝える時間を少しだけ取る
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// メニューバー常駐アプリなので、ウインドウは AppKit で管理して確実に前面へ出す
@MainActor
final class WindowPresenter {
    static let shared = WindowPresenter()

    private var windows: [String: NSWindow] = [:]
    private var closeObservers: [String: NSObjectProtocol] = [:]

    func showPairing() {
        let controller = HostController.shared
        show(id: "pairing", title: "iPhoneを追加", size: CGSize(width: 500, height: 620), onClose: { controller.pairing.close() }) {
            PairingView()
                .environmentObject(controller)
                .environmentObject(controller.pairing)
        }
    }

    func showSettings() {
        let controller = HostController.shared
        show(id: "settings", title: "DocodemoWork Host の設定", size: CGSize(width: 600, height: 520), resizable: true, scrollable: false) {
            HostSettingsView()
                .environmentObject(controller)
        }
    }

    func showOnboarding() {
        let controller = HostController.shared
        show(id: "onboarding", title: "DocodemoWork Host へようこそ", size: CGSize(width: 560, height: 560), alignment: .top) {
            OnboardingView()
                .environmentObject(controller)
        }
    }

    func close(_ id: String) {
        windows[id]?.close()
    }

    private func show<Content: View>(
        id: String,
        title: String,
        size: CGSize,
        resizable: Bool = false,
        scrollable: Bool = true,
        alignment: Alignment = .center,
        onClose: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        if let window = windows[id] {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        // 中身に合わせてウインドウを自動で伸縮させると、表示の更新（ペアリングの残り時間など）のたびに
        // ウインドウ枠とレイアウトが互いに更新し合い、macOS に強制終了されることがあった。
        // ウインドウは固定の大きさにして、中身はその中に収める。
        let hosting = NSHostingView(rootView: WindowContent(scrollable: scrollable, alignment: alignment, content: content()))
        hosting.sizingOptions = []
        let style: NSWindow.StyleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable, .miniaturizable]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        window.contentView = hosting
        window.contentMinSize = size
        window.title = title
        window.isReleasedWhenClosed = false
        window.center()
        windows[id] = window
        closeObservers[id] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                onClose?()
                self?.windows.removeValue(forKey: id)
                if let observer = self?.closeObservers.removeValue(forKey: id) {
                    NotificationCenter.default.removeObserver(observer)
                }
            }
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

/// 固定サイズのウインドウの中身。収まらない場合はスクロールできるようにする。
private struct WindowContent<Content: View>: View {
    let scrollable: Bool
    let alignment: Alignment
    let content: Content

    var body: some View {
        if scrollable {
            GeometryReader { proxy in
                ScrollView {
                    content.frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: alignment)
                }
            }
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        }
    }
}
