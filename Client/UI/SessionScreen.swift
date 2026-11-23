import RemoteCore
import SwiftUI

/// 接続中の全画面。Mac の映像をできるだけ大きく表示し、操作は端末の形に合わせて置く。
/// - iPhone 縦向き：上に接続状態・ディスプレイの切り替え・Mac の操作、下に入力/アクション/メニュー
/// - iPhone 横向き：左に操作バー（接続状態・ディスプレイ・入力/アクション/メニュー）と Mac の操作の列。
///   Dynamic Island がある側には映像も操作バーも置かず、反対側の余白は映像に使う
/// - iPad（幅に余裕があるとき）：上の1本のバーにすべてまとめる。画面を分けて幅が狭いときは iPhone 縦向きと同じ
struct SessionScreen: View {
    @ObservedObject var session: RemoteSession
    let onClose: () -> Void

    @StateObject private var inputState = InputState()
    @State private var router = InputRouter()
    @State private var inputActive = false
    @State private var showActions = false
    @State private var showMenu = false
    @State private var showUnlock = false
    @State private var showStats = false
    @State private var fullscreen = false
    @State private var keyboardVisible = false
    /// ×で閉じた警告（接続状態をタップすると再表示する）
    @State private var dismissedBanners: Set<String> = []
    /// Mac の操作（Mission Control など）をいつも並べておくか
    @AppStorage(ClientPrefs.Key.quickActionBar) private var quickActionBar = true
    /// 横向きのとき Dynamic Island（本体上部）が左右どちらにあるか
    @State private var islandSide: IslandSide = .unknown
    /// 画面左端の安全領域の幅（横向きでは Dynamic Island の分。左右同じ値になる）
    @State private var safeLeading: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// iPhone を横に持っているとき（高さ方向が狭い）
    private var isLandscape: Bool { verticalSizeClass == .compact }

    /// iPad のように幅にも高さにも余裕があるとき（上の1本のバーにまとめる）
    private var isPadLayout: Bool { !isLandscape && horizontalSizeClass == .regular }

    private var toolbarVisible: Bool { !fullscreen && !keyboardVisible }

    private var hiddenWarningCount: Int {
        session.statusBanners.filter { dismissedBanners.contains($0.message) }.count
    }

    /// Spotlight のあと、続けて検索語を入れられるように入力欄を開く
    private func openInput() { inputActive = true }

