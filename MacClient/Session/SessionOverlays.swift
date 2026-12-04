import RemoteCore
import SwiftUI

/// 画面の上に重ねる警告（ロック中・権限なしなど）とお知らせ
struct StatusOverlay: View {
    @ObservedObject var session: RemoteSession
    let onUnlock: () -> Void
    /// ×で閉じた警告
    @State private var dismissed: Set<String> = []

    var body: some View {
        VStack(spacing: 6) {
            ForEach(banners.filter { !dismissed.contains($0.message) }, id: \.message) { banner in
                BannerView(
                    symbol: banner.symbol, message: banner.message, tint: banner.tint,
                    actionTitle: banner.actionTitle, action: banner.action,
                    onDismiss: { withAnimation { _ = dismissed.insert(banner.message) } }
                )
            }
            ForEach(session.notices) { item in
                BannerView(
                    symbol: symbol(for: item.notice.kind),
                    message: item.notice.message,
                    tint: tint(for: item.notice.kind),
                    onDismiss: { session.dismissNotice(item.id) }
                )
                .transition(.opacity)
            }
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 12)
        .animation(.easeOut(duration: 0.2), value: session.notices)
    }

    private struct Banner {
        var symbol: String
        var message: String
        var tint: Color
        var actionTitle: String?
        var action: (() -> Void)?
    }

    private var banners: [Banner] {
        guard session.isConnected, let status = session.hostStatus else { return [] }
        var list: [Banner] = []
        if status.screenLocked {
            list.append(Banner(
                symbol: "lock.fill",
                message: "接続先のMacはロックされています。",
                tint: .orange,
                actionTitle: status.unlockAllowed ? "解除…" : nil,
                action: status.unlockAllowed ? onUnlock : nil
            ))
        } else if status.displayAsleep {
            list.append(Banner(symbol: "moon.fill", message: "接続先のMacのディスプレイがスリープしています。", tint: .orange, actionTitle: "起こす") {
                session.send(.wakeDisplay)
            })
        }
        if !status.screenRecordingGranted {
            list.append(Banner(symbol: "rectangle.dashed.badge.record", message: "接続先のMacで画面収録が許可されていないため、画面を表示できません（接続先のメニューバーの DocodemoWork Host から許可してください）。", tint: .red))
        }
        if !status.accessibilityGranted {
            list.append(Banner(symbol: "hand.raised.slash", message: "接続先のMacでアクセシビリティが許可されていないため、操作が届きません（接続先のメニューバーの DocodemoWork Host から許可してください）。", tint: .red))
        }
        for warning in status.warnings where warning != .sleepNotPrevented {
            list.append(Banner(symbol: "exclamationmark.triangle.fill", message: message(for: warning), tint: .yellow))
        }
        return list
    }

    private func message(for warning: HostWarning) -> String {
        switch warning {
        case .spacesShortcutDisabled:
            "接続先のMacでキーボードショートカット「左/右の操作スペースに移動」が無効のため、「左/右の操作スペースへ」が効きません（接続先のシステム設定 > キーボード > キーボードショートカット > Mission Control）。"
        default:
            warning.message
        }
    }

    private func symbol(for kind: Notice.Kind) -> String {
        switch kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func tint(for kind: Notice.Kind) -> Color {
        switch kind {
        case .info: .blue
        case .success: .green
        case .warning: .yellow
        case .error: .red
        }
    }
}

private struct BannerView: View {
    let symbol: String
    let message: String
    let tint: Color
    var actionTitle: String?
    var action: (() -> Void)?
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("閉じる")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }
}

struct StatsView: View {
    @ObservedObject var session: RemoteSession
    /// 映像の番号（ディスプレイごとにウインドウを分けているとき、フレーム数と解像度はそのウインドウの映像のもの）
    var stream = 0

