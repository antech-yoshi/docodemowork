import CoreImage.CIFilterBuiltins
import RemoteCore
import SwiftUI

struct PairingView: View {
    @EnvironmentObject private var controller: HostController
    @EnvironmentObject private var pairing: PairingManager

    var body: some View {
        VStack(spacing: 18) {
            if let request = pairing.pendingRequest {
                ApprovalView(request: request)
            } else if let name = pairing.lastPairedName {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(.green)
                    Text("「\(name)」を登録しました").font(.title3.weight(.semibold))
                    Text("iPhoneからこのMacを操作できるようになりました。").foregroundStyle(.secondary)
                    Button("閉じる") { WindowPresenter.shared.close("pairing") }
                        .keyboardShortcut(.defaultAction)
                }
            } else if pairing.isOpen {
                if let link = controller.pairingLink {
                    OpenPairingView(link: link)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "network.slash").font(.system(size: 44)).foregroundStyle(.orange)
                        Text("Tailscaleが接続されていません").font(.headline)
                        Text("このMacでTailscaleにログイン・接続すると、ここにQRコードが表示されます。")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Text(pairing.resultMessage ?? "ペアリングの受付は終了しました。")
                        .multilineTextAlignment(.center)
                    Button("もう一度受け付ける") { pairing.open() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(28)
        .frame(width: 460)
        .onAppear {
            if !pairing.isOpen, pairing.pendingRequest == nil { pairing.open() }
        }
    }
}

private struct OpenPairingView: View {
    @EnvironmentObject private var controller: HostController
    @EnvironmentObject private var pairing: PairingManager
    let link: PairingLink

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                Text("iPhoneでQRコードを読み取ってください").font(.title3.weight(.semibold))
                Text("iPhoneのカメラ、または「どこでもワーク」の「Macを追加」から読み取れます。")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            QRCodeImage(text: link.url.absoluteString)
                .frame(width: 210, height: 210)
                .padding(10)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 8) {
                Text("手入力する場合").font(.caption).foregroundStyle(.secondary)
                LabeledContent("アドレス") {
                    Text(link.addresses.first ?? "-").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                LabeledContent("ポート") {
                    Text(String(link.port)).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                LabeledContent("ペアリングコード") {
                    Text(formatted(link.code))
                        .font(.system(size: 28, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))

            if let expiresAt = pairing.expiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(expiresAt.timeIntervalSince(context.date)))
                    Text("有効期限 残り \(remaining / 60):\(String(format: "%02d", remaining % 60))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let message = pairing.resultMessage {
                Text(message).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
            Text("このMacの鍵の指紋: \(controller.identity.fingerprint)")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func formatted(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}

private struct ApprovalView: View {
    @EnvironmentObject private var pairing: PairingManager
    let request: PairingApprovalRequest

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                .font(.system(size: 46))
                .foregroundStyle(Color.accentColor)
            Text("「\(request.deviceName)」を登録しますか？").font(.title3.weight(.semibold))
            VStack(spacing: 6) {
                Text("確認コード").font(.caption).foregroundStyle(.secondary)
                Text(request.verificationCode)
                    .font(.system(size: 40, weight: .bold, design: .monospaced))
                Text("iPhoneに表示されている確認コードと同じであることを確かめてから許可してください。")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Text("\(request.deviceModel) · \(request.remoteAddress ?? "不明なアドレス") · 指紋 \(DeviceIdentity.fingerprint(of: request.publicKey))")
                .font(.caption2).foregroundStyle(.tertiary)
            HStack(spacing: 12) {
                Button("拒否", role: .destructive) { pairing.reject() }
                    .keyboardShortcut(.cancelAction)
                Button("許可して登録") { pairing.approve() }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
    }
}

struct QRCodeImage: View {
    let text: String

    var body: some View {
        if let image = Self.render(text) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "qrcode").resizable().scaledToFit().foregroundStyle(.secondary)
        }
    }

    static func render(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
