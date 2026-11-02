import RemoteCore
import SwiftUI

struct HostSettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem { Label("一般", systemImage: "gearshape") }
            DevicesSettingsTab()
                .tabItem { Label("登録端末", systemImage: "iphone.gen3") }
            SecuritySettingsTab()
                .tabItem { Label("セキュリティ", systemImage: "lock.shield") }
            DiagnosticsTab()
                .tabItem { Label("状態", systemImage: "stethoscope") }
        }
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 470, maxHeight: .infinity)
    }
}

private struct GeneralSettingsTab: View {
    @EnvironmentObject private var controller: HostController
    @AppStorage(HostSettings.Key.port) private var port = Int(RemoteProtocol.defaultPort)
    @AppStorage(HostSettings.Key.preventSleep) private var preventSleep = true
    @AppStorage(HostSettings.Key.notifyOnConnect) private var notifyOnConnect = true
    @AppStorage(HostSettings.Key.textInputMethod) private var textInputMethod = HostSettings.TextInputMethod.unicode.rawValue
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginItemError: String?
    @State private var portText = ""

    var body: some View {
        Form {
            Section {
                Toggle("ログイン時に自動で起動する", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            try LoginItem.set(enabled)
                            loginItemError = nil
                        } catch {
                            loginItemError = "設定できませんでした（\(error.localizedDescription)）。アプリを「アプリケーション」フォルダに置いてから試してください。"
                            launchAtLogin = LoginItem.isEnabled
                        }
                    }
                if let loginItemError {
                    Text(loginItemError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Macを自動でスリープさせない（ディスプレイの消灯は可）", isOn: $preventSleep)
                    .onChange(of: preventSleep) { controller.settingsChanged() }
                Text("スリープ中のMacにはTailscale経由でも接続できません。外出先から使う場合はオンにしてください。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("iPhoneから接続されたら通知する", isOn: $notifyOnConnect)
            }
            Section("接続") {
                HStack {
                    TextField("受付ポート", text: $portText)
                        .frame(width: 110)
                        .onSubmit(applyPort)
                    Button("適用", action: applyPort)
                        .disabled(Int(portText) == port)
                    Spacer()
                }
                Text("iPhone側の接続先にも同じポートを設定してください（初期値 \(RemoteProtocol.defaultPort)）。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("文字入力") {
                Picker("iPhoneから送った文字の入れ方", selection: $textInputMethod) {
                    ForEach(HostSettings.TextInputMethod.allCases) { method in
                        Text(method.displayName).tag(method.rawValue)
                    }
                }
                Text("直接入力では、Macの日本語入力がオンでも一時的に英字に切り替えて、iPhoneで変換済みの文字をそのまま入れます。うまく入らないアプリがある場合はクリップボード経由を選んでください（Macのクリップボードは入力後に元へ戻します）。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { portText = String(port) }
    }

    private func applyPort() {
        guard let value = Int(portText), (1024...65535).contains(value) else {
            portText = String(port)
            return
        }
        port = value
        controller.settingsChanged()
    }
}

private struct DevicesSettingsTab: View {
    @EnvironmentObject private var controller: HostController
    @AppStorage(HostSettings.Key.expiryDays) private var expiryDays = 180

    var body: some View {
        Form {
            Section("登録済みのiPhone") {
                if controller.pairedDevices.isEmpty {
                    Text("まだ登録されていません。メニューの「iPhoneを追加…」から登録してください。")
                        .foregroundStyle(.secondary)
                }
                ForEach(controller.pairedDevices) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).font(.headline)
                            Text("\(device.model) · 指紋 \(device.fingerprint)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("登録 \(device.pairedAt.formatted(date: .abbreviated, time: .shortened)) · 最終接続 \(device.lastSeenAt?.formatted(date: .abbreviated, time: .shortened) ?? "なし")")
                                .font(.caption2).foregroundStyle(.tertiary)
                            if device.isExpired(expiryDays: expiryDays) {
                                Text("有効期限切れ（再ペアリングが必要）").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Button("登録解除", role: .destructive) { controller.revoke(device) }
                    }
                }
            }
            Section {
                Picker("使われていない端末を自動で無効にする", selection: $expiryDays) {
                    Text("しない").tag(0)
                    Text("30日").tag(30)
                    Text("90日").tag(90)
                    Text("180日").tag(180)
                    Text("365日").tag(365)
                }
                Text("最後の接続からこの期間が過ぎた端末は接続できなくなります（もう一度ペアリングすれば使えます）。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SecuritySettingsTab: View {
    @EnvironmentObject private var controller: HostController
    @AppStorage(HostSettings.Key.clipboardAllowed) private var clipboardAllowed = false
    @AppStorage(HostSettings.Key.unlockAllowed) private var unlockAllowed = true
    @AppStorage(HostSettings.Key.allowLAN) private var allowLAN = false
    @AppStorage(HostSettings.Key.allowLoopback) private var allowLoopback = false

    var body: some View {
        Form {
            Section("iPhoneに許可する操作") {
                Toggle("クリップボードの送受信を許可する", isOn: $clipboardAllowed)
                    .onChange(of: clipboardAllowed) { controller.settingsChanged() }
                Text("iPhoneのメニューから明示的に操作したときだけ、文字をやり取りします（自動同期はしません）。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("ロック画面の解除操作を許可する（試験的）", isOn: $unlockAllowed)
                    .onChange(of: unlockAllowed) { controller.settingsChanged() }
                Text("iPhoneでFace ID等の本人確認をしたうえで、ロック画面にパスワードを入力します。パスワードは保存しません。macOSがロック画面への入力を受け付けない場合は解除できません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("待ち受け") {
                Toggle("LAN上のすべてのアドレスでも待ち受ける（非推奨）", isOn: $allowLAN)
                    .onChange(of: allowLAN) { controller.settingsChanged() }
                Toggle("このMac内（127.0.0.1）からの接続を受け付ける（開発用）", isOn: $allowLoopback)
                    .onChange(of: allowLoopback) { controller.settingsChanged() }
                Text("通常はTailscaleのアドレスだけで待ち受けます。どの場合もペアリング済みの端末しか操作できません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("緊急時") {
                HStack {
                    Button("接続中の端末を切断", role: .destructive) { controller.disconnectActiveSession() }
                        .disabled(controller.activeSession == nil)
                    Button("受付を停止") { controller.listeningEnabled = false }
                        .disabled(!controller.listeningEnabled)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct DiagnosticsTab: View {
    @EnvironmentObject private var controller: HostController

    var body: some View {
        Form {
            Section("権限") {
                PermissionRow(title: "画面収録", detail: "Macの画面をiPhoneに映すため", granted: controller.screenRecordingGranted) {
                    Permissions.requestScreenRecording()
                    Permissions.openScreenRecordingSettings()
                }
                PermissionRow(title: "アクセシビリティ", detail: "iPhoneからマウス・キーボードを操作するため", granted: controller.accessibilityGranted) {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }
                Text("画面収録を許可した直後は、このアプリの再起動が必要なことがあります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Mission Control・操作スペース") {
                HStack {
                    Image(systemName: controller.spacesShortcutsEnabled ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(controller.spacesShortcutsEnabled ? .green : .orange)
                    Text(controller.spacesShortcutsEnabled
                        ? "「左/右の操作スペースに移動」のショートカットが有効です（4本指の左右スワイプが使えます）"
                        : "「左/右の操作スペースに移動」のショートカットが無効です")
                    Spacer()
                    if !controller.spacesShortcutsEnabled {
                        Button("設定を開く") { Permissions.openKeyboardShortcutSettings() }
                    }
                }
            }
            Section("このMac") {
                LabeledContent("名前", value: controller.hostName)
                LabeledContent("鍵の指紋", value: controller.identity.fingerprint)
                LabeledContent("Tailscale", value: controller.tailscale.connectAddresses.joined(separator: ", ").isEmpty ? "未接続" : controller.tailscale.connectAddresses.joined(separator: ", "))
                LabeledContent("待ち受け", value: controller.listening.map { "\($0.address ?? "*"):\($0.port)" }.sorted().joined(separator: ", ").isEmpty ? "なし" : controller.listening.map { "\($0.address ?? "*"):\($0.port)" }.sorted().joined(separator: ", "))
            }
            Section("最近の出来事") {
                if controller.events.isEmpty {
                    Text("まだありません").foregroundStyle(.secondary)
                }
                ForEach(controller.events) { event in
                    HStack(alignment: .firstTextBaseline) {
                        Text(event.date.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text(event.message).font(.caption)
                            .foregroundStyle(event.isWarning ? .orange : .primary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { controller.refreshStatus() }
    }
}
