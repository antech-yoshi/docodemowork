import AppKit
import RemoteCore
import SwiftUI

struct MenuContentView: View {
    @EnvironmentObject private var controller: HostController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            if let session = controller.activeSession {
                SessionCard(session: session) { controller.disconnectActiveSession() }
            }
            ConnectionInfoSection()
            ChecklistSection()
            Divider()
            HStack {
                Button {
                    WindowPresenter.shared.showPairing()
                } label: {
                    Label("iPhoneを追加…", systemImage: "plus.circle")
                }
                Spacer()
                Button("設定…") { WindowPresenter.shared.showSettings() }
                Button("終了") { NSApp.terminate(nil) }
            }
            .controlSize(.regular)
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { controller.refreshStatus() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: controller.activeSession == nil ? "macmini" : "macmini.fill")
                .font(.title2)
                .foregroundStyle(controller.listeningEnabled ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("DocodemoWork Host").font(.headline)
                Text(statusLine).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("受付", isOn: $controller.listeningEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .help("iPhoneからの接続を受け付ける")
        }
    }

    private var statusLine: String {
        if !controller.listeningEnabled { return "受付を停止しています" }
        if controller.activeSession != nil { return "iPhoneから操作中" }
        if controller.listening.isEmpty { return "待ち受けできていません" }
        return "iPhoneからの接続を待っています"
    }
}

private struct SessionCard: View {
    let session: HostController.SessionSummary
    let onDisconnect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone.gen3")
                .font(.title2)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.deviceName).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("切断", role: .destructive, action: onDisconnect)
        }
        .padding(10)
        .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private var detail: String {
        var parts = [session.remoteAddress ?? "不明なアドレス"]
        if let rtt = session.rttMilliseconds { parts.append("遅延 \(rtt)ms") }
        parts.append(session.connectedAt.formatted(date: .omitted, time: .shortened) + "から")
        return parts.joined(separator: " · ")
    }
}

private struct ConnectionInfoSection: View {
    @EnvironmentObject private var controller: HostController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("接続先（iPhoneで入力する値）").font(.caption).foregroundStyle(.secondary)
            if controller.tailscale.isConnected {
                if let name = controller.tailscale.dnsName {
                    CopyRow(label: "MagicDNS", value: name)
                }
                ForEach(controller.tailscale.addresses.filter { !$0.isIPv6 }, id: \.self) { address in
                    CopyRow(label: "Tailscale IP", value: address.address)
                }
                CopyRow(label: "ポート", value: String(HostSettings.port))
                if controller.tailscaleShieldsUp {
                    ShieldsUpWarning()
                }
            } else {
                Label("Tailscaleが接続されていません。Tailscaleアプリでログイン・接続してください。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            ForEach(controller.listenerErrors, id: \.self) { error in
                Label(error, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
            }
        }
    }
}

private struct CopyRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 78, alignment: .leading)
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("コピー")
        }
    }
}

private struct ChecklistSection: View {
    @EnvironmentObject private var controller: HostController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PermissionRow(
                title: "画面収録",
                detail: "Macの画面をiPhoneに映すため",
                granted: controller.screenRecordingGranted,
                request: {
                    Permissions.requestScreenRecording()
                    Permissions.openScreenRecordingSettings()
                }
            )
            PermissionRow(
                title: "アクセシビリティ",
                detail: "iPhoneからマウス・キーボードを操作するため",
                granted: controller.accessibilityGranted,
                request: {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }
            )
            if controller.isInProtectedFolder {
                Label("このアプリを「アプリケーション」フォルダへ移動してから起動してください（今の場所では映像の開始が止まることがあります）。", systemImage: "folder.badge.questionmark")
                    .font(.caption).foregroundStyle(.orange)
            }
            if controller.screenLocked {
                Label("Macはロック中です（iPhoneから解除を試せます）", systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if case let .failed(message, _, _) = controller.streamerStatus, controller.activeSession != nil {
                Label(message, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let request: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("許可する…", action: request).controlSize(.small)
            }
        }
    }
}

/// Tailscale の Shields Up がオンだと、iPhone からの接続がすべて拒否される
struct ShieldsUpWarning: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Tailscaleで受信接続が拒否されています（Shields Up）。このままではiPhoneから接続できません。", systemImage: "shield.slash.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
            Text("Tailscaleのメニュー > Settings で「Allow Incoming Connections」をオンにするか、ターミナルで次を実行してください。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("tailscale set --shields-up=false")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
        }
        .padding(8)
        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
