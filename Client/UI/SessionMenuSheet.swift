import RemoteCore
import SwiftUI

/// 「メニュー」：画質・音声・Mac の操作・クリップボード・通信状況・切断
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

                Section("Macの操作") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                        ActionTile(title: "Mission Control", symbol: "rectangle.3.group") { system(.missionControl) }
                        ActionTile(title: "アプリのウインドウ", symbol: "macwindow.on.rectangle") { system(.appExpose) }
                        ActionTile(title: "デスクトップ", symbol: "menubar.dock.rectangle") { system(.showDesktop) }
                        ActionTile(title: "左のスペース", symbol: "arrow.left.square") { system(.spaceLeft) }
                        ActionTile(title: "右のスペース", symbol: "arrow.right.square") { system(.spaceRight) }
                        ActionTile(title: "画面を起こす", symbol: "sun.max") { session.send(.wakeDisplay) }
                        ActionTile(title: "Macをロック", symbol: "lock") { system(.lockScreen) }
                        if session.hostStatus?.screenLocked == true {
                            ActionTile(title: "ロック解除…", symbol: "lock.open") { onUnlock() }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Button {
                        guard let text = UIPasteboard.general.string, !text.isEmpty else {
                            session.post(Notice(.info, "iPhoneのクリップボードに文字がありません。"))
                            return
                        }
                        session.send(.clipboardPush(text))
                        dismiss()
                    } label: {
                        Label("iPhoneのクリップボードをMacへ送る", systemImage: "arrow.up.doc.on.clipboard")
                    }
                    Button {
                        session.send(.clipboardPull)
                        dismiss()
                    } label: {
                        Label("Macのクリップボードを取り込む", systemImage: "arrow.down.doc")
                    }
                } header: {
                    Text("クリップボード")
                } footer: {
                    if session.hostStatus?.clipboardAllowed == false {
                        Text("Mac側の設定（セキュリティ）で「クリップボードの送受信を許可する」をオンにすると使えます。")
                    }
                }
                .disabled(session.hostStatus?.clipboardAllowed == false)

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

    private func system(_ action: SystemAction) {
        session.send(.systemAction(action))
        Haptics.click()
        dismiss()
    }
}

private struct ActionTile: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title3)
                Text(title).font(.caption2).multilineTextAlignment(.center).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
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
                    Text("本人確認のあと、Macのロック画面にパスワードを入力します。パスワードはこのiPhoneにもMacにも保存しません。macOSの制限でロック画面への入力が受け付けられない場合は解除できません（試験的な機能です）。")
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
