import Foundation
import RemoteCore

/// 新しい Mac の登録（ペアリング）。Mac に表示されたコードで本人の操作であることを確かめ、
/// 確認コードを両方の画面で見比べたうえで Mac 側で承認してもらう。
@MainActor
final class PairingFlow: ObservableObject {
    enum Step: Equatable {
        case idle
        case connecting(String)
        case awaitingApproval(code: String)
        case succeeded(SavedHost)
        case failed(String)
    }

    @Published private(set) var step: Step = .idle
    @Published private(set) var verificationCode: String?

    private var task: Task<Void, Never>?
    private let queue = DispatchQueue(label: "client.pairing")

    var isWorking: Bool {
        switch step {
        case .connecting, .awaitingApproval: true
        default: false
        }
    }

    /// - name: 入力欄の名前。空、または suggestedName（QR コードなどから自動で入った名前）のままなら、
    ///   自分で付けた名前とはみなさず、接続するたびに Mac が名乗る名前（製品名）に合わせる。
    func start(name: String, suggestedName: String? = nil, addresses: [String], port: UInt16, code: String, hostKeyDigest: Data?, model: AppModel) {
        task?.cancel()
        verificationCode = nil
        let addresses = addresses.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !addresses.isEmpty else {
            step = .failed("接続先（Tailscale IP または MagicDNS名）を入力してください。")
            return
        }
        guard code.filter(\.isNumber).count == 6 else {
            step = .failed("Macに表示されている6桁のペアリングコードを入力してください。")
            return
        }
        let identity = model.identity
        let deviceName = ClientPrefs.deviceName
        let deviceModel = model.deviceModel
        task = Task { [weak self] in
            guard let self else { return }
            var lastError: Error?
            var unresolved: [String] = []
            for address in addresses {
                step = .connecting(address)
                let framed = FramedConnection(host: address, port: port, queue: queue)
                framed.start()
                do {
                    try await framed.waitUntilReady(timeout: 8)
                    let outcome = try await ClientHandshake.run(
                        connection: framed,
                        identity: identity,
                        deviceName: deviceName,
                        deviceModel: deviceModel,
                        mode: .pairing(
                            code: code,
                            expectedHostKeyDigest: hostKeyDigest,
                            onVerificationCode: { [weak self] value in
                                Task { @MainActor in self?.verificationCode = value }
                            },
                            onAwaitingApproval: { [weak self] in
                                Task { @MainActor in
                                    guard let flow = self else { return }
                                    flow.step = .awaitingApproval(code: flow.verificationCode ?? "")
                                }
                            }
                        )
                    )
                    // 登録の確認だけなので、ここでいったん閉じる（一覧から接続する）
                    SecureTransport(connection: framed, channel: outcome.channel).close(reason: .userDisconnect)
                    let reported = outcome.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isCustom = !name.isEmpty && name != suggestedName && name != reported
                    var host = SavedHost(
                        name: isCustom || reported.isEmpty ? (name.isEmpty ? "Mac" : name) : reported,
                        addresses: addresses,
                        port: port,
                        hostPublicKey: outcome.hostPublicKey,
                        hasCustomName: isCustom ? true : nil,
                        reportedName: reported.isEmpty ? nil : reported
                    )
                    // 名前が引けなかった接続先は、最初から後ろへ回しておく
                    host.addresses = ConnectAddresses.demoting(unresolved, in: host.addresses)
                    model.save(host)
                    step = .succeeded(host)
                    return
                } catch {
                    framed.cancel()
                    if Task.isCancelled { return }
                    lastError = error
                    if error is HandshakeError { break }
                    if (error as? FramedConnectionError)?.isNameResolutionFailure == true { unresolved.append(address) }
                }
            }
            let failure = SessionFailure.from(lastError ?? SessionFailure.unreachable, tailscaleUp: TailscaleAddress.primaryLocalAddress() != nil)
            step = .failed(failure.title + "\n" + failure.message)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        step = .idle
    }
}
