#if DEBUG
import Foundation

/// 開発版だけの自動操作。画面を触らずに、ペアリング → 接続 → 入力の送信までを通しで確かめるために使う。
/// テスト用ホスト（-testPattern YES）と組み合わせると、届いた操作がテスト映像に描かれる。
///
///   -testAutoPair YES     ペアリング用リンクで開いた登録画面を、そのまま進める
///   -testAutoConnect YES  一覧の先頭の Mac にすぐ接続する
///   -testInputScript YES  接続したら、決まった順にマウス・スクロール・キーの操作を送り、最後にウインドウを閉じる
///   -testOpenSettings YES 起動したら設定ウインドウを開く
///   -testZoom 2.5         最初の映像が届いたら、画面の中央でその倍率に拡大する（ピンチの代わり）
enum MacTestHooks {
    static var autoPair: Bool { UserDefaults.standard.bool(forKey: "testAutoPair") }
    static var autoConnect: Bool { UserDefaults.standard.bool(forKey: "testAutoConnect") }
    static var inputScript: Bool { UserDefaults.standard.bool(forKey: "testInputScript") }
    static var openSettings: Bool { UserDefaults.standard.bool(forKey: "testOpenSettings") }
    static var zoomScale: CGFloat { CGFloat(UserDefaults.standard.double(forKey: "testZoom")) }
}
#endif
