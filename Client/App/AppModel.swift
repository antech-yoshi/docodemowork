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
    /// 接続先候補（MagicDNS 名・Tailscale IP）。上から順に試す。名前が引けなくなった接続先は後ろへ回す。
    var addresses: [String]
    var port: UInt16
    var hostPublicKey: Data
    var pairedAt = Date()
    var lastConnectedAt: Date?
    /// 自分で付けた名前か。true でなければ、接続するたびに Mac が名乗る名前（「Mac mini」などの製品名）に合わせる。
    var hasCustomName: Bool?
    /// Mac が最後に名乗った名前（自分で名前を付けていても覚えておき、アイコンの出し分けに使う）
    var reportedName: String?

    var primaryAddress: String { addresses.first ?? "-" }
    var fingerprint: String { DeviceIdentity.fingerprint(of: hostPublicKey) }

    /// 一覧に出すアイコン（SF Symbols）。Mac が名乗った製品名で出し分ける。
    var symbolName: String {
        let product = reportedName ?? name
        if product.contains("MacBook") { return "laptopcomputer" }
        if product.contains("Mac mini") { return "macmini.fill" }
        if product.contains("Mac Studio") { return "macstudio.fill" }
        if product.contains("Mac Pro") { return "macpro.gen3.fill" }
        if product.contains("iMac") { return "desktopcomputer" }
        return Self.defaultSymbolName
    }

    #if os(macOS)
    private static let defaultSymbolName = "desktopcomputer"
    #else
    private static let defaultSymbolName = "macmini.fill"
    #endif

    /// 接続できたときに、Mac が名乗った名前と、名前が引けなかった接続先を反映する。
    /// 名前は、自分で付けていなければ Mac が名乗った名前にする（Mac を買い替えても古い名前が残らないように）。
    /// 名前が引けなかった接続先（古くなった MagicDNS 名など）は後ろへ回し、次から先に試さないようにする。
    mutating func noteConnection(reportedName reported: String, unresolvedAddresses: [String]) {
        let reported = reported.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reported.isEmpty {
            reportedName = reported
            if hasCustomName != true { name = reported }
        }
        addresses = ConnectAddresses.demoting(unresolvedAddresses, in: addresses)
    }

    /// 編集画面で名前を変えたとき。空にすると「接続するたびに Mac の名前に合わせる」に戻す。
    mutating func setEditedName(_ edited: String) {
        let edited = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        if edited.isEmpty {
            hasCustomName = nil
            if let reportedName { name = reportedName }
        } else if edited != name {
            name = edited
            hasCustomName = true
        }
    }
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

    /// 接続のたびに、Mac が名乗った名前と、名前が引けなかった接続先を登録内容に反映する
    func noteConnection(_ hostID: UUID, reportedName: String, unresolvedAddresses: [String]) {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }) else { return }
        var host = hosts[index]
        host.noteConnection(reportedName: reportedName, unresolvedAddresses: unresolvedAddresses)
        guard host != hosts[index] else { return }
        hosts[index] = host
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(data, forKey: hostsKey)
        }
    }

    // MARK: - 接続

    /// 登録済みの Mac への接続を用意する（接続できたら、最終接続の時刻・Mac の名前・接続先の並びを登録内容に書き戻す）
    func makeSession(for host: SavedHost) -> RemoteSession {
        let session = RemoteSession(host: host, identity: identity, deviceName: ClientPrefs.deviceName, deviceModel: deviceModel)
        let hostID = host.id
        session.onConnected = { [weak self] in self?.markConnected(hostID) }
        session.onHandshake = { [weak self] reportedName, unresolvedAddresses in
            self?.noteConnection(hostID, reportedName: reportedName, unresolvedAddresses: unresolvedAddresses)
        }
        return session
    }

    func connect(to host: SavedHost) {
        Task { [weak self] in
            if ClientPrefs.requireBiometrics {
                guard await Biometrics.authenticate(reason: "「\(host.name)」に接続します") else { return }
            }
            guard let self else { return }
            let session = makeSession(for: host)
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