    var body: some View {
        // 縦横で並べ方だけを切り替える（AnyLayout なら映像のビューは作り直されない）
        let layout = isLandscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        ZStack {
            Color.black.ignoresSafeArea()
            layout {
                // 映像の列は常に2番目に置く（向きで並びを変えても作り直されないように）
                if isLandscape, toolbarVisible {
                    SideToolbar(
                        session: session, inputActive: $inputActive, showActions: $showActions, showMenu: $showMenu,
                        showStats: $showStats, showsQuickActions: quickActionBar, onOpenInput: openInput
                    )
                    // Dynamic Island が右にあるときは、左端の空いた安全領域までバーを寄せる
                    .padding(.leading, islandSide == .right ? 8 - safeLeading : 0)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
                VStack(spacing: 0) {
                    // 上の操作は映像に重ねず、自分の場所を取る（Mac のメニューバーを隠さないため）
                    if isPadLayout, toolbarVisible {
                        PadTopBar(
                            session: session, showStats: $showStats, hiddenWarningCount: hiddenWarningCount,
                            showsQuickActions: quickActionBar,
                            inputActive: $inputActive, showActions: $showActions, showMenu: $showMenu, onOpenInput: openInput
                        )
                        .transition(.move(edge: .top).combined(with: .opacity))
                    } else if !isLandscape, !isPadLayout, !fullscreen {
                        // キーボードを出しているあいだも、接続状態とディスプレイの切り替えは残す
                        PhoneTopBar(
                            session: session, showStats: $showStats, hiddenWarningCount: hiddenWarningCount,
                            showsActions: quickActionBar && toolbarVisible, onOpenInput: openInput
                        )
                    }
                    contentArea
                    if inputActive {
                        InputBar(session: session, inputState: inputState, isActive: $inputActive, router: router)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                if !isLandscape, !isPadLayout, toolbarVisible {
                    SessionToolbar(inputActive: $inputActive, showActions: $showActions, showMenu: $showMenu)
                }
            }
            if showActions {
                ActionPanel(session: session, onSpotlight: openInput, onClose: { showActions = false })
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading } action: { safeLeading = $0 }
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        #if DEBUG
        // 動作確認用：起動引数 -debugShow input|actions|menu|menuLarge|stats|fullscreen のときは、つないだあとにその画面を開いておく。
        // allDisplays・display1・display2 は、ディスプレイの切り替えボタンを押したのと同じ動きをする
        // （実機の画面はこちらからタップできないので、Mac からの起動だけで各画面の見た目と動きを確かめるため）
        .task {
            guard let show = UserDefaults.standard.string(forKey: "debugShow") else { return }
            // Mac の状態が届くまで待つ（最長 20 秒）
            for _ in 0..<80 where session.hostStatus == nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .seconds(1))
            switch show {
            case "input": inputActive = true
            case "actions": showActions = true
            case "menu", "menuLarge": showMenu = true
            case "stats": showStats = true
            case "fullscreen": fullscreen = true
            case "allDisplays": session.selectAllDisplays()
            case "display1", "display2", "display3":
                let index = (Int(show.suffix(1)) ?? 1) - 1
                if let displays = session.hostStatus?.displays, displays.indices.contains(index) {
                    session.selectDisplay(displays[index].id)
                }
            default: break
            }
        }
        #endif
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
            .presentationDetents(menuDetents)
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showUnlock) {
            UnlockSheet(session: session)
                .presentationDetents([.medium])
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
        .animation(.easeOut(duration: 0.2), value: showActions)
        .animation(.easeOut(duration: 0.2), value: fullscreen)
    }

    /// 「メニュー」の高さ。ふだんは半分の高さで開き、引き上げると全体になる
    private var menuDetents: Set<PresentationDetent> {
        #if DEBUG
        // 動作確認用：-debugShow menuLarge のときは、最初から全体の高さで開く（下の方の項目を画面の取り込みで確かめるため）
        if UserDefaults.standard.string(forKey: "debugShow") == "menuLarge" { return [.large] }
        #endif
        return [.medium, .large]
    }

    /// 映像（トラックパッド）と、その上に重ねる状態表示
    private var contentArea: some View {
        ZStack(alignment: .top) {
            SessionCanvas(session: session, inputState: inputState, router: router) { orientation in
                islandSide = IslandSide(orientation)
            }
            .ignoresSafeArea(edges: canvasIgnoredEdges)
            if !fullscreen {
                StatusOverlay(session: session, dismissed: $dismissedBanners, showStats: $showStats, onUnlock: { showUnlock = true })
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
    }

    /// 映像を画面の端まで広げる方向。
    /// 横向きは上下いっぱいに使い、左右は Dynamic Island のない側だけ端まで広げる。
    private var canvasIgnoredEdges: Edge.Set {
        guard isLandscape else { return fullscreen ? .all : .horizontal }
        var edges: Edge.Set = [.top, .bottom]
        switch islandSide {
        case .left:
            edges.insert(.trailing)
        case .right:
            // 左側は操作バーが無いときだけ端まで使う
            if !toolbarVisible { edges.insert(.leading) }
        case .unknown:
            break
        }
        return edges
    }
}

/// 横向きのとき Dynamic Island（本体上部）がある側
enum IslandSide {
    case left
    case right
    case unknown

    init(_ orientation: UIInterfaceOrientation) {
        switch orientation {
        // ホームボタン側（本体下部）が右 → 本体上部の Dynamic Island は左
        case .landscapeRight: self = .left
        case .landscapeLeft: self = .right
        default: self = .unknown
        }
    }
}

/// iPhone 縦向きのときの下部の操作バー（アイコンだけ）
struct SessionToolbar: View {
    @Binding var inputActive: Bool
    @Binding var showActions: Bool
    @Binding var showMenu: Bool

    var body: some View {
        HStack(spacing: 4) {
            BarButton(symbol: "keyboard", label: "入力", selected: inputActive, stretch: true) { inputActive.toggle() }
            BarButton(symbol: "square.grid.2x2", label: "アクション", selected: showActions, stretch: true) { showActions = true }
            BarButton(symbol: "slider.horizontal.3", label: "メニュー", stretch: true) { showMenu = true }
        }
        .padding(5)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

/// iPhone 横向きのときの左側の操作バー（アイコンだけ）。接続状態もここにまとめて、映像の上には重ねない。
/// 1列目に接続状態・ディスプレイの切り替え・入力/アクション/メニュー、2列目に Mac の操作（Mission Control など）を並べる。
/// 横向きは映像が上下いっぱいで左右に余りがあるので、上ではなく横に置く（映像がほとんど小さくならない）。
struct SideToolbar: View {
    @ObservedObject var session: RemoteSession
    @Binding var inputActive: Bool
    @Binding var showActions: Bool
    @Binding var showMenu: Bool
    @Binding var showStats: Bool
    let showsQuickActions: Bool
    let onOpenInput: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            column { mainColumn }
            if showsQuickActions {
                column {
                    QuickActionButtons(session: session, axis: .vertical, onOpenInput: onOpenInput)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 3)
                }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
    }

    private var mainColumn: some View {
        VStack(spacing: 4) {
            Button {
                withAnimation { showStats.toggle() }
            } label: {
                VStack(spacing: 3) {
                    Circle().fill(session.indicatorColor).frame(width: 9, height: 9)
                    Text(session.stats.rttMilliseconds.map { "\($0)ms" } ?? "--")
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("通信状況")
            .accessibilityValue(session.statusLabel)
            .accessibilityHint("通信状況の詳細を表示")

            if session.hasMultipleDisplays {
                Divider().frame(width: 28)
                DisplaySwitcher(session: session, axis: .vertical)
            }

            Divider().frame(width: 28)

            BarButton(symbol: "keyboard", label: "入力", selected: inputActive) { inputActive.toggle() }
            BarButton(symbol: "square.grid.2x2", label: "アクション", selected: showActions) { showActions = true }
            BarButton(symbol: "slider.horizontal.3", label: "メニュー") { showMenu = true }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
    }

    /// ガラスの列。高さが足りないとき（小さい iPhone・ディスプレイが3枚以上）は、列の中を縦にスクロールできるようにする
    private func column<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let content = content()
        return ViewThatFits(in: .vertical) {
            content
            ScrollView(.vertical, showsIndicators: false) { content }
                .fixedSize(horizontal: true, vertical: false)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }
}

extension RemoteSession {
    /// 接続状態を表す色（遅延が大きいほど黄・赤）
    var indicatorColor: Color {
        guard isConnected else { return .orange }
        switch stats.quality {
        case .good, .unknown: return .green
        case .fair: return .yellow
        case .poor: return .red
        }
    }

    /// 「良好 23ms」などの短い状態表示
    var statusLabel: String {
        switch phase {
        case .connecting: return "接続中…"
        case .connected:
            let label: String = switch stats.quality {
            case .good, .unknown: "良好"
            case .fair: "普通"
            case .poor: "不安定"
            }
            if let rtt = stats.rttMilliseconds { return "\(label) \(rtt)ms" }
            return label
        case .reconnecting: return "再接続中…"
        case .suspended: return "一時停止"
        case .failed, .ended: return "切断"
        }
    }
}

/// 映像の上に重ねる警告（ロック中・権限なしなど）
struct StatusBanner: Identifiable {
    enum Action {
        case unlock
        case wakeDisplay

        var title: String {
            switch self {
            case .unlock: "解除…"
            case .wakeDisplay: "起こす"
            }
        }
    }

    var symbol: String
    var message: String
    var tint: Color
    var action: Action?

    var id: String { message }
}

extension RemoteSession {
    /// いま出すべき警告。×で閉じたものも含む（閉じたかどうかは画面側で覚える）。
    var statusBanners: [StatusBanner] {
        guard isConnected, let status = hostStatus else { return [] }
        var list: [StatusBanner] = []
        if status.screenLocked {
            list.append(StatusBanner(symbol: "lock.fill", message: "Macはロックされています。", tint: .orange, action: status.unlockAllowed ? .unlock : nil))
        } else if status.displayAsleep {
            list.append(StatusBanner(symbol: "moon.fill", message: "Macのディスプレイがスリープしています。", tint: .orange, action: .wakeDisplay))
        }
        if !status.screenRecordingGranted {
            list.append(StatusBanner(symbol: "rectangle.dashed.badge.record", message: "Macで画面収録が許可されていないため、画面を表示できません（Macのメニューバーの DocodemoWork Host から許可してください）。", tint: .red))
        }
        if !status.accessibilityGranted {
            list.append(StatusBanner(symbol: "hand.raised.slash", message: "Macでアクセシビリティが許可されていないため、操作が届きません（Macのメニューバーの DocodemoWork Host から許可してください）。", tint: .red))
        }
        for warning in status.warnings where warning != .sleepNotPrevented {
            list.append(StatusBanner(symbol: "exclamationmark.triangle.fill", message: warning.message, tint: .yellow))
        }
        return list
    }
}

/// 映像の上に重ねる、通信状況の詳細・警告・お知らせ（接続状態そのものは、上や左の操作バーに出す）
struct StatusOverlay: View {
    @ObservedObject var session: RemoteSession
    /// ×で閉じた警告（接続状態をタップすると再表示する）
    @Binding var dismissed: Set<String>
    @Binding var showStats: Bool
    let onUnlock: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            if showStats {
                StatsView(session: session)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            ForEach(session.statusBanners.filter { !dismissed.contains($0.message) }) { banner in
                BannerView(
                    symbol: banner.symbol, message: banner.message, tint: banner.tint,
                    actionTitle: banner.action?.title, action: banner.action.map { action in { run(action) } },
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
        .onChange(of: showStats) {
            if showStats { dismissed.removeAll() }
        }
    }

    private func run(_ action: StatusBanner.Action) {
        switch action {
        case .unlock: onUnlock()
        case .wakeDisplay: session.send(.wakeDisplay)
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
