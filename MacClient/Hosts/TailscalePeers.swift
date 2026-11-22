import Foundation

/// この Mac の Tailscale に見えている Mac の一覧（`tailscale status --json` を読む）。
/// 接続先のアドレスを手で打たずに選べるようにするためだけに使う。
enum TailscalePeers {
    struct Peer: Identifiable, Hashable {
        var id: String { addresses.first ?? name }
        var name: String
        /// MagicDNS 名を先頭に、Tailscale の IPv4 を続ける（ペアリング用のリンクと同じ順）
        var addresses: [String]
        var online: Bool
    }

    private static let commandCandidates = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/usr/local/bin/tailscale",
        "/opt/homebrew/bin/tailscale",
    ]

    static func load() async -> [Peer] {
        await Task.detached(priority: .userInitiated) { () -> [Peer] in
            guard let command = commandCandidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return [] }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command)
            process.arguments = ["status", "--json"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return []
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return parse(data)
        }.value
    }

    static func parse(_ data: Data) -> [Peer] {
        struct Status: Decodable {
            var Peer: [String: Node]?
        }
        struct Node: Decodable {
            var HostName: String?
            var DNSName: String?
            var OS: String?
            var TailscaleIPs: [String]?
            var Online: Bool?
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else { return [] }
        return (status.Peer ?? [:]).values
            .filter { $0.OS == "macOS" }
            .compactMap { node -> Peer? in
                var addresses: [String] = []
                if let dns = node.DNSName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !dns.isEmpty {
                    addresses.append(dns)
                }
                addresses += (node.TailscaleIPs ?? []).filter { !$0.contains(":") }
                guard !addresses.isEmpty else { return nil }
                let name = node.HostName.flatMap { $0.isEmpty || $0 == "localhost" ? nil : $0 } ?? addresses[0]
                return Peer(name: name, addresses: addresses, online: node.Online ?? false)
            }
            .sorted { ($0.online ? 0 : 1, $0.name) < ($1.online ? 0 : 1, $1.name) }
    }
}
