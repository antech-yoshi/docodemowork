import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import RemoteCore

/// iPhone からの操作を Mac の入力イベントとして送る。
/// ポインターは疑似カーソルではなく Mac 本来のマウスポインターを相対移動させる。
/// すべての処理を専用キューで直列に行う。
final class InputInjector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "host.input", qos: .userInteractive)
    private let source: CGEventSource?

    private var buttonsDown: Set<MouseButton> = []
    private var keysDown: Set<UInt16> = []
    private var heldModifiers: KeyModifiers = []
    private var deltaRemainderX = 0.0
    private var deltaRemainderY = 0.0
    private var scrollRemainderX = 0.0
    private var scrollRemainderY = 0.0
    private var lastClick: (button: MouseButton, time: CFTimeInterval, location: CGPoint, count: Int)?
    private var momentumTimer: DispatchSourceTimer?
    private var missionControlOpenedAt: CFTimeInterval?
    private let inputSourceGuard = InputSourceGuard()
    private var languageKeys = LanguageKeyGuard()
    private var releaseItem: DispatchWorkItem?

    /// テスト映像モード：本物の入力イベントは送らず、仮想のポインターで動きだけを再現する
    private let simulated = HostSettings.testPattern
    private var simulatedLocation: CGPoint?
    /// テスト映像モードで受け取った操作（映像に重ねて表示する）
    var onSimulatedEvent: ((String) -> Void)?

    /// 表示中ディスプレイ（ポインターの移動範囲と絶対座標の基準）
    var displayIDProvider: () -> CGDirectDisplayID? = { nil }
    /// 2枚以上のディスプレイを映しているときの、その全部を囲む範囲（ポインターの移動範囲と絶対座標の基準。ふだんは nil）
    var combinedBoundsProvider: () -> CGRect? = { nil }
    /// ディスプレイごとに別の映像を送っているときの、そのディスプレイの範囲（送っていないディスプレイなら nil）
    var displayFrameProvider: (CGDirectDisplayID) -> CGRect? = { _ in nil }
    /// ポインター位置が変わったとき（表示中ディスプレイ内の正規化座標）
    var onCursorMoved: ((CGPoint) -> Void)?

    init() {
        source = CGEventSource(stateID: .hidSystemState)
        // Mac の前に人がいても操作が抑制されないようにする
        source?.localEventsSuppressionInterval = 0
    }

    // MARK: - 受付

    func handle(_ message: WireMessage) {
        queue.async { [self] in
            switch message {
            case let .pointerMove(dx, dy): movePointer(dx: Double(dx), dy: Double(dy))
            case let .pointerAbsolute(x, y): movePointerAbsolute(x: Double(x), y: Double(y), in: activeBounds())
            case let .pointerOnDisplay(displayID, x, y):
                // 映像を送っていないディスプレイを指した位置は捨てる（表示を切り替えた直後に届いた古い位置など）
                guard let bounds = displayFrameProvider(displayID), !bounds.isEmpty else { return }
                movePointerAbsolute(x: Double(x), y: Double(y), in: bounds)
            case let .mouseButton(button, isDown, modifiers): mouseButton(button, isDown: isDown, modifiers: modifiers)
            case let .scroll(dx, dy, phase): scroll(dx: Double(dx), dy: Double(dy), phase: phase)
            case let .key(code, isDown, modifiers): key(code, isDown: isDown, modifiers: modifiers)
            default: break
            }
        }
    }

    func handle(_ control: ControlMessage, onNotice: @escaping (Notice) -> Void) {
        queue.async { [self] in
            switch control {
            case .text, .keyCombo, .systemAction, .scrollFling, .releaseAll:
                languageKeys.interrupted()
                postPendingRelease()
            default: break
            }
            switch control {
            case let .text(text): type(text)
            case let .keyCombo(combo): press(combo)
            case let .systemAction(action): perform(action, onNotice: onNotice)
            case let .scrollFling(vx, vy): startMomentum(vx: vx, vy: vy)
            case .releaseAll: releaseAllLocked()
            default: break
            }
        }
    }

    func releaseAll() {
        queue.async { [self] in releaseAllLocked() }
    }

    // MARK: - ポインター

    private func currentLocation() -> CGPoint {
        if simulated {
            let bounds = activeBounds()
            return simulatedLocation ?? CGPoint(x: bounds.midX, y: bounds.midY)
        }
        return CGEvent(source: nil)?.location ?? .zero
    }

    private func post(_ event: CGEvent) {
        guard !simulated else { return }
        event.post(tap: .cghidEventTap)
    }

    private func simulate(_ text: @autoclosure () -> String) {
        guard simulated else { return }
        onSimulatedEvent?(text())
    }

    private func activeBounds() -> CGRect {
        if let combined = combinedBoundsProvider(), !combined.isEmpty { return combined }
        if let id = displayIDProvider() {
            let bounds = CGDisplayBounds(id)
            if !bounds.isEmpty { return bounds }
        }
        return CGDisplayBounds(CGMainDisplayID())
    }

    private func dragType() -> (CGEventType, CGMouseButton) {
        if buttonsDown.contains(.left) { return (.leftMouseDragged, .left) }
        if buttonsDown.contains(.right) { return (.rightMouseDragged, .right) }
        if buttonsDown.contains(.middle) { return (.otherMouseDragged, .center) }
        return (.mouseMoved, .left)
    }

    private func movePointer(dx: Double, dy: Double) {
        stopMomentum()
        let bounds = activeBounds()
        let current = currentLocation()
        var target = CGPoint(x: current.x + dx, y: current.y + dy)
        target.x = min(max(target.x, bounds.minX), bounds.maxX - 1)
        target.y = min(max(target.y, bounds.minY), bounds.maxY - 1)
        postMove(to: target, dx: dx, dy: dy)
    }

    /// bounds（グローバル座標）の中の割合で示された位置へ動かす
    private func movePointerAbsolute(x: Double, y: Double, in bounds: CGRect) {
        stopMomentum()
        let current = currentLocation()
        let target = CGPoint(
            x: min(max(bounds.minX + x * bounds.width, bounds.minX), bounds.maxX - 1),
            y: min(max(bounds.minY + y * bounds.height, bounds.minY), bounds.maxY - 1)
        )
        postMove(to: target, dx: target.x - current.x, dy: target.y - current.y)
    }

    private func postMove(to point: CGPoint, dx: Double, dy: Double) {
        let (type, button) = dragType()
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        deltaRemainderX += dx
        deltaRemainderY += dy
        let ix = deltaRemainderX.rounded(.towardZero)
        let iy = deltaRemainderY.rounded(.towardZero)
        deltaRemainderX -= ix
        deltaRemainderY -= iy
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(ix))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(iy))
        event.flags = heldModifiers.cgFlags
        post(event)
        if simulated { simulatedLocation = point }
        reportCursor(point)
    }

    private func reportCursor(_ point: CGPoint) {
        let bounds = activeBounds()
        guard bounds.width > 0, bounds.height > 0 else { return }
        onCursorMoved?(CGPoint(x: (point.x - bounds.minX) / bounds.width, y: (point.y - bounds.minY) / bounds.height))
    }

    // MARK: - クリック

    private func mouseButton(_ button: MouseButton, isDown: Bool, modifiers: KeyModifiers) {
        languageKeys.interrupted()
        postPendingRelease()
        stopMomentum()
        missionControlOpenedAt = nil
        let location = currentLocation()
        let now = CACurrentMediaTime()
        if isDown {
            var count = 1
            if let last = lastClick, last.button == button,
               now - last.time <= NSEvent.doubleClickInterval,
               hypot(last.location.x - location.x, last.location.y - location.y) < 6 {
                count = last.count + 1
            }
            lastClick = (button, now, location, count)
            buttonsDown.insert(button)
        } else {
            buttonsDown.remove(button)
        }
        let type: CGEventType
        let cgButton: CGMouseButton
        switch button {
        case .left:
            type = isDown ? .leftMouseDown : .leftMouseUp
            cgButton = .left
        case .right:
            type = isDown ? .rightMouseDown : .rightMouseUp
            cgButton = .right
        case .middle:
            type = isDown ? .otherMouseDown : .otherMouseUp
            cgButton = .center
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: cgButton) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(lastClick?.count ?? 1))
        event.flags = heldModifiers.union(modifiers).cgFlags
        post(event)
        let buttonName = switch button {
        case .left: "左"
        case .right: "右"
        case .middle: "中"
        }
        simulate("\(buttonName)ボタン \(isDown ? "押下" : "解放")（\(lastClick?.count ?? 1)回目）\(modifiers.union(heldModifiers).symbols)")
    }

    // MARK: - スクロール

    private func scroll(dx: Double, dy: Double, phase: ScrollPhase) {
        postPendingRelease()
        if phase == .began || phase == .none { stopMomentum() }
        if phase == .began || phase == .ended { simulate("スクロール \(phase == .began ? "開始" : "終了") dx=\(Int(dx)) dy=\(Int(dy))") }
        switch phase {
        case .none: postScroll(dx: dx, dy: dy, scrollPhase: 0, momentumPhase: 0)
        case .began: postScroll(dx: dx, dy: dy, scrollPhase: 1, momentumPhase: 0)
        case .changed: postScroll(dx: dx, dy: dy, scrollPhase: 2, momentumPhase: 0)
        case .ended: postScroll(dx: 0, dy: 0, scrollPhase: 4, momentumPhase: 0)
        case .momentumBegan: postScroll(dx: dx, dy: dy, scrollPhase: 0, momentumPhase: 1)
        case .momentumChanged: postScroll(dx: dx, dy: dy, scrollPhase: 0, momentumPhase: 2)
        case .momentumEnded: postScroll(dx: 0, dy: 0, scrollPhase: 0, momentumPhase: 3)
        }
    }

    /// dx, dy は「内容を動かす量」。正の dy で内容が下へ動く（上方向へのスクロール）。
    private func postScroll(dx: Double, dy: Double, scrollPhase: Int64, momentumPhase: Int64) {
        scrollRemainderX += dx
        scrollRemainderY += dy
        let ix = scrollRemainderX.rounded(.towardZero)
        let iy = scrollRemainderY.rounded(.towardZero)
        scrollRemainderX -= ix
        scrollRemainderY -= iy
        guard let event = CGEvent(
            scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
            wheel1: Int32(clamping: Int(iy)), wheel2: Int32(clamping: Int(ix)), wheel3: 0
        ) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
        event.flags = heldModifiers.cgFlags
        post(event)
    }

    /// 指を離したあとの慣性スクロール（Mac 側で減衰させながら送る）
    private func startMomentum(vx: Double, vy: Double) {
        stopMomentum()
        simulate("慣性スクロール vx=\(Int(vx)) vy=\(Int(vy))")
        var velocityX = vx
        var velocityY = vy
        var first = true
        let interval = 1.0 / 60
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            velocityX *= 0.95
            velocityY *= 0.95
            if hypot(velocityX, velocityY) < 15 {
                stopMomentum()
                return
            }
            postScroll(dx: velocityX * interval, dy: velocityY * interval, scrollPhase: 0, momentumPhase: first ? 1 : 2)
            first = false
        }
        momentumTimer = timer
        timer.resume()
    }

    private func stopMomentum() {
        guard let timer = momentumTimer else { return }
        timer.cancel()
        momentumTimer = nil
        postScroll(dx: 0, dy: 0, scrollPhase: 0, momentumPhase: 3)
    }

    // MARK: - キーボード

    private func key(_ code: UInt16, isDown: Bool, modifiers: KeyModifiers) {
        missionControlOpenedAt = nil
        if let flag = MacKey.modifierFlag(for: code) {
            postPendingRelease()
            if flag == .capsLock {
                languageKeys.interrupted()
                postKey(code, isDown: isDown, flags: heldModifiers.union(modifiers))
                return
            }
            if isDown {
                heldModifiers.insert(flag)
                languageKeys.modifierPressed(code)
            } else {
                heldModifiers.remove(flag)
                if languageKeys.modifierReleased(code, othersHeld: !heldModifiers.isEmpty) {
                    schedulePendingRelease()
                    return
                }
            }
            postFlagsChanged(code, flags: heldModifiers)
            return
        }
        if isDown {
            languageKeys.interrupted()
            if languageKeys.pendingRelease != nil {
                if MacKey.isLanguageKey(code) {
                    postPendingRelease(asTap: false)
                } else {
                    postPendingRelease()
                    // この Mac のアプリが単独押しをかなに置き換えるときに、次の文字より先に届くようにする
                    Thread.sleep(forTimeInterval: 0.005)
                }
            }
            guard languageKeys.acceptsKeyDown(code, at: CACurrentMediaTime()) else { return }
            keysDown.insert(code)
        } else {
            languageKeys.keyReleased(code)
            keysDown.remove(code)
        }
        postKey(code, isDown: isDown, flags: heldModifiers.union(modifiers))
        if isDown { simulate("キー code=\(code) \(heldModifiers.union(modifiers).symbols)") }
    }

    /// 単独で押した修飾キーの「離す」を、すぐ後に英数・かなが届くかどうか分かるまで待つ（`LanguageKeyGuard` を参照）
    private func schedulePendingRelease() {
        releaseItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.postPendingRelease() }
        releaseItem = item
        queue.asyncAfter(deadline: .now() + LanguageKeyGuard.releaseDelay, execute: item)
    }

    /// 待っていた「離す」を送る。asTap が false なら、この Mac のアプリに単独押しと見なされないように、
    /// 離す前に別の修飾キーを押して離す（操作する側で英数・かなに置き換え済みのとき）。
    private func postPendingRelease(asTap: Bool = true) {
        releaseItem?.cancel()
        releaseItem = nil
        guard let code = languageKeys.takePendingRelease(), let flag = MacKey.modifierFlag(for: code) else { return }
        if !asTap {
            let (other, otherFlag): (UInt16, KeyModifiers) = flag == .shift ? (MacKey.control, .control) : (MacKey.shift, .shift)
            postFlagsChanged(other, flags: [flag, otherFlag])
            postFlagsChanged(other, flags: flag)
        }
        postFlagsChanged(code, flags: heldModifiers)
    }

    private func postKey(_ code: UInt16, isDown: Bool, flags: KeyModifiers) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown) else { return }
        var flags = flags
        // 実キーボードと同じく、矢印などには fn / テンキーのフラグを付ける（操作スペース移動のショートカットが反応するため）
        if MacKey.carriesFunctionFlag(code) { flags.insert(.function) }
        if MacKey.isArrow(code) { flags.insert(.numericPad) }
        event.flags = flags.cgFlags
        post(event)
    }

    private func postFlagsChanged(_ code: UInt16, flags: KeyModifiers) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else { return }
        event.type = .flagsChanged
        event.flags = flags.cgFlags
        post(event)
    }

    /// 修飾キーを順に押してからキーを押す（実際の操作と同じ順序の方がショートカットとして認識されやすい）
    private func press(_ combo: KeyCombo) {
        missionControlOpenedAt = nil
        simulate("ショートカット \(combo.modifiers.symbols)code=\(combo.keyCode)")
        let order: [(KeyModifiers, UInt16)] = [(.control, MacKey.control), (.option, MacKey.option), (.shift, MacKey.shift), (.command, MacKey.command)]
        var current = heldModifiers
        for (flag, code) in order where combo.modifiers.contains(flag) && !current.contains(flag) {
            current.insert(flag)
            postFlagsChanged(code, flags: current)
        }
        let keyFlags = current.union(combo.modifiers.intersection(.function))
        postKey(combo.keyCode, isDown: true, flags: keyFlags)
        postKey(combo.keyCode, isDown: false, flags: keyFlags)
        for (flag, code) in order.reversed() where combo.modifiers.contains(flag) && !heldModifiers.contains(flag) {
            current.remove(flag)
            postFlagsChanged(code, flags: current)
        }
    }

    // MARK: - 文字入力

    private func type(_ text: String) {
        missionControlOpenedAt = nil
        guard !text.isEmpty else { return }
        if simulated { return simulate("文字「\(text)」") }
        switch HostSettings.textInputMethod {
        case .unicode: typeUnicode(text)
        case .pasteboard: typeViaPasteboard(text)
        }
    }

    private func typeUnicode(_ text: String) {
        if inputSourceGuard.ensureASCIILayout() {
            // 入力ソースの切り替えが前面アプリに反映されるのを待つ
            Thread.sleep(forTimeInterval: 0.08)
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            if index > 0 {
                postKey(MacKey.returnKey, isDown: true, flags: [])
                postKey(MacKey.returnKey, isDown: false, flags: [])
            }
            var chunk = ""
            for character in line {
                if character == "\t" {
                    flushUnicode(&chunk)
                    postKey(MacKey.tab, isDown: true, flags: [])
                    postKey(MacKey.tab, isDown: false, flags: [])
                    continue
                }
                if chunk.utf16.count + character.utf16.count > 16 { flushUnicode(&chunk) }
                chunk.append(character)
            }
            flushUnicode(&chunk)
        }
        inputSourceGuard.scheduleRestore()
    }

    private func flushUnicode(_ chunk: inout String) {
        guard !chunk.isEmpty else { return }
        let units = Array(chunk.utf16)
        chunk = ""
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else { return }
        units.withUnsafeBufferPointer { buffer in
            down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
            up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
        }
        down.flags = []
        up.flags = []
        post(down)
        post(up)
        Thread.sleep(forTimeInterval: 0.002)
    }

    private func typeViaPasteboard(_ text: String) {
        let saved = PasteboardBridge.snapshot()
        PasteboardBridge.writeString(text)
        press(KeyCombo(keyCode: MacKey.v, modifiers: .command))
        queue.asyncAfter(deadline: .now() + 0.8) {
            PasteboardBridge.restore(saved)
        }
    }

    // MARK: - システム操作

    private func perform(_ action: SystemAction, onNotice: @escaping (Notice) -> Void) {
        if simulated { return simulate("システム操作: \(action.displayName)") }
        switch action {
        case .missionControl:
            toggleMissionControl()
            missionControlOpenedAt = CACurrentMediaTime()
        case .closeMissionControl:
            // 開いたのがこちらで、その後クリックやキー入力がなければ閉じる
            if missionControlOpenedAt != nil {
                toggleMissionControl()
                missionControlOpenedAt = nil
            }
        case .appExpose:
            pressHotKey(.applicationWindows, name: "アプリケーションウインドウ", onNotice: onNotice)
        case .showDesktop:
            pressHotKey(.showDesktop, name: "デスクトップを表示", onNotice: onNotice)
        case .spaceLeft:
            pressHotKey(.moveLeftSpace, name: "左の操作スペースに移動", onNotice: onNotice)
        case .spaceRight:
            pressHotKey(.moveRightSpace, name: "右の操作スペースに移動", onNotice: onNotice)
        case .lockScreen:
            press(KeyCombo(keyCode: MacKey.q, modifiers: [.control, .command]))
        case .maximizeWindow:
            do {
                try WindowArranger.maximizeFrontWindow(on: displayForWindowActions())
            } catch {
                onNotice(Notice(.warning, (error as? WindowArranger.Failure)?.message ?? "ウインドウを最大化できませんでした。"))
            }
        }
    }

    /// ウインドウを広げる先のディスプレイ。並べて映しているときは、ポインターのあるディスプレイ。
    private func displayForWindowActions() -> CGDirectDisplayID {
        if combinedBoundsProvider() != nil {
            var display: CGDirectDisplayID = 0
            var count: UInt32 = 0
            if CGGetDisplaysWithPoint(currentLocation(), 1, &display, &count) == .success, count > 0 { return display }
        }
        return displayIDProvider() ?? CGMainDisplayID()
    }

    private func pressHotKey(_ hotKey: SymbolicHotKey, name: String, onNotice: (Notice) -> Void) {
        guard let combo = hotKey.combo else {
            onNotice(Notice(.warning, "Macのショートカット「\(name)」が無効になっています（システム設定 > キーボード > キーボードショートカット）。"))
            return
        }
        press(combo)
    }

    private func toggleMissionControl() {
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        DispatchQueue.main.async {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: - 解除・ロック画面

    /// ロック画面にパスワードを入力して解除を試みる。macOS がロック画面への入力を受け付けない場合は失敗する。
    func attemptUnlock(password: String, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            releaseAllLocked()
            PowerManager.wakeDisplay()
            Thread.sleep(forTimeInterval: 0.8)
            // 何かキーを押すとパスワード欄が表示される（Shift は文字を入力しない）
            postFlagsChanged(MacKey.shift, flags: .shift)
            postFlagsChanged(MacKey.shift, flags: [])
            Thread.sleep(forTimeInterval: 0.6)
            let layout = KeyboardLayoutMap.current()
            for character in password {
                if let (code, modifiers) = layout.lookup(character) {
                    postKey(code, isDown: true, flags: modifiers)
                    postKey(code, isDown: false, flags: modifiers)
                } else {
                    var chunk = String(character)
                    flushUnicode(&chunk)
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            postKey(MacKey.returnKey, isDown: true, flags: [])
            postKey(MacKey.returnKey, isDown: false, flags: [])
            queue.asyncAfter(deadline: .now() + 3) {
                completion(!LockMonitor.isScreenLocked())
            }
        }
    }

    // MARK: - 解放

    private func releaseAllLocked() {
        postPendingRelease()
        languageKeys = LanguageKeyGuard()
        stopMomentum()
        let location = currentLocation()
        for button in buttonsDown {
            let (type, cgButton): (CGEventType, CGMouseButton) = switch button {
            case .left: (.leftMouseUp, .left)
            case .right: (.rightMouseUp, .right)
            case .middle: (.otherMouseUp, .center)
            }
            if let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: cgButton) {
                post(event)
            }
        }
        buttonsDown.removeAll()
        for code in keysDown {
            postKey(code, isDown: false, flags: [])
        }
        keysDown.removeAll()
        if !heldModifiers.isEmpty {
            heldModifiers = []
            for code in [MacKey.command, MacKey.shift, MacKey.option, MacKey.control] {
                postFlagsChanged(code, flags: [])
            }
        }
    }
}
