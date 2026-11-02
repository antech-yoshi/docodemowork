import Foundation
import Network
import RemoteCore

/// 待ち受け。原則として Tailscale のアドレスだけにバインドし、LAN やインターネットへは公開しない。
final class HostServer: @unchecked Sendable {
    struct Endpoint: Hashable {
        /// nil なら全インターフェース（「LANでも待ち受ける」を有効にしたとき）
        var address: String?
        var port: UInt16
    }

    private let queue = DispatchQueue(label: "host.server")
    private var listeners: [Endpoint: NWListener] = [:]
    private var failures: [Endpoint: String] = [:]

    /// 新しい接続（queue 上で呼ばれる）
    var onConnection: ((NWConnection) -> Void)?
    /// 待ち受け状態の変化（メインスレッドで呼ばれる）
    var onStateChange: ((_ listening: [Endpoint], _ errors: [String]) -> Void)?

    func update(_ endpoints: Set<Endpoint>) {
        queue.async { [self] in
            for (endpoint, listener) in listeners where !endpoints.contains(endpoint) {
                listener.cancel()
                listeners.removeValue(forKey: endpoint)
                failures.removeValue(forKey: endpoint)
            }
            for endpoint in endpoints where listeners[endpoint] == nil {
                start(endpoint)
            }
            publish()
        }
    }

    func stopAll() {
        update([])
    }

    private func start(_ endpoint: Endpoint) {
        let params = FramedConnection.tcpParameters()
        params.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else { return }
        let listener: NWListener
        do {
            if let address = endpoint.address {
                params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: port)
                listener = try NWListener(using: params)
            } else {
                listener = try NWListener(using: params, on: port)
            }
        } catch {
            failures[endpoint] = "\(endpoint.address ?? "*"):\(endpoint.port) で待ち受けできません（\(error.localizedDescription)）"
            return
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.onConnection?(connection)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self else { return }
            switch state {
            case let .failed(error):
                failures[endpoint] = "\(endpoint.address ?? "*"):\(endpoint.port) で待ち受けできません（\(error.localizedDescription)）"
                listener?.cancel()
                if listeners[endpoint] === listener { listeners.removeValue(forKey: endpoint) }
                // アドレスが一時的に使えないことがあるので少し後に再挑戦する
                queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, listeners[endpoint] == nil, failures[endpoint] != nil else { return }
                    start(endpoint)
                    publish()
                }
                publish()
            case .ready:
                failures.removeValue(forKey: endpoint)
                publish()
            default:
                break
            }
        }
        listeners[endpoint] = listener
        listener.start(queue: queue)
    }

    private func publish() {
        let listening = listeners.compactMap { endpoint, listener in
            listener.state == .ready ? endpoint : nil
        }
        let errors = Array(failures.values)
        DispatchQueue.main.async { self.onStateChange?(listening, errors) }
    }
}
