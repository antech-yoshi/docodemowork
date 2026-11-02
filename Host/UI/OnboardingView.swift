import Combine
import SwiftUI

/// 初回起動時の準備チェックリスト
struct OnboardingView: View {
    @EnvironmentObject private var controller: HostController
    @State private var launchAtLogin = LoginItem.isEnabled
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("iPhoneからこのMacを操作する準備").font(.title2.weight(.semibold))
                Text("上から順に設定してください。あとからメニューバーのアイコンでいつでも確認できます。")
                    .foregroundStyle(.secondary)
            }

            StepRow(number: 1, title: "Tailscaleに接続する", done: controller.tailscale.isConnected && !controller.tailscaleShieldsUp,
                    detail: controller.tailscale.isConnected
                        ? "接続中: \(controller.tailscale.connectAddresses.joined(separator: " / "))"
                        : "このMacとiPhoneの両方で、同じアカウントでTailscaleにログインしてください。") {
                EmptyView()
            }
            if controller.tailscaleShieldsUp {
                ShieldsUpWarning()
            }
            StepRow(number: 2, title: "画面収録を許可する", done: controller.screenRecordingGranted,
                    detail: "システム設定で「DocodemoWork Host」をオンにします。許可後にアプリの再起動を求められたら従ってください。") {
                Button("許可する…") {
                    Permissions.requestScreenRecording()
                    Permissions.openScreenRecordingSettings()
                }
            }
            StepRow(number: 3, title: "アクセシビリティを許可する", done: controller.accessibilityGranted,
                    detail: "iPhoneからマウスとキーボードを操作するために必要です。") {
                Button("許可する…") {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }
            }
            StepRow(number: 4, title: "ログイン時に自動で起動する", done: launchAtLogin,
                    detail: "Macを再起動しても待ち受けを続けられます（アプリを「アプリケーション」フォルダに置いてください）。") {
                Button("オンにする") {
                    try? LoginItem.set(true)
                    launchAtLogin = LoginItem.isEnabled
                }
            }
            StepRow(number: 5, title: "iPhoneを登録する", done: !controller.pairedDevices.isEmpty,
                    detail: "iPhoneに「どこでもワーク」を入れてから、QRコードを読み取って登録します。") {
                Button("iPhoneを追加…") { WindowPresenter.shared.showPairing() }
            }

            HStack {
                Spacer()
                Button("閉じる") {
                    UserDefaults.standard.set(true, forKey: HostSettings.Key.onboardingDone)
                    WindowPresenter.shared.close("onboarding")
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 520)
        .onReceive(refresh) { _ in
            controller.refreshStatus()
            launchAtLogin = LoginItem.isEnabled
        }
    }
}

private struct StepRow<Action: View>: View {
    let number: Int
    let title: String
    let done: Bool
    let detail: String
    @ViewBuilder let action: () -> Action

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Color.accentColor.opacity(0.15)).frame(width: 28, height: 28)
                if done {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !done { action() }
        }
    }
}
