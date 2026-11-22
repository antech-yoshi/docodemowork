import RemoteCore
import SwiftUI

/// 「メニュー」：画質・音声・解像度・Mac のロック・通信状況・切断（Mac の操作とクリップボードは「アクション」にまとめる）
struct SessionMenuSheet: View {
    @ObservedObject var session: RemoteSession
    @Binding var fullscreen: Bool
    let onUnlock: () -> Void
    let onDisconnect: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("画質", selection: Binding(get: { session.quality }, set: { session.setQuality($0) })) {
                        ForEach(QualityPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle(isOn: Binding(get: { session.audioEnabled }, set: { session.setAudioEnabled($0) })) {
                        Label("Macの音を聞く", systemImage: "speaker.wave.2")
                    }
                    Toggle(isOn: $fullscreen) {
                        Label("全画面表示", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                } header: {
                    Text("表示")
                } footer: {
                    Text("いまの回線（\(session.network.displayName)）では「\(session.quality.displayName)」を使います。モバイル通信では通信量節約が初期値です。")
                }

                if let displays = session.hostStatus?.displays, displays.count > 1 {
                    Section("ディスプレイ") {
                        ForEach(displays) { display in
                            Button {
                                session.send(.selectDisplay(display.id))
                            } label: {
                                HStack {
                                    Text(display.name)
                                    Text("\(display.width)×\(display.height)").foregroundStyle(.secondary)
                                    Spacer()
                                    if session.hostStatus?.activeDisplayID == display.id {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }

                resolutionSection

                Section("Macのロック") {
                    Button {
                        system(.lockScreen)
                    } label: {
                        Label("Macをロック", systemImage: "lock")
                    }
                    if session.hostStatus?.screenLocked == true {
                        Button(action: onUnlock) {
                            Label("ロック解除…", systemImage: "lock.open")
                        }
                    }
                }

                Section("通信状況") {
                    StatsView(session: session)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    NavigationLink {
                        SettingsView(showsHostSection: false)
                    } label: {
                        Label("操作感の設定", systemImage: "slider.horizontal.3")
                    }
                    Button(role: .destructive, action: onDisconnect) {
                        Label("切断する", systemImage: "xmark.circle")
                    }
                }
            }
            .navigationTitle(session.host.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }

    /// 接続中だけ Mac の解像度を下げて、iPhone で文字を大きく見せる（試験的）
    @ViewBuilder
    private var resolutionSection: some View {
        if let status = session.hostStatus {
            Section {
                if status.supports(.displayResolution), let choice = status.resolution {
                    if choice.options.isEmpty {
                        Text("このディスプレイ（\(choice.original.label)）では、これより下げられる解像度がありません。")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker(selection: Binding(get: { selectedResolution(in: choice) }, set: { session.setResolution($0) })) {
                            Text("元のまま（\(choice.original.label)）").tag(DisplayResolution?.none)
                            ForEach(choice.options, id: \.self) { option in
                                Text(option.label).tag(DisplayResolution?.some(option))
                            }
                        } label: {
                            Label("Macの解像度", systemImage: "textformat.size")
                        }
                    }
                } else {
                    Text("Mac側のアプリを新しくすると選べます。").foregroundStyle(.secondary)
                }
            } header: {
                Text("文字の大きさ（試験的）")
            } footer: {
                Text("接続中だけMacの解像度を下げて、文字を大きく映します。次の接続でも同じ解像度にし、切断すると元に戻します（一時的に切れたときは1分後）。Macのウインドウの位置や大きさが変わることがあります。")
            }
        }
    }

    private func selectedResolution(in choice: ResolutionChoice) -> DisplayResolution? {
        session.preferredResolution.flatMap { choice.options.contains($0) ? $0 : nil }
    }

    private func system(_ action: SystemAction) {
        session.send(.systemAction(action))
        Haptics.click()
        dismiss()
    }
}

/// ロック画面の解除。Face ID などで本人確認してから、パスワードを Mac のロック画面に入力する。
struct UnlockSheet: View {
    @ObservedObject var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Macのログインパスワード", text: $password)
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit(send)
                } footer: {
                    Text("本人確認のあと、Macのロック画面にパスワードを入力します。パスワードはこの\(ThisDevice.name)にもMacにも保存しません。macOSの制限でロック画面への入力が受け付けられない場合は解除できません（試験的な機能です）。")
                }
                Section {
                    Button(action: send) {
                        HStack {
                            Spacer()
                            if working { ProgressView() } else { Label("本人確認してロック解除", systemImage: "faceid") }
                            Spacer()
                        }
                    }
                    .disabled(password.isEmpty || working)
                }
            }
            .navigationTitle("Macのロック解除")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
            .onAppear { focused = true }
        }
    }

    private func send() {
        guard !password.isEmpty, !working else { return }
        working = true
        Task {
            let ok = await Biometrics.authenticate(reason: "Macのロックを解除します")
            working = false
            guard ok else { return }
            session.send(.unlock(password: password))
            session.post(Notice(.info, "ロック解除を試しています…"))
            password = ""
            dismiss()
        }
    }
}
