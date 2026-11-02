import RemoteCore
import SwiftUI

/// 接続中の全画面。上に状態表示、中央に Mac の映像（またはトラックパッド）、下に操作バー。
struct SessionScreen: View {
    @ObservedObject var session: RemoteSession
    let onClose: () -> Void

    @StateObject private var inputState = InputState()
    @State private var router = InputRouter()
    @State private var mode: SessionMode = .screen
    @State private var inputActive = false
    @State private var showMenu = false
    @State private var showUnlock = false
    @State private var fullscreen = false
    @State private var keyboardVisible = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    SessionCanvas(session: session, inputState: inputState, router: router, mode: mode)
                        .ignoresSafeArea(edges: fullscreen ? .all : .horizontal)
                    if !fullscreen {
                        StatusOverlay(session: session, mode: mode, onUnlock: { showUnlock = true })
                            .padding(.top, 4)
                    } else {
                        HStack {
                            Spacer()
                            Button {
                                withAnimation { fullscreen = false }
                            } label: {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.callout.weight(.semibold))
                                    .padding(10)
                                    .glassEffect(.regular.interactive(), in: .circle)
                            }
                            .accessibilityLabel("全画面表示を終了")
                            .padding(.trailing, 12)
                        }
                        .padding(.top, 6)
                    }
                    ConnectionOverlay(session: session, onClose: onClose)
                }
                if inputActive {
                    InputBar(session: session, inputState: inputState, isActive: $inputActive, router: router)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !fullscreen, !keyboardVisible {
                    SessionToolbar(mode: $mode, inputActive: $inputActive, showMenu: $showMenu)
                }
            }
        }
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showMenu) {
            SessionMenuSheet(
                session: session,
                fullscreen: $fullscreen,
                onUnlock: {
                    showMenu = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showUnlock = true }
                },
                onDisconnect: {
                    showMenu = false
                    onClose()
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showUnlock) {
            UnlockSheet(session: session)
                .presentationDetents([.medium])
        }
        .onChange(of: mode) {
            Haptics.select()
            if inputActive && mode == .pad { inputActive = false }
        }
        .onChange(of: inputActive) {
            if !inputActive { router.focusCanvas() }
        }
        .onChange(of: scenePhase) {
            switch scenePhase {
            case .background: session.suspend()
            case .active: session.resume()
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.easeOut(duration: 0.2)) { keyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.2)) { keyboardVisible = false }
        }
        .animation(.easeOut(duration: 0.2), value: inputActive)
        .animation(.easeOut(duration: 0.2), value: fullscreen)
    }
}

/// 下部の操作バー（画面 / パッド / 入力 / メニュー）
struct SessionToolbar: View {
    @Binding var mode: SessionMode
    @Binding var inputActive: Bool
    @Binding var showMenu: Bool

    var body: some View {
        HStack(spacing: 4) {
            ToolbarItemButton(title: "画面", symbol: "display", selected: mode == .screen) { mode = .screen }
            ToolbarItemButton(title: "パッド", symbol: "hand.point.up.left", selected: mode == .pad) { mode = .pad }
            ToolbarItemButton(title: "入力", symbol: "keyboard", selected: inputActive) { inputActive.toggle() }
            ToolbarItemButton(title: "メニュー", symbol: "slider.horizontal.3", selected: false) { showMenu = true }
        }
        .padding(6)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

private struct ToolbarItemButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 20))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 上部の状態表示とお知らせ
struct StatusOverlay: View {
    @ObservedObject var session: RemoteSession
    let mode: SessionMode
    let onUnlock: () -> Void
    @State private var showStats = false
    /// ×で閉じた警告（状態表示をタップすると再表示する）
    @State private var dismissed: Set<String> = []

