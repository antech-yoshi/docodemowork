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
    @StateObject private var zoom = ScreenZoom()
    private let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showUnlock = false
    @State private var isFullScreen = false
    @State private var isZoomed = false

    init(host: SavedHost, model: AppModel) {
        self.model = model
        _session = StateObject(wrappedValue: RemoteSession(
            host: host,
            identity: model.identity,
            deviceName: ClientPrefs.deviceName,
            deviceModel: model.deviceModel
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            // 全画面・最大化のときは、画面上部の余白に操作バーを常に出す
            if isFullScreen || isZoomed {
                SessionControlBar(
                    session: session,
                    zoom: zoom,
                    isFullScreen: isFullScreen,
                    onUnlock: { showUnlock = true },
                    onDisconnect: { dismiss() }
                )
            }
            ZStack(alignment: .top) {
                RemoteScreen(session: session, zoom: zoom)
                StatusOverlay(session: session, onUnlock: { showUnlock = true })
                    .padding(.top, 10)
                ConnectionOverlay(session: session, onClose: { dismiss() })
            }
        }
        .background(.black)
        .background(WindowStateReader(isFullScreen: $isFullScreen, isZoomed: $isZoomed))
        .frame(minWidth: 480, minHeight: 300)
        .navigationTitle(session.host.name)
        .navigationSubtitle(session.statusText)
        .toolbar {
            SessionToolbar(session: session, zoom: zoom, onUnlock: { showUnlock = true }, onDisconnect: { dismiss() })
        }
        // 全画面では上の操作バーがあるので、ウインドウのツールバーは出さない
        .toolbar(isFullScreen ? .hidden : .visible, for: .windowToolbar)
        .sheet(isPresented: $showUnlock) {
            UnlockSheet(session: session)
        }
        .focusedSceneObject(session)
        .focusedSceneValue(\.unlockSheet, $showUnlock)
        .onAppear {
            let hostID = session.host.id
            session.onConnected = { [model] in model.markConnected(hostID) }
            session.connect()
        }
        .onDisappear {
            session.disconnect()
        }
    }
}

private struct SessionToolbar: ToolbarContent {
    @ObservedObject var session: RemoteSession
    @ObservedObject var zoom: ScreenZoom
    let onUnlock: () -> Void
    let onDisconnect: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            StatsButton(session: session)
        }
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 8) {
                ZoomIndicator(zoom: zoom)
                DisplaySwitcher(session: session)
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
            StatsView(session: session).padding(4)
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
