import SwiftUI

@main
struct DocodemoWorkApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onOpenURL { model.handle(url: $0) }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HostListView()
            .fullScreenCover(item: $model.activeSession) { session in
                SessionScreen(session: session) {
                    model.endSession()
                }
            }
            #if DEBUG
            // 動作確認用：起動引数 -autoConnect YES のときは、登録済みの Mac が1台だけならすぐつなぐ
            // （実機の画面はこちらからタップできないので、Mac からの起動だけで接続中の画面まで進めるため）
            .task {
                if UserDefaults.standard.bool(forKey: "autoConnect"), model.hosts.count == 1, model.activeSession == nil {
                    model.connect(to: model.hosts[0])
                }
            }
            #endif
            .alert("お知らせ", isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.alertMessage ?? "")
            }
    }
}

extension RemoteSession: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}
