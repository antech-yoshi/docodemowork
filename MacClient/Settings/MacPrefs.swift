import AppKit
import Foundation

/// Mac 版だけの設定（iPhone 版と共通の設定は ClientPrefs）
enum MacPrefs {
    enum Key {
        static let pointerStyle = "mac.pointerStyle"
        static let forwardCommandShortcuts = "mac.forwardCommandShortcuts"
    }

    /// 接続先の画面の上に出す、この Mac のポインター
    enum PointerStyle: String, CaseIterable, Identifiable {
        /// 小さな点（接続先のポインターの形が見やすい）
        case dot
        /// いつもの矢印
        case arrow
        /// 出さない（映像の中の接続先のポインターだけを見る）
        case hidden

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .dot: "小さな点"
            case .arrow: "矢印"
            case .hidden: "表示しない"
            }
        }

        var cursor: NSCursor {
            switch self {
            case .dot: Self.dotCursor
            case .arrow: .arrow
            case .hidden: Self.hiddenCursor
            }
        }

        private static let dotCursor: NSCursor = {
            let size = NSSize(width: 10, height: 10)
            let image = NSImage(size: size, flipped: false) { rect in
                let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
                NSColor.white.setFill()
                circle.fill()
                NSColor.black.withAlphaComponent(0.75).setStroke()
                circle.lineWidth = 1.2
                circle.stroke()
                return true
            }
            return NSCursor(image: image, hotSpot: NSPoint(x: 5, y: 5))
        }()

        private static let hiddenCursor: NSCursor = {
            let image = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
            return NSCursor(image: image, hotSpot: .zero)
        }()
    }

    static func registerDefaults() {
        ClientPrefs.registerDefaults()
        UserDefaults.standard.register(defaults: [
            Key.pointerStyle: PointerStyle.dot.rawValue,
            Key.forwardCommandShortcuts: true,
        ])
    }

    static var pointerStyle: PointerStyle {
        PointerStyle(rawValue: UserDefaults.standard.string(forKey: Key.pointerStyle) ?? "") ?? .dot
    }

    /// ⌘Q・⌘W などのショートカットを接続先に送るか（オフならこの Mac のメニューが受け取る）
    static var forwardCommandShortcuts: Bool {
        UserDefaults.standard.bool(forKey: Key.forwardCommandShortcuts)
    }
}
