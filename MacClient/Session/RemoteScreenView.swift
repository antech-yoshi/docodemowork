import AppKit
import AVFoundation
import RemoteCore
import SwiftUI

/// 接続ウインドウの表示の拡大率（ピンチで変える）。この Mac の表示だけを変え、接続先には何も送らない。
@MainActor
final class ScreenZoom: ObservableObject {
    /// 1 = ウインドウに合わせた大きさ
    @Published fileprivate(set) var scale: CGFloat = 1
    fileprivate weak var view: RemoteScreenView?

    var isZoomed: Bool { scale > 1.001 }

    /// ウインドウに合わせた大きさに戻す
    func reset() {
        view?.resetZoom(animated: true)
    }
}

/// 接続先の画面を表示し、その上でのマウス・トラックパッド・キーボードの操作を接続先へ送る。
struct RemoteScreen: NSViewRepresentable {
    @ObservedObject var session: RemoteSession
    let zoom: ScreenZoom

    func makeNSView(context: Context) -> RemoteScreenView {
        RemoteScreenView(session: session, zoom: zoom)
    }

    func updateNSView(_ view: RemoteScreenView, context: Context) {
        view.videoSize = session.videoSize
        view.isLive = session.isConnected
        view.refreshPointerStyle()
        view.updateCapture()
    }
}

/// ポインターは接続先の画面内の位置（正規化座標）で送り、接続先のポインターを手元のポインターに重ねる。
/// キーは仮想キーコードのまま送るので、日本語入力などは接続先の入力ソースで行われる。
final class RemoteScreenView: NSView {
    private weak var session: RemoteSession?
    private let displayLayer: AVSampleBufferDisplayLayer
    private var trackingArea: NSTrackingArea?
    private var keyMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// こちらから押下を送ったボタン・キー（離したときに対応する解放だけを送る）
    private var pressedButtons: Set<MouseButton> = []
    private var pressedKeys: Set<UInt16> = []
    private var scrolling = false
    private var swipe = FourFingerSwipeRecognizer()
    /// このMacの Mission Control などのジェスチャーを、前面のときだけ横取りする（試験的）
    private let dockSwipes = DockSwipeInterceptor()
    private var lastSwipeAt: CFTimeInterval = 0
    private var pointerStyle = MacPrefs.pointerStyle
    /// ウインドウの大きさを合わせた映像の縦横比
    private var fittedAspect: CGFloat?

    /// 映像の表示範囲（ピンチで拡大・縮小、拡大中はポインターを端に寄せると動く）
    private var viewport = ZoomViewport()
    private let zoom: ScreenZoom
    /// この画面の上の手元のポインターの位置（画面の外に出たら nil）
    private var pointerLocation: CGPoint?
    /// 拡大中、ポインターが端の帯にあるあいだ表示を動かし続けるタイマー
    private var edgePanTimer: Timer?
    private var lastEdgePanAt: CFTimeInterval = 0
    /// 端の帯の幅と、いちばん端での動く速さ（ポイント/秒）
    private static let edgeMargin: CGFloat = 40
    private static let edgePanSpeed: CGFloat = 1400

    var videoSize: CGSize? {
        didSet {
            guard videoSize != oldValue else { return }
            // 映像の形が変わったら（ディスプレイの切り替え・並べる表示）、拡大をやめる
            if let old = oldValue, let new = videoSize, old.height > 0, new.height > 0,
               abs(old.width / old.height - new.width / new.height) > 0.01 {
                viewport.reset()
                stopEdgePan()
            }
            viewport.contentSize = videoSize
            needsLayout = true
            fitWindowToVideo()
        }
    }

    var isLive = false {
        didSet {
            guard isLive != oldValue else { return }
            if isLive {
                focus()
                #if DEBUG
                runInputScriptForTesting()
                #endif
            } else {
                forgetPressed()
            }
            updateCapture()
        }
    }

