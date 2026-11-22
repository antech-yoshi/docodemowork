import UIKit

/// このアプリが動いている端末の呼び名。同じアプリが iPhone でも iPad でも動くので、画面の文言はここから取る。
enum ThisDevice {
    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// 「iPhone」または「iPad」
    static let name = isPad ? "iPad" : "iPhone"
}
