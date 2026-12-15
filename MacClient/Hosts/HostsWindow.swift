import RemoteCore
import SwiftUI

/// 登録済みの Mac の一覧。ダブルクリック（または「接続」）で接続ウインドウを開く。
struct HostsWindow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var selection: SavedHost.ID?
    @State private var adding: AddRequest?
    @State private var editing: SavedHost?
    @State private var deleting: SavedHost?

    var body: some View {
        Group {
            if model.hosts.isEmpty {
                GettingStartedView { adding = AddRequest(link: nil) }
            } else {
                List(selection: $selection) {
                    ForEach(model.hosts) { host in
                        HostRow(host: host).tag(host.id)
                    }
                }
                .contextMenu(forSelectionType: SavedHost.ID.self) { ids in
                    if let host = host(ids.first) {
                        Button("接続") { connect(host) }
                        Button("編集…") { editing = host }
                        Divider()
                        Button("削除…", role: .destructive) { deleting = host }
                    }
                } primaryAction: { ids in
                    if let host = host(ids.first) { connect(host) }
                }
            }
        }
        .frame(minWidth: 420, minHeight: 300)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    if let host = host(selection) { connect(host) }
                } label: {
                    Label("接続", systemImage: "play.fill")
                }
                .disabled(host(selection) == nil)
                .help("選んだMacに接続する")

                Button {
                    adding = AddRequest(link: nil)
                } label: {
                    Label("Macを追加", systemImage: "plus")
                }
                .keyboardShortcut("n")
                .help("Macを追加（ペアリング）")
            }
        }
        .sheet(item: $adding) { request in
            AddHostSheet(link: request.link)
        }
        .sheet(item: $editing) { host in
            EditHostSheet(host: host)
        }
        .confirmationDialog(
            "「\(deleting?.name ?? "")」を一覧から削除しますか？",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { host in
            Button("削除", role: .destructive) { model.delete(host) }
        } message: { _ in
            Text("もう一度使うには、接続先でペアリングし直す必要があります。")
        }
        .alert("お知らせ", isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
        .onAppear(perform: reconnectAfterUpdate)
        .onChange(of: model.pendingPairingLink) { _, link in
            // ペアリング用のリンク（docodemowork://pair?...）を開いたとき
            guard let link else { return }
            model.pendingPairingLink = nil
            adding = AddRequest(link: link)
        }
        #if DEBUG
        .onAppear(perform: autoConnectForTesting)
        .onChange(of: model.hosts.count) { autoConnectForTesting() }
        .onChange(of: adding?.id) { autoConnectForTesting() }
        #endif
    }

    #if DEBUG
    @State private var autoConnected = false
    @Environment(\.openSettings) private var openSettings

    private func autoConnectForTesting() {
        if MacTestHooks.openSettings, !autoConnected {
            autoConnected = true
            openSettings()
            return
        }
        guard MacTestHooks.autoConnect, !autoConnected, adding == nil, let host = model.hosts.first else { return }
        autoConnected = true
        if let layout = MacTestHooks.layout { ClientPrefs.setDisplayLayout(layout, for: host.id) }
        connect(host)
    }
    #endif

    /// 新しい版に入れ替えて起動し直したら、入れ替える前に接続していた Mac につなぎ直す
    private func reconnectAfterUpdate() {
        for id in Updater.shared.takeHostsToReopen() {
            guard let host = host(id) else { continue }
            #if DEBUG
            MacTestHooks.log("update: reconnecting to \(host.name)")
            #endif
            connect(host)
        }
    }

    private func host(_ id: SavedHost.ID?) -> SavedHost? {
        id.flatMap { id in model.hosts.first { $0.id == id } }
    }

    private func connect(_ host: SavedHost) {
        Task {
            if ClientPrefs.requireBiometrics {
                guard await Biometrics.authenticate(reason: "「\(host.name)」に接続します") else { return }
            }
            // 同じ Mac のウインドウが開いていれば、それを前に出す
            openWindow(id: WindowID.session, value: host.id)
        }
    }
}

private struct AddRequest: Identifiable {
    let id = UUID()
    var link: PairingLink?
}

private struct HostRow: View {
    let host: SavedHost

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: host.symbolName)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name).font(.headline)
                Text("\(host.primaryAddress):\(String(host.port))")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                if let last = host.lastConnectedAt {
                    Text("最終接続 \(last.formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// まだ1台も登録していないとき
private struct GettingStartedView: View {
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("はじめに").font(.title2.weight(.semibold))
            Step(number: 1, text: "操作したいMac（自宅のMac miniなど）で「DocodemoWork Host」を起動しておきます。")
            Step(number: 2, text: "このMacと操作したいMacの両方で、同じアカウントでTailscaleに接続します。")
            Step(number: 3, text: "操作したいMacのメニューバーの DocodemoWork Host から「iPhoneを追加…」を開き、表示されたアドレスとペアリングコードをここで入力します。")
            Button(action: onAdd) {
                Label("Macを追加…", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private struct Step: View {
        let number: Int
        let text: String

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(number)")
                    .font(.callout.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor, in: Circle())
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 名前と接続先の変更
private struct EditHostSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var host: SavedHost
    @State private var nameText: String
    @State private var addressText: String
    @State private var portText: String

    init(host: SavedHost) {
        _host = State(initialValue: host)
        _nameText = State(initialValue: host.name)
        _addressText = State(initialValue: host.addresses.joined(separator: ", "))
        _portText = State(initialValue: String(host.port))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("名前", text: $nameText, prompt: Text(host.reportedName ?? "接続先の製品名"))
                TextField("接続先", text: $addressText)
                TextField("ポート", text: $portText)
                Text(host.hasCustomName == true
                    ? "名前は自分で付けたものを使っています。空にして保存すると、接続するたびに接続先の製品名（Mac mini など）に合わせます。"
                    : "名前は、接続するたびに接続先の製品名（Mac mini など）に合わせます。別の名前にしたいときは、ここで変えるとその名前のままにします。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("接続先はカンマ区切りで複数指定すると、上から順に試します。名前が引けなくなった接続先は、接続できたときに後ろへ回します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(addresses.isEmpty)
            }
            .padding()
        }
        .frame(width: 440)
    }

    private var addresses: [String] {
        addressText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func save() {
        var updated = host
        updated.setEditedName(nameText)
        updated.addresses = addresses
        updated.port = UInt16(portText) ?? host.port
        model.save(updated)
        dismiss()
    }
}
