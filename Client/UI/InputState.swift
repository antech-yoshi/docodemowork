import Combine
import RemoteCore
import UIKit

/// 画面モード（見る）とトラックパッドモード（操作する）
enum SessionMode: String {
    case screen
    case pad
}

/// ショートカットバーの修飾キー（⌘⌥⌃⇧）。1回タップで次の1操作だけ、長押しで固定。
@MainActor
final class InputState: ObservableObject {
    @Published private(set) var latched: KeyModifiers = []
    @Published private(set) var locked: KeyModifiers = []

    var active: KeyModifiers { latched.union(locked) }

    func tap(_ modifier: KeyModifiers) {
        if locked.contains(modifier) {
            locked.remove(modifier)
        } else if latched.contains(modifier) {
            latched.remove(modifier)
        } else {
            latched.insert(modifier)
        }
    }

    func lock(_ modifier: KeyModifiers) {
        latched.remove(modifier)
        locked.insert(modifier)
    }

    /// 1 回分の修飾キーを取り出す（固定されたものは残る）
    func consume() -> KeyModifiers {
        let value = active
        latched = []
        return value
    }

    func clear() {
        latched = []
        locked = []
    }
}

/// どのビューがキー入力を受けるか（文字入力欄 / ハードウェアキーボード用の受け口）を切り替える
@MainActor
final class InputRouter {
    weak var canvas: SessionCanvasController?
    weak var textField: RemoteTextField?

    func focusCanvas() {
        canvas?.claimKeyboardFocus()
    }

    func focusTextField() {
        textField?.becomeFirstResponder()
    }
}

/// 触覚フィードバック
@MainActor
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()

    static func click() {
        guard ClientPrefs.haptics else { return }
        light.impactOccurred()
    }

    static func strong() {
        guard ClientPrefs.haptics else { return }
        medium.impactOccurred()
    }

    static func select() {
        guard ClientPrefs.haptics else { return }
        selection.selectionChanged()
    }
}

extension KeyModifiers {
    init(_ flags: UIKeyModifierFlags) {
        self.init(rawValue: UInt32(truncatingIfNeeded: flags.rawValue))
    }
}
