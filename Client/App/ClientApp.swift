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
                #if DEBUG
                .modifier(DebugPhoneFrame())
                #endif
            }
            #if DEBUG
            // 動作確認用：起動引数 -autoConnect YES のときは、登録済みの Mac が1台だけならすぐつなぐ
            // （実機の画面はこちらからタップできないので、Mac からの起動だけで接続中の画面まで進めるため）
            .task {
                // -debugAddresses "100.x.y.z,fd7a:…" のときは、登録済みの Mac が1台だけなら、その接続先をこの並びに書き換える
                // （確認の途中で変わった接続先の並びを、画面を触らずに戻すため）
                if let list = UserDefaults.standard.string(forKey: "debugAddresses"), model.hosts.count == 1 {
                    let addresses = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    if !addresses.isEmpty {
                        var host = model.hosts[0]
                        host.addresses = addresses
                        model.save(host)
                    }
                }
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

#if DEBUG
/// 動作確認用：起動引数 -debugPhoneFrame portrait|landscape のときは、接続中の画面を iPhone 17 の大きさの枠の中に、
/// iPhone と同じ配置（縦向き／横向き）で出す。iPad の実機で、iPhone 用の配置が枠に収まるかを確かめるため
/// （iPhone が手元で使えないときや、iPhone を回せないときに使う。Dynamic Island の側の余白は再現しない）。
private struct DebugPhoneFrame: ViewModifier {
    func body(content: Content) -> some View {
        switch UserDefaults.standard.string(forKey: "debugPhoneFrame") {
        case "portrait":
            // 幅は iPhone 17 と同じ 402。高さは iPad の横向きの画面に収まる 700 にする（実機で使える高さは 778）
            framed(content, width: 402, height: 700, horizontal: .compact, vertical: .regular)
        case "landscape":
            // 874×402 から、Dynamic Island の側 62 と下 21 を引いた範囲
            framed(content, width: 812, height: 381, horizontal: .compact, vertical: .compact)
        default:
            content
        }
    }

    private func framed(_ content: Content, width: CGFloat, height: CGFloat, horizontal: UserInterfaceSizeClass, vertical: UserInterfaceSizeClass) -> some View {
        content
            .environment(\.horizontalSizeClass, horizontal)
            .environment(\.verticalSizeClass, vertical)
            .frame(width: width, height: height)
            .clipped()
            .border(Color.yellow.opacity(0.6), width: 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.2).ignoresSafeArea())
    }
}
#endif
