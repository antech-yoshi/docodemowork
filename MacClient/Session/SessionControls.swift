import AppKit
import RemoteCore
import SwiftUI

/// 接続先のディスプレイを、番号つきのディスプレイのボタンで1回押すだけで切り替える（ディスプレイが2枚以上のときだけ出す）。
/// 「並べる」ボタンで、すべてのディスプレイを配置どおりに1つのウインドウへ並べて映す。
/// 「分ける」ボタンで、ディスプレイごとにウインドウを分けて映す（それぞれ1枚ぶんの大きさ。もう一度押すと1つのウインドウに戻る）。
/// 分けているあいだの番号のボタンは、そのディスプレイのウインドウを前に出す。
struct DisplaySwitcher: View {
    @ObservedObject var session: RemoteSession
    /// 同じ接続のウインドウたちと、このウインドウが映している映像の番号（ウインドウを分けているときに使う）
    let screens: ScreenGroup
    let stream: Int

    var body: some View {
        if let status = session.hostStatus, status.displays.count > 1 {
            let showsAll = status.showsAllDisplays == true
            let separate = session.separateDisplays
            HStack(spacing: 4) {
                ForEach(Array(status.displays.enumerated()), id: \.element.id) { index, display in
                    let name = "ディスプレイ\(index + 1)：\(display.name)（\(display.width)×\(display.height)）"
                    // 分けているあいだは、このウインドウが映しているディスプレイに印を付ける
                    let shownHere = separate.map { $0.indices.contains(stream) && $0[stream] == display.id }
                    switcherButton(
                        active: shownHere ?? (!showsAll && status.activeDisplayID == display.id),
                        help: separate == nil ? name : "\(name)のウインドウを前に出す"
                    ) {
                        if separate == nil {
                            session.selectDisplay(display.id)
                        } else {
                            screens.focus(displayID: display.id)
                        }
                    } icon: {
                        ZStack {
                            Image(systemName: "display")
                                .font(.system(size: 18))
                            Text("\(index + 1)")
                                .font(.system(size: 9, weight: .heavy, design: .rounded))
                                // 画面の部分（絵の上の方）の真ん中に置く
                                .offset(y: -2.5)
                        }
                    }
                }
                if status.supports(.allDisplays) {
                    switcherButton(
                        active: showsAll && separate == nil,
                        help: "すべてのディスプレイを1つのウインドウに並べて表示（ウインドウをディスプレイ間で動かせます）"
                    ) {
                        session.selectAllDisplays()
                    } icon: {
                        Image(systemName: "display.2")
                            .font(.system(size: 16))
                    }
                }
                if status.supports(.separateDisplays) {
                    switcherButton(
                        active: separate != nil,
                        pressesWhenActive: true,
                        help: separate == nil
                            ? "ディスプレイごとにウインドウを分けて表示（それぞれを1枚ぶんの大きさで映します。ウインドウをまたいでドラッグできます）"
                            : "ウインドウを分けるのをやめて、1つのウインドウに戻す"
                    ) {
                        if separate == nil {
                            session.selectSeparateDisplays()
                        } else {
                            session.leaveSeparateDisplays()
                        }
                    } icon: {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 15))
                    }
                }
            }
            .disabled(!session.isConnected)
        }
    }

    /// - Parameter pressesWhenActive: 選ばれているときに押しても action を呼ぶか（押すたびに入・切を切り替えるボタン）
    private func switcherButton(
        active: Bool, pressesWhenActive: Bool = false, help: String, action: @escaping () -> Void, @ViewBuilder icon: () -> some View
    ) -> some View {
        Button {
            if !active || pressesWhenActive { action() }
        } label: {
            icon()
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 32, height: 26)
                .background(active ? Color.accentColor.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// 表示を拡大しているときだけ出す倍率。押すとウインドウに合わせた大きさに戻す。
/// 映像の上に重ねると、端に寄せたときに表示が動く操作とぶつかるので、ツールバーと全画面のバーに置く。
struct ZoomIndicator: View {
    @ObservedObject var zoom: ScreenZoom

    var body: some View {
        if zoom.isZoomed {
            Button {
                zoom.reset()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus.magnifyingglass")
                    Text("\(Int((zoom.scale * 100).rounded()))%")
                        .monospacedDigit()
                }
                .font(.callout)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(Color.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("表示を拡大しています。押すとウインドウに合わせた大きさに戻します（ピンチで拡大・縮小、2本指のダブルタップでも切り替えられます。拡大中はポインターを端に寄せると表示が動きます）")
            .accessibilityLabel("拡大 \(Int((zoom.scale * 100).rounded()))%、押すと元の大きさに戻す")
        }
    }
}

/// 全画面・最大化のとき、画面上部の余白に出す操作バー。
/// 全画面ではツールバーが隠れるので、通信状況・ディスプレイの切り替え・切断もここに並べる。
/// 最大化（ツールバーが見えている）では、よく使う操作（Mission Control など）だけを並べる。
struct SessionControlBar: View {
    @ObservedObject var session: RemoteSession
    @ObservedObject var zoom: ScreenZoom
    let screens: ScreenGroup
    let stream: Int
    /// ウインドウの名前（ウインドウを分けているあいだは、ディスプレイの番号つき）
    let title: String
    let isFullScreen: Bool
    let onUnlock: () -> Void
    let onDisconnect: () -> Void

    static let height: CGFloat = 40

    var body: some View {
        HStack(spacing: 12) {
            if isFullScreen {
                StatsButton(session: session, stream: stream)
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .fixedSize()
                if session.hostStatus.map({ $0.displays.count > 1 }) == true {
                    Divider().frame(height: 20)
                    DisplaySwitcher(session: session, screens: screens, stream: stream)
                }
                ZoomIndicator(zoom: zoom)
                Divider().frame(height: 20)
            } else {
                Spacer(minLength: 8)
            }
            // 幅が足りなければ、名前を省いてアイコンだけにする
            ViewThatFits(in: .horizontal) {
                actions(showsTitles: true)
                actions(showsTitles: false)
            }
            Spacer(minLength: 8)
            if isFullScreen {
                Menu {
                    ActionsMenuContent(session: session, onUnlock: onUnlock)
                    Divider()
                    ClipboardMenuContent(session: session)
                    Divider()
                    ViewMenuContent(session: session)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("ほかの操作・クリップボード・画質")
                barButton("全画面を終了", "arrow.down.right.and.arrow.up.left", showsTitle: false) {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                }
                barButton("切断", "xmark.circle", showsTitle: false, action: onDisconnect)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func actions(showsTitles: Bool) -> some View {
        HStack(spacing: 2) {
            barButton("Spotlight", "magnifyingglass", showsTitle: showsTitles) {
                session.send(.keyCombo(KeyCombo(keyCode: MacKey.space, modifiers: .command)))
            }
            barButton("Mission Control", "rectangle.3.group", showsTitle: showsTitles) { system(.missionControl) }
            barButton("アプリのウインドウ", "macwindow.on.rectangle", showsTitle: showsTitles) { system(.appExpose) }
            barButton("デスクトップ", "menubar.dock.rectangle", showsTitle: showsTitles) { system(.showDesktop) }
            barButton("左のスペース", "arrow.left.square", showsTitle: showsTitles) { system(.spaceLeft) }
            barButton("右のスペース", "arrow.right.square", showsTitle: showsTitles) { system(.spaceRight) }
            barButton("ウインドウを最大化", "arrow.up.left.and.arrow.down.right.square", showsTitle: showsTitles) {
                system(.maximizeWindow)
            }
            .disabled(session.hostStatus?.supports(.maximizeWindow) != true)
        }
        .fixedSize()
        .disabled(!session.isConnected)
    }

    private func barButton(_ title: String, _ symbol: String, showsTitle: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if showsTitle {
                    Label(title, systemImage: symbol)
                } else {
                    Image(systemName: symbol)
                }
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .focusable(false)
        .help(title)
        .accessibilityLabel(title)
    }

    private func system(_ action: SystemAction) {
        session.send(.systemAction(action))
    }
}

/// 接続ウインドウが全画面か、最大化（画面いっぱい）されているかを知らせる
struct WindowStateReader: NSViewRepresentable {
    @Binding var isFullScreen: Bool
    @Binding var isZoomed: Bool

    func makeNSView(context: Context) -> WindowStateView {
        let view = WindowStateView()
        view.onChange = { fullScreen, zoomed in
            if isFullScreen != fullScreen { isFullScreen = fullScreen }
            if isZoomed != zoomed { isZoomed = zoomed }
        }
        return view
    }

    func updateNSView(_ view: WindowStateView, context: Context) {}
}

final class WindowStateView: NSView {
    var onChange: ((_ fullScreen: Bool, _ zoomed: Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard let window else { return }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification, NSWindow.didResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
        }
        report()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func report() {
        guard let window else { return }
        let fullScreen = window.styleMask.contains(.fullScreen)
        onChange?(fullScreen, !fullScreen && window.isZoomed)
    }
}
