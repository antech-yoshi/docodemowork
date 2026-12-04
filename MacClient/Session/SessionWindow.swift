import RemoteCore
import SwiftUI

/// 1 台の Mac への接続ウインドウ。開くと接続し、閉じると切断する。
struct SessionWindow: View {
    let hostID: UUID?
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let host = hostID.flatMap({ id in model.hosts.first { $0.id == id } }) {
            SessionView(host: host, model: model)
        } else {
            ContentUnavailableView(
                "接続先が見つかりません",
                systemImage: "questionmark.square.dashed",
                description: Text("一覧から接続し直してください。")
            )
            .frame(minWidth: 480, minHeight: 300)
        }
    }
}

private struct SessionView: View {
    @StateObject private var session: RemoteSession
    @StateObject private var screens = ScreenGroup()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    init(host: SavedHost, model: AppModel) {
        _session = StateObject(wrappedValue: model.makeSession(for: host))
    }

    var body: some View {
        SessionScreen(session: session, screens: screens, stream: 0, onDisconnect: { dismiss() })
            .onAppear {
                screens.bind(session, closeSession: { dismiss() })
                SessionDirectory.shared.register(session: session, screens: screens)
                session.connect()
            }
            .onDisappear {
                // 先に切断して、ディスプレイごとのウインドウに「接続が終わった」と伝わるようにする
                session.disconnect()
                SessionDirectory.shared.unregister(session)
            }
            .onChange(of: session.separateDisplays) { _, displays in
                openDisplayWindows(displays)
            }
    }

    /// 接続先がディスプレイごとの映像を送り始めたら、2枚目以降のディスプレイのウインドウを開く
    private func openDisplayWindows(_ displays: [UInt32]?) {
        guard let displays, displays.count > 1 else { return }
        for stream in 1..<displays.count {
            openWindow(id: WindowID.display, value: DisplayWindowKey(hostID: session.host.id, stream: stream))
        }
    }
}

/// 接続先のディスプレイごとに開くウインドウ（映像 1 番以降）。元のウインドウの接続を使って、別のディスプレイを映す。
/// ウインドウを分ける表示をやめたとき・接続が終わったときは自動で閉じる。利用者が閉じたときは、分ける表示をやめる。
struct DisplayWindow: View {
    let key: DisplayWindowKey?
    @ObservedObject private var directory = SessionDirectory.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let key, let entry = directory.entries[key.hostID] {
            DisplayView(session: entry.session, screens: entry.screens, stream: key.stream)
        } else {
            // 元のウインドウが閉じた（接続が終わった）ら、このウインドウも閉じる
            Color.black
                .frame(minWidth: 480, minHeight: 300)
                .onAppear { dismiss() }
        }
    }
}

private struct DisplayView: View {
    @ObservedObject var session: RemoteSession
    let screens: ScreenGroup
    let stream: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SessionScreen(session: session, screens: screens, stream: stream, onDisconnect: { screens.closeSession() })
            .onAppear { closeIfUnused(session.separateDisplays) }
            .onChange(of: session.separateDisplays) { _, displays in closeIfUnused(displays) }
            .onDisappear {
                // 映している最中に閉じたのは、利用者が閉じたとき。分けるのをやめて、元のウインドウ1つに戻す
                // （アプリの終了・接続の終わり・表示の切り替えで閉じたときは、選んだ表示を覚えたままにする）
                guard !MacAppDelegate.isTerminating, session.separateDisplays?.indices.contains(stream) == true else { return }
                session.leaveSeparateDisplays()
            }
    }

    /// このウインドウが映すディスプレイがなくなったら閉じる
    private func closeIfUnused(_ displays: [UInt32]?) {
        if displays?.indices.contains(stream) != true { dismiss() }
    }
}

/// 接続ウインドウの中身。元のウインドウ（映像 0 番）と、ディスプレイごとに開いたウインドウ（1 番以降）で同じものを使う。
private struct SessionScreen: View {
    @ObservedObject var session: RemoteSession
    let screens: ScreenGroup
    let stream: Int
    let onDisconnect: () -> Void
    @StateObject private var zoom = ScreenZoom()
    @State private var showUnlock = false
    @State private var isFullScreen = false
    @State private var isZoomed = false

