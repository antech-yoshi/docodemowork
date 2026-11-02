import AppKit
import Carbon
import CoreGraphics
import Foundation
import RemoteCore

extension KeyModifiers {
    var cgFlags: CGEventFlags { CGEventFlags(rawValue: UInt64(rawValue)) }
}

/// TIS（入力ソース）関数はメインスレッドで呼ぶ
@discardableResult
func onMain<T>(_ body: () -> T) -> T {
    Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
}

/// 現在の Mac のキーボード配列で「どのキーを押すとその文字になるか」の逆引き表。
/// ロック画面のパスワード入力など、Unicode 直接入力が効かない場面で使う。
struct KeyboardLayoutMap {
    private var table: [Character: (code: UInt16, modifiers: KeyModifiers)] = [:]

    static func current() -> KeyboardLayoutMap {
        onMain { build() }
    }

    func lookup(_ character: Character) -> (code: UInt16, modifiers: KeyModifiers)? {
        table[character]
    }

    private static func build() -> KeyboardLayoutMap {
        var map = KeyboardLayoutMap()
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return map }
        let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        // 修飾なし → Shift → Option → Shift+Option の順に登録（先に見つかった簡単な押し方を優先）
        let states: [(UInt32, KeyModifiers)] = [
            (0, []),
            (UInt32(shiftKey >> 8) & 0xFF, .shift),
            (UInt32(optionKey >> 8) & 0xFF, .option),
            (UInt32((shiftKey | optionKey) >> 8) & 0xFF, [.shift, .option]),
        ]
        layoutData.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            for (state, modifiers) in states {
                for code in UInt16(0)...UInt16(0x7F) {
                    // 修飾キー・テンキーは逆引きに使わない
                    if MacKey.modifierFlag(for: code) != nil { continue }
                    var deadKeyState: UInt32 = 0
                    var length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(
                        layout, code, UInt16(kUCKeyActionDown), state, keyboardType,
                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, chars.count, &length, &chars
                    )
                    guard status == noErr, length == 1 else { continue }
                    let string = String(utf16CodeUnits: chars, count: length)
                    guard let character = string.first, !character.isNewline, map.table[character] == nil else { continue }
                    map.table[character] = (code, modifiers)
                }
            }
        }
        return map
    }
}

/// 入力メソッド（日本語入力など）が有効なとき、iPhone で変換済みの文字が Mac 側で再変換されないよう
/// 一時的に英字配列へ切り替え、しばらく入力がなければ元に戻す。
final class InputSourceGuard {
    private var savedSource: TISInputSource?
    private var restoreItem: DispatchWorkItem?

    /// 必要なら英字配列へ切り替える。切り替えた場合は true（反映待ちが必要）。
    func ensureASCIILayout() -> Bool {
        onMain {
            restoreItem?.cancel()
            restoreItem = nil
            guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return false }
            if Self.isPlainLayout(current) { return false }
            guard let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return false }
            if savedSource == nil { savedSource = current }
            return TISSelectInputSource(ascii) == noErr
        }
    }

    /// 最後の入力から一定時間後に元の入力ソースへ戻す
    func scheduleRestore(after delay: TimeInterval = 1.5) {
        onMain {
            restoreItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, let saved = savedSource else { return }
                TISSelectInputSource(saved)
                savedSource = nil
            }
            restoreItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private static func isPlainLayout(_ source: TISInputSource) -> Bool {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return true }
        let type = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue()
        return CFEqual(type, kTISTypeKeyboardLayout)
    }
}

/// クリップボード経由の文字入力・共有。退避した内容は少し後に元へ戻す。
enum PasteboardBridge {
    static func readString() -> String? {
        onMain { NSPasteboard.general.string(forType: .string) }
    }

    static func writeString(_ string: String) {
        onMain {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(string, forType: .string)
        }
    }

    typealias Snapshot = [[NSPasteboard.PasteboardType: Data]]

    static func snapshot() -> Snapshot {
        onMain {
            (NSPasteboard.general.pasteboardItems ?? []).map { item in
                var entry: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) { entry[type] = data }
                }
                return entry
            }
        }
    }

    static func restore(_ snapshot: Snapshot) {
        onMain {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let items = snapshot.map { entry -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in entry { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
        }
    }
}

/// macOS の「システム環境のショートカット」（Mission Control など）を読み取る
enum SymbolicHotKey: Int {
    case missionControl = 32
    case applicationWindows = 33
    case showDesktop = 36
    case moveLeftSpace = 79
    case moveRightSpace = 81

    private var fallback: KeyCombo {
        let controlFn: KeyModifiers = [.control, .function]
        return switch self {
        case .missionControl: KeyCombo(keyCode: MacKey.upArrow, modifiers: controlFn)
        case .applicationWindows: KeyCombo(keyCode: MacKey.downArrow, modifiers: controlFn)
        case .showDesktop: KeyCombo(keyCode: MacKey.f11, modifiers: .function)
        case .moveLeftSpace: KeyCombo(keyCode: MacKey.leftArrow, modifiers: controlFn)
        case .moveRightSpace: KeyCombo(keyCode: MacKey.rightArrow, modifiers: controlFn)
        }
    }

    /// 有効ならそのキー組み合わせ、無効化されていれば nil
    var combo: KeyCombo? {
        guard let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"),
              let entry = all[String(rawValue)] as? [String: Any]
        else { return fallback }
        if let enabled = entry["enabled"] as? Bool, !enabled { return nil }
        guard let value = entry["value"] as? [String: Any],
              let params = value["parameters"] as? [Int], params.count >= 3,
              params[1] >= 0, params[1] < 0xFFFF
        else { return fallback }
        let modifiers = KeyModifiers(rawValue: UInt32(truncatingIfNeeded: params[2])).intersection([.shift, .control, .option, .command, .function])
        return KeyCombo(keyCode: UInt16(params[1]), modifiers: modifiers)
    }
}
