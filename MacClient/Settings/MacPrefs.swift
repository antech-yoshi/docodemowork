import AppKit
import Foundation
import RemoteCore

/// Mac 版だけの設定（iPhone 版と共通の設定は ClientPrefs）
enum MacPrefs {
    enum Key {
        static let pointerStyle = "mac.pointerStyle"
        static let forwardCommandShortcuts = "mac.forwardCommandShortcuts"
        static func splitFrames(_ hostID: UUID) -> String { "mac.splitFrames.\(hostID.uuidString)" }
        /// 「並べる」で1つのウインドウに並べるときの並べ方（どの接続先でも同じ）
        static let canvasArrangement = "mac.canvasArrangement"
        /// 「大小に並べる」で大きく映すディスプレイ（接続先ごと）
        static func canvasFocus(_ hostID: UUID) -> String { "mac.canvasFocus.\(hostID.uuidString)" }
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
            Key.canvasArrangement: DisplayCanvas.Arrangement.automatic.rawValue,
            UpdateKey.automatic: true,
        ])
    }

    // MARK: - 「並べる」の並べ方

    static var canvasArrangement: DisplayCanvas.Arrangement {
        get { DisplayCanvas.Arrangement(rawValue: UserDefaults.standard.string(forKey: Key.canvasArrangement) ?? "") ?? .automatic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.canvasArrangement) }
    }

    static func canvasFocus(for hostID: UUID) -> UInt32? {
        (UserDefaults.standard.object(forKey: Key.canvasFocus(hostID)) as? NSNumber).map(\.uint32Value)
    }

    static func setCanvasFocus(_ displayID: UInt32, for hostID: UUID) {
        UserDefaults.standard.set(NSNumber(value: displayID), forKey: Key.canvasFocus(hostID))
    }

    static var pointerStyle: PointerStyle {
        PointerStyle(rawValue: UserDefaults.standard.string(forKey: Key.pointerStyle) ?? "") ?? .dot
    }

    /// ⌘Q・⌘W などのショートカットを接続先に送るか（オフならこの Mac のメニューが受け取る）
    static var forwardCommandShortcuts: Bool {
        UserDefaults.standard.bool(forKey: Key.forwardCommandShortcuts)
    }

    // MARK: - ディスプレイごとに分けたウインドウの場所

    /// 手元の画面のつなぎ方（画面の大きさと並び）。外付けの画面をつないだ・外したで変わる。
    /// ウインドウの置き場所は、このつなぎ方ごとに覚える（ノートの画面だけのときと、外付けの画面があるときで別々に）。
    static var screenArrangement: String {
        NSScreen.screens
            .map { "\(Int($0.frame.width))x\(Int($0.frame.height))@\(Int($0.frame.minX)),\(Int($0.frame.minY))" }
            .sorted()
            .joined(separator: "|")
    }

    /// 接続先のディスプレイごとにウインドウを分けて映したとき、利用者が置いたウインドウの場所（接続先のディスプレイの番号ごと）。
    /// いまの画面のつなぎ方で置いたことがなければ空（そのときは手元の画面に合わせて並べる）。
    static func splitFrames(for hostID: UUID, arrangement: String = screenArrangement) -> [UInt32: CGRect] {
        let all = UserDefaults.standard.dictionary(forKey: Key.splitFrames(hostID)) as? [String: [String: String]]
        guard let stored = all?[arrangement] else { return [:] }
        var frames: [UInt32: CGRect] = [:]
        for (id, text) in stored {
            guard let id = UInt32(id) else { continue }
            let frame = NSRectFromString(text)
            if frame.width > 0, frame.height > 0 { frames[id] = frame }
        }
        return frames
    }

    static func setSplitFrames(_ frames: [UInt32: CGRect], for hostID: UUID, arrangement: String = screenArrangement) {
        var all = UserDefaults.standard.dictionary(forKey: Key.splitFrames(hostID)) as? [String: [String: String]] ?? [:]
        all[arrangement] = Dictionary(uniqueKeysWithValues: frames.map { (String($0.key), NSStringFromRect($0.value)) })
        UserDefaults.standard.set(all, forKey: Key.splitFrames(hostID))
    }
}
