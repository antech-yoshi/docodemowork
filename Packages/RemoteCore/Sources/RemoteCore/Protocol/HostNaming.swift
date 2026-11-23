import Foundation

/// 一覧に出す Mac の名前。「Mac mini」「MacBook Air」のような製品名だけにする
/// （コンピュータ名は「○○のノートブックコンピュータ」のように長くなりやすく、Mac を買い替えても古い名前が残るため）。
public enum HostNaming {
    /// 名前として送る長さの上限（ハンドシェイクで送れる長さに合わせる）
    public static let maxLength = 64

    /// Mac 側アプリが名乗る名前を決める。分かる順に、製品名 → 機種 ID から決めた製品名 → コンピュータ名 →「Mac」。
    /// - marketingName: macOS が持っている製品名（例: "Mac mini (M6)"、"MacBook Air (13-inch, M2, 2022)"）
    /// - modelIdentifier: 機種の ID（例: "Macmini9,1"、"Mac18,5"）
    /// - computerName: システム設定の「共有」にあるコンピュータ名
    public static func productName(marketingName: String?, modelIdentifier: String?, computerName: String?) -> String {
        if let name = marketingName.flatMap(simplified) { return name }
        if let name = modelIdentifier.flatMap(productName(forModelIdentifier:)) { return name }
        let fallback = (computerName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? "Mac" : String(fallback.prefix(maxLength))
    }

    /// 製品名から、かっこ書き（チップ・画面の大きさ・発売年）を除く。「Mac mini (M6)」→「Mac mini」
    public static func simplified(_ marketingName: String) -> String? {
        let head = marketingName.prefix { $0 != "(" && $0 != "（" }
        let name = head.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// 機種の ID から製品名を決める。Apple シリコン以降の「Mac18,5」のような ID は製品を表さないので nil。
    public static func productName(forModelIdentifier identifier: String) -> String? {
        // 前から順に当てるので、長い方（MacBookAir）を短い方（MacBook）より先に置く
        let table: [(prefix: String, name: String)] = [
            ("MacBookAir", "MacBook Air"),
            ("MacBookPro", "MacBook Pro"),
            ("MacBook", "MacBook"),
            ("Macmini", "Mac mini"),
            ("iMacPro", "iMac Pro"),
            ("iMac", "iMac"),
            ("MacPro", "Mac Pro"),
        ]
        return table.first { identifier.hasPrefix($0.prefix) }?.name
    }
}

/// 登録してある接続先の並び。上から順に試す。
public enum ConnectAddresses {
    /// unresolved（名前が引けなかった接続先）を、一覧の後ろへ回した並びを返す。ほかの接続先の順は変えない。
    ///
    /// 古くなった MagicDNS 名（Mac の名前を変える前のものなど）が先頭に残っていると、接続のたびにその名前の時間切れを待つことになる。
    /// 一方で、名前以外の理由（Mac 側アプリの起動し直し中に断られた、回線が切り替わる途中で届かなかった、など）で
    /// 先の接続先が使えなかっただけのときは、その接続先はまだ正しいので、並びを変えない。
    public static func demoting(_ unresolved: [String], in addresses: [String]) -> [String] {
        guard !unresolved.isEmpty else { return addresses }
        let kept = addresses.filter { !unresolved.contains($0) }
        // すべて引けなかったことになる場合は、何かの間違いなので並びを変えない
        guard !kept.isEmpty else { return addresses }
        return kept + addresses.filter { unresolved.contains($0) }
    }
}
