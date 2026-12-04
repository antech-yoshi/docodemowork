#if DEBUG
import Foundation
import os

/// 開発版だけの自動操作。画面を触らずに、ペアリング → 接続 → 入力の送信までを通しで確かめるために使う。
/// テスト用ホスト（-testPattern YES）と組み合わせると、届いた操作がテスト映像に描かれる。
///
///   -testAutoPair YES      ペアリング用リンクで開いた登録画面を、そのまま進める
///   -testAutoConnect YES   一覧の先頭の Mac にすぐ接続する
///   -testInputScript YES   接続したら、決まった順にマウス・スクロール・キーの操作を送り、最後にウインドウを閉じる
///   -testOpenSettings YES  起動したら設定ウインドウを開く
///   -testZoom 2.5          最初の映像が届いたら、画面の中央でその倍率に拡大する（ピンチの代わり）
///   -testLayout separate   接続する前に、ディスプレイの映し方を選んでおく（single・mosaic・separate）
///   -testSplitScript YES   ウインドウを分けて映したら、それぞれのウインドウでの操作と、ウインドウをまたぐドラッグを送り、
///                          分けるのをやめてからウインドウを閉じる（経過はログの category "test" に出す）。
///                          toggle を含めると、1枚の表示でつないでから「分ける」を押したのと同じ動きで始める。
///                          close を含めると、分けるのをやめる代わりに、2枚目のウインドウを閉じる。
///                          move を含めると、2枚目のウインドウを動かしてから分けるのをやめ、もう一度分けて、覚えた場所に開くのを確かめる。
///                          end を含めると、分けたまま元のウインドウを閉じて切断する（2枚目も閉じ、選んだ表示は覚えたままになる）
///   -testProbe YES         操作を一切送らずに、映し方を 1枚 → 並べる → ウインドウを分ける → 1枚 の順に切り替えて、
///                          それぞれの映像の大きさと届いている数をログに出す（本物の画面を映すホストで、取り込みだけを確かめる）。
///                          drag にすると、ウインドウを分けているあいだに、このアプリの一覧のウインドウだけを、タイトルバーを押して
///                          ディスプレイ1 からディスプレイ2 まで運ぶ（同じ Mac の上で本物の画面を映すホストを動かしているとき用。
///                          本物のポインターが動く。押す場所のいちばん前が一覧のウインドウでなければ、何も押さずにやめる）
///   -testSingleScreen YES  手元の画面が2枚以上あっても、ウインドウを1枚の画面の中に並べる（ノートの画面だけのときの置き方を確かめる）
enum MacTestHooks {
    static var autoPair: Bool { UserDefaults.standard.bool(forKey: "testAutoPair") }
    static var autoConnect: Bool { UserDefaults.standard.bool(forKey: "testAutoConnect") }
    static var inputScript: Bool { UserDefaults.standard.bool(forKey: "testInputScript") }
    static var openSettings: Bool { UserDefaults.standard.bool(forKey: "testOpenSettings") }
    static var zoomScale: CGFloat { CGFloat(UserDefaults.standard.double(forKey: "testZoom")) }
    static var layout: DisplayLayout? { UserDefaults.standard.string(forKey: "testLayout").flatMap(DisplayLayout.init(rawValue:)) }
    static var splitScript: String? { UserDefaults.standard.string(forKey: "testSplitScript") }
    static var singleScreen: Bool { UserDefaults.standard.bool(forKey: "testSingleScreen") }
    static var probe: String? { UserDefaults.standard.string(forKey: "testProbe") }

    private static let logger = Logger(subsystem: "technology.ansung.DocodemoWorkMac", category: "test")

    /// 自動操作の経過（log show --predicate 'subsystem == "technology.ansung.DocodemoWorkMac" AND category == "test"' で読む）
    static func log(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }
}
#endif
