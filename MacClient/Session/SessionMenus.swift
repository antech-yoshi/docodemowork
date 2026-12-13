import AppKit
import RemoteCore
import SwiftUI

// 接続ウインドウのツールバーとメニューバーで同じ項目を出す。
// ⌘Space・⌘Tab・Mission Control などはこの Mac が先に受け取ってしまうため、ここから送る。

extension FocusedValues {
    /// いま前面の接続ウインドウの「ロック解除」シート
    @Entry var unlockSheet: Binding<Bool>?
}

/// メニューバーの「操作」と「表示」。前面の接続ウインドウに対して実行する。
struct SessionCommands: Commands {
    @FocusedObject private var session: RemoteSession?
    @FocusedValue(\.unlockSheet) private var unlockSheet

    var body: some Commands {
        CommandMenu("操作") {
            ActionsMenuContent(session: session, onUnlock: { unlockSheet?.wrappedValue = true })
            Divider()
            ClipboardMenuContent(session: session)
        }
        CommandGroup(before: .toolbar) {
            ViewMenuContent(session: session)
            Divider()
        }
    }
}

/// 接続先の Mac で実行する操作
struct ActionsMenuContent: View {
    let session: RemoteSession?
    var onUnlock: () -> Void = {}

    var body: some View {
        Group {
            Button("Spotlight（⌘スペース）") { combo(MacKey.space, .command) }
            Button("Mission Control") { system(.missionControl) }
            Button("アプリケーションウインドウ") { system(.appExpose) }
            Button("デスクトップを表示") { system(.showDesktop) }
            Button("左の操作スペースへ") { system(.spaceLeft) }
            Button("右の操作スペースへ") { system(.spaceRight) }
            Button("前面のウインドウを最大化") { system(.maximizeWindow) }
                .disabled(status?.supports(.maximizeWindow) != true)
            Menu("ショートカットを送る") {
                Button("アプリを切り替える（⌘Tab）") { combo(MacKey.tab, .command) }
                Button("入力ソースを切り替える（⌃スペース）") { combo(MacKey.space, .control) }
                Button("画面全体を撮る（⇧⌘3）") { combo(MacKey.n3, [.shift, .command]) }
                Button("範囲を選んで撮る（⇧⌘4）") { combo(MacKey.n4, [.shift, .command]) }
                Button("スクリーンショットと画面収録（⇧⌘5）") { combo(MacKey.n5, [.shift, .command]) }
                Button("アプリを強制終了…（⌥⌘esc）") { combo(MacKey.escape, [.option, .command]) }
            }
            Divider()
            Button("画面を起こす") { session?.send(.wakeDisplay) }
            Button("Macをロック") { system(.lockScreen) }
            Button("ロックを解除…", action: onUnlock)
                .disabled(status?.screenLocked != true || status?.unlockAllowed != true)
        }
        .disabled(session?.isConnected != true)
    }

    private var status: HostStatus? { session?.hostStatus }

    private func system(_ action: SystemAction) {
        session?.send(.systemAction(action))
    }

    private func combo(_ keyCode: UInt16, _ modifiers: KeyModifiers) {
        session?.send(.keyCombo(KeyCombo(keyCode: keyCode, modifiers: modifiers)))
    }
}

/// クリップボードの文字のやり取り（接続先で許可されているときだけ）
struct ClipboardMenuContent: View {
    let session: RemoteSession?

    var body: some View {
        Group {
            Button("このMacのクリップボードを送る", action: push)
            Button("接続先のクリップボードを取り込む") { session?.send(.clipboardPull) }
        }
        .disabled(session?.isConnected != true || session?.hostStatus?.clipboardAllowed == false)
        if session?.hostStatus?.clipboardAllowed == false {
            Text("クリップボードは接続先の設定（セキュリティ）で許可すると使えます")
        }
    }

    private func push() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            session?.post(Notice(.info, "このMacのクリップボードに文字がありません。"))
            return
        }
        session?.send(.clipboardPush(text))
    }
}

/// 画質・音・ディスプレイ・解像度
struct ViewMenuContent: View {
    let session: RemoteSession?
    @AppStorage(MacPrefs.Key.canvasArrangement) private var arrangement = DisplayCanvas.Arrangement.automatic

    var body: some View {
        if let session {
            Picker("画質", selection: Binding(get: { session.quality }, set: { session.setQuality($0) })) {
                ForEach(QualityPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            Toggle("接続先の音を聞く", isOn: Binding(get: { session.audioEnabled }, set: { session.setAudioEnabled($0) }))
            if let status = session.hostStatus {
                if status.displays.count > 1 {
                    let separate = session.splitDisplays != nil
                    // 並べて映している（接続先が1枚に並べた映像か、ディスプレイごとの映像をこちらで1つのウインドウに並べている）
                    let showsAll = (status.showsAllDisplays == true || session.composedDisplays != nil) && !separate
                    Menu("ディスプレイ") {
                        ForEach(Array(status.displays.enumerated()), id: \.element.id) { index, display in
                            Toggle("\(index + 1)：\(display.name)（\(display.width)×\(display.height)）", isOn: Binding(
                                get: { !showsAll && !separate && status.activeDisplayID == display.id },
                                set: { _ in
                                    if separate {
                                        // ウインドウを分けているあいだは、そのディスプレイのウインドウを前に出す
                                        SessionDirectory.shared.entries[session.host.id]?.screens.focus(displayID: display.id)
                                    } else {
                                        session.selectDisplay(display.id)
                                    }
                                }
                            ))
                        }
                        if status.supports(.allDisplays) || status.supports(.separateDisplays) {
                            Divider()
                        }
                        if status.supports(.allDisplays) {
                            Toggle("すべて並べて表示", isOn: Binding(
                                get: { showsAll },
                                set: { if $0 { session.selectAllDisplays() } }
                            ))
                        }
                        // 接続先がディスプレイごとの映像を送れるときは、並べ方を選べる（選ぶと並べて表示する）
                        if status.supports(.allDisplays), status.supports(.separateDisplays) {
                            Picker("並べ方", selection: Binding(
                                get: { arrangement },
                                set: { option in
                                    arrangement = option
                                    if session.composedDisplays == nil { session.selectAllDisplays() }
                                }
                            )) {
                                ForEach(DisplayCanvas.Arrangement.allCases) { option in
                                    Text(option.menuTitle(current: nil)).tag(option)
                                }
                            }
                        }
                        if status.supports(.separateDisplays) {
                            Toggle("ディスプレイごとにウインドウを分ける", isOn: Binding(
                                get: { separate },
                                set: { $0 ? session.selectSeparateDisplays() : session.leaveSeparateDisplays() }
                            ))
                        }
                    }
                }
                if status.supports(.displayResolution), let choice = status.resolution, !choice.options.isEmpty {
                    Picker("接続先の解像度（試験的）", selection: Binding(
                        get: { session.preferredResolution.flatMap { choice.options.contains($0) ? $0 : nil } },
                        set: { session.setResolution($0) }
                    )) {
                        Text("元のまま（\(choice.original.label)）").tag(DisplayResolution?.none)
                        ForEach(choice.options, id: \.self) { option in
                            Text(option.label).tag(DisplayResolution?.some(option))
                        }
                    }
                }
            }
        } else {
            Group {
                Button("画質") {}
                Button("接続先の音を聞く") {}
            }
            .disabled(true)
        }
    }
}
