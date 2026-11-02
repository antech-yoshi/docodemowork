import RemoteCore
import SwiftUI

/// 「アクション」：Mac の操作を画面中央のパネルに並べる。押すと実行してパネルを閉じる。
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
                    ActionTile(title: "左のスペース", symbol: "arrow.left.square") { run(.systemAction(.spaceLeft)) }
                    ActionTile(title: "右のスペース", symbol: "arrow.right.square") { run(.systemAction(.spaceRight)) }
                    ActionTile(title: "画面を起こす", symbol: "sun.max") { run(.wakeDisplay) }
                }
            }
            .padding(16)
            .frame(maxWidth: 440)
            // パネルの余白を押しても閉じないようにする
            .contentShape(.rect(cornerRadius: 28))
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
            .accessibilityAddTraits(.isModal)
            .padding(24)
        }
    }

    private func run(_ message: ControlMessage) {
        session.send(message)
        Haptics.click()
        onClose()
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