    init(session: RemoteSession, zoom: ScreenZoom) {
        self.session = session
        self.zoom = zoom
        displayLayer = session.renderer.displayLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .black
        // 拡大した映像は、この画面の範囲で切り取って見せる
        layer?.masksToBounds = true
        layer?.addSublayer(displayLayer)
        zoom.view = self
        // トラックパッドの指の位置を受け取る（4本指スワイプの判定）
        allowedTouchTypes = [.indirect]
        setAccessibilityLabel("接続先の画面")
        dockSwipes.onSwipe = { [weak self] direction in self?.sendSwipe(direction) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override var acceptsFirstResponder: Bool { true }

    /// ウインドウを前に出すためのクリックは接続先に送らない（うっかり押してしまわないように）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func layout() {
        super.layout()
        viewport.bounds = bounds
        #if DEBUG
        applyTestZoomIfNeeded()
        #endif
        applyViewport(animated: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        updateCapture()
        guard let window else { return }

        // ⌘Q などをこの Mac のメニューより先に受け取るため、ウインドウに届く前のキーを見る
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let forwarded = MainActor.assumeIsolated { self?.forwardKeyIfCaptured(event) ?? false }
            return forwarded ? nil : event
        }
        let center = NotificationCenter.default
        // 別のウインドウ・アプリに移るときは、押したままのキー・ボタンを接続先で離す
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releaseAll()
                self?.updateCapture()
            }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releaseAll()
                self?.updateCapture()
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.focus()
                self?.updateCapture()
            }
        })
        focus()
    }

    // MARK: - フォーカス・ポインターの形

    /// キー入力をこの画面で受ける（文字入力欄などにフォーカスがあるときは奪わない）
    private func focus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window, window.isKeyWindow else { return }
            if window.firstResponder === self { return }
            if window.firstResponder is NSText { return }
            window.makeFirstResponder(self)
        }
    }

    func refreshPointerStyle() {
        let style = MacPrefs.pointerStyle
        guard style != pointerStyle else { return }
        pointerStyle = style
        window?.invalidateCursorRects(for: self)
    }

    /// 接続中で、このウインドウが前面にあるときだけ、このMacの4本指スワイプと全体のショートカット（⌘Tab・⌘スペースなど）を横取りする
    func updateCapture() {
        let active = isLive && NSApp.isActive && window?.isKeyWindow == true
        if active, ClientPrefs.fourFingerSwipes {
            dockSwipes.start()
        } else {
            dockSwipes.stop()
        }
        GlobalHotKeys.set(disabled: active && window?.firstResponder === self && MacPrefs.forwardCommandShortcuts, by: self)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: pointerStyle.cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - ポインター

    /// 映像が表示されている範囲（縦横比を保って中央に置かれ、拡大中ははみ出す）
    private var videoRect: CGRect { viewport.displayRect }

    private func sendPointer(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointerLocation = point
        sendPointer(at: point)
        updateEdgePan()
    }

    private func sendPointer(at point: CGPoint) {
        guard isLive, let session else { return }
        let rect = videoRect
        guard rect.width > 0, rect.height > 0 else { return }
        let position = viewport.normalized(point)
        // NSView は左下が原点、接続先の座標は左上が原点
        session.send(.pointerAbsolute(x: Float(position.x), y: Float(1 - position.y)))
    }

    override func mouseExited(with event: NSEvent) {
        // ボタンを押したまま外へ出たとき（ドラッグ）は、外でも位置が届き続ける
        guard pressedButtons.isEmpty else { return }
        pointerLocation = nil
        stopEdgePan()
    }

    override func mouseMoved(with event: NSEvent) { sendPointer(event) }
    override func mouseDragged(with event: NSEvent) { sendPointer(event) }
    override func rightMouseDragged(with event: NSEvent) { sendPointer(event) }
    override func otherMouseDragged(with event: NSEvent) { sendPointer(event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        button(.left, isDown: true, event)
    }

    override func mouseUp(with event: NSEvent) { button(.left, isDown: false, event) }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        button(.right, isDown: true, event)
    }

    override func rightMouseUp(with event: NSEvent) { button(.right, isDown: false, event) }

    override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 2: button(.middle, isDown: true, event)
        // マウスの「戻る」「進む」ボタン
        case 3: sendCombo(KeyCombo(keyCode: MacKey.leftBracket, modifiers: .command))
        case 4: sendCombo(KeyCombo(keyCode: MacKey.rightBracket, modifiers: .command))
        default: break
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { button(.middle, isDown: false, event) }
    }

    private func button(_ button: MouseButton, isDown: Bool, _ event: NSEvent) {
        guard isLive, let session else { return }
        if isDown {
            pressedButtons.insert(button)
        } else if pressedButtons.remove(button) == nil {
            return
        }
        sendPointer(event)
        session.send(.mouseButton(button, isDown: isDown, modifiers: Self.modifiers(of: event)))
    }

    private func sendCombo(_ combo: KeyCombo) {
        guard isLive else { return }
        session?.send(.keyCombo(combo))
    }

    // MARK: - スクロール

    /// トラックパッドのスクロールはフェーズ（指を置いた・離した・慣性）ごと送り、接続先でも同じ動きにする
    override func scrollWheel(with event: NSEvent) {
        guard isLive, let session else { return }
        // SwiftUI にも同じ名前の型があるので明示する
        let phase: RemoteCore.ScrollPhase
        if !event.momentumPhase.isEmpty {
            switch event.momentumPhase {
            case .began: phase = .momentumBegan
            case .changed: phase = .momentumChanged
            case .ended, .cancelled: phase = .momentumEnded
            default: return
            }
        } else if !event.phase.isEmpty {
            switch event.phase {
            case .began:
                scrolling = true
                phase = .began
            case .changed:
                guard scrolling else { return }
                phase = .changed
            case .ended, .cancelled:
                guard scrolling else { return }
                scrolling = false
                phase = .ended
            default:
                // 指を置いただけ（mayBegin）・止めているだけ（stationary）
                return
            }
        } else {
            phase = .none
        }
        // マウスのホイールは行単位なので、ポイントに直す
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        session.send(.scroll(dx: Float(event.scrollingDeltaX * scale), dy: Float(event.scrollingDeltaY * scale), phase: phase))
    }

    // MARK: - 表示の拡大（この Mac の表示だけ。接続先には送らない）

    /// 2本指のピンチで拡大・縮小する。指の下（ポインターの位置）にある場所を動かさずに大きさを変える。
    override func magnify(with event: NSEvent) {
        guard videoSize != nil else { return }
        stopEdgePan()
        let anchor = convert(event.locationInWindow, from: nil)
        viewport.zoom(to: viewport.scale * (1 + event.magnification), anchor: anchor)
        applyViewport(animated: false)
        if event.phase == .ended || event.phase == .cancelled {
            // ほぼ元の大きさまで戻したら、ぴったりウインドウに合わせる
            if viewport.scale < 1.05 {
                viewport.reset()
                applyViewport(animated: true)
            }
            // 端で寄せきったときは指の下の場所が少しずれるので、接続先のポインターを合わせ直す
            if bounds.contains(anchor) { sendPointer(at: anchor) }
        }
    }

    /// 2本指のダブルタップ（スマートズーム）で、2倍とウインドウに合わせた大きさを切り替える
    override func smartMagnify(with event: NSEvent) {
        guard videoSize != nil else { return }
        stopEdgePan()
        let anchor = convert(event.locationInWindow, from: nil)
        if viewport.isZoomed {
            viewport.reset()
        } else {
            viewport.zoom(to: 2, anchor: anchor)
        }
        applyViewport(animated: true)
        if bounds.contains(anchor) { sendPointer(at: anchor) }
    }

    func resetZoom(animated: Bool) {
        guard viewport.isZoomed else { return }
        stopEdgePan()
        viewport.reset()
        applyViewport(animated: animated)
    }

    /// 映像の層を、いまの表示範囲に置く
    private func applyViewport(animated: Bool) {
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.2)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        displayLayer.frame = viewport.displayRect
        CATransaction.commit()
        if zoom.scale != viewport.scale { zoom.scale = viewport.scale }
    }

    /// 拡大中にポインターが端の帯へ入ったら、その向きへ表示を動かし始める
    private func updateEdgePan() {
        guard edgePanVelocity() != .zero else {
            stopEdgePan()
            return
        }
        guard edgePanTimer == nil else { return }
        lastEdgePanAt = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepEdgePan() }
        }
        RunLoop.main.add(timer, forMode: .common)
        edgePanTimer = timer
    }

    private func edgePanVelocity() -> CGVector {
        guard viewport.isZoomed, var point = pointerLocation, window?.isKeyWindow == true else { return .zero }
        if !pressedButtons.isEmpty {
            // ドラッグ中は画面の外まで行っても、いちばん端にいるものとして動かす（ウインドウを運ぶときなど）
            point.x = min(max(point.x, bounds.minX), bounds.maxX - 0.5)
            point.y = min(max(point.y, bounds.minY), bounds.maxY - 0.5)
        }
        let margin = min(Self.edgeMargin, bounds.width / 6, bounds.height / 6)
        return viewport.edgePanVelocity(at: point, margin: margin, maxSpeed: Self.edgePanSpeed)
    }

    private func stepEdgePan() {
        let now = CACurrentMediaTime()
        let elapsed = min(now - lastEdgePanAt, 0.05)
        lastEdgePanAt = now
        let velocity = edgePanVelocity()
        guard velocity != .zero, let point = pointerLocation else {
            stopEdgePan()
            return
        }
        viewport.pan(dx: velocity.dx * elapsed, dy: velocity.dy * elapsed)
        applyViewport(animated: false)
        // 手元のポインターは止まっていても、その下の映像が動いたので、接続先のポインターも合わせる
        sendPointer(at: point)
    }

    private func stopEdgePan() {
        edgePanTimer?.invalidate()
        edgePanTimer = nil
    }

    // MARK: - 4本指スワイプ

    override func touchesBegan(with event: NSEvent) { trackSwipe(event) }
    override func touchesMoved(with event: NSEvent) { trackSwipe(event) }
    override func touchesEnded(with event: NSEvent) { trackSwipe(event) }
    override func touchesCancelled(with event: NSEvent) { swipe.reset() }

    /// このMacのトラックパッドで4本指スワイプしたら、接続先で Mission Control・操作スペースの切り替えをする。
    /// このMac側で同じジェスチャーがオンだと macOS が先に受け取るので、ここには届かない（システム設定でオフにしてもらう）。
    private func trackSwipe(_ event: NSEvent) {
        let touches = event.touches(matching: .touching, in: self).map {
            FourFingerSwipeRecognizer.Point(x: Double($0.normalizedPosition.x), y: Double($0.normalizedPosition.y))
        }
        guard let direction = swipe.update(touches) else { return }
        sendSwipe(direction)
    }

    /// 4本指スワイプの向きに応じて、接続先でシステム操作をする
    private func sendSwipe(_ direction: SwipeDirection) {
        guard isLive, ClientPrefs.fourFingerSwipes else { return }
        // 同じスワイプを指の動きとイベントタップの両方で受け取ったときは1回だけ送る
        let now = CACurrentMediaTime()
        guard now - lastSwipeAt > 0.6 else { return }
        lastSwipeAt = now
        let action: SystemAction?
        switch direction {
        // 指を左へ払う＝右隣の操作スペースへ（macOS のトラックパッドと同じ向き）
        case .left: action = .spaceRight
        case .right: action = .spaceLeft
        case .up: action = .missionControl
        case .down: action = ClientPrefs.fourFingerDownAction.systemAction
        }
        if let action { session?.send(.systemAction(action)) }
    }

    // MARK: - キーボード

    /// この画面がキー入力を受けているときだけ接続先へ送る。送ったら true（この Mac では処理しない）。
    private func forwardKeyIfCaptured(_ event: NSEvent) -> Bool {
        guard isLive, let window, event.window === window, window.isKeyWindow, window.firstResponder === self else { return false }
        if event.type != .flagsChanged, event.modifierFlags.contains(.command), !MacPrefs.forwardCommandShortcuts {
            return false
        }
        forwardKey(event)
        return true
    }

    private func forwardKey(_ event: NSEvent) {
        guard let session else { return }
        let code = event.keyCode
        switch event.type {
        case .flagsChanged:
            // Caps Lock と fn は押下状態を送らない（文字キーの修飾フラグとして伝わる）
            guard let isDown = MacKey.isModifierKeyDown(code, eventFlags: event.modifierFlags.rawValue) else { return }
            session.send(.key(code: code, isDown: isDown, modifiers: []))
            if !isDown, MacKey.modifierFlag(for: code) == .command {
                // ⌘ を押している間に離したキーは keyUp が届かないことがあるので、⌘ を離したときにまとめて離す
                for key in pressedKeys {
                    session.send(.key(code: key, isDown: false, modifiers: []))
                }
                pressedKeys.removeAll()
            }
        case .keyDown:
            // 押し続けたときの繰り返しもそのまま送る（接続先では自動で繰り返されない）
            pressedKeys.insert(code)
            session.send(.key(code: code, isDown: true, modifiers: Self.modifiers(of: event)))
        case .keyUp:
            guard pressedKeys.remove(code) != nil else { return }
            session.send(.key(code: code, isDown: false, modifiers: Self.modifiers(of: event)))
        default:
            break
        }
    }

    /// NSEvent の修飾フラグは KeyModifiers とビット配置が同じ
    private static func modifiers(of event: NSEvent) -> KeyModifiers {
        KeyModifiers(rawValue: UInt32(truncatingIfNeeded: event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue))
    }

    /// 押したままのキー・ボタン・修飾キーを接続先ですべて離す
    private func releaseAll() {
        forgetPressed()
        pointerLocation = nil
        stopEdgePan()
        guard isLive else { return }
        session?.send(.releaseAll)
    }

    private func forgetPressed() {
        pressedButtons.removeAll()
        pressedKeys.removeAll()
        scrolling = false
    }

    // MARK: - 開発版の自動確認

    #if DEBUG
    private var ranInputScript = false
    private var appliedTestZoom = false

    /// 最初の映像が届いたら、画面の中央で決まった倍率に拡大する（-testZoom 2.5。ピンチの代わり）
    private func applyTestZoomIfNeeded() {
        guard !appliedTestZoom, MacTestHooks.zoomScale > 1, viewport.contentSize != nil, bounds.width > 0, bounds.height > 0 else { return }
        appliedTestZoom = true
        viewport.zoom(to: MacTestHooks.zoomScale, anchor: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    /// 映像の上の決まった位置で、クリック・ドラッグ・スクロール・キー入力を順に送る（-testInputScript YES）。
    /// 実際のイベントと同じ処理を通すため、NSEvent を作ってこの画面の受け口に渡す。
    private func runInputScriptForTesting() {
        guard MacTestHooks.inputScript, !ranInputScript else { return }
        ranInputScript = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            await self?.playInputScript()
        }
    }

    private func playInputScript() async {
        guard let window else { return }
        func location(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            let rect = videoRect
            return convert(NSPoint(x: rect.minX + rect.width * x, y: rect.maxY - rect.height * y), to: nil)
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: location(x, y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        func scroll(_ dy: Int32, phase: Int64) -> NSEvent? {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: 0, wheel3: 0)
            event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event?.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            return event.flatMap(NSEvent.init(cgEvent:))
        }
        func key(_ code: UInt16, down: Bool, flags: UInt64 = 0, type: CGEventType? = nil) -> NSEvent? {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            if let type { event?.type = type }
            event?.flags = CGEventFlags(rawValue: flags)
            return event.flatMap(NSEvent.init(cgEvent:))
        }
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

        // 1. 移動して左クリック、右クリック
        mouseMoved(with: mouse(.mouseMoved, 0.25, 0.25))
        await pause(0.3)
        mouseDown(with: mouse(.leftMouseDown, 0.25, 0.25))
        mouseUp(with: mouse(.leftMouseUp, 0.25, 0.25))
        await pause(0.3)
        rightMouseDown(with: mouse(.rightMouseDown, 0.5, 0.5))
        rightMouseUp(with: mouse(.rightMouseUp, 0.5, 0.5))
        await pause(4)
        // 2. ドラッグ
        mouseDown(with: mouse(.leftMouseDown, 0.3, 0.6))
        for x in stride(from: 0.35, through: 0.7, by: 0.05) {
            mouseDragged(with: mouse(.leftMouseDragged, x, 0.6))
            await pause(0.05)
        }
        mouseUp(with: mouse(.leftMouseUp, 0.7, 0.6))
        await pause(4)
        // 3. トラックパッドのスクロール（指を置く → 動かす → 離す）
        for (dy, phase) in [(Int32(12), Int64(1)), (24, 2), (24, 2), (0, 4)] {
            if let event = scroll(dy, phase: phase) { scrollWheel(with: event) }
            await pause(0.05)
        }
        await pause(4)
        // 4. キー：a、⌘C（左 ⌘ の押下・解放は左右を区別するビット 0x08 付き）
        for event in [key(MacKey.a, down: true), key(MacKey.a, down: false)].compactMap({ $0 }) { forwardKey(event) }
        let command: UInt64 = 0x0010_0108
        for event in [
            key(MacKey.command, down: true, flags: command, type: .flagsChanged),
            key(MacKey.c, down: true, flags: command),
            key(MacKey.c, down: false, flags: command),
            key(MacKey.command, down: false, flags: 0x100, type: .flagsChanged),
        ].compactMap({ $0 }) {
            forwardKey(event)
        }
        await pause(4)
        // 5. 最後の位置
        mouseMoved(with: mouse(.mouseMoved, 0.75, 0.75))
        await pause(4)
        // 6. ウインドウを閉じる（閉じると切断する）
        window.performClose(nil)
    }
    #endif

    // MARK: - ウインドウの大きさ

    /// 映像の縦横比が変わったら（最初の映像・ディスプレイの切り替え）、ウインドウを映像の形に合わせる。
    /// 初回は画面に収まる最大の大きさ、以降はいまの幅を保つ。
    private func fitWindowToVideo() {
        guard let size = videoSize, size.width > 0, size.height > 0,
              let window, !window.styleMask.contains(.fullScreen),
              let screen = window.screen ?? NSScreen.main,
              bounds.width > 0, bounds.height > 0
        else { return }
        let aspect = size.width / size.height
        if let fittedAspect, abs(fittedAspect - aspect) < 0.01 { return }
        let isFirst = fittedAspect == nil
        fittedAspect = aspect

        // タイトルバー・ツールバーの分
        let chrome = CGSize(width: window.frame.width - bounds.width, height: window.frame.height - bounds.height)
        let visible = screen.visibleFrame
        let limit = CGSize(width: visible.width - chrome.width - 24, height: visible.height - chrome.height - 24)
        var content: CGSize
        if isFirst {
            content = AVMakeRect(aspectRatio: size, insideRect: CGRect(origin: .zero, size: limit)).size
        } else {
            content = CGSize(width: bounds.width, height: bounds.width / aspect)
            if content.height > limit.height {
                content = CGSize(width: limit.height * aspect, height: limit.height)
            }
        }
        var frame = window.frame
        frame.size = CGSize(width: (content.width + chrome.width).rounded(), height: (content.height + chrome.height).rounded())
        if isFirst {
            frame.origin = CGPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
        } else {
            // 左上の位置を保つ
            frame.origin.y = window.frame.maxY - frame.height
        }
        window.setFrame(window.constrainFrameRect(frame, to: screen), display: true, animate: !isFirst)
    }
}
