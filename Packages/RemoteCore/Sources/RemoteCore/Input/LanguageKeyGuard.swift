import Foundation

/// 英数・かなキーが、1回の操作で2回押されたことになるのを防ぐための判定。
///
/// macOS の日本語入力は「かな」を続けて2回押すと直前の文字を変換し直す（英数は英字に戻す）ので、二重に送ると打った文字が変わってしまう。
/// 二重になるのは次の2つの場合。
///
/// 1. 手元と接続先の両方で、⌘ や ⌥ の単独押しを英数・かなに置き換えるアプリ（InputHub・⌘英かな など）が動いているとき。
///    手元で置き換えたかなに加えて、そのまま届いた ⌘ の押し離しを、接続先のアプリがもう一度かなに置き換える。
///    → 単独で押した修飾キーの「離す」を少しだけ待ち、すぐ後に英数・かなが届いたら、手元で置き換え済みとみなす。
/// 2. 英数・かなキーを少し長く押して、手元のキーの繰り返しが届いたとき。
///    → 押したままのあいだに届いた2回目以降は捨てる。
public struct LanguageKeyGuard: Sendable {
    /// 単独で押した修飾キーの「離す」を待つ時間。手元の置き換えは離した直後（1ミリ秒ほど）に出るので、通信の揺れの分だけ待てばよい
    public static let releaseDelay: TimeInterval = 0.06
    /// 押したままとみなす時間の上限（離したことが届かなかったときに、そのキーがずっと効かなくならないように。
    /// macOS で選べる、繰り返しが始まるまでの時間より長くする）
    static let holdTimeout: TimeInterval = 2.5

    private var loneModifier: UInt16?
    private var lastDown: [UInt16: TimeInterval] = [:]
    /// 送るのを待っている「離す」の修飾キー
    public private(set) var pendingRelease: UInt16?

    public init() {}

    public mutating func modifierPressed(_ code: UInt16) {
        loneModifier = code
    }

    /// 修飾キーが離されたとき。true なら「離す」をすぐには送らず、`releaseDelay` だけ待つ。
    public mutating func modifierReleased(_ code: UInt16, othersHeld: Bool) -> Bool {
        let isLone = loneModifier == code && !othersHeld
        loneModifier = nil
        if isLone { pendingRelease = code }
        return isLone
    }

    /// 修飾キーを押しているあいだに、ほかのキーやボタンを押したとき（単独押しではなくなる）
    public mutating func interrupted() {
        loneModifier = nil
    }

    /// 待っていた「離す」を取り出す（取り出した側が送る）
    public mutating func takePendingRelease() -> UInt16? {
        defer { pendingRelease = nil }
        return pendingRelease
    }

    /// キーが押されたとき。false なら、英数・かなを押したままのあいだの繰り返しなので送らない。
    public mutating func acceptsKeyDown(_ code: UInt16, at now: TimeInterval) -> Bool {
        guard MacKey.isLanguageKey(code) else { return true }
        defer { lastDown[code] = now }
        guard let last = lastDown[code] else { return true }
        return now - last > Self.holdTimeout
    }

    public mutating func keyReleased(_ code: UInt16) {
        lastDown[code] = nil
    }
}
