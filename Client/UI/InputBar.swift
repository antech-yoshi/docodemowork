import RemoteCore
import SwiftUI
import UIKit

/// iPhone 標準キーボード（日本語変換・音声入力を含む）の入力を受ける欄。
/// 変換中の文字はこの欄に表示し、確定した文字だけを Mac へ送る。
final class RemoteTextField: UITextField, UITextFieldDelegate {
    var onCommit: ((String) -> Void)?
    var onBackspace: (() -> Void)?
    var onReturn: (() -> Void)?
    var onEndEditing: (() -> Void)?
    var hardwareKeyHandler: ((Set<UIPress>, Bool) -> Bool)?

    var sendMode: ClientPrefs.TextSendMode = .immediate {
        didSet {
            guard sendMode != oldValue else { return }
            applyTraits()
            reloadInputViews()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        borderStyle = .none
        font = .systemFont(ofSize: 17)
        returnKeyType = .default
        clearButtonMode = .never
        addTarget(self, action: #selector(textChanged), for: .editingChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged), name: UITextInputMode.currentInputModeDidChangeNotification, object: nil)
        applyTraits()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 3本指の取り消し/やり直しなど、iOS の編集ジェスチャーをトラックパッド操作と競合させない
    /// （キーボードを出している間は、この入力欄が操作の受け手になるため、ここでも切っておく）
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    private func applyTraits() {
        // すぐ送るときは自動修正を切る（送った後の文字は直せないため）
        let immediate = sendMode == .immediate
        autocorrectionType = immediate ? .no : .default
        spellCheckingType = immediate ? .no : .default
        smartQuotesType = immediate ? .no : .default
        smartDashesType = immediate ? .no : .default
        smartInsertDeleteType = immediate ? .no : .default
        autocapitalizationType = immediate ? .none : .sentences
        placeholder = immediate ? "確定した文字がすぐMacに入ります" : "まとめて入力して「送信」"
    }

    /// 音声入力中は途中経過を送らない
    private var isDictating: Bool {
        textInputMode?.primaryLanguage == "dictation"
    }

    @objc private func textChanged() {
        guard sendMode == .immediate, markedTextRange == nil, !isDictating,
              let value = text, !value.isEmpty
        else { return }
        text = ""
        onCommit?(value)
    }

    /// 欄が空のときの ⌫ は Mac 側の文字を消す
    override func deleteBackward() {
        if markedTextRange == nil, (text ?? "").isEmpty {
            onBackspace?()
            return
        }
        super.deleteBackward()
    }

    func flush() {
        guard let value = text, !value.isEmpty else { return }
        text = ""
        onCommit?(value)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if sendMode == .buffered { flush() }
        onReturn?()
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        onEndEditing?()
    }

    // 外付けキーボードはそのままのキーとして Mac に送る（Mac 側の日本語入力が使える）
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if hardwareKeyHandler?(presses, true) != true { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if hardwareKeyHandler?(presses, false) != true { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if hardwareKeyHandler?(presses, false) != true { super.pressesCancelled(presses, with: event) }
    }
}

struct RemoteTextFieldView: UIViewRepresentable {
    @Binding var isActive: Bool
    var sendMode: ClientPrefs.TextSendMode
    var asciiOnly: Bool
    let router: InputRouter
    let session: RemoteSession
    let onCommit: (String) -> Void
    let onBackspace: () -> Void
    let onReturn: () -> Void

    func makeUIView(context: Context) -> RemoteTextField {
        let field = RemoteTextField()
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        router.textField = field
        return field
    }

    func updateUIView(_ field: RemoteTextField, context: Context) {
        field.sendMode = sendMode
        field.onCommit = onCommit
        field.onBackspace = onBackspace
        field.onReturn = onReturn
        field.onEndEditing = { isActive = false }
        let session = session
        field.hardwareKeyHandler = { presses, isDown in
            HardwareKeyForwarder.forward(presses, isDown: isDown, to: session)
        }
        // ⌘ などを押している間は英字キーボードにする（⌘C などを入力しやすくするため）
        let keyboardType: UIKeyboardType = asciiOnly ? .asciiCapable : .default
        if field.keyboardType != keyboardType {
            field.keyboardType = keyboardType
            field.reloadInputViews()
        }
        if isActive, !field.isFirstResponder {
            DispatchQueue.main.async { field.becomeFirstResponder() }
        } else if !isActive, field.isFirstResponder {
            DispatchQueue.main.async { field.resignFirstResponder() }
        }
    }
}

/// キーボードの上に出す入力バー（修飾キー・特殊キー・よく使うショートカット・入力欄）
struct InputBar: View {
    @ObservedObject var session: RemoteSession
    @ObservedObject var inputState: InputState
    @Binding var isActive: Bool
    let router: InputRouter

    @AppStorage(ClientPrefs.Key.textSendMode) private var sendModeRaw = ClientPrefs.TextSendMode.immediate.rawValue
    @AppStorage(ClientPrefs.Key.shortcutIDs) private var shortcutIDsRaw = ShortcutCatalog.defaultIDs.joined(separator: ",")
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 横向きでは1段にまとめて、キーボードの上に残る映像の高さを確保する
    private var isLandscape: Bool { verticalSizeClass == .compact }

    private var sendMode: ClientPrefs.TextSendMode {
        ClientPrefs.TextSendMode(rawValue: sendModeRaw) ?? .immediate
    }

    private var favorites: [ShortcutDefinition] {
        ShortcutCatalog.definitions(for: shortcutIDsRaw.split(separator: ",").map(String.init))
    }

    var body: some View {
        // 縦横で並べ方だけを変える（入力欄を作り直すとキーボードが閉じてしまうため AnyLayout を使う）
        let layout = isLandscape ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ModifierKey(symbol: "⌘", name: "command", modifier: .command, state: inputState)
                    ModifierKey(symbol: "⌥", name: "option", modifier: .option, state: inputState)
                    ModifierKey(symbol: "⌃", name: "control", modifier: .control, state: inputState)
                    ModifierKey(symbol: "⇧", name: "shift", modifier: .shift, state: inputState)
                    Divider().frame(height: 26)
                    KeyCap(title: "esc") { press(KeyCombo(keyCode: MacKey.escape)) }
                    KeyCap(title: "tab") { press(KeyCombo(keyCode: MacKey.tab)) }
                    KeyCap(systemImage: "arrow.left", label: "左") { press(KeyCombo(keyCode: MacKey.leftArrow)) }
                    KeyCap(systemImage: "arrow.up", label: "上") { press(KeyCombo(keyCode: MacKey.upArrow)) }
                    KeyCap(systemImage: "arrow.down", label: "下") { press(KeyCombo(keyCode: MacKey.downArrow)) }
                    KeyCap(systemImage: "arrow.right", label: "右") { press(KeyCombo(keyCode: MacKey.rightArrow)) }
                    KeyCap(systemImage: "delete.left", label: "削除") { press(KeyCombo(keyCode: MacKey.delete)) }
                    KeyCap(systemImage: "return", label: "改行") { press(KeyCombo(keyCode: MacKey.returnKey)) }
                    if !favorites.isEmpty {
                        Divider().frame(height: 26)
                        ForEach(favorites) { item in
                            KeyCap(title: item.title, caption: item.combo.modifiers.symbols) { press(item.combo) }
                        }
                    }
                }
                .padding(.horizontal, 12)
            }

            HStack(spacing: 8) {
                RemoteTextFieldView(
                    isActive: $isActive,
                    sendMode: sendMode,
                    asciiOnly: !inputState.active.intersection([.command, .control, .option]).isEmpty,
                    router: router,
                    session: session,
                    onCommit: commit,
                    onBackspace: { press(KeyCombo(keyCode: MacKey.delete)) },
                    onReturn: { press(KeyCombo(keyCode: MacKey.returnKey)) }
                )
                .frame(height: 38)
                .padding(.horizontal, 12)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))

                if sendMode == .buffered {
                    Button {
                        router.textField?.flush()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                    .accessibilityLabel("Macへ送信")
                }

                Menu {
                    Picker("文字の送り方", selection: $sendModeRaw) {
                        ForEach(ClientPrefs.TextSendMode.allCases) { mode in
                            Text(mode.displayName).tag(mode.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: sendMode == .immediate ? "bolt.fill" : "tray.full")
                        .font(.title3)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("文字の送り方")

                Button {
                    isActive = false
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down").font(.title3).frame(width: 34, height: 34)
                }
                .accessibilityLabel("キーボードを閉じる")
            }
            .padding(.horizontal, 12)
            .frame(width: isLandscape ? 340 : nil)
        }
        .padding(.vertical, isLandscape ? 6 : 8)
        .background(.bar)
    }

    private func press(_ combo: KeyCombo) {
        var combo = combo
        combo.modifiers.formUnion(inputState.consume())
        session.send(.keyCombo(combo))
        Haptics.click()
    }

    private func commit(_ text: String) {
        let modifiers = inputState.consume()
        if !modifiers.subtracting(.shift).isEmpty, text.count == 1,
           let character = text.first, let mapped = MacKey.fromCharacter(character) {
            var combo = KeyCombo(keyCode: mapped.code, modifiers: modifiers)
            if mapped.shift { combo.modifiers.insert(.shift) }
            session.send(.keyCombo(combo))
        } else {
            session.send(.text(text))
        }
        Haptics.click()
    }
}

private struct ModifierKey: View {
    let symbol: String
    let name: String
    let modifier: KeyModifiers
    @ObservedObject var state: InputState

    var body: some View {
        let isLocked = state.locked.contains(modifier)
        let isOn = state.active.contains(modifier)
        Text(symbol)
            .font(.system(size: 18, weight: .semibold))
            .frame(minWidth: 40, minHeight: 36)
            .background(isOn ? Color.accentColor : Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 9))
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .overlay(alignment: .bottom) {
                if isLocked {
                    Capsule().fill(.white).frame(width: 14, height: 3).padding(.bottom, 4)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                state.tap(modifier)
                Haptics.select()
            }
            .onLongPressGesture(minimumDuration: 0.4) {
                state.lock(modifier)
                Haptics.strong()
            }
            .accessibilityLabel(name)
            .accessibilityValue(isLocked ? "固定" : isOn ? "オン" : "オフ")
            .accessibilityAddTraits(.isButton)
    }
}

private struct KeyCap: View {
    var title: String?
    var systemImage: String?
    var label: String?
    var caption: String?
    let action: () -> Void

    init(title: String, caption: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.caption = caption
        self.action = action
    }

    init(systemImage: String, label: String, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 15, weight: .semibold))
                } else if let title {
                    Text(title).font(.system(size: 14, weight: .medium))
                }
                if let caption, !caption.isEmpty {
                    Text(caption).font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 40, minHeight: 36)
            .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? title ?? "")
    }
}
