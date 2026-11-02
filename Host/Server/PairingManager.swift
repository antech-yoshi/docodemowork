import Foundation
import RemoteCore

/// 「iPhoneを追加」画面の状態。画面を開いている間だけペアリングを受け付ける。
@MainActor
final class PairingManager: ObservableObject {
    @Published private(set) var isOpen = false
    @Published private(set) var code = ""
    @Published private(set) var expiresAt: Date?
    @Published private(set) var pendingRequest: PairingApprovalRequest?
    @Published private(set) var resultMessage: String?
    @Published private(set) var lastPairedName: String?

    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var expiryTask: Task<Void, Never>?
    private var failedAttempts = 0

    /// 通信キューから同期的に読むための写し
    private let codeLock = NSLock()
    nonisolated(unsafe) private var openCode: String?

    static let lifetime: TimeInterval = 300
    static let maxFailures = 5

    func open() {
        let newCode = HostSettings.fixedPairingCode ?? String(format: "%06d", Int.random(in: 0..<1_000_000))
        code = newCode
        isOpen = true
        failedAttempts = 0
        resultMessage = nil
        lastPairedName = nil
        expiresAt = Date().addingTimeInterval(Self.lifetime)
        setOpenCode(newCode)
        expiryTask?.cancel()
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.lifetime))
            guard !Task.isCancelled else { return }
            self?.close(message: "ペアリングコードの有効期限が切れました。")
        }
    }

    func close(message: String? = nil) {
        isOpen = false
        expiresAt = nil
        setOpenCode(nil)
        expiryTask?.cancel()
        expiryTask = nil
        if let message { resultMessage = message }
        resolve(false)
    }

    func approve() { resolve(true) }
    func reject() { resolve(false) }

    nonisolated func currentCode() -> String? {
        codeLock.lock()
        defer { codeLock.unlock() }
        return openCode
    }

    nonisolated private func setOpenCode(_ value: String?) {
        codeLock.lock()
        openCode = value
        codeLock.unlock()
    }

    func recordFailure() {
        failedAttempts += 1
        if failedAttempts >= Self.maxFailures {
            close(message: "ペアリングコードの誤りが続いたため受付を停止しました。もう一度「iPhoneを追加」を開いてください。")
        } else {
            resultMessage = "ペアリングコードが違う端末からの接続がありました（\(failedAttempts)回目）。"
        }
    }

    /// Mac 上で承認を求める。受付中でなければ即座に拒否。
    func requestApproval(_ request: PairingApprovalRequest) async -> Bool {
        guard isOpen else { return false }
        if HostSettings.autoApprovePairing { return true }
        resolve(false)
        pendingRequest = request
        return await withCheckedContinuation { continuation in
            approvalContinuation = continuation
        }
    }

    func didPair(name: String) {
        lastPairedName = name
        resultMessage = "「\(name)」を登録しました。"
        if HostSettings.keepPairingOpen { return }
        isOpen = false
        expiresAt = nil
        setOpenCode(nil)
        expiryTask?.cancel()
    }

    private func resolve(_ approved: Bool) {
        pendingRequest = nil
        if let continuation = approvalContinuation {
            approvalContinuation = nil
            continuation.resume(returning: approved)
        }
    }
}
