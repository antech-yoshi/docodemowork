import AppKit
import RemoteCore
import SwiftUI

/// Mac の追加（ペアリング）。接続先に表示されたアドレスとコードを入れ、確認コードを見比べて接続先で承認してもらう。
struct AddHostSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var flow = PairingFlow()

    var link: PairingLink?

    @State private var name = ""
    /// リンクや Tailscale の一覧から自動で入った名前（このままなら、自分で付けた名前とはみなさない）
    @State private var suggestedName: String?
    @State private var addressText = ""
    @State private var portText = String(RemoteProtocol.defaultPort)
    @State private var code = ""
    @State private var hostKeyDigest: Data?
    @State private var peers: [TailscalePeers.Peer]?
    @State private var linkMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名前", text: $name, prompt: Text("空なら接続先の製品名（Mac mini など）"))
                    TextField("接続先", text: $addressText, prompt: Text("Tailscale IP または MagicDNS名"))
                    TextField("ポート", text: $portText)
                    TextField("ペアリングコード", text: $code, prompt: Text("6桁"))
                        .font(.body.monospacedDigit())
                } header: {
                    Text("操作したいMac")
                } footer: {
                    if hostKeyDigest != nil {
                        Label("リンクの内容を読み込みました。接続先の鍵も確認します。", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text("操作したいMacのメニューバーの DocodemoWork Host から「iPhoneを追加…」を開くと、アドレス・ポート・ペアリングコードが表示されます。")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    HStack {
                        tailscaleMenu
                        Button {
                            pasteLink()
                        } label: {
                            Label("リンクを貼り付け", systemImage: "doc.on.clipboard")
                        }
                        .help("コピーしたペアリング用のリンク（docodemowork://pair?…）から入力する")
                    }
                    if let linkMessage {
                        Text(linkMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }

                if flow.step != .idle {
                    Section {
                        statusView
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("キャンセル") {
                    flow.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    startPairing()
                } label: {
                    if flow.isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("ペアリングして登録")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(flow.isWorking)
            }
            .padding()
        }
        .frame(width: 480)
        .task { peers = await TailscalePeers.load() }
        .onAppear {
            if let link {
                apply(link)
                #if DEBUG
                if MacTestHooks.autoPair { startPairing() }
                #endif
            }
        }
        .onChange(of: flow.step) { _, step in
            if case .succeeded = step {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { dismiss() }
            }
        }
    }

    private var tailscaleMenu: some View {
        Menu {
            if let peers, !peers.isEmpty {
                ForEach(peers) { peer in
                    Button(peer.online ? peer.name : "\(peer.name)（オフライン）") { apply(peer) }
                }
            } else {
                Text(peers == nil ? "読み込み中…" : "Tailscaleで見えるMacがありません")
            }
        } label: {
            Label("Tailscaleから選ぶ", systemImage: "network")
        }
        .fixedSize()
        .help("このMacのTailscaleに見えているMacから接続先を入れる")
    }

    @ViewBuilder
    private var statusView: some View {
        switch flow.step {
        case .idle:
            EmptyView()
        case let .connecting(address):
            Label("\(address) に接続しています…", systemImage: "antenna.radiowaves.left.and.right")
                .foregroundStyle(.secondary)
        case let .awaitingApproval(code):
            VStack(alignment: .leading, spacing: 8) {
                Text("接続先のMacで「許可して登録」を押してください").font(.headline)
                Text("接続先に表示されている確認コードが、次と同じか確かめてください。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(code.isEmpty ? (flow.verificationCode ?? "------") : code)
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .frame(maxWidth: .infinity)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 4)
        case let .succeeded(host):
            Label("「\(host.name)」を登録しました", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private func apply(_ link: PairingLink) {
        name = link.hostName
        suggestedName = link.hostName
        addressText = link.addresses.joined(separator: ", ")
        portText = String(link.port)
        code = link.code
        hostKeyDigest = link.hostKeyDigest
    }

    private func apply(_ peer: TailscalePeers.Peer) {
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            name = peer.name
            suggestedName = peer.name
        }
        addressText = peer.addresses.joined(separator: ", ")
    }

    private func pasteLink() {
        guard let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text), let link = PairingLink(url: url)
        else {
            linkMessage = "クリップボードにペアリング用のリンク（docodemowork://pair?…）がありません。"
            return
        }
        linkMessage = nil
        apply(link)
    }

    private func startPairing() {
        let addresses = addressText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        flow.start(
            name: name.trimmingCharacters(in: .whitespaces),
            suggestedName: suggestedName,
            addresses: addresses,
            port: UInt16(portText.trimmingCharacters(in: .whitespaces)) ?? RemoteProtocol.defaultPort,
            code: code,
            hostKeyDigest: hostKeyDigest,
            model: model
        )
    }
}