    var body: some View {
        VStack(spacing: 6) {
            Button {
                withAnimation {
                    showStats.toggle()
                    if showStats { dismissed.removeAll() }
                }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(dotColor).frame(width: 8, height: 8)
                    Text(session.host.name).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                    if hiddenWarningCount > 0 {
                        Label("\(hiddenWarningCount)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("非表示の警告 \(hiddenWarningCount)件")
                    }
                    if mode == .pad {
                        Image(systemName: "hand.point.up.left.fill").font(.caption2).foregroundStyle(Color.accentColor)
                    }
                    if session.audioEnabled {
                        Image(systemName: "speaker.wave.2.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityHint("通信状況の詳細を表示")

            if showStats {
                StatsView(session: session)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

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
                    actionTitle: nil,
                    action: nil
                )
                .onTapGesture { session.dismissNotice(item.id) }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .animation(.easeOut(duration: 0.2), value: session.notices)
    }

    private var hiddenWarningCount: Int {
        banners.filter { dismissed.contains($0.message) }.count
    }

    private var dotColor: Color {
        guard session.isConnected else { return .orange }
        switch session.stats.quality {
        case .good: return .green
        case .fair: return .yellow
        case .poor: return .red
        case .unknown: return .green
        }
    }

    private var statusText: String {
        switch session.phase {
        case .connecting: return "接続中…"
        case .connected:
            let label: String = switch session.stats.quality {
            case .good, .unknown: "良好"
            case .fair: "普通"
            case .poor: "不安定"
            }
            if let rtt = session.stats.rttMilliseconds { return "\(label) \(rtt)ms" }
            return label
        case .reconnecting: return "再接続中…"
        case .suspended: return "一時停止"
        case .failed: return "切断"
        case .ended: return "切断"
        }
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
                message: "Macはロックされています。",
                tint: .orange,
                actionTitle: status.unlockAllowed ? "解除…" : nil,
                action: status.unlockAllowed ? onUnlock : nil
            ))
        } else if status.displayAsleep {
            list.append(Banner(symbol: "moon.fill", message: "Macのディスプレイがスリープしています。", tint: .orange, actionTitle: "起こす") {
                session.send(.wakeDisplay)
            })
        }
        if !status.screenRecordingGranted {
            list.append(Banner(symbol: "rectangle.dashed.badge.record", message: "Macで画面収録が許可されていないため、画面を表示できません（Macのメニューバーの DocodemoWork Host から許可してください）。", tint: .red))
        }
        if !status.accessibilityGranted {
            list.append(Banner(symbol: "hand.raised.slash", message: "Macでアクセシビリティが許可されていないため、操作が届きません（Macのメニューバーの DocodemoWork Host から許可してください）。", tint: .red))
        }
        for warning in status.warnings where warning != .sleepNotPrevented {
            list.append(Banner(symbol: "exclamationmark.triangle.fill", message: warning.message, tint: .yellow))
        }
        return list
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
    let actionTitle: String?
    let action: (() -> Void)?
    var onDismiss: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(message)
                .font(.footnote)
                .lineLimit(expanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture { withAnimation { expanded.toggle() } }
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("この警告を閉じる")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}

struct StatsView: View {
    @ObservedObject var session: RemoteSession

    var body: some View {
        let stats = session.stats
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("遅延").foregroundStyle(.secondary)
                Text(stats.rttMilliseconds.map { "\($0) ms" } ?? "-")
                Text("フレーム").foregroundStyle(.secondary)
                Text(String(format: "%.0f fps", stats.framesPerSecond))
            }
            GridRow {
                Text("通信").foregroundStyle(.secondary)
                Text(String(format: "%.0f kbps", stats.kilobitsPerSecond))
                Text("解像度").foregroundStyle(.secondary)
                Text(stats.resolution.map { "\(Int($0.width))×\(Int($0.height))" } ?? "-")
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
        .font(.caption.monospacedDigit())
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}

/// 接続中・再接続中・失敗の表示
private struct ConnectionOverlay: View {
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
                    Text(session.host.primaryAddress).font(.footnote).foregroundStyle(.secondary)
                    Button("キャンセル", action: onClose).buttonStyle(.bordered)
                }
            case let .reconnecting(attempt, reason):
                card {
                    ProgressView().controlSize(.large)
                    Text("再接続しています…（\(attempt)回目）").font(.headline)
                    Text(reason).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("切断する", action: onClose).buttonStyle(.bordered)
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
                    Text(failure.message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack {
                        Button("一覧に戻る", action: onClose).buttonStyle(.bordered)
                        if failure.kind != .notPaired, failure.kind != .revoked, failure.kind != .hostKeyMismatch {
                            Button("再試行") { session.retry() }.buttonStyle(.borderedProminent)
                        }
                    }
                }
            case let .ended(message):
                card {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text(message).font(.headline).multilineTextAlignment(.center)
                    HStack {
                        Button("一覧に戻る", action: onClose).buttonStyle(.bordered)
                        Button("再接続") { session.retry() }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12, content: content)
            .padding(24)
            .frame(maxWidth: 340)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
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