    var body: some View {
        let stats = session.stats
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("遅延").foregroundStyle(.secondary)
                Text(stats.rttMilliseconds.map { "\($0) ms" } ?? "-")
                Text("フレーム").foregroundStyle(.secondary)
                Text(String(format: "%.0f fps", stats.framesPerSecond(forStream: stream)))
            }
            GridRow {
                Text("通信").foregroundStyle(.secondary)
                Text(String(format: "%.0f kbps", stats.kilobitsPerSecond))
                Text("解像度").foregroundStyle(.secondary)
                Text(stats.resolution(forStream: stream).map { "\(Int($0.width))×\(Int($0.height))" } ?? "-")
            }
            GridRow {
                Text("今回").foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: Int64(stats.totalBytes), countStyle: .file))
                Text("1時間").foregroundStyle(.secondary)
                Text(String(format: "約%.0f MB", stats.megabytesPerHour))
            }
            GridRow {
                Text("回線").foregroundStyle(.secondary)
                Text(session.network.displayName)
                Text("画質").foregroundStyle(.secondary)
                Text(session.quality.displayName)
            }
        }
        .font(.callout.monospacedDigit())
        .padding(12)
    }
}

/// 接続中・再接続中・失敗の表示
struct ConnectionOverlay: View {
    @ObservedObject var session: RemoteSession
    let onClose: () -> Void

    var body: some View {
        Group {
            switch session.phase {
            case .connected:
                EmptyView()
            case .connecting:
                card {
                    ProgressView().controlSize(.large)
                    Text("「\(session.host.name)」に接続しています…").font(.headline)
                    Text(session.host.primaryAddress).font(.callout).foregroundStyle(.secondary)
                    Button("キャンセル", action: onClose)
                }
            case let .reconnecting(attempt, reason):
                card {
                    ProgressView().controlSize(.large)
                    Text("再接続しています…（\(attempt)回目）").font(.headline)
                    Text(reason).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("切断する", action: onClose)
                }
            case .suspended:
                card {
                    ProgressView()
                    Text("再開しています…").font(.headline)
                }
            case let .failed(failure):
                card {
                    Image(systemName: icon(for: failure.kind)).font(.system(size: 40)).foregroundStyle(.orange)
                    Text(failure.title).font(.headline).multilineTextAlignment(.center)
                    Text(failure.message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack {
                        Button("閉じる", action: onClose)
                        if failure.kind != .notPaired, failure.kind != .revoked, failure.kind != .hostKeyMismatch {
                            Button("再試行") { session.retry() }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            case let .ended(message):
                card {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text(message).font(.headline).multilineTextAlignment(.center)
                    HStack {
                        Button("閉じる", action: onClose)
                        Button("再接続") { session.retry() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12, content: content)
            .padding(24)
            .frame(maxWidth: 380)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .padding(24)
    }

    private func icon(for kind: SessionFailure.Kind) -> String {
        switch kind {
        case .tailscaleOff: "network.slash"
        case .notPaired, .expired, .revoked, .rejected, .rateLimited: "person.badge.key"
        case .hostKeyMismatch: "exclamationmark.shield"
        default: "wifi.exclamationmark"
        }
    }
}

/// ロック画面の解除。Touch ID などで本人確認してから、パスワードを接続先のロック画面に入力する。
struct UnlockSheet: View {
    @ObservedObject var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("接続先のMacのロック解除").font(.headline)
            SecureField("接続先のMacのログインパスワード", text: $password)
                .textContentType(.password)
                .onSubmit(send)
            Text("本人確認のあと、接続先のロック画面にパスワードを入力します。パスワードはこのMacにも接続先にも保存しません。macOSの制限でロック画面への入力が受け付けられない場合は解除できません（試験的な機能です）。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    send()
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text("本人確認して解除") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func send() {
        guard !password.isEmpty, !working else { return }
        working = true
        Task {
            let ok = await Biometrics.authenticate(reason: "接続先のMacのロックを解除します")
            working = false
            guard ok else { return }
            session.send(.unlock(password: password))
            session.post(Notice(.info, "ロック解除を試しています…"))
            password = ""
            dismiss()
        }
    }
}
