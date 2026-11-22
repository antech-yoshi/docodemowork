import RemoteCore
import SwiftUI

/// 操作感・画質・入力・セキュリティの設定
struct SettingsView: View {
    var showsHostSection: Bool

    @EnvironmentObject private var model: AppModel

    @AppStorage(ClientPrefs.Key.pointerSpeed) private var pointerSpeed = 1.0
    @AppStorage(ClientPrefs.Key.pointerAcceleration) private var pointerAcceleration = true
    @AppStorage(ClientPrefs.Key.scrollSpeed) private var scrollSpeed = 1.0
    @AppStorage(ClientPrefs.Key.naturalScrolling) private var naturalScrolling = true
    @AppStorage(ClientPrefs.Key.tapToClick) private var tapToClick = true
    @AppStorage(ClientPrefs.Key.tapSensitivity) private var tapSensitivity = ClientPrefs.TapSensitivity.standard.rawValue
    @AppStorage(ClientPrefs.Key.longPressDrag) private var longPressDrag = true
    @AppStorage(ClientPrefs.Key.threeFingerDrag) private var threeFingerDrag = true
    @AppStorage(ClientPrefs.Key.padPinchZoom) private var padPinchZoom = true
    @AppStorage(ClientPrefs.Key.fourFingerSwipes) private var fourFingerSwipes = true
    @AppStorage(ClientPrefs.Key.swipeFingers) private var swipeFingers = ThisDevice.isPad ? 3 : 4
    @AppStorage(ClientPrefs.Key.fourFingerDownAction) private var fourFingerDownAction = ClientPrefs.FourFingerDownAction.closeMissionControl.rawValue
    @AppStorage(ClientPrefs.Key.haptics) private var haptics = true
    @AppStorage(ClientPrefs.Key.followPointer) private var followPointer = true
    @AppStorage(ClientPrefs.Key.qualityWiFi) private var qualityWiFi = QualityPreset.standard.rawValue
    @AppStorage(ClientPrefs.Key.qualityCellular) private var qualityCellular = QualityPreset.saver.rawValue
    @AppStorage(ClientPrefs.Key.audioEnabled) private var audioEnabled = false
    @AppStorage(ClientPrefs.Key.requireBiometrics) private var requireBiometrics = false
    @AppStorage(ClientPrefs.Key.deviceName) private var deviceName = ThisDevice.name
    @AppStorage(ClientPrefs.Key.textSendMode) private var textSendMode = ClientPrefs.TextSendMode.immediate.rawValue

    /// 3本指・4本指の使い方の説明（設定に合わせて変わる）
    private var threeAndFourFingerSummary: String {
        var parts: [String] = []
        if threeFingerDrag { parts.append("3本指でドラッグ") }
        if fourFingerSwipes { parts.append("\(swipeFingers == 3 ? 3 : 4)本指のスワイプで操作スペースの切り替えとMission Control") }
        return parts.isEmpty ? "" : parts.joined(separator: "、") + "。"
    }

