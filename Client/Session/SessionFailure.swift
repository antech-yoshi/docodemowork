import Foundation
import Network
import RemoteCore

/// 利用者に見せる接続失敗の理由と対処
struct SessionFailure: Error, Equatable {
    enum Kind: Equatable {
        case tailscaleOff
        case unreachable
        case refused
        case nameResolution
        case timeout
        case notPaired
        case expired
        case rejected
        case hostKeyMismatch
        case versionMismatch
        case rateLimited
        case revoked
        case closedByHost
        case network
    }

    var kind: Kind
    var title: String
    var message: String

    /// 自動で再試行してよいか（認証の問題などは再試行しても直らない）
    var isRetryable: Bool {
        switch kind {
        case .tailscaleOff, .unreachable, .refused, .nameResolution, .timeout, .network: true
        default: false
        }
    }

    static func from(_ error: Error, tailscaleUp: Bool) -> SessionFailure {
        if let failure = error as? SessionFailure { return failure }
        if let handshake = error as? HandshakeError { return from(handshake) }
        if let connection = error as? FramedConnectionError {
            switch connection {
            case let .timedOut(nwError):
                if let nwError { return from(nwError, tailscaleUp: tailscaleUp) }
                return tailscaleUp ? .unreachable : .tailscaleOff
            case let .failed(nwError):
                return from(nwError, tailscaleUp: tailscaleUp)
            case .closed, .frameTooLarge:
                return .network
            }
        }
        if let nwError = error as? NWError { return from(nwError, tailscaleUp: tailscaleUp) }
        return .network
    }

    private static func from(_ error: NWError, tailscaleUp: Bool) -> SessionFailure {
        switch error {
        case .dns:
            return tailscaleUp ? .nameResolution : .tailscaleOff
        case let .posix(code):
            switch code {
            case .ECONNREFUSED: return .refused
            case .ETIMEDOUT, .EHOSTUNREACH, .EHOSTDOWN, .ENETUNREACH, .ENETDOWN, .ENOTCONN:
                return tailscaleUp ? .unreachable : .tailscaleOff
            default:
                return tailscaleUp ? .network : .tailscaleOff
            }
        default:
            return tailscaleUp ? .network : .tailscaleOff
        }
    }

    private static func from(_ error: HandshakeError) -> SessionFailure {
        switch error {
        case .timeout: return .timeout
        case .malformed: return .network
        case .versionMismatch: return .versionMismatch
        case .badServerSignature, .hostKeyMismatch: return .hostKeyMismatch
        case .badClientSignature: return .rejected(HandshakeStatus.badSignature.defaultMessage)
        case let .rejected(status, message):
            switch status {
            case .notPaired: return .notPaired
            case .expired: return .expired
            case .rateLimited: return .rateLimited
            case .versionMismatch: return .versionMismatch
            default: return .rejected(message)
            }
        }
    }

    static let tailscaleOff = SessionFailure(
        kind: .tailscaleOff,
        title: "Tailscaleがつながっていません",
        message: "\(ThisDevice.name)のTailscaleアプリを開いて接続（VPNをオン）してから、もう一度お試しください。"
    )
    static let unreachable = SessionFailure(
        kind: .unreachable,
        title: "Macに届きません",
        message: "Macの電源が入っているか、スリープしていないか、MacでTailscaleが接続中かを確認してください。MacのTailscaleで受信接続が拒否（Shields Up）されている場合も届きません。"
    )
    static let refused = SessionFailure(
        kind: .refused,
        title: "Macに接続を断られました",
        message: "Macで「DocodemoWork Host」が起動して受付中か、ポート番号が合っているかを確認してください。"
    )
    static let nameResolution = SessionFailure(
        kind: .nameResolution,
        title: "Macの名前が見つかりません",
        message: "MagicDNS名の綴りを確認するか、接続先をTailscale IP（100.で始まるアドレス）に変えてください。"
    )
    static let timeout = SessionFailure(
        kind: .timeout,
        title: "Macから応答がありません",
        message: "回線が不安定な可能性があります。少し待ってからもう一度お試しください。"
    )
    static let notPaired = SessionFailure(
        kind: .notPaired,
        title: "この\(ThisDevice.name)はMacに登録されていません",
        message: "Mac側で登録が解除された可能性があります。Macのメニューから「iPhoneを追加」を開き、もう一度ペアリングしてください。"
    )
    static let expired = SessionFailure(
        kind: .expired,
        title: "登録の有効期限が切れています",
        message: "長期間使われていなかったため無効になりました。Macでもう一度ペアリングしてください。"
    )
    static let hostKeyMismatch = SessionFailure(
        kind: .hostKeyMismatch,
        title: "接続先のMacが登録時と違います",
        message: "Mac側のアプリを入れ直した場合は、このMacを一覧から削除して登録し直してください。心当たりがない場合は接続しないでください。"
    )
    static let versionMismatch = SessionFailure(
        kind: .versionMismatch,
        title: "アプリのバージョンが合いません",
        message: "\(ThisDevice.name)とMacのアプリを同じバージョンに更新してください。"
    )
    static let rateLimited = SessionFailure(
        kind: .rateLimited,
        title: "しばらく接続できません",
        message: "認証の失敗が続いたため、Macが一時的に接続を止めています。10分ほど待ってからお試しください。"
    )
    static let network = SessionFailure(
        kind: .network,
        title: "通信エラー",
        message: "接続が切れました。回線の状態を確認してください。"
    )

    static func rejected(_ message: String) -> SessionFailure {
        SessionFailure(kind: .rejected, title: "接続が拒否されました", message: message)
    }

    static func byHost(_ reason: ByeReason) -> SessionFailure {
        switch reason {
        case .revoked:
            SessionFailure(kind: .revoked, title: "登録が解除されました", message: reason.message + "使い続けるにはもう一度ペアリングしてください。")
        default:
            SessionFailure(kind: .closedByHost, title: "接続が終了しました", message: reason.message)
        }
    }
}
