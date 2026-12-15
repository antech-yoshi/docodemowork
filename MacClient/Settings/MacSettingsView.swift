import RemoteCore
import SwiftUI

/// 「設定…」（⌘,）
struct MacSettingsView: View {
    @AppStorage(ClientPrefs.Key.deviceName) private var deviceName = ""
    @AppStorage(ClientPrefs.Key.requireBiometrics) private var requireBiometrics = false
    @AppStorage(ClientPrefs.Key.qualityWiFi) private var qualityWiFi = QualityPreset.standard.rawValue
    @AppStorage(ClientPrefs.Key.qualityCellular) private var qualityCellular = QualityPreset.saver.rawValue
    @AppStorage(ClientPrefs.Key.audioEnabled) private var audioEnabled = false
    @AppStorage(MacPrefs.Key.pointerStyle) private var pointerStyle = MacPrefs.PointerStyle.dot.rawValue
    @AppStorage(MacPrefs.Key.forwardCommandShortcuts) private var forwardCommandShortcuts = true
    @AppStorage(ClientPrefs.Key.fourFingerSwipes) private var fourFingerSwipes = true
    @AppStorage(ClientPrefs.Key.fourFingerDownAction) private var fourFingerDownAction = ClientPrefs.FourFingerDownAction.closeMissionControl.rawValue
    @AppStorage(UpdateKey.automatic) private var automaticUpdates = true
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Form {
            Section {
                TextField("このMacの名前", text: $deviceName)
                Toggle("接続する前にTouch IDで確認する", isOn: $requireBiometrics)
            } footer: {
                Text("名前は接続先の「登録済み」一覧と接続の通知に出ます。ペアリングと接続のときに伝えます。")
            }

            Section("画質") {
                Picker("Wi-Fi・有線", selection: $qualityWiFi) {
                    ForEach(QualityPreset.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                Picker("テザリング", selection: $qualityCellular) {
                    ForEach(QualityPreset.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                Toggle("接続先の音を聞く", isOn: $audioEnabled)
            }

            Section {
                Picker("このMacのポインター", selection: $pointerStyle) {
                    ForEach(MacPrefs.PointerStyle.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                Toggle("⌘Q・⌘Tab・⌘スペースなどのショートカットも接続先に送る", isOn: $forwardCommandShortcuts)
            } header: {
                Text("操作")
            } footer: {
                Text("オンのとき、接続ウインドウが前面のあいだは、⌘Q・⌘W のほか、⌘Tab・⌘スペース（Alfred など）・⌃↑ など、このMac全体のショートカットも接続先で働きます（試験的）。このMacに戻るときは、ほかのウインドウや Dock をクリックしてください。オフにすると、⌘を使うショートカットはこのMacが受け取ります。")
            }

            Section {
                Toggle("4本指のスワイプを接続先に送る", isOn: $fourFingerSwipes)
                Picker("4本指で下へスワイプ", selection: $fourFingerDownAction) {
                    ForEach(ClientPrefs.FourFingerDownAction.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                .disabled(!fourFingerSwipes)
                LabeledContent("このMacのジェスチャーの横取り") {
                    if accessibilityGranted {
                        Label("許可済み", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("アクセシビリティを許可…") {
                            DockSwipeInterceptor.requestPermission()
                        }
                    }
                }
                .disabled(!fourFingerSwipes)
            } header: {
                Text("トラックパッド")
            } footer: {
                Text("接続先の画面の上で4本指を上に払うと Mission Control、左右に払うと操作スペースの切り替えを接続先で行います。このMacで同じジェスチャー（システム設定 > トラックパッド > その他のジェスチャ）がオンのままでも、接続ウインドウが前面のときだけこのMacの Mission Control を止めて接続先へ送ります（試験的。アクセシビリティの許可が必要です）。ほかのアプリでは、いつもどおりこのMacで動きます。")
            }

            updateSection
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 800)
        .onAppear { accessibilityGranted = DockSwipeInterceptor.isPermitted }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // システム設定で許可してから戻ってきたとき
            accessibilityGranted = DockSwipeInterceptor.isPermitted
        }
    }

    @State private var accessibilityGranted = false

    // MARK: - アップデート

    @State private var tokenDraft = ""
    @State private var tokenSaved = false
    @State private var tokenMessage: String?

    @ViewBuilder private var updateSection: some View {
        Section {
            LabeledContent("いまの版", value: updater.currentLabel)
            if updater.repository != nil {
                Toggle("起動したときと1日1回、新しい版を確かめる", isOn: $automaticUpdates)
                LabeledContent("GitHub のトークン") {
                    HStack {
                        SecureField("トークン", text: $tokenDraft, prompt: Text(tokenSaved ? "保存済み" : "github_pat_…"))
                            .labelsHidden()
                            .onSubmit(saveToken)
                        Button("保存", action: saveToken)
                            .disabled(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if tokenSaved {
                            Button("消す", action: deleteToken)
                        }
                    }
                }
                if let tokenMessage {
                    Text(tokenMessage).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("今すぐ確かめる") { updater.checkNow() }
                        .disabled(!updater.canCheck)
                    Spacer()
                    Text(updateStatus).font(.callout).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("アップデート")
        } footer: {
            Text(updateFooter)
        }
        .onAppear { tokenSaved = UpdateToken.saved != nil }
    }

    private var updateStatus: String {
        if let available = updater.available {
            return "新しい版があります（\(Updater.label(for: available.build))）"
        }
        guard let lastChecked = updater.lastChecked else { return "まだ確かめていません" }
        return "最後に確かめた日時: " + lastChecked.formatted(date: .abbreviated, time: .shortened)
    }

    private var updateFooter: String {
        guard let repository = updater.repository else {
            return "このアプリには、新しい版を探しに行く先が入っていません（Xcode から動かした開発版など）。scripts/install-mac-client.sh で組み立てて入れたアプリで使えます。"
        }
        let cli = UpdateToken.githubCLIPath == nil ? "" : "トークンを入れていなければ、この Mac の gh（GitHub CLI）のログインを使います。"
        return "GitHub の \(repository) の Release から新しい版を探し、見つけたら画面の右上で知らせます。メニューの「どこでもワーク」>「アップデートを確認…」からも確かめられます。公開のリポジトリならトークンは要りません。非公開のときだけ、このリポジトリの「Contents」を読むことだけを許した fine-grained トークンを入れてください（キーチェーンに保存します）。\(cli)"
    }

    private func saveToken() {
        let token = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        do {
            try UpdateToken.save(token)
            tokenDraft = ""
            tokenSaved = true
            tokenMessage = "トークンを保存しました。「今すぐ確かめる」で使えるか確かめられます。"
        } catch {
            tokenMessage = "トークンを保存できませんでした（\(error.localizedDescription)）。"
        }
    }

    private func deleteToken() {
        do {
            try UpdateToken.delete()
            tokenSaved = false
            tokenMessage = "トークンを消しました。"
        } catch {
            tokenMessage = "トークンを消せませんでした（\(error.localizedDescription)）。"
        }
    }
}
