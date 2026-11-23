import RemoteCore
import SwiftUI

// 接続中の画面にいつも出しておく操作：ディスプレイの切り替え（1回のタップ・並べて表示）と、Mac の操作（Mission Control など）。
// Mac 版の「全画面・最大化のときの操作バー」にあたるものを、端末の形に合わせて置く。
//   iPhone 縦向き：画面の上に2段（状態とディスプレイ／Mac の操作）。入力・アクション・メニューは今までどおり下
//   iPhone 横向き：左の操作バーにディスプレイの切り替えを足し、その隣に Mac の操作の列を並べる（上には置かない。映像の高さを削らないため）
//   iPad：画面の上の1本のバーに、状態・ディスプレイ・Mac の操作・入力/アクション/メニューをまとめる

/// いつも並べておく Mac の操作（Mac 版の操作バーと同じ並び）
struct QuickAction: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let message: ControlMessage
    /// 古い Mac 側アプリが知らない操作（送ると通信を切られるので、対応を確かめてから送る）
    var requires: HostFeature?
    /// 送ったあと、続けて文字を入れられるように入力欄を開く
    var opensInput = false

    static let all: [QuickAction] = [
        // ⌘Space を送る（Mac 側で ⌘Space を別のアプリに割り当てていれば、そのアプリが開く）
        QuickAction(id: "spotlight", title: "Spotlight", symbol: "magnifyingglass",
                    message: .keyCombo(KeyCombo(keyCode: MacKey.space, modifiers: .command)), opensInput: true),
        QuickAction(id: "missionControl", title: "Mission Control", symbol: "rectangle.3.group",
                    message: .systemAction(.missionControl)),
        QuickAction(id: "appExpose", title: "アプリのウインドウ", symbol: "macwindow.on.rectangle",
                    message: .systemAction(.appExpose)),
        QuickAction(id: "showDesktop", title: "デスクトップ", symbol: "menubar.dock.rectangle",
                    message: .systemAction(.showDesktop)),
        QuickAction(id: "spaceLeft", title: "左のスペース", symbol: "arrow.left.square",
                    message: .systemAction(.spaceLeft)),
        QuickAction(id: "spaceRight", title: "右のスペース", symbol: "arrow.right.square",
                    message: .systemAction(.spaceRight)),
        QuickAction(id: "maximize", title: "最大化", symbol: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left",
                    message: .systemAction(.maximizeWindow), requires: .maximizeWindow),
    ]
}

extension RemoteSession {
    /// 接続先にディスプレイが2枚以上あるか（切り替えのボタンを出すか）
    var hasMultipleDisplays: Bool { (hostStatus?.displays.count ?? 0) > 1 }

    /// Mac の操作を送る
    func perform(_ action: QuickAction) {
        if let feature = action.requires, hostStatus?.supports(feature) != true {
            post(Notice(.info, "Mac側のアプリを新しくすると使えます。"))
            return
        }
        send(action.message)
        Haptics.click()
    }
}

/// 操作バーに並べるボタン（アイコンだけ、または名前つき）
struct BarButton: View {
    let symbol: String
    let label: String
    var selected = false
    var showsTitle = false
    /// 横に並べるとき、幅いっぱいに均等に広げる
    var stretch = false
    var height: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                if showsTitle {
                    Text(label)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, showsTitle ? 10 : 0)
            .frame(minWidth: 44, minHeight: height)
            .frame(maxWidth: stretch ? .infinity : nil)
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        // iPad でポインター（マウス・トラックパッド）を重ねたときに名前を出す
        .help(label)
    }
}

/// Mac の操作ボタンの並び（Mission Control など）。押すとすぐ実行する。
struct QuickActionButtons: View {
    @ObservedObject var session: RemoteSession
    var axis: Axis = .horizontal
    var showsTitles = false
    var stretch = false
    /// Spotlight のあと、続けて検索語を入れられるように入力欄を開く
    let onOpenInput: () -> Void

    var body: some View {
        let layout = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            ForEach(QuickAction.all) { action in
                BarButton(symbol: action.symbol, label: action.title, showsTitle: showsTitles, stretch: stretch) {
                    session.perform(action)
                    if action.opensInput { onOpenInput() }
                }
                .opacity(action.requires.map { session.hostStatus?.supports($0) == true } ?? true ? 1 : 0.35)
            }
        }
        .disabled(!session.isConnected)
    }
}

/// 接続先のディスプレイを、番号つきのボタンで1回タップするだけで切り替える（ディスプレイが2枚以上のときだけ出す）。
/// 最後の「並べる」ボタンで、すべてのディスプレイを Mac の配置どおりに並べて1つの映像にする。
struct DisplaySwitcher: View {
    @ObservedObject var session: RemoteSession
    var axis: Axis = .horizontal