    var body: some View {
        VStack(spacing: 0) {
            // 全画面・最大化のときは、画面上部の余白に操作バーを常に出す
            if isFullScreen || isZoomed {
                SessionControlBar(
                    session: session,
                    zoom: zoom,
                    screens: screens,
                    stream: stream,
                    title: title,
                    isFullScreen: isFullScreen,
                    onUnlock: { showUnlock = true },
                    onDisconnect: onDisconnect
                )
            }
            ZStack(alignment: .top) {
                RemoteScreen(session: session, zoom: zoom, stream: stream, screens: screens)
                StatusOverlay(session: session, onUnlock: { showUnlock = true })
                    .padding(.top, 10)
                ConnectionOverlay(session: session, onClose: onDisconnect)
            }
        }
        .background(.black)
        .background(WindowStateReader(isFullScreen: $isFullScreen, isZoomed: $isZoomed))
        .frame(minWidth: 480, minHeight: 300)
        .navigationTitle(title)
        .navigationSubtitle(session.statusText)
        .toolbar {
            SessionToolbar(
                session: session, zoom: zoom, screens: screens, stream: stream,
                onUnlock: { showUnlock = true }, onDisconnect: onDisconnect
            )
        }
        // 全画面では上の操作バーがあるので、ウインドウのツールバーは出さない
        .toolbar(isFullScreen ? .hidden : .visible, for: .windowToolbar)
        .sheet(isPresented: $showUnlock) {
            UnlockSheet(session: session)
        }
        .focusedSceneObject(session)
        .focusedSceneValue(\.unlockSheet, $showUnlock)
    }

    /// ウインドウを分けているあいだは、どのディスプレイのウインドウかを名前に付ける
    private var title: String {
        guard let displays = session.separateDisplays, displays.indices.contains(stream) else { return session.host.name }
        let number = session.hostStatus?.displays.firstIndex { $0.id == displays[stream] }.map { $0 + 1 } ?? stream + 1
        return "\(session.host.name) — ディスプレイ\(number)"
    }
}

private struct SessionToolbar: ToolbarContent {
    @ObservedObject var session: RemoteSession
    @ObservedObject var zoom: ScreenZoom
    let screens: ScreenGroup
    let stream: Int
    let onUnlock: () -> Void
    let onDisconnect: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            StatsButton(session: session, stream: stream)
        }
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 8) {
                ZoomIndicator(zoom: zoom)
                DisplaySwitcher(session: session, screens: screens, stream: stream)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                ActionsMenuContent(session: session, onUnlock: onUnlock)
            } label: {
                Label("操作", systemImage: "command")
            }
            .help("接続先のMacで実行する操作")

            Menu {
                ClipboardMenuContent(session: session)
            } label: {
                Label("クリップボード", systemImage: "doc.on.clipboard")
            }
            .help("クリップボードの文字をやり取りする")

            Menu {
                ViewMenuContent(session: session)
            } label: {
                Label("画質・音", systemImage: "slider.horizontal.3")
            }
            .help("画質・音・解像度")

            Button(action: onDisconnect) {
                Label("切断", systemImage: "xmark.circle")
            }
            .help("切断してウインドウを閉じる")
        }
    }
}

/// 回線の状態（色と遅延）。押すと通信状況の詳細を出す。
struct StatsButton: View {
    @ObservedObject var session: RemoteSession
    /// このウインドウが映している映像の番号（フレーム数と解像度は映像ごとに出す）
    var stream = 0
    @State private var showStats = false

    var body: some View {
        Button {
            showStats.toggle()
        } label: {
            HStack(spacing: 5) {
                Circle().fill(session.indicatorColor).frame(width: 8, height: 8)
                if session.isConnected, let rtt = session.stats.rttMilliseconds {
                    Text("\(rtt) ms").font(.caption.monospacedDigit())
                }
            }
            .padding(.horizontal, 4)
        }
        .help("通信状況")
        .popover(isPresented: $showStats, arrowEdge: .bottom) {
            StatsView(session: session, stream: stream).padding(4)
        }
    }
}

extension RemoteSession {
    var indicatorColor: Color {
        switch phase {
        case .connected:
            switch stats.quality {
            case .good, .unknown: .green
            case .fair: .yellow
            case .poor: .red
            }
        case .connecting, .reconnecting, .suspended: .orange
        case .failed, .ended: .gray
        }
    }

    var statusText: String {
        switch phase {
        case .connecting: "接続しています…"
        case .connected:
            switch stats.quality {
            case .good, .unknown: "接続中 · 良好"
            case .fair: "接続中 · 普通"
            case .poor: "接続中 · 不安定"
            }
        case .reconnecting: "再接続しています…"
        case .suspended: "一時停止中"
        case .failed: "接続できませんでした"
        case .ended: "切断しました"
        }
    }
}
