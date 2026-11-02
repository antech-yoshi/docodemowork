import Foundation
import RemoteCore

/// 登録済み iPhone。公開鍵だけを保存する（秘密鍵は iPhone のキーチェーンから出ない）。
struct PairedDevice: Codable, Identifiable, Equatable {
    var publicKey: Data
    var name: String
    var model: String
    var pairedAt: Date
    var lastSeenAt: Date?

    var id: String { publicKey.base64EncodedString() }
    var fingerprint: String { DeviceIdentity.fingerprint(of: publicKey) }

    func isExpired(expiryDays: Int, now: Date = Date()) -> Bool {
        guard expiryDays > 0 else { return false }
        let reference = lastSeenAt ?? pairedAt
        return now.timeIntervalSince(reference) > Double(expiryDays) * 86_400
    }
}

final class PairedDeviceStore: @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [PairedDevice] = []
    private let fileURL: URL

    /// 変更の通知（メインスレッドで呼ばれる）
    var onChange: (([PairedDevice]) -> Void)?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(HostSettings.isolatedData ? "DocodemoWorkHost-Test" : "DocodemoWorkHost", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        fileURL = support.appendingPathComponent("paired-devices.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([PairedDevice].self, from: data) {
            devices = decoded
        }
    }

    var all: [PairedDevice] {
        lock.lock()
        defer { lock.unlock() }
        return devices
    }

    func device(for publicKey: Data) -> PairedDevice? {
        lock.lock()
        defer { lock.unlock() }
        return devices.first { $0.publicKey == publicKey }
    }

    func lookup(_ publicKey: Data) -> PairedDeviceLookup {
        guard let device = device(for: publicKey) else { return .notPaired }
        return device.isExpired(expiryDays: HostSettings.expiryDays) ? .expired : .paired
    }

    func add(publicKey: Data, name: String, model: String) {
        mutate { devices in
            devices.removeAll { $0.publicKey == publicKey }
            devices.append(PairedDevice(publicKey: publicKey, name: name, model: model, pairedAt: Date(), lastSeenAt: Date()))
        }
    }

    func remove(publicKey: Data) {
        mutate { $0.removeAll { $0.publicKey == publicKey } }
    }

    func touch(publicKey: Data, name: String) {
        mutate { devices in
            guard let index = devices.firstIndex(where: { $0.publicKey == publicKey }) else { return }
            devices[index].lastSeenAt = Date()
            if !name.isEmpty { devices[index].name = name }
        }
    }

    private func mutate(_ change: (inout [PairedDevice]) -> Void) {
        lock.lock()
        change(&devices)
        let snapshot = devices
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: fileURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
        DispatchQueue.main.async { self.onChange?(snapshot) }
    }
}

/// 認証失敗が続く送信元を一時的に締め出す（10 分間に 5 回失敗で 10 分間）
final class AuthRateLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [String: [Date]] = [:]
    private var blockedUntil: [String: Date] = [:]
    private let window: TimeInterval = 600
    private let limit = 5
    private let blockDuration: TimeInterval = 600

    func isAllowed(_ address: String?) -> Bool {
        let key = address ?? "?"
        lock.lock()
        defer { lock.unlock() }
        if let until = blockedUntil[key] {
            if until > Date() { return false }
            blockedUntil.removeValue(forKey: key)
        }
        return true
    }

    /// 失敗を記録し、締め出しが始まったら true を返す
    @discardableResult
    func recordFailure(_ address: String?) -> Bool {
        let key = address ?? "?"
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        var list = (failures[key] ?? []).filter { now.timeIntervalSince($0) < window }
        list.append(now)
        failures[key] = list
        if list.count >= limit {
            blockedUntil[key] = now.addingTimeInterval(blockDuration)
            failures[key] = []
            return true
        }
        return false
    }

    func reset(_ address: String?) {
        let key = address ?? "?"
        lock.lock()
        failures.removeValue(forKey: key)
        lock.unlock()
    }
}

/// 端末側から送られるロック解除の試行回数を制限する（5 分間に 3 回まで）
final class UnlockLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [Date] = []

    func tryAcquire() -> Bool {
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        attempts = attempts.filter { now.timeIntervalSince($0) < 300 }
        guard attempts.count < 3 else { return false }
        attempts.append(now)
        return true
    }
}
