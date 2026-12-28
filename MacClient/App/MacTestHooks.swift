#if DEBUG
import AppKit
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
///   -testCanvasScript YES  「並べる」で1つのウインドウに並べたら、並べ方を 左右 → 上下 → 大小（左右）→ 大小（上下）→ 自動 と変えて、それぞれの置き方と、
///                          ディスプレイの真ん中・あいだを指したときに接続先のポインターがどこへ動いたか（接続先が知らせてくる位置）をログに出す。
///                          大小では、小さい方を押すと場所はそのままで大きくなるか、続けて押した2回目を送らないか、大きい方から小さい方へ
///                          運んで離したら、運んだ先が大きくなるかを確かめる。最後に 分ける → 並べる → 1枚 と切り替えて、映像の層の持ち主と映像の大きさを出し、
///                          ウインドウを閉じる（並べ方の設定は元に戻す）。toggle を含めると、1枚の表示でつないでから「並べる」を押して始める
///   -testWindowScreen 2    このアプリのウインドウを、手元の左から2枚目の画面に置く（同じ Mac を使っている人の邪魔をしないように）
///   -testUpdateAPI http://127.0.0.1:47811
///                          新しい版を、GitHub の代わりにこの URL（GitHub の API と同じ形で答える試しのサーバー）へ探しに行く
///   -testUpdateRepository example/docodemowork   そのとき見に行くリポジトリ（省くと example/docodemowork）
///   -testUpdateToken test-token                  キーチェーンや gh の代わりに使うトークン（"" ならトークンなし）
///   -testUpdateScript check  起動したら「アップデートを確認…」を押したのと同じように確かめ、経過をログに出す。
///                          install を含めると、新しい版があれば「更新して再起動」まで進める
///                          （起動し直すときは、-testUpdateScript 以外の -test… の引数を引き継ぐ）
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
    static var canvasScript: String? { UserDefaults.standard.string(forKey: "testCanvasScript") }
    static var windowScreen: Int { UserDefaults.standard.integer(forKey: "testWindowScreen") }
    static var updateAPI: URL? { UserDefaults.standard.string(forKey: "testUpdateAPI").flatMap(URL.init(string:)) }
    static var updateRepository: String? { UserDefaults.standard.string(forKey: "testUpdateRepository") }
    static var updateToken: String? { UserDefaults.standard.string(forKey: "testUpdateToken") }
    static var updateScript: String? { UserDefaults.standard.string(forKey: "testUpdateScript") }

    private static let logger = Logger(subsystem: "technology.ansung.DocodemoWorkMac", category: "test")

    /// 自動操作の経過（log show --predicate 'subsystem == "technology.ansung.DocodemoWorkMac" AND category == "test"' で読む）
    static func log(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }

    /// -testWindowScreen で選んだ画面（手元の画面を左から数えて何枚目か。無ければ nil）
    @MainActor static var testScreen: NSScreen? {
        let screens = NSScreen.screens.sorted { $0.frame.minX < $1.frame.minX }
        return screens.indices.contains(windowScreen - 1) ? screens[windowScreen - 1] : nil
    }

    /// -testWindowScreen を付けたときは、このアプリのウインドウが開いたら、すぐに選んだ画面へ移す
    @MainActor static func keepWindowsOnTestScreen() {
        guard windowScreen > 0 else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { moveWindowsToTestScreen() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    @MainActor private static func moveWindowsToTestScreen() {
        guard let target = testScreen else { return }
        for window in NSApp.windows where window.isVisible && window.canBecomeMain && window.screen != target
            && !window.styleMask.contains(.fullScreen) {
            let from = window.screen?.visibleFrame ?? window.frame
            var frame = window.frame
            frame.origin.x = target.visibleFrame.minX + (frame.minX - from.minX)
            frame.origin.y = target.visibleFrame.minY + (frame.minY - from.minY)
            window.setFrame(window.constrainFrameRect(frame, to: target), display: true)
        }
    }
}
#endif
