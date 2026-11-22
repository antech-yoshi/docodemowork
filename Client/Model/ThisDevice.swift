#if canImport(UIKit)
import UIKit
#endif

/// このアプリが動いている端末の呼び名。同じアプリが iPhone でも iPad でも動くので、画面の文言はここから取る。
/// Mac 版も Client/Model を共有するので、Mac では「Mac」を返す。
enum ThisDevice {
    #if os(macOS)
    static let isPad = false
    static let name = "Mac"
    #else
    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// 「iPhone」または「iPad」
    static let name = isPad ? "iPad" : "iPhone"
    #endif
}
