import RemoteCore
import SwiftUI

/// 「アクション」：Mac の操作とクリップボードの送受信を画面中央のパネルに並べる。押すと実行してパネルを閉じる。
struct ActionPanel: View {
    @ObservedObject var session: RemoteSession
    /// Spotlight を開いたあと、続けて検索語を入れられるように入力欄を開く
    let onSpotlight: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)
            // 横向きで文字を大きくしている場合など、収まらないときはスクロールできるようにする
            ViewThatFits(in: .vertical) {
                card
                ScrollView { card.frame(maxWidth: .infinity) }
            }
            .padding(24)
        }
    }

    private var card: some View {
        VStack(spacing: 12) {
            HStack {
                Text("アクション").font(.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.callout.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("閉じる")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], spacing: 10) {
                // ⌘Space を送る（Mac 側で ⌘Space を別のアプリに割り当てていれば、そのアプリが開く）
                ActionTile(title: "Spotlight", symbol: "magnifyingglass") {
                    run(.keyCombo(KeyCombo(keyCode: MacKey.space, modifiers: .command)))
                    onSpotlight()
                }
                ActionTile(title: "Mission Control", symbol: "rectangle.3.group") { run(.systemAction(.missionControl)) }
                ActionTile(title: "アプリのウインドウ", symbol: "macwindow.on.rectangle") { run(.systemAction(.appExpose)) }
                ActionTile(title: "デスクトップ", symbol: "menubar.dock.rectangle") { run(.systemAction(.showDesktop)) }
                ActionTile(title: "ウインドウを最大化", symbol: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left") {
                    run(.systemAction(.maximizeWindow), requires: .maximizeWindow)
                }
                ActionTile(title: "画面を起こす", symbol: "sun.max") { run(.wakeDisplay) }
                ActionTile(title: "左のスペース", symbol: "arrow.left.square") { run(.systemAction(.spaceLeft)) }
                ActionTile(title: "右のスペース", symbol: "arrow.right.square") { run(.systemAction(.spaceRight)) }
            }
            clipboard
        }
        .padding(16)
        .frame(maxWidth: 440)
        // パネルの余白を押しても閉じないようにする
        .contentShape(.rect(cornerRadius: 28))
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .accessibilityAddTraits(.isModal)
    }

    private var clipboardAllowed: Bool { session.hostStatus?.clipboardAllowed != false }

    private var clipboard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("クリップボード").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ActionTile(title: "Macへ送る", symbol: "arrow.up.doc.on.clipboard", compact: true, action: pushClipboard)
                ActionTile(title: "Macから取り込む", symbol: "arrow.down.doc", compact: true) { run(.clipboardPull) }
            }
            .disabled(!clipboardAllowed)
            .opacity(clipboardAllowed ? 1 : 0.4)
            if !clipboardAllowed {
                Text("Mac側の設定（セキュリティ）で許可すると使えます。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func pushClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            session.post(Notice(.info, "\(ThisDevice.name)のクリップボードに文字がありません。"))
            return onClose()
        }
        run(.clipboardPush(text))
    }

    private func run(_ message: ControlMessage, requires feature: HostFeature? = nil) {
        if let feature, session.hostStatus?.supports(feature) != true {
            // 古い Mac 側アプリは知らない操作を受け取ると通信を切ってしまうので送らない
            session.post(Notice(.info, "Mac側のアプリを新しくすると使えます。"))
        } else {
            session.send(message)
            Haptics.click()
        }
        onClose()
    }
}

private struct ActionTile: View {
    let title: String
    let symbol: String
    /// 横長の低いタイル（アイコンと文字を横に並べる）
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if compact {
                    Label(title, systemImage: symbol).font(.footnote)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: symbol).font(.title3)
                        Text(title).font(.caption2).multilineTextAlignment(.center).lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 44 : 64)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}
