import RemoteCore
import SwiftUI

/// 起動画面：登録済みの Mac の一覧。タップで接続。
struct HostListView: View {
    @EnvironmentObject private var model: AppModel
    @State private var addSheet: AddHostRequest?
    @State private var editingHost: SavedHost?
    @State private var showSettings = false
    @State private var tailscaleAddress = TailscaleAddress.primaryLocalAddress()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TailscaleStatusRow(address: tailscaleAddress)
                }
                if model.hosts.isEmpty {
                    Section {
                        EmptyHostsView { addSheet = AddHostRequest(link: nil) }
                    }
                } else {
                    Section("Mac") {
                        ForEach(model.hosts) { host in
                            Button {
                                model.connect(to: host)
                            } label: {
                                HostRow(host: host)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    model.delete(host)
                                } label: {
                                    Label("削除", systemImage: "trash")
                                }
                                Button {
                                    editingHost = host
                                } label: {
                                    Label("編集", systemImage: "pencil")
                                }
                                .tint(.gray)
                            }
                            .contextMenu {
                                Button("接続", systemImage: "play.fill") { model.connect(to: host) }
                                Button("編集", systemImage: "pencil") { editingHost = host }
                                Button("削除", systemImage: "trash", role: .destructive) { model.delete(host) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("どこでもワーク")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("設定")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        addSheet = AddHostRequest(link: nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Macを追加")
                }
            }
            .refreshable { tailscaleAddress = TailscaleAddress.primaryLocalAddress() }
        }
        .sheet(item: $addSheet) { request in
            AddHostView(link: request.link)
        }
        .sheet(item: $editingHost) { host in
            EditHostView(host: host)
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView(showsHostSection: true)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完了") { showSettings = false }
                        }
                    }
            }
        }
        .onChange(of: model.pendingPairingLink) {
            if let link = model.pendingPairingLink {
                addSheet = AddHostRequest(link: link)
                model.pendingPairingLink = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            tailscaleAddress = TailscaleAddress.primaryLocalAddress()
        }
        .onAppear {
            if let link = model.pendingPairingLink {
                addSheet = AddHostRequest(link: link)
                model.pendingPairingLink = nil
            }
        }
    }
}

struct AddHostRequest: Identifiable {
    let id = UUID()
    var link: PairingLink?
}

private struct HostRow: View {
    let host: SavedHost

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: host.symbolName)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(host.name).font(.headline)
                Text("\(host.primaryAddress):\(String(host.port))")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let last = host.lastConnectedAt {
                    Text("最終接続 \(last.formatted(.relative(presentation: .named)))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("タップで接続")
    }
}

private struct TailscaleStatusRow: View {
    let address: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: address == nil ? "network.slash" : "network")
                .foregroundStyle(address == nil ? .orange : .green)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(address == nil ? "Tailscaleが未接続です" : "Tailscale 接続中")
                    .font(.subheadline.weight(.semibold))
                Text(address.map { "この\(ThisDevice.name): \($0)" } ?? "Tailscaleアプリを開いて接続すると、外出先から自宅のMacにつながります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct EmptyHostsView: View {
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("はじめに").font(.headline)
            StepLine(number: 1, text: "Macと\(ThisDevice.name)の両方でTailscaleにログインして接続します。")
            StepLine(number: 2, text: "Macで「DocodemoWork Host」を起動し、画面収録とアクセシビリティを許可します。")
            StepLine(number: 3, text: "Macのメニューバーから「iPhoneを追加…」を開き、表示されたQRコードを読み取ります。")
            Button(action: onAdd) {
                Label("Macを追加", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(.vertical, 8)
    }
}

private struct StepLine: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(Color.accentColor.opacity(0.15), in: Circle())
            Text(text).font(.subheadline)
        }
    }
}

/// 名前と接続先の編集（鍵は変えない）
struct EditHostView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var host: SavedHost
    @State private var nameText = ""
    @State private var addressesText = ""
    @State private var portText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(host.reportedName ?? "Macの製品名", text: $nameText)
                } header: {
                    Text("名前")
                } footer: {
                    Text(host.hasCustomName == true
                        ? "自分で付けた名前を使っています。空にして保存すると、接続するたびにMacの製品名（Mac mini など）に合わせます。"
                        : "接続するたびにMacの製品名（Mac mini など）に合わせます。別の名前にしたいときは、ここで変えるとその名前のままにします。")
                }
                Section {
                    TextField("mac-mini.tailxxxx.ts.net, 100.x.y.z", text: $addressesText, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("ポート", text: $portText)
                        .keyboardType(.numberPad)
                } header: {
                    Text("接続先")
                } footer: {
                    Text("カンマ区切りで複数指定すると、上から順に試します。名前が引けなくなった接続先は、接続できたときに後ろへ回します。")
                }
                Section("Macの鍵の指紋") {
                    Text(host.fingerprint).font(.footnote.monospaced())
                }
            }
            .navigationTitle("Macを編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let addresses = addressesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        if !addresses.isEmpty { host.addresses = addresses }
                        if let port = UInt16(portText) { host.port = port }
                        host.setEditedName(nameText)
                        model.save(host)
                        dismiss()
                    }
                }
            }
            .onAppear {
                nameText = host.name
                addressesText = host.addresses.joined(separator: ", ")
                portText = String(host.port)
            }
        }
    }
}
