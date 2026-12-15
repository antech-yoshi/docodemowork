import Foundation
import RemoteCore

/// 新しい版を GitHub へ探しに行くときのトークン（非公開のリポジトリのときだけ要る。公開ならトークンなしで読む）。
/// 設定で入れたもの（キーチェーンに保存）を先に使い、無ければこの Mac の gh（GitHub CLI）のログインを使う。
enum UpdateToken {
    enum Source: Equatable {
        case saved
        case githubCLI
    }

    private static let store = KeychainStore(service: "technology.ansung.DocodemoWorkMac.update")
    private static let account = "github-token"
    private static let githubCLICandidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]

    /// 設定で入れたトークン
    static var saved: String? {
        guard let data = try? store.load(account), let token = String(data: data, encoding: .utf8), !token.isEmpty else { return nil }
        return token
    }

    static func save(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try store.delete(account)
        } else {
            try store.save(Data(trimmed.utf8), for: account)
        }
    }

    static func delete() throws {
        try store.delete(account)
    }

    /// この Mac の gh（GitHub CLI）の場所（入っていなければ nil）
    static var githubCLIPath: String? {
        githubCLICandidates.first(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// 使うトークン（どれも無ければ nil）
    static func resolve() async -> (token: String, source: Source)? {
        #if DEBUG
        if let token = MacTestHooks.updateToken { return token.isEmpty ? nil : (token, .saved) }
        #endif
        if let saved { return (saved, .saved) }
        if let token = await fromGitHubCLI() { return (token, .githubCLI) }
        return nil
    }

    /// `gh auth token` が返すトークン（gh が無い・ログインしていなければ nil）
    static func fromGitHubCLI() async -> String? {
        guard let path = githubCLIPath else { return nil }
        return await Task.detached(priority: .utility) { () -> String? in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["auth", "token", "--hostname", "github.com"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return nil
            }
            // 返事が無いまま止まらないように、10 秒で打ち切る
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                if process.isRunning { process.terminate() }
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty || token.contains(where: \.isWhitespace) ? nil : token
        }.value
    }
}