    var body: some View {
        Form {
            Section {
                LabeledSlider(title: "ポインターの速さ", value: $pointerSpeed, range: 0.3...3.0)
                Toggle("速く動かすと遠くまで動く（加速）", isOn: $pointerAcceleration)
                LabeledSlider(title: "スクロールの速さ", value: $scrollSpeed, range: 0.3...3.0)
                Picker("スクロールの向き", selection: $naturalScrolling) {
                    Text("ナチュラル（指に内容が付いてくる）").tag(true)
                    Text("逆方向").tag(false)
                }
                Toggle("タップでクリック", isOn: $tapToClick)
                Picker("タップの感度", selection: $tapSensitivity) {
                    ForEach(ClientPrefs.TapSensitivity.allCases) { item in
                        Text(item.displayName).tag(item.rawValue)
                    }
                }
            } header: {
                Text("トラックパッド")
            } footer: {
                Text("1本指で移動・タップで左クリック、2本指でスクロール・タップで右クリック・ピンチで表示の拡大縮小。" + threeAndFourFingerSummary)
            }

            Section {
                Toggle("1本指の長押しでボタンを押したままにする", isOn: $longPressDrag)
                Toggle("2本指のピンチで表示を拡大・縮小", isOn: $padPinchZoom)
                Toggle("スワイプで操作スペースを切り替える（Mission Controlも）", isOn: $fourFingerSwipes)
                Picker("スワイプに使う指", selection: $swipeFingers) {
                    Text("3本指").tag(3)
                    Text("4本指").tag(4)
                }
                .disabled(!fourFingerSwipes)
                Picker("下にスワイプ", selection: $fourFingerDownAction) {
                    ForEach(ClientPrefs.FourFingerDownAction.allCases) { item in
                        Text(item.displayName).tag(item.rawValue)
                    }
                }
                .disabled(!fourFingerSwipes)
                Toggle("3本指でドラッグ", isOn: $threeFingerDrag)
            } header: {
                Text("ジェスチャー")
            } footer: {
                Text("スワイプとドラッグの両方を3本指にしているときは、素早く払って指を離すとスワイプ、指を置いたまま動かすとドラッグになります（触れてすぐ動かしたドラッグは、動き出しが少し遅れます）。"
                    + (ThisDevice.isPad ? "iPadでは、4本指・5本指の操作はiPad自身のジェスチャー（アプリの切り替えなど）に使われ、アプリからは止められないため、3本指を初期値にしています。" : ""))
            }

            Section {
                Toggle("拡大中はポインターに合わせて表示を動かす", isOn: $followPointer)
            } header: {
                Text("画面表示")
            } footer: {
                Text("トラックパッドの背景にMacの画面を表示します。\(ThisDevice.name)側に疑似カーソルは表示せず、映像内のMacのポインターがそのまま見えます。")
            }

            Section {
                Picker("Wi-Fiのとき", selection: $qualityWiFi) {
                    ForEach(QualityPreset.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                Picker("モバイル通信のとき", selection: $qualityCellular) {
                    ForEach(QualityPreset.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                Toggle("接続したらMacの音を流す", isOn: $audioEnabled)
            } header: {
                Text("画質と音声")
            } footer: {
                Text("高画質: 最大2560px・60fps / 標準: 最大1920px・30fps / 通信量節約: 最大1280px・15fps。画面が変わらない間はほとんど通信しません。")
            }

            Section("文字入力") {
                Picker("文字の送り方", selection: $textSendMode) {
                    ForEach(ClientPrefs.TextSendMode.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                NavigationLink("ショートカットバーの項目") {
                    ShortcutEditorView()
                }
                Toggle("触覚フィードバック", isOn: $haptics)
            }

            Section {
                Toggle("接続の前に\(Biometrics.methodName)で本人確認する", isOn: $requireBiometrics)
                TextField("この\(ThisDevice.name)の名前", text: $deviceName)
                LabeledContent("この\(ThisDevice.name)の鍵の指紋") {
                    Text(model.identity.fingerprint).font(.footnote.monospaced())
                }
            } header: {
                Text("セキュリティ")
            } footer: {
                Text("名前はMacの登録端末一覧に表示されます。接続にはTailscaleへの参加に加えて、この\(ThisDevice.name)の鍵による認証が必要です。")
            }

            if showsHostSection {
                Section("このアプリについて") {
                    LabeledContent("バージョン", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")
                    LabeledContent("通信方式", value: "TCP + ChaCha20-Poly1305")
                    LabeledContent("映像", value: "H.264（ハードウェア）")
                }
            }
        }
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.1f×", value)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $value, in: range, step: 0.1)
        }
    }
}

/// ショートカットバーに並べるキーの選択と並べ替え
struct ShortcutEditorView: View {
    @AppStorage(ClientPrefs.Key.shortcutIDs) private var shortcutIDsRaw = ShortcutCatalog.defaultIDs.joined(separator: ",")

    private var selected: [String] {
        shortcutIDsRaw.split(separator: ",").map(String.init)
    }

    var body: some View {
        List {
            Section("表示する（ドラッグで並べ替え）") {
                ForEach(ShortcutCatalog.definitions(for: selected)) { item in
                    row(item, isOn: true)
                }
                .onMove { from, to in
                    var ids = selected
                    ids.move(fromOffsets: from, toOffset: to)
                    shortcutIDsRaw = ids.joined(separator: ",")
                }
                .onDelete { offsets in
                    var ids = selected
                    ids.remove(atOffsets: offsets)
                    shortcutIDsRaw = ids.joined(separator: ",")
                }
            }
            Section("追加できるキー") {
                ForEach(ShortcutCatalog.all.filter { !selected.contains($0.id) }) { item in
                    row(item, isOn: false)
                }
            }
            Section {
                Button("初期設定に戻す") {
                    shortcutIDsRaw = ShortcutCatalog.defaultIDs.joined(separator: ",")
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("ショートカットバー")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ item: ShortcutDefinition, isOn: Bool) -> some View {
        HStack {
            Text(item.title)
            Text(item.combo.modifiers.symbols).foregroundStyle(.secondary)
            Spacer()
            if !isOn {
                Button {
                    shortcutIDsRaw = (selected + [item.id]).joined(separator: ",")
                } label: {
                    Image(systemName: "plus.circle.fill").foregroundStyle(.green)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}
