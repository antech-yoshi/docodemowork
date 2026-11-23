import RemoteCore
import SwiftUI
import VisionKit

/// Mac の追加。QR コードの読み取り、または手入力でペアリングする。
struct AddHostView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var flow = PairingFlow()

    var link: PairingLink?

    @State private var name = ""
    /// QR コードから自動で入った名前（このままなら、自分で付けた名前とはみなさない）
    @State private var suggestedName: String?
    @State private var addressText = ""
    @State private var portText = String(RemoteProtocol.defaultPort)
    @State private var code = ""
    @State private var hostKeyDigest: Data?
    @State private var showScanner = false

    var body: some View {
        NavigationStack {
            Form {
                if DataScannerViewController.isSupported {
                    Section {
                        Button {
                            showScanner = true
                        } label: {
                            Label("MacのQRコードを読み取る", systemImage: "qrcode.viewfinder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    } footer: {
                        Text("Macのメニューバーにある DocodemoWork Host から「iPhoneを追加…」を開くとQRコードが表示されます。")
                    }
                }

                Section {
                    TextField("名前（空ならMacの製品名）", text: $name)
                    TextField("Tailscale IP または MagicDNS名", text: $addressText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("ポート", text: $portText)
                        .keyboardType(.numberPad)
                    TextField("ペアリングコード（6桁）", text: $code)
                        .keyboardType(.numberPad)
                        .font(.body.monospacedDigit())
                } header: {
                    Text("手入力で追加")
                } footer: {
                    if hostKeyDigest != nil {
                        Label("QRコードの内容を読み込みました。Macの鍵も確認します。", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text("アドレスとポート、ペアリングコードはMacの「iPhoneを追加」画面に表示されています。")
                    }
                }

                Section {
                    statusView
                    Button {
                        startPairing()
                    } label: {
                        HStack {
                            Spacer()
                            if flow.isWorking { ProgressView() } else { Text("ペアリングして登録").bold() }
                            Spacer()
                        }
                    }
                    .disabled(flow.isWorking)
                }
            }
            .navigationTitle("Macを追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        flow.cancel()
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet { scanned in
                    showScanner = false
                    apply(scanned)
                    startPairing()
                }
            }
            .onAppear {
                guard let link else { return }
                apply(link)
                #if DEBUG
                // 動作確認用：起動引数 -autoStartPairing YES のときは、URL から開いた登録をそのまま始める。
                // （ふだんは、URL から開いたときは内容を見てから自分でボタンを押す。知らない相手の URL で勝手に登録が始まらないように）
                if UserDefaults.standard.bool(forKey: "autoStartPairing") { startPairing() }
                #endif
            }
            .onChange(of: flow.step) {
                if case .succeeded = flow.step {
                    Haptics.strong()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { dismiss() }
                }
            }
        }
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
                Text("Macで「許可して登録」を押してください").font(.headline)
                Text("Macに表示されている確認コードが次と同じか確かめてください。").font(.footnote).foregroundStyle(.secondary)
                Text(code.isEmpty ? (flow.verificationCode ?? "------") : code)
                    .font(.system(size: 36, weight: .bold, design: .monospaced))
                    .frame(maxWidth: .infinity)
            }
            .padding(.vertical, 6)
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

    private func startPairing() {
        let addresses = addressText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        flow.start(
            name: name.trimmingCharacters(in: .whitespaces),
            suggestedName: suggestedName,
            addresses: addresses,
            port: UInt16(portText) ?? RemoteProtocol.defaultPort,
            code: code,
            hostKeyDigest: hostKeyDigest,
            model: model
        )
    }
}

/// カメラで Mac のペアリング用 QR コードを読む
struct QRScannerSheet: View {
    let onScan: (PairingLink) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var message = "MacのQRコードを枠に入れてください"

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                QRScannerView { payload in
                    guard let url = URL(string: payload), let link = PairingLink(url: url) else {
                        message = "どこでもワークのQRコードではありません"
                        return
                    }
                    Haptics.strong()
                    onScan(link)
                }
                .ignoresSafeArea()
                Text(message)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 40)
            }
            .navigationTitle("QRコードを読み取る")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    let onPayload: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPayload: onPayload) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onPayload: (String) -> Void
        private var delivered = false

        init(onPayload: @escaping (String) -> Void) {
            self.onPayload = onPayload
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !delivered else { return }
            for item in addedItems {
                guard case let .barcode(barcode) = item, let payload = barcode.payloadStringValue else { continue }
                // 正しい QR を読んだら一度だけ知らせる（同じコードを何度も処理しない）
                if payload.hasPrefix("\(RemoteProtocol.urlScheme)://") { delivered = true }
                onPayload(payload)
                return
            }
        }
    }
}
