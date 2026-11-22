import Foundation
import LocalAuthentication
import RemoteCore
#if canImport(UIKit)
import UIKit
#endif

/// 登録済みの Mac。秘密情報は持たず、ペアリング時に確認した Mac の公開鍵を保持する。
struct SavedHost: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// 接続先候補（MagicDNS 名・Tailscale IP）。上から順に試す。
    var addresses: [String]
    var port: UInt16
    var hostPublicKey: Data
    var pairedAt = Date()
    var lastConnectedAt: Date?

    var primaryAddress: String { addresses.first ?? "-" }
    var fingerprint: String { DeviceIdentity.fingerprint(of: hostPublicKey) }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var hosts: [SavedHost] = []
    @Published var activeSession: RemoteSession?
    /// QR コード（URL）から開かれたペアリング情報
    @Published var pendingPairingLink: PairingLink?
    @Published var alertMessage: String?

    let identity: DeviceIdentity
    private let hostsKey = "savedHosts"

    init() {
        ClientPrefs.registerDefaults()
        do {
            identity = try DeviceIdentity.loadOrCreate(keychain: KeychainStore(service: "technology.ansung.DocodemoWork"), account: "client-identity")
        } catch {
            identity = DeviceIdentity.generate()
        }
        if let data = UserDefaults.standard.data(forKey: hostsKey),
           let decoded = try? JSONDecoder().decode([SavedHost].self, from: data) {
            hosts = decoded
        }
    }

    var deviceModel: String {
        #if os(macOS)
        // Mac の uname は "arm64" を返すので、機種（例: "Mac15,12"）を別に読む
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let name = String(cString: model)
        return name.isEmpty ? "Mac" : name
        #else
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? UIDevice.current.model : machine
        #endif
    }

    // MARK: - 登録先

    func save(_ host: SavedHost) {
        if let index = hosts.firstIndex(where: { $0.id == host.id || $0.hostPublicKey == host.hostPublicKey }) {
            var merged = host
            merged.id = hosts[index].id
            hosts[index] = merged
        } else {
            hosts.append(host)
        }
        persist()
    }

    func delete(_ host: SavedHost) {
        hosts.removeAll { $0.id == host.id }
        persist()
    }

    func markConnected(_ hostID: UUID) {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }) else { return }
        hosts[index].lastConnectedAt = Date()
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(data, forKey: hostsKey)
        }
    }

    // MARK: - 接続

    func connect(to host: SavedHost) {
        Task { [weak self] in
            if ClientPrefs.requireBiometrics {
                guard await Biometrics.authenticate(reason: "「\(host.name)」に接続します") else { return }
            }
            guard let self else { return }
            let session = RemoteSession(host: host, identity: identity, deviceName: ClientPrefs.deviceName, deviceModel: deviceModel)
            session.onConnected = { [weak self] in self?.markConnected(host.id) }
            activeSession = session
            session.connect()
        }
    }

    func endSession() {
        activeSession?.disconnect()
        activeSession = nil
    }

    func handle(url: URL) {
        guard let link = PairingLink(url: url) else {
            alertMessage = "このQRコードはどこでもワークのペアリング用ではありません。"
            return
        }
        if activeSession != nil { endSession() }
        pendingPairingLink = link
    }
}

enum Biometrics {
    /// この端末での本人確認の呼び名（「Face ID」「Touch ID」。どちらも使えなければ「パスコード」）
    static var methodName: String {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return "パスコード" }
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "パスコード"
        }
    }

    /// Face ID / Touch ID（使えなければ端末のパスコード）で本人確認する
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // パスコード未設定の端末では確認できないので通す（端末自体が保護されていない）
            return true
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }
}