    var body: some View {
        if let status = session.hostStatus, status.displays.count > 1 {
            let showsAll = status.showsAllDisplays == true
            let layout = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 2)) : AnyLayout(VStackLayout(spacing: 2))
            layout {
                ForEach(Array(status.displays.enumerated()), id: \.element.id) { index, display in
                    item(
                        active: !showsAll && status.activeDisplayID == display.id,
                        label: "ディスプレイ\(index + 1)：\(display.name)"
                    ) {
                        session.selectDisplay(display.id)
                    } icon: {
                        ZStack {
                            Image(systemName: "display")
                                .font(.system(size: 21))
                            Text("\(index + 1)")
                                .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                                // 画面の部分（絵の上の方）の真ん中に置く
                                .offset(y: -3)
                        }
                    }
                }
                if status.supports(.allDisplays) {
                    item(active: showsAll, label: "すべてのディスプレイを並べて表示") {
                        session.selectAllDisplays()
                    } icon: {
                        Image(systemName: "display.2")
                            .font(.system(size: 18))
                    }
                }
            }
            .disabled(!session.isConnected)
        }
    }

    private func item(active: Bool, label: String, action: @escaping () -> Void, @ViewBuilder icon: () -> some View) -> some View {
        Button {
            guard !active else { return }
            action()
            Haptics.select()
        } label: {
            icon()
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 44, height: 36)
                .background(active ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label)
    }
}

/// 接続状態（色・名前・遅延）。押すと通信状況の詳細を出す。
struct StatusPill: View {
    @ObservedObject var session: RemoteSession
    @Binding var showStats: Bool
    /// ×で閉じた警告の数（押すと再表示する）
    var hiddenWarningCount = 0
    /// 幅が足りないときは、色と遅延だけにする
    var compact = false

    var body: some View {
        Button {
            withAnimation { showStats.toggle() }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(session.indicatorColor).frame(width: 8, height: 8)
                if compact {
                    Text(session.stats.rttMilliseconds.map { "\($0)ms" } ?? "--")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(session.host.name).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(session.statusLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                if hiddenWarningCount > 0 {
                    Label("\(hiddenWarningCount)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                        .fixedSize()
                        .accessibilityLabel("非表示の警告 \(hiddenWarningCount)件")
                }
                if session.audioEnabled {
                    Image(systemName: "speaker.wave.2.fill").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("通信状況")
        .accessibilityValue("\(session.host.name) \(session.statusLabel)")
        .accessibilityHint("通信状況の詳細を表示")
    }
}

/// iPhone 縦向きの、画面の上の操作。1段目に接続状態とディスプレイの切り替え、2段目に Mac の操作を並べる。
/// 縦向きは映像の上下が空いているので、映像には重ねずに自分の場所を取る。
struct PhoneTopBar: View {
    @ObservedObject var session: RemoteSession
    @Binding var showStats: Bool
    let hiddenWarningCount: Int
    /// Mac の操作の段を出すか（キーボードを出しているあいだと、設定でオフのときは出さない）
    let showsActions: Bool
    let onOpenInput: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                StatusPill(session: session, showStats: $showStats, hiddenWarningCount: hiddenWarningCount)
                if session.hasMultipleDisplays {
                    Spacer(minLength: 0)
                    DisplaySwitcher(session: session)
                        .padding(3)
                        .glassEffect(.regular, in: .capsule)
                }
            }
            if showsActions {
                QuickActionButtons(session: session, stretch: true, onOpenInput: onOpenInput)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .glassEffect(.regular, in: .capsule)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }
}

/// iPad の、画面の上の操作バー。接続状態・ディスプレイの切り替え・Mac の操作・入力/アクション/メニューを1本にまとめる
/// （iPad では下の操作バーを出さず、その分の高さを映像に使う）。
struct PadTopBar: View {
    @ObservedObject var session: RemoteSession
    @Binding var showStats: Bool
    let hiddenWarningCount: Int
    let showsQuickActions: Bool
    @Binding var inputActive: Bool
    @Binding var showActions: Bool
    @Binding var showMenu: Bool
    let onOpenInput: () -> Void

    var body: some View {
        // 幅に合わせて、名前つき → アイコンだけ → 接続状態を短く、の順に詰める。それでも収まらなければ横にスクロールする
        ViewThatFits(in: .horizontal) {
            row(actionTitles: true, mainTitles: true, compactStatus: false)
            row(actionTitles: false, mainTitles: true, compactStatus: false)
            row(actionTitles: false, mainTitles: false, compactStatus: false)
            row(actionTitles: false, mainTitles: false, compactStatus: true)
            ScrollView(.horizontal, showsIndicators: false) {
                row(actionTitles: false, mainTitles: false, compactStatus: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func row(actionTitles: Bool, mainTitles: Bool, compactStatus: Bool) -> some View {
        HStack(spacing: 8) {
            StatusPill(session: session, showStats: $showStats, hiddenWarningCount: hiddenWarningCount, compact: compactStatus)
            if session.hasMultipleDisplays {
                DisplaySwitcher(session: session)
                    .padding(4)
                    .glassEffect(.regular, in: .capsule)
            }
            if showsQuickActions {
                QuickActionButtons(session: session, showsTitles: actionTitles, onOpenInput: onOpenInput)
                    .padding(.horizontal, 4)
                    .glassEffect(.regular, in: .capsule)
            }
            HStack(spacing: 0) {
                BarButton(symbol: "keyboard", label: "入力", selected: inputActive, showsTitle: mainTitles) { inputActive.toggle() }
                BarButton(symbol: "square.grid.2x2", label: "アクション", selected: showActions, showsTitle: mainTitles) { showActions = true }
                BarButton(symbol: "slider.horizontal.3", label: "メニュー", showsTitle: mainTitles) { showMenu = true }
            }
            .padding(.horizontal, 4)
            .glassEffect(.regular, in: .capsule)
        }
        .fixedSize()
    }
}
