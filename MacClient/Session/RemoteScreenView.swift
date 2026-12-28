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
    /// 映す映像の番号（0 がいつもの映像。1 以降は、接続先のディスプレイごとに開いたウインドウ）
    let stream: Int
    let screens: ScreenGroup

    func makeNSView(context: Context) -> RemoteScreenView {
        RemoteScreenView(session: session, zoom: zoom, stream: stream, screens: screens)
    }

    func updateNSView(_ view: RemoteScreenView, context: Context) {
        view.videoSize = session.videoSize(forStream: stream)
        view.updateCanvas()
        view.isLive = session.isConnected
        view.refreshPointerStyle()
        view.updateCapture()
    }
}

/// ポインターは接続先の画面内の位置（正規化座標）で送り、接続先のポインターを手元のポインターに重ねる。
/// キーは仮想キーコードのまま送るので、日本語入力などは接続先の入力ソースで行われる。
///
/// 接続先のディスプレイごとにウインドウを分けて映すときは、ウインドウごとにこの画面を1つずつ置く（映像の番号が違う）。
/// 同じ接続のウインドウどうしは1つの机のように扱い、ポインターはどのウインドウの上でも届き、
/// ドラッグは押し始めたウインドウから別のウインドウへ続けられる。
///
/// 「並べる」で、ディスプレイごとの映像を1つのウインドウに並べて映すときは、元のウインドウ（映像 0 番）のこの画面に
/// ほかの映像の層も足し、選んだ並べ方（左右・上下・大小）で置く。ポインターは、いちばん近いディスプレイの中の位置として送る。
final class RemoteScreenView: NSView {
    /// 映している映像の番号
    let stream: Int
    private weak var session: RemoteSession?
    /// 同じ接続のウインドウたち
    private weak var screens: ScreenGroup?
    private let displayLayer: AVSampleBufferDisplayLayer
    private var trackingArea: NSTrackingArea?
    private var keyMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// こちらから押下を送ったボタン・キー（離したときに対応する解放だけを送る）
    private var pressedButtons: Set<MouseButton> = []
    private var pressedKeys: Set<UInt16> = []
    /// ボタンを押したままポインターが同じ接続の別のウインドウの映像へ移ったとき、その画面
    /// （ドラッグの位置を、そちらの映像の上の位置として送る）
    private weak var dragScreen: RemoteScreenView?
    /// キーウインドウでないあいだに、ポインターの形をこちらで変えたか
    private var changedCursor = false
    private var scrolling = false
    private var swipe = FourFingerSwipeRecognizer()
    /// このMacの Mission Control などのジェスチャーを、前面のときだけ横取りする（試験的）
    private let dockSwipes = DockSwipeInterceptor()
    private var lastSwipeAt: CFTimeInterval = 0
    private var pointerStyle = MacPrefs.pointerStyle
    /// ウインドウの大きさを合わせた映像の縦横比
    private var fittedAspect: CGFloat?
    /// ウインドウを分けているあいだに最初の映像が届いた（ウインドウの大きさは、まだこの画面では合わせていない）
    private var fittedWhileSplit = false

    /// 「並べる」で、ディスプレイごとの映像を1つのウインドウに並べて映しているときの置き方（映像 0 番の画面だけ。ふだんは nil）
    private var canvas: DisplayCanvas?
    /// 並べているディスプレイ（映像の番号の順）
    private var canvasDisplays: [UInt32] = []
    /// 並べて映すために、この画面に足したほかの映像の層（映像の番号ごと）
    private var canvasLayers: [Int: AVSampleBufferDisplayLayer] = [:]
    /// 大小に並べるときに大きく映すディスプレイ（接続先ごとに覚える）
    private lazy var canvasFocus: UInt32? = session.flatMap { MacPrefs.canvasFocus(for: $0.host.id) }
    /// 全画面に入る・出るあいだ（画面の大きさが決まるまで、並べ方を決め直さない）
    private var inFullScreenTransition = false
    /// 左ボタンを押した場所のディスプレイ（大小に並べているとき、別のディスプレイの上で離したら、そちらを大きく映す）
    private var pressedOnDisplay: UInt32?
    /// 小さく映していたディスプレイを押して大きくした時刻（直後のダブルクリックの2回目は送らない）
    private var enlargedAt: CFTimeInterval = 0
    /// 「押すと大きく映す」のツールチップを付けた範囲（変わったときだけ付け直す）
    private var toolTipRects: [CGRect] = []
    /// 並べる表示にする前のウインドウの場所（1枚の表示に戻したときに戻す）
    private var frameBeforeCanvas: CGRect?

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
            // 並べて映しているあいだは、並べた全体が中身（映像 0 番の大きさでは変わらない）
            guard canvas == nil else { return }
            contentChanged(from: oldValue)
        }
    }

    /// 映す中身の大きさ（並べて映しているときは、並べた全体）
    private var contentSize: CGSize? { canvas?.size ?? videoSize }

    /// 中身の大きさが変わったら、表示範囲とウインドウの形を合わせる。
    /// 形が変わったら（ディスプレイの切り替え・並べる表示・並べ方の変更）、拡大をやめる。
    /// - Parameter keepingArea: ウインドウの広さを保って形だけを合わせる（並べ方を変えたとき。幅を保つと細長くなりすぎるため）
    private func contentChanged(from old: CGSize?, animated: Bool = false, keepingArea: Bool = false) {
        let new = contentSize
        if let old, let new, old.height > 0, new.height > 0, abs(old.width / old.height - new.width / new.height) > 0.01 {
            viewport.reset()
            stopEdgePan()
        }
        viewport.contentSize = new
        applyViewport(animated: animated)
        needsLayout = true
        fitWindowToVideo(keepingArea: keepingArea)
    }

    var isLive = false {
        didSet {
            guard isLive != oldValue else { return }
            if isLive {
                focus()
                #if DEBUG
                runInputScriptForTesting()
                runSplitScriptForTesting()
                runProbeForTesting()
                runCanvasScriptForTesting()
                #endif
            } else {
                forgetPressed()
            }
            updateCapture()
        }
    }

    init(session: RemoteSession, zoom: ScreenZoom, stream: Int, screens: ScreenGroup) {
        self.session = session
        self.zoom = zoom
        self.stream = stream
        self.screens = screens
        displayLayer = session.renderer(forStream: stream).displayLayer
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

    /// ウインドウを前に出すためのクリックは接続先に送らない（うっかり押してしまわないように）。
    /// 同じ接続のほかのウインドウを使っている最中で、ウインドウを並べて置いてあるときだけは、そのまま送る
    /// （接続先のディスプレイを行き来するのと同じ）。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        screens?.acceptsFirstMouse(for: self) ?? false
    }

    override func layout() {
        super.layout()
        viewport.bounds = bounds
        #if DEBUG
        applyTestZoomIfNeeded()
        #endif
        applyViewport(animated: false)
        // 全画面では、この画面の形に合わせて並べ方を決める
        if window?.styleMask.contains(.fullScreen) == true { updateCanvas() }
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
        guard let window else {
            screens?.unregister(self)
            return
        }
        // ディスプレイごとのウインドウが、タブとして1つのウインドウにまとめられないようにする
        window.tabbingMode = .disallowed

        // ⌘Q などをこの Mac のメニューより先に受け取るため、ウインドウに届く前のキーを見る
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let forwarded = MainActor.assumeIsolated { self?.forwardKeyIfCaptured(event) ?? false }
            return forwarded ? nil : event
        }
        let center = NotificationCenter.default
        // 別のウインドウ・アプリに移るときは、押したままのキー・ボタンを接続先で離す
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.screens?.noteResignedKey(self)
                self.releaseAll()
                self.updateCapture()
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
        if stream == 0 {
            // 並べ方を変えたとき（どのウインドウのメニューからでも）
            observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateCanvas() }
            })
            // 全画面に入る・出る・別の画面へ移ったときは、映せる範囲の形が変わるので、並べ方を決め直す
            for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.inFullScreenTransition = true }
                })
            }
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.inFullScreenTransition = false
                        self?.updateCanvas()
                    }
                })
            }
            observers.append(center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateCanvas() }
            })
        }
        focus()
        screens?.register(self)
        // 映像の大きさが、ウインドウに入る前に届いていたとき
        DispatchQueue.main.async { [weak self] in self?.fitWindowToVideo() }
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
        // 同じ接続のほかのウインドウが前面のときも、ポインターの動きを受け取る（接続先へ送るかどうかは acceptsHover で決める）
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - ポインター

    /// 映像が表示されている範囲（縦横比を保って中央に置かれ、拡大中ははみ出す）
    private var videoRect: CGRect { viewport.displayRect }

    /// このウインドウか、同じ接続のほかのウインドウ（ディスプレイごとに分けたウインドウ）が前面にあるか
    private var isSessionFrontmost: Bool {
        guard let window else { return false }
        if window.isKeyWindow { return true }
        return NSApp.isActive && screens?.containsKeyWindow == true
    }

    /// ポインターを動かしただけの位置を接続先へ送るか。
    /// 同じ接続のほかのウインドウが前面のときも送る（接続先のディスプレイを行き来するように、ウインドウのあいだを動ける）。
    private func acceptsHover(_ event: NSEvent) -> Bool {
        guard let window else { return false }
        if window.isKeyWindow { return true }
        guard NSApp.isActive, screens?.containsKeyWindow == true else { return false }
        // 後ろに回っているウインドウでは、ほかのウインドウに隠れていない所だけ
        let point = (event.window ?? window).convertPoint(toScreen: event.locationInWindow)
        return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    /// - Parameter dragging: ボタンを押したまま動かしているか（離す瞬間も含む）。省くと、押しているボタンがあるかで決める
    private func sendPointer(_ event: NSEvent, dragging: Bool? = nil) {
        if dragging ?? !pressedButtons.isEmpty, routeDrag(event) { return }
        let point = convert(event.locationInWindow, from: nil)
        pointerLocation = point
        sendPointer(at: point)
        updateEdgePan()
    }

    private func sendPointer(at point: CGPoint) {
        guard isLive, let session else { return }
        let rect = videoRect
        guard rect.width > 0, rect.height > 0 else { return }
        if canvas != nil {
            // 並べて映しているときは、いちばん近いディスプレイの中の位置として送る
            // （ディスプレイのあいだ・まわりでは、そのディスプレイの端。ドラッグでディスプレイをまたいでも途切れない）
            guard let target = canvasTarget(at: point) else { return }
            session.sendPointer(displayID: target.id, x: target.position.x, y: target.position.y)
            return
        }
        let position = viewport.normalized(point)
        // NSView は左下が原点、接続先の座標は左上が原点
        session.sendPointer(stream: stream, x: position.x, y: 1 - position.y)
    }

    /// ボタンを押したまま、ポインターが同じ接続の別のウインドウの映像の上へ出たら、位置をそのウインドウの映像の上として送る
    /// （接続先のディスプレイをまたいで、ウインドウやファイルを運べる）。別のウインドウへ送ったら true。
    ///
    /// ドラッグのあいだのイベントは、押し始めたウインドウのこの画面に届き続けるので、ここで行き先を選ぶ。
    private func routeDrag(_ event: NSEvent) -> Bool {
        guard let screens, screens.hasSeveralWindows, let window = event.window ?? window else {
            dragScreen = nil
            return false
        }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let current = dragScreen ?? self
        // どの映像の上でもない（タイトルバー・デスクトップ・ほかのアプリの上）あいだは、直前の映像の端にとどめる
        let target = screens.screen(atScreenPoint: point) ?? current
        if target !== current {
            // 入った先のウインドウを前に出して、運んでいるものが見えるようにする
            // （キー入力を受けるウインドウは、ボタンを離すまで変えない。変えると、押したままのボタンを離してしまう）
            target.window?.orderFront(nil)
            if target !== self {
                pointerLocation = nil
                stopEdgePan()
            }
        }
        dragScreen = target === self ? nil : target
        guard target !== self else { return false }
        target.sendPointer(atScreenPoint: point)
        return true
    }

    /// 同じ接続の別のウインドウから続いているドラッグの位置を、この画面の映像の上の位置として送る
    private func sendPointer(atScreenPoint point: NSPoint) {
        guard let window else { return }
        sendPointer(at: convert(window.convertPoint(fromScreen: point), from: nil))
    }

    /// ドラッグを別のウインドウの上で終えたら、そのウインドウを前面にする（キー入力もそちらで受ける）
    private func finishDrag() {
        guard let target = dragScreen else { return }
        dragScreen = nil
        target.window?.makeKeyAndOrderFront(nil)
    }

    override func mouseExited(with event: NSEvent) {
        if changedCursor {
            changedCursor = false
            if window?.isKeyWindow != true { NSCursor.arrow.set() }
        }
        // ボタンを押したまま外へ出たとき（ドラッグ）は、外でも位置が届き続ける
        guard pressedButtons.isEmpty else { return }
        pointerLocation = nil
        stopEdgePan()
    }

    override func mouseMoved(with event: NSEvent) {
        guard acceptsHover(event) else { return }
        if window?.isKeyWindow != true {
            // キーウインドウでないあいだは macOS がポインターの形を合わせないので、こちらで合わせる
            pointerStyle.cursor.set()
            changedCursor = true
        }
        sendPointer(event)
    }

    override func mouseDragged(with event: NSEvent) { sendPointer(event) }
    override func rightMouseDragged(with event: NSEvent) { sendPointer(event) }
    override func otherMouseDragged(with event: NSEvent) { sendPointer(event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if enlargeIfSmall(event) { return }
        pressedOnDisplay = canvasTarget(at: convert(event.locationInWindow, from: nil))?.id
        button(.left, isDown: true, event)
    }

    override func mouseUp(with event: NSEvent) {
        let pressedOn = pressedOnDisplay
        pressedOnDisplay = nil
        let sent = pressedButtons.contains(.left)
        button(.left, isDown: false, event)
        // 大小に並べているとき、大きいディスプレイから小さいディスプレイへ運んで離したら、運んだ先を大きく映す
        // （ウインドウを別のディスプレイへ移したら、移した先がそのまま大きく見えるように）
        guard sent, let focus = canvas?.focus, let pressedOn,
              let released = canvasTarget(at: convert(event.locationInWindow, from: nil))?.id,
              released != pressedOn, released != focus
        else { return }
        // 離したことが接続先で済んでから大きくする
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.enlarge(released) }
    }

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
        // 押した位置は、必ずこの画面の上。離した位置は、ドラッグの続きとして別のウインドウの上のこともある
        sendPointer(event, dragging: !isDown)
        session.send(.mouseButton(button, isDown: isDown, modifiers: Self.modifiers(of: event)))
        if !isDown, pressedButtons.isEmpty { finishDrag() }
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
        guard contentSize != nil else { return }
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
        guard contentSize != nil else { return }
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
        if let canvas {
            let shown = viewport.displayRect
            for (index, id) in canvasDisplays.enumerated() {
                guard let tile = canvas.tiles.first(where: { $0.id == id }),
                      let tileLayer = index == 0 ? displayLayer : canvasLayers[index]
                else { continue }
                tileLayer.frame = Self.viewRect(of: tile.frame, in: shown, canvasSize: canvas.size)
            }
        } else if displayLayer.superlayer === layer {
            // ディスプレイごとのウインドウの映像の層は、並べる表示の画面へ移ったあとは動かさない
            displayLayer.frame = viewport.displayRect
        }
        CATransaction.commit()
        if zoom.scale != viewport.scale { zoom.scale = viewport.scale }
        updateToolTips()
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
        guard viewport.isZoomed, var point = pointerLocation, isSessionFrontmost else { return .zero }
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
        dragScreen = nil
        pressedOnDisplay = nil
        scrolling = false
    }

    // MARK: - 並べて映す（「並べる」で、ディスプレイごとの映像を1つのウインドウに並べる）

    /// 並べて映す置き方を、いまの状態（受け取っている映像・並べ方の設定・手元の画面の形）に合わせる
    func updateCanvas(animated: Bool = false) {
        guard stream == 0, !inFullScreenTransition else { return }
        // 1枚の表示に戻ったら（ウインドウを分ける表示から戻ったときなど）、並べる前の場所はもう使わない
        if canvas == nil, session?.preferredLayout == .single { frameBeforeCanvas = nil }
        var next: DisplayCanvas?
        var displays: [UInt32] = []
        if let session, let composed = session.composedDisplays, composed.count > 1, let status = session.hostStatus {
            let items = composed.compactMap { id -> DisplayCanvas.Display? in
                guard let info = status.displays.first(where: { $0.id == id }) else { return nil }
                return DisplayCanvas.Display(
                    id: id, size: CGSize(width: info.width, height: info.height),
                    origin: CGPoint(x: info.x ?? 0, y: info.y ?? 0)
                )
            }
            if items.count == composed.count {
                next = DisplayCanvas.layout(
                    items, arrangement: MacPrefs.canvasArrangement, focus: canvasFocus, container: arrangementContainer
                )
                displays = next == nil ? [] : composed
            }
        }
        guard next != canvas || displays != canvasDisplays else { return }
        let old = contentSize
        let entering = canvas == nil && next != nil
        let leaving = canvas != nil && next == nil
        if entering, frameBeforeCanvas == nil {
            // 1枚の表示に戻したときに戻せるよう、いまの場所を覚える（全画面・ウインドウを分けているあいだは覚えない。
            // 並べる → 分ける → 並べる と行き来したときは、最初に並べる前の場所を覚えたままにする）
            frameBeforeCanvas = window.flatMap { window in
                hasFittedWindow && !window.styleMask.contains(.fullScreen) && screens?.isSplit != true ? window.frame : nil
            }
        }
        canvas = next
        canvasDisplays = displays
        attachCanvasLayers()
        screens?.noteCanvas(next)
        if leaving, session?.preferredLayout == .single, restoreFrameBeforeCanvas() {
            viewport.contentSize = contentSize
            applyViewport(animated: false)
            needsLayout = true
            return
        }
        if leaving, session?.preferredLayout == .separate {
            // ウインドウを分ける表示へ移るときは、置き場所と大きさを ScreenGroup に任せる
            // （ここで大きさを変えると、それが分ける前の場所として覚えられ、並べる表示に戻したときに小さくなる）
            viewport.reset()
            stopEdgePan()
            if let size = videoSize, size.width > 0, size.height > 0 { fittedAspect = size.width / size.height }
            viewport.contentSize = contentSize
            applyViewport(animated: false)
            needsLayout = true
            return
        }
        if leaving { frameBeforeCanvas = nil }
        contentChanged(from: old, animated: animated, keepingArea: true)
    }

    /// 並べる表示から1枚の表示に戻したとき、並べる前のウインドウの場所へ戻す。戻したら true
    private func restoreFrameBeforeCanvas() -> Bool {
        defer { frameBeforeCanvas = nil }
        guard let frame = frameBeforeCanvas, let window, !window.styleMask.contains(.fullScreen),
              let size = videoSize, size.width > 0, size.height > 0
        else { return false }
        viewport.reset()
        stopEdgePan()
        fittedAspect = size.width / size.height
        fittedWhileSplit = false
        window.setFrame(frame, display: true, animate: true)
        // 戻した形と映像の形が合わなければ（並べているあいだにディスプレイが変わったときなど）、映像に合わせ直す
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, canvas == nil else { return }
            refitWindowIfNeeded()
        }
        return true
    }

    /// 並べ方が自動のとき、左右と上下のどちらにするかを決めるための、映せる範囲の大きさ。
    /// 全画面ではこの画面の大きさ。ウインドウでは、ウインドウを広げられるいっぱいの大きさ
    /// （ウインドウは並べた形に合わせて大きさを変えるので、いまのウインドウの形では決めない）。
    private var arrangementContainer: CGSize {
        guard let window, !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main,
              bounds.width > 0, bounds.height > 0
        else { return bounds.size }
        let chrome = CGSize(width: window.frame.width - bounds.width, height: window.frame.height - bounds.height)
        let visible = screen.visibleFrame
        return CGSize(width: visible.width - chrome.width - 24, height: visible.height - chrome.height - 24)
    }

    /// 並べて映すほかの映像の層を、この画面に足す・外す
    private func attachCanvasLayers() {
        guard let session, let root = layer else { return }
        var wanted: [Int: AVSampleBufferDisplayLayer] = [:]
        if canvas != nil {
            for index in canvasDisplays.indices where index > 0 {
                wanted[index] = session.renderer(forStream: index).displayLayer
            }
        }
        // ディスプレイごとのウインドウへ移った層には触らない
        for (index, old) in canvasLayers where wanted[index] !== old && old.superlayer === root {
            old.removeFromSuperlayer()
        }
        for added in wanted.values where added.superlayer !== root {
            root.addSublayer(added)
        }
        canvasLayers = wanted
        // ディスプレイのあいだと、まわりの余白を、映像の黒と見分けられる色にする
        root.backgroundColor = canvas == nil ? .black : NSColor(white: 0.17, alpha: 1).cgColor
    }

    /// 並べた全体（キャンバス。左上が原点）の中の範囲を、この画面の中の範囲（左下が原点）に直す
    private static func viewRect(of frame: CGRect, in shown: CGRect, canvasSize: CGSize) -> CGRect {
        let sx = shown.width / canvasSize.width
        let sy = shown.height / canvasSize.height
        return CGRect(x: shown.minX + frame.minX * sx, y: shown.maxY - frame.maxY * sy, width: frame.width * sx, height: frame.height * sy)
    }

    /// 並べて映しているとき、画面の上の点（左下が原点）にいちばん近いディスプレイと、その中の位置（幅・高さに対する割合。左上が原点）
    private func canvasTarget(at point: CGPoint) -> (id: UInt32, position: CGPoint)? {
        guard let canvas else { return nil }
        let shown = viewport.displayRect
        guard shown.width > 0, shown.height > 0 else { return nil }
        return canvas.locate(CGPoint(
            x: (point.x - shown.minX) / shown.width * canvas.size.width,
            y: (shown.maxY - point.y) / shown.height * canvas.size.height
        ))
    }

    /// 大小に並べているとき、小さく映しているディスプレイを押したら、並ぶ場所はそのままで、そのディスプレイを大きく映す
    /// （押したことは接続先へ送らない）
    private func enlargeIfSmall(_ event: NSEvent) -> Bool {
        guard let focus = canvas?.focus else { return false }
        // 大きくした直後のダブルクリックの2回目は、大きさが変わったあとの、ねらいと違うところを押してしまわないように送らない
        if event.clickCount > 1, CACurrentMediaTime() - enlargedAt < NSEvent.doubleClickInterval { return true }
        guard let target = canvasTarget(at: convert(event.locationInWindow, from: nil)), target.id != focus else { return false }
        enlarge(target.id)
        return true
    }

    /// 大小に並べているとき、そのディスプレイを大きく映す
    private func enlarge(_ displayID: UInt32) {
        guard let session, let focus = canvas?.focus, focus != displayID, canvasDisplays.contains(displayID) else { return }
        enlargedAt = CACurrentMediaTime()
        resetZoom(animated: false)
        canvasFocus = displayID
        updateCanvas(animated: true)
        MacPrefs.setCanvasFocus(displayID, for: session.host.id)
    }

    /// 大小に並べているとき、小さく映しているディスプレイに「押すと大きく映す」と出す
    private func updateToolTips() {
        var rects: [CGRect] = []
        // 拡大しているあいだは出さない（表示が動くたびに付け直さないように）
        if let canvas, let focus = canvas.focus, !viewport.isZoomed {
            let shown = viewport.displayRect
            rects = canvas.tiles
                .filter { $0.id != focus }
                .map { Self.viewRect(of: $0.frame, in: shown, canvasSize: canvas.size).intersection(bounds) }
                .filter { !$0.isNull && !$0.isEmpty }
        }
        guard rects != toolTipRects else { return }
        toolTipRects = rects
        removeAllToolTips()
        for rect in rects { addToolTip(rect, owner: self, userData: nil) }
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
        guard MacTestHooks.inputScript, stream == 0, !ranInputScript else { return }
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
        func describe(_ label: String) {
            let size = videoSize.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-"
            let windows = NSApp.orderedWindows.filter(\.isVisible).map(\.title)
            MacTestHooks.log("input: \(label) video=\(size) layout=\(session?.preferredLayout.rawValue ?? "-") frame=\(NSStringFromRect(window.frame)) windows=\(windows)")
        }

        describe("start")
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
        describe("last position")
        await pause(4)
        // 6. ウインドウを閉じる（閉じると切断する）
        describe("closing")
        window.performClose(nil)
    }

    private var ranProbe = false

    /// 操作を一切送らずに、映し方を 1枚 → 並べる → ディスプレイごとにウインドウを分ける → 1枚 の順に切り替えて、
    /// それぞれの映像が届くのを確かめる（-testProbe YES）。本物の画面を映すホストにつないで確かめるときに使う。
    private func runProbeForTesting() {
        guard let mode = MacTestHooks.probe, stream == 0, !ranProbe else { return }
        ranProbe = true
        Task { @MainActor [weak self] in await self?.playProbe(mode: mode) }
    }

    private func playProbe(mode: String) async {
        do {
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            func wait(_ condition: () -> Bool) async -> Bool {
                for _ in 0..<40 {
                    if condition() { return true }
                    await pause(0.5)
                }
                return condition()
            }
            guard let session, let screens else { return }
            func report(_ label: String) {
                let count = session.separateDisplays?.count ?? 1
                let streams = (0..<count).map { index -> String in
                    let size = session.videoSize(forStream: index).map { "\(Int($0.width))x\(Int($0.height))" } ?? "-"
                    return "\(index):\(size) \(String(format: "%.0f", session.stats.framesPerSecond(forStream: index)))fps"
                }
                let status = session.hostStatus
                let displays = status?.displays.map { "\($0.id):\($0.width)x\($0.height)@\($0.x ?? 0),\($0.y ?? 0)" } ?? []
                let windows = screens.screens.map { "\($0.stream):\($0.window.map { NSStringFromRect($0.frame) } ?? "-")" }
                MacTestHooks.log("probe: \(label) canvas=\(self.canvas?.placement.rawValue ?? "nil") streams=[\(streams.joined(separator: ", "))] active=\(status?.activeDisplayID ?? 0) showsAll=\(status?.showsAllDisplays == true) separate=\(session.separateDisplays.map(String.init(describing:)) ?? "nil") recording=\(status?.screenRecordingGranted == true) displays=\(displays) windows=\(windows)")
            }

            guard await wait({ self.videoSize != nil && session.hostStatus != nil }) else {
                report("no video")
                return MacTestHooks.log("probe: finished")
            }
            await pause(2)
            report("single")
            guard let status = session.hostStatus, status.displays.count > 1 else {
                MacTestHooks.log("probe: finished")
                return
            }
            if status.supports(.allDisplays) {
                let before = self.videoSize
                session.selectAllDisplays()
                // 接続先がディスプレイごとの映像を送れるときは、それをこの画面に並べる（接続先の「並べる」表示は使わない）
                _ = await wait {
                    status.supports(.separateDisplays)
                        ? self.canvas != nil && session.videoSize(forStream: 1) != nil
                        : session.hostStatus?.showsAllDisplays == true && self.videoSize != before
                }
                await pause(2)
                report("mosaic")
                session.selectDisplay(status.activeDisplayID ?? status.displays[0].id)
                _ = await wait {
                    session.hostStatus?.showsAllDisplays != true && session.separateDisplays == nil
                        && self.canvas == nil && self.videoSize == before
                }
                await pause(1)
            }
            if status.supports(.separateDisplays) {
                session.selectSeparateDisplays()
                _ = await wait { screens.screen(forStream: 1)?.videoSize != nil }
                await pause(3)
                report("separate")
                if mode.contains("drag") {
                    await probeDrag(session: session, screens: screens)
                } else {
                    await pause(6)
                }
                report("separate later")
                session.leaveSeparateDisplays()
                _ = await wait { session.separateDisplays == nil && screens.screen(forStream: 1) == nil }
                await pause(2)
                report("single again")
            }
            MacTestHooks.log("probe: finished")
            self.window?.performClose(nil)
        }
    }

    /// 同じ Mac の上で本物の画面を映すホストを動かしているときに、ディスプレイをまたぐドラッグが実際に届くのを確かめる。
    /// 動かすのは、このアプリの一覧のウインドウだけ：ディスプレイ1 に置き、タイトルバーを押して、ディスプレイ2 まで運んで離す。
    /// 押す場所に本物のポインターが来ていて、そのいちばん前が一覧のウインドウのときだけ押す（ほかのアプリには触れない）。
    private func probeDrag(session: RemoteSession, screens: ScreenGroup) async {
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        guard let status = session.hostStatus, let ids = session.separateDisplays, ids.count == 2,
              let first = screens.screen(forStream: 0), let second = screens.screen(forStream: 1),
              let firstWindow = first.window, let secondWindow = second.window,
              let list = NSApp.windows.first(where: { $0.isVisible && $0.title == "どこでもワーク" }),
              let mainHeight = NSScreen.screens.first?.frame.height
        else { return MacTestHooks.log("probe: drag skipped (windows)") }
        guard status.accessibilityGranted else { return MacTestHooks.log("probe: drag skipped (accessibility is not granted)") }
        // 接続先のディスプレイの範囲（左上が原点）。同じ Mac なので、この Mac の画面と同じ場所を指す
        let rects = ids.compactMap { id -> CGRect? in
            guard let info = status.displays.first(where: { $0.id == id }), let x = info.x, let y = info.y else { return nil }
            return CGRect(x: x, y: y, width: info.width, height: info.height)
        }
        guard rects.count == 2 else { return MacTestHooks.log("probe: drag skipped (display positions are unknown)") }
        let (displayA, displayB) = (rects[0], rects[1])
        func local(_ point: CGPoint) -> NSPoint { NSPoint(x: point.x, y: mainHeight - point.y) }
        func topLeft(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.minX, y: mainHeight - frame.maxY) }
        func frame(topLeft: CGPoint, size: CGSize) -> CGRect {
            CGRect(x: topLeft.x, y: mainHeight - topLeft.y - size.height, width: size.width, height: size.height)
        }

        // 接続のウインドウ2枚はディスプレイ2 の上のほうに小さく並べ、本物のポインターが通る所（下のほう）を空ける
        let chrome = first.windowChrome?.height ?? 52
        func small(_ display: CGRect) -> CGSize { CGSize(width: 900, height: (900 * display.height / display.width).rounded() + chrome) }
        firstWindow.setFrame(frame(topLeft: CGPoint(x: displayB.minX + 20, y: displayB.minY + 60), size: small(displayA)), display: true)
        secondWindow.setFrame(frame(topLeft: CGPoint(x: displayB.minX + 980, y: displayB.minY + 60), size: small(displayB)), display: true)
        // 一覧のウインドウは、ディスプレイ1 の左下へ。押す前から、このウインドウをキーウインドウにしておく：
        // 同じ Mac の上なので、本物のクリックは一覧のウインドウに届く。そのとき接続のウインドウがキーウインドウだと、
        // キーウインドウでなくなった合図で「押したままのボタンを離す」が送られて、ドラッグがそこで終わってしまう
        // （別の Mac から使うときは、押し始めた接続のウインドウがキーウインドウのままなので、これは起きない）。
        // このアプリが前面のアプリでないとき（macOS の確認の窓が前にあるときなど）は、どのウインドウもキーウインドウではなく、
        // クリックでアプリごと前面になって一覧のウインドウがキーウインドウになるので、同じく起きない
        let listFrame = list.frame
        list.setFrameOrigin(frame(topLeft: CGPoint(x: displayA.minX + 60, y: displayA.minY + 720), size: listFrame.size).origin)
        list.makeKeyAndOrderFront(nil)
        await pause(1)
        func restore() { list.setFrame(listFrame, display: true) }

        let start = topLeft(list.frame)
        // 押す場所は、タイトルバーの、ボタンも題名もない所
        let themeFrame = list.contentView?.superview
        var itemFrames: [CGRect] = []
        func collect(_ view: NSView) {
            if String(describing: type(of: view)).contains("ToolbarItemViewer") {
                itemFrames.append(view.convert(view.bounds, to: nil).insetBy(dx: -8, dy: -8))
            }
            view.subviews.forEach(collect)
        }
        themeFrame.map(collect)
        func hitView(_ offset: CGFloat) -> NSView? {
            themeFrame?.hitTest(list.convertPoint(fromScreen: local(CGPoint(x: start.x + offset, y: start.y + 26))))
        }
        func isFree(_ offset: CGFloat) -> Bool {
            let point = list.convertPoint(fromScreen: local(CGPoint(x: start.x + offset, y: start.y + 26)))
            return !itemFrames.contains { $0.contains(point) } && !(hitView(offset) is NSControl)
        }
        guard let offset = ([260, 230, 290, 200, 320] as [CGFloat]).first(where: isFree) else {
            restore()
            return MacTestHooks.log("probe: drag skipped (no free place in the title bar of the list window)")
        }
        let press = CGPoint(x: start.x + offset, y: start.y + 26)
        let drop = CGPoint(x: displayB.minX + 600, y: displayB.minY + 820)
        MacTestHooks.log("probe: press point is \(Int(offset)) pt from the left of the list window, on \(hitView(offset).map { String(describing: type(of: $0)) } ?? "nothing"); toolbar items=\(itemFrames.count)")
        let sessionFrames = [firstWindow.frame, secondWindow.frame]
        guard NSWindow.windowNumber(at: local(press), belowWindowWithWindowNumber: 0) == list.windowNumber,
              !sessionFrames.contains(where: { $0.insetBy(dx: -20, dy: -20).contains(local(press)) || $0.insetBy(dx: -20, dy: -20).contains(local(drop)) })
        else {
            restore()
            return MacTestHooks.log("probe: drag skipped (the list window is not in front at the press point)")
        }

        /// 接続先の位置にあたる、その映像の上の点（この Mac の画面上の位置）
        func videoPoint(_ view: RemoteScreenView, _ host: CGPoint, in display: CGRect) -> NSPoint {
            let rect = view.videoRect
            let point = NSPoint(
                x: rect.minX + rect.width * (host.x - display.minX) / display.width,
                y: rect.maxY - rect.height * (host.y - display.minY) / display.height
            )
            return view.window?.convertPoint(toScreen: view.convert(point, to: nil)) ?? .zero
        }
        /// 元のウインドウあてのイベント（ドラッグのあいだは、押し始めたウインドウに届く）
        func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: firstWindow.convertPoint(fromScreen: point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: firstWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }

        // 1. 押す場所へ動かし、本物のポインターがそこへ来たのを確かめてから押す
        //    （接続のウインドウがキーウインドウでないあいだ、動かしただけの位置は送らない作りなので、
        //      ボタンを押していないドラッグとして位置だけを送る。接続先では、ただのポインターの移動になる）
        first.mouseDragged(with: mouse(.leftMouseDragged, at: videoPoint(first, press, in: displayA)))
        await pause(0.7)
        let reached = NSEvent.mouseLocation
        guard hypot(reached.x - local(press).x, reached.y - local(press).y) < 4 else {
            restore()
            return MacTestHooks.log("probe: drag skipped (pointer is at \(NSStringFromPoint(reached)), expected \(NSStringFromPoint(local(press))))")
        }
        let frontNumber = NSWindow.windowNumber(at: local(press), belowWindowWithWindowNumber: 0)
        guard frontNumber == list.windowNumber, !screens.containsKeyWindow else {
            func describe(_ window: NSWindow?) -> String {
                window.map { "\(type(of: $0)) '\($0.title)' \(NSStringFromRect($0.frame))" } ?? "none"
            }
            let front = NSApp.windows.first { $0.windowNumber == frontNumber }
            restore()
            return MacTestHooks.log("probe: drag skipped (the list window is no longer in front: at the press point=\(frontNumber) \(front.map { describe($0) } ?? "not this app") list=\(list.windowNumber) list key=\(list.isKeyWindow) key window=\(describe(NSApp.keyWindow)) session key=\(screens.containsKeyWindow) active=\(NSApp.isActive) sheet=\(list.attachedSheet != nil))")
        }
        MacTestHooks.log("probe: pointer reached the press point \(NSStringFromPoint(press)) on display \(ids[0]) app active=\(NSApp.isActive) list key=\(list.isKeyWindow)")
        first.mouseDown(with: mouse(.leftMouseDown, at: videoPoint(first, press, in: displayA)))
        await pause(0.4)
        // 2. ディスプレイ1 の右端まで運ぶ
        let edge = CGPoint(x: displayA.maxX - 3, y: (press.y + drop.y) / 2)
        for step in 1...14 {
            let t = CGFloat(step) / 14
            let point = CGPoint(x: press.x + (edge.x - press.x) * t, y: press.y + (edge.y - press.y) * t)
            first.mouseDragged(with: mouse(.leftMouseDragged, at: videoPoint(first, point, in: displayA)))
            await pause(0.05)
        }
        // 3. もう1枚のウインドウ（ディスプレイ2）の映像の上へ移って、離す場所まで運ぶ
        let entry = CGPoint(x: displayB.minX + 3, y: edge.y)
        for step in 0...14 {
            let t = CGFloat(step) / 14
            let point = CGPoint(x: entry.x + (drop.x - entry.x) * t, y: entry.y + (drop.y - entry.y) * t)
            first.mouseDragged(with: mouse(.leftMouseDragged, at: videoPoint(second, point, in: displayB)))
            await pause(0.05)
        }
        let routed = first.dragScreen === second
        await pause(0.4)
        first.mouseUp(with: mouse(.leftMouseUp, at: videoPoint(second, drop, in: displayB)))
        await pause(1.2)

        let end = topLeft(list.frame)
        let expected = CGPoint(x: start.x + drop.x - press.x, y: start.y + drop.y - press.y)
        let onSecond = displayB.contains(CGPoint(x: end.x + offset, y: end.y + 26))
        MacTestHooks.log("probe: drag routed to window1=\(routed) list window moved from \(NSStringFromPoint(start)) to \(NSStringFromPoint(end)) expected \(NSStringFromPoint(expected)) on display \(ids[1])=\(onSecond) size kept=\(list.frame.size == listFrame.size) app active=\(NSApp.isActive) pointer=\(NSStringFromPoint(NSEvent.mouseLocation)) expected \(NSStringFromPoint(local(drop)))")
        restore()
        await pause(0.5)
    }

    private var ranSplitScript = false

    /// ディスプレイごとにウインドウを分けたときの操作を順に確かめる（-testSplitScript YES）。
    /// それぞれのウインドウでの移動とクリック、ウインドウをまたぐドラッグ、分けるのをやめるところまで。
    private func runSplitScriptForTesting() {
        guard let mode = MacTestHooks.splitScript, stream == 0, !ranSplitScript else { return }
        ranSplitScript = true
        Task { @MainActor [weak self] in
            if mode.contains("toggle") {
                // 1枚の表示で映像が届いてから、「分ける」ボタンを押したのと同じことをする
                for _ in 0..<60 {
                    try? await Task.sleep(for: .seconds(0.5))
                    guard let self else { return }
                    if videoSize != nil, self.session?.hostStatus?.supports(.separateDisplays) == true { break }
                }
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                MacTestHooks.log("split: before splitting frame=\(window.map { NSStringFromRect($0.frame) } ?? "-")")
                self.session?.selectSeparateDisplays()
            }
            // 2枚目のウインドウに映像が届くまで待つ
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(0.5))
                guard let self else { return }
                if videoSize != nil, let other = screens?.screen(forStream: 1), other.isLive, other.videoSize != nil { break }
            }
            try? await Task.sleep(for: .seconds(2.5))
            await self?.playSplitScript(mode: mode)
        }
    }

    private func playSplitScript(mode: String) async {
        guard let screens, let session, let window, let other = screens.screen(forStream: 1), let otherWindow = other.window else {
            return MacTestHooks.log("split: ウインドウが2枚そろっていません")
        }
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        /// view の映像の上の位置（割合。左上が原点）にあたる、画面上の点
        func screenPoint(_ view: RemoteScreenView, _ x: CGFloat, _ y: CGFloat) -> NSPoint {
            let rect = view.videoRect
            let local = NSPoint(x: rect.minX + rect.width * x, y: rect.maxY - rect.height * y)
            return view.window?.convertPoint(toScreen: view.convert(local, to: nil)) ?? .zero
        }
        /// 画面上の点での、origin のウインドウあてのイベント（ドラッグのあいだは、押し始めたウインドウに届く）
        func mouse(_ type: NSEvent.EventType, at point: NSPoint, in origin: NSWindow) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: origin.convertPoint(fromScreen: point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: origin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        /// view の映像のうち、ほかのウインドウに隠れていない所（割合）
        func visibleSpot(_ view: RemoteScreenView) -> CGFloat? {
            [0.5, 0.6, 0.7, 0.8, 0.9, 0.95, 0.97, 0.4, 0.3, 0.2, 0.1, 0.05, 0.03].first { x in
                screens.screen(atScreenPoint: screenPoint(view, x, 0.5)) === view
            }
        }
        func describe(_ label: String) {
            let frames = screens.screens.map { "\($0.stream):\($0.window.map { NSStringFromRect($0.frame) } ?? "-")\($0.window?.isKeyWindow == true ? " key" : "")" }
            // 前にあるウインドウから順に
            let order = NSApp.orderedWindows.filter(\.isVisible).map(\.title)
            MacTestHooks.log("split: \(label) windows=[\(frames.joined(separator: ", "))] front-to-back=\(order) active=\(NSApp.isActive) displays=\(session.separateDisplays.map(String.init(describing:)) ?? "nil") layout=\(session.preferredLayout.rawValue)")
        }

        describe("start")
        guard let ownX = visibleSpot(self), let otherX = visibleSpot(other) else {
            return MacTestHooks.log("split: 見えている所がありません（ほかのウインドウに隠れています）")
        }
        MacTestHooks.log("split: visible spots window0 x=\(ownX) window1 x=\(otherX)")

        // 1. 元のウインドウ：移動してクリック
        let first = screenPoint(self, ownX, 0.5)
        mouseMoved(with: mouse(.mouseMoved, at: first, in: window))
        await pause(0.4)
        mouseDown(with: mouse(.leftMouseDown, at: first, in: window))
        mouseUp(with: mouse(.leftMouseUp, at: first, in: window))
        await pause(2)

        // 2. もう1枚のウインドウ：前面にしないまま動かす（接続先のポインターが、そのディスプレイへ移る）
        let second = screenPoint(other, otherX, 0.5)
        let hover = mouse(.mouseMoved, at: second, in: otherWindow)
        MacTestHooks.log("split: hover on window1 accepted=\(other.acceptsHover(hover)) window1 key=\(otherWindow.isKeyWindow)")
        other.mouseMoved(with: hover)
        await pause(2)

        // 3. そのままクリックする。実際のクリックでは、macOS がウインドウを前面にしてから押下を届ける
        let down = mouse(.leftMouseDown, at: second, in: otherWindow)
        let accepted = other.acceptsFirstMouse(for: down)
        MacTestHooks.log("split: first click on window1 accepted=\(accepted)")
        otherWindow.makeKeyAndOrderFront(nil)
        await pause(0.2)
        if accepted {
            other.mouseDown(with: down)
            other.mouseUp(with: mouse(.leftMouseUp, at: second, in: otherWindow))
        }
        await pause(2)
        describe("after click on window1")

        // 4. ウインドウをまたぐドラッグ：もう1枚（いま前面）で押し、元のウインドウの上まで運んで離す
        guard let fromX = visibleSpot(other), let toX = visibleSpot(self) else {
            return MacTestHooks.log("split: ドラッグの行き先が見えていません")
        }
        let from = screenPoint(other, fromX, 0.4)
        let edge = screenPoint(self, toX, 0.4)
        other.mouseDown(with: mouse(.leftMouseDown, at: from, in: otherWindow))
        for step in 1...12 {
            let t = CGFloat(step) / 12
            let point = NSPoint(x: from.x + (edge.x - from.x) * t, y: from.y + (edge.y - from.y) * t)
            other.mouseDragged(with: mouse(.leftMouseDragged, at: point, in: otherWindow))
            await pause(0.06)
        }
        MacTestHooks.log("split: drag entered window0=\(other.dragScreen === self)")
        // 入った先のウインドウは前に出ているので、中ほどまで運ぶ
        let drop = screenPoint(self, 0.5, 0.6)
        for step in 1...8 {
            let t = CGFloat(step) / 8
            let point = NSPoint(x: edge.x + (drop.x - edge.x) * t, y: edge.y + (drop.y - edge.y) * t)
            other.mouseDragged(with: mouse(.leftMouseDragged, at: point, in: otherWindow))
            await pause(0.06)
        }
        MacTestHooks.log("split: before drop target is window0=\(other.dragScreen === self)")
        other.mouseUp(with: mouse(.leftMouseUp, at: drop, in: otherWindow))
        await pause(0.5)
        describe("after drop on window0")
        await pause(8)

        // end のときは、分けたまま元のウインドウを閉じる（切断）。もう1枚も閉じ、選んだ表示は覚えたままになる
        if mode.contains("end") {
            let hostID = session.host.id
            window.performClose(nil)
            await pause(2.5)
            let titles = NSApp.windows.filter(\.isVisible).map(\.title)
            MacTestHooks.log("split: after closing the session windows=\(titles) layout=\(ClientPrefs.displayLayout(for: hostID).rawValue)")
            return MacTestHooks.log("split: finished")
        }

        // 5. move のときは、もう1枚のウインドウを動かす（利用者が動かしたときと同じ通知が出て、置き場所を覚える）
        if mode.contains("move") {
            otherWindow.setFrame(otherWindow.frame.insetBy(dx: 60, dy: 40), display: true)
            await pause(1.5)
            let saved = MacPrefs.splitFrames(for: session.host.id)
            let list = saved.keys.sorted().map { "\($0):\(NSStringFromRect(saved[$0] ?? .zero))" }
            MacTestHooks.log("split: moved window1 to \(NSStringFromRect(otherWindow.frame)) remembered=\(list) for screens \(MacPrefs.screenArrangement)")
        }

        // 6. 分けるのをやめる（もう1枚のウインドウが閉じ、元のウインドウが前の場所へ戻る）。
        //    close のときは、もう1枚のウインドウを閉じる（閉じても、分けるのをやめたことになる）
        if mode.contains("close") {
            otherWindow.performClose(nil)
        } else {
            session.leaveSeparateDisplays()
        }
        await pause(4)
        describe("after leaving")

        // 7. move のときは、もう一度分けて、覚えた場所に開くのを確かめる
        if mode.contains("move") {
            session.selectSeparateDisplays()
            for _ in 0..<40 {
                await pause(0.5)
                if let again = screens.screen(forStream: 1), again !== other, again.isLive, again.videoSize != nil { break }
            }
            await pause(2.5)
            describe("split again")
            session.leaveSeparateDisplays()
            await pause(4)
            describe("after leaving again")
        }
        await pause(3)
        // 8. ウインドウを閉じる（閉じると切断する）
        MacTestHooks.log("split: finished")
        window.performClose(nil)
    }

    private var ranCanvasScript = false

    /// 「並べる」で1つのウインドウに並べる表示を、並べ方ごとに確かめる（-testCanvasScript YES。MacTestHooks の説明を参照）
    private func runCanvasScriptForTesting() {
        guard let mode = MacTestHooks.canvasScript, stream == 0, !ranCanvasScript else { return }
        ranCanvasScript = true
        Task { @MainActor [weak self] in await self?.playCanvasScript(mode: mode) }
    }

    private func playCanvasScript(mode: String) async {
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func wait(seconds: Double = 30, _ condition: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 4) {
                if condition() { return true }
                await pause(0.25)
            }
            return condition()
        }
        guard let session, let window else { return }
        let defaults = UserDefaults.standard
        let focusKey = MacPrefs.Key.canvasFocus(session.host.id)
        let savedArrangement = defaults.object(forKey: MacPrefs.Key.canvasArrangement)
        let savedFocus = defaults.object(forKey: focusKey)
        var cursor: CGPoint?
        session.onCursor = { cursor = $0 }
        defer {
            session.onCursor = nil
            // 並べ方の設定を、確かめる前に戻す
            defaults.set(savedArrangement, forKey: MacPrefs.Key.canvasArrangement)
            defaults.set(savedFocus, forKey: focusKey)
        }

        func ok(_ passed: Bool) -> String { passed ? "OK" : "NG" }
        func tileRect(_ id: UInt32) -> CGRect? {
            guard let canvas, let tile = canvas.tiles.first(where: { $0.id == id }) else { return nil }
            return Self.viewRect(of: tile.frame, in: viewport.displayRect, canvasSize: canvas.size)
        }
        func layerOwners() -> String {
            (0..<max(2, session.separateDisplays?.count ?? 1)).map { index -> String in
                let tileLayer = session.renderer(forStream: index).displayLayer
                let owner: String
                if tileLayer.superlayer == nil {
                    owner = "none"
                } else if tileLayer.superlayer === layer {
                    owner = "here"
                } else if let view = screens?.screen(forStream: index), tileLayer.superlayer === view.layer {
                    owner = "window\(index)"
                } else {
                    owner = "other"
                }
                return "\(index):\(owner)"
            }.joined(separator: " ")
        }
        func describe(_ label: String) {
            let tiles = canvas?.tiles.map { tile in
                "\(tile.id)=\(tileRect(tile.id).map { NSStringFromRect($0.integral) } ?? "-")"
            }.joined(separator: " ") ?? "-"
            let videos = (0..<max(1, session.separateDisplays?.count ?? 1)).map { index in
                session.videoSize(forStream: index).map { "\(index):\(Int($0.width))x\(Int($0.height))" } ?? "\(index):-"
            }.joined(separator: " ")
            let windows = screens?.screens.map { "\($0.stream):\($0.window.map { NSStringFromRect($0.frame) } ?? "-")" } ?? []
            MacTestHooks.log(
                "canvas: \(label) layout=\(session.preferredLayout.rawValue) arrangement=\(MacPrefs.canvasArrangement.rawValue) "
                    + "placement=\(canvas?.placement.rawValue ?? "nil") focus=\(canvas?.focus.map(String.init) ?? "-") "
                    + "canvasSize=\(canvas.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "-") "
                    + "bounds=\(NSStringFromSize(bounds.size)) shown=\(NSStringFromRect(viewport.displayRect.integral)) tiles=[\(tiles)] "
                    + "quality=\(session.quality.rawValue) video=[\(videos)] layers=[\(layerOwners())] windows=\(windows)"
            )
        }
        /// 接続先のディスプレイの並び（テスト用ホストでは、同じ大きさの2枚が横に並ぶ）。
        /// テスト用ホストは、ポインターの位置を2枚を合わせた範囲に対する割合で知らせてくる
        func displayOrder() -> [UInt32] {
            (session.hostStatus?.displays ?? []).sorted { ($0.x ?? 0) < ($1.x ?? 0) }.map(\.id)
        }
        func expected(_ id: UInt32, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let order = displayOrder()
            let index = CGFloat(order.firstIndex(of: id) ?? 0)
            return CGPoint(x: (index + x) / CGFloat(max(order.count, 1)), y: y)
        }
        /// 画面の上の点を指して、接続先が知らせてくるポインターの位置を確かめる
        func point(_ label: String, _ at: CGPoint, expect: CGPoint) async {
            cursor = nil
            sendPointer(at: at)
            _ = await wait(seconds: 3) { cursor != nil }
            let reported = cursor
            let passed = reported.map { abs($0.x - expect.x) < 0.02 && abs($0.y - expect.y) < 0.02 } ?? false
            MacTestHooks.log(
                "canvas: point \(label) at=\(NSStringFromPoint(at)) reported=\(reported.map { String(format: "%.3f,%.3f", $0.x, $0.y) } ?? "-") "
                    + "expected=\(String(format: "%.3f,%.3f", expect.x, expect.y)) \(ok(passed))"
            )
            await pause(0.3)
        }
        func mouse(_ type: NSEvent.EventType, _ at: CGPoint, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: convert(at, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
            )!
        }
        func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
        /// ディスプレイが、接続先の配置の順に、左から右（上下に並べるときは上から下）へ、重ならずに画面の中へ並んでいるか
        func inPlace() -> Bool {
            guard let canvas else { return false }
            let rects = displayOrder().compactMap(tileRect)
            let vertical = canvas.placement == .column || canvas.placement == .focusColumn
            // 映像の層も、その場所に置いてあるか
            let layersMatch = canvasDisplays.enumerated().allSatisfy { index, id in
                guard let rect = tileRect(id), let frame = (index == 0 ? displayLayer : canvasLayers[index])?.frame else { return false }
                return abs(frame.minX - rect.minX) < 1 && abs(frame.minY - rect.minY) < 1
                    && abs(frame.width - rect.width) < 1 && abs(frame.height - rect.height) < 1
            }
            return layersMatch && rects.count == canvas.tiles.count
                && rects.allSatisfy { bounds.insetBy(dx: -1, dy: -1).contains($0) }
                && zip(rects, rects.dropFirst()).allSatisfy { vertical ? $1.maxY < $0.minY : $0.maxX < $1.minX }
        }
        /// 1枚の表示で、映像の上の位置（割合。左上が原点）を指す（テスト用ホストは、映しているディスプレイに対する割合で知らせてくる）
        func pointSingle(_ label: String, _ x: CGFloat, _ y: CGFloat) async {
            let rect = videoRect
            await point(label, CGPoint(x: rect.minX + rect.width * x, y: rect.maxY - rect.height * y), expect: CGPoint(x: x, y: y))
        }

        // 1. 並べて映すまで
        if mode.contains("toggle") {
            _ = await wait { self.videoSize != nil && session.hostStatus?.supports(.separateDisplays) == true }
            await pause(2)
            describe("single before")
            await pointSingle("single center", 0.5, 0.5)
            await pointSingle("single lower left", 0.25, 0.75)
            session.selectAllDisplays()
        }
        guard await wait({ self.canvas != nil && session.videoSize(forStream: 1) != nil }) else {
            describe("no canvas")
            return window.performClose(nil)
        }
        await pause(2)
        describe("composed")

        // 2. 並べ方ごとに、置き方とポインターの行き先
        for arrangement in [DisplayCanvas.Arrangement.row, .column, .focusRow, .focusColumn, .automatic] {
            MacPrefs.canvasArrangement = arrangement
            _ = await wait(seconds: 3) { self.canvas.map { arrangement.placement == nil || $0.placement == arrangement.placement } ?? false }
            await pause(1.5)
            describe("arranged \(arrangement.rawValue)")
            guard let canvas else { continue }
            if let placement = arrangement.placement {
                MacTestHooks.log("canvas: placement \(canvas.placement.rawValue) \(ok(canvas.placement == placement && inPlace()))")
            }
            for tile in canvas.tiles {
                guard let rect = tileRect(tile.id) else { continue }
                await point("center of \(tile.id)", center(rect), expect: expected(tile.id, 0.5, 0.5))
            }
            // ディスプレイのあいだ（左右なら右寄り・上下なら下寄りに、前のディスプレイの端の近く）
            if canvas.placement == .row || canvas.placement == .column, let first = tileRect(canvas.tiles[0].id),
               let second = tileRect(canvas.tiles[1].id) {
                if canvas.placement == .row {
                    let gapPoint = CGPoint(x: first.maxX + (second.minX - first.maxX) * 0.3, y: first.midY)
                    await point("gap right of \(canvas.tiles[0].id)", gapPoint, expect: expected(canvas.tiles[0].id, 1, 0.5))
                } else {
                    let gapPoint = CGPoint(x: first.midX, y: first.minY - (first.minY - second.maxY) * 0.3)
                    await point("gap below \(canvas.tiles[0].id)", gapPoint, expect: expected(canvas.tiles[0].id, 0.5, 1))
                }
            }
            if let focus = canvas.focus,
               let small = canvas.tiles.first(where: { $0.id != focus }), let smallRect = tileRect(small.id) {
                // 3. 小さい方を押すと、場所はそのままで大きくなる（押したことは送らない）。続けて押した2回目も送らない
                mouseDown(with: mouse(.leftMouseDown, center(smallRect)))
                mouseUp(with: mouse(.leftMouseUp, center(smallRect)))
                let enlarged = await wait(seconds: 3) { self.canvas?.focus == small.id }
                MacTestHooks.log("canvas: click small \(small.id) -> focus=\(self.canvas?.focus.map(String.init) ?? "-") \(ok(enlarged))")
                mouseDown(with: mouse(.leftMouseDown, center(smallRect), clicks: 2))
                let swallowed = pressedButtons.isEmpty
                mouseUp(with: mouse(.leftMouseUp, center(smallRect), clicks: 2))
                MacTestHooks.log("canvas: second click of a double click not sent \(ok(swallowed && self.canvas?.focus == small.id))")
                await pause(1.5)
                describe("after click")
                let grown = tileRect(small.id) ?? .zero
                MacTestHooks.log(
                    "canvas: \(small.id) grew in place \(ok(inPlace() && grown.contains(center(smallRect)) && grown.width > smallRect.width * 1.9))"
                )
                // 4. 大きい方から小さい方へ運んで離すと、運んだ先が大きくなる
                if let big = tileRect(small.id), let other = self.canvas?.tiles.first(where: { $0.id != small.id }),
                   let target = tileRect(other.id) {
                    let start = center(big)
                    let end = center(target)
                    mouseDown(with: mouse(.leftMouseDown, start))
                    for step in 1...10 {
                        let t = CGFloat(step) / 10
                        mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)))
                        await pause(0.05)
                    }
                    cursor = nil
                    mouseUp(with: mouse(.leftMouseUp, end))
                    let dropped = await wait(seconds: 3) { self.canvas?.focus == other.id }
                    MacTestHooks.log(
                        "canvas: drag \(small.id) -> \(other.id) focus=\(self.canvas?.focus.map(String.init) ?? "-") "
                            + "reported=\(cursor.map { String(format: "%.3f,%.3f", $0.x, $0.y) } ?? "-") \(ok(dropped))"
                    )
                    await pause(1.5)
                    describe("after drag")
                    MacTestHooks.log("canvas: \(other.id) grew in place \(ok(inPlace() && (tileRect(other.id)?.contains(end) ?? false)))")
                }
            }
        }

        // 5. 分ける → 並べる → 1枚
        session.selectSeparateDisplays()
        let split = await wait { self.canvas == nil && self.screens?.screen(forStream: 1)?.videoSize != nil }
        await pause(2.5)
        describe("split \(ok(split))")
        session.selectAllDisplays()
        let composedAgain = await wait { self.canvas != nil && self.screens?.screen(forStream: 1) == nil }
        await pause(2.5)
        describe("composed again \(ok(composedAgain))")
        session.selectDisplay(displayOrder().first ?? 0)
        let single = await wait {
            self.canvas == nil && session.separateDisplays == nil
                && self.videoSize.map { abs($0.width / $0.height - 16.0 / 9) < 0.02 } == true
        }
        await pause(2.5)
        describe("single \(ok(single && canvasLayers.isEmpty && layer?.backgroundColor == CGColor.black))")
        await pointSingle("single again upper right", 0.8, 0.2)
        MacTestHooks.log("canvas: finished")
        window.performClose(nil)
    }
    #endif

    // MARK: - ウインドウの大きさ

    /// 映像の縦横比が変わったら（最初の映像・ディスプレイの切り替え・並べ方の変更）、ウインドウを映像の形に合わせる。
    /// 初回は画面に収まる最大の大きさ、以降はいまの幅を保つ（画面に収まらなければ高さいっぱい）。
    private func fitWindowToVideo(keepingArea: Bool = false) {
        guard let size = contentSize, size.width > 0, size.height > 0,
              let window, !window.styleMask.contains(.fullScreen),
              let screen = window.screen ?? NSScreen.main,
              bounds.width > 0, bounds.height > 0
        else { return }
        let aspect = size.width / size.height
        if let fittedAspect, abs(fittedAspect - aspect) < 0.01 { return }
        // ディスプレイごとにウインドウを分けているあいだに映し始めたウインドウは、置き場所と大きさを ScreenGroup が決める
        if fittedAspect == nil, screens?.isSplit == true {
            fittedAspect = aspect
            fittedWhileSplit = true
            return
        }
        let isFirst = fittedAspect == nil
        fittedAspect = aspect
        fittedWhileSplit = false

        // タイトルバー・ツールバーの分
        let chrome = CGSize(width: window.frame.width - bounds.width, height: window.frame.height - bounds.height)
        let visible = screen.visibleFrame
        let limit = CGSize(width: visible.width - chrome.width - 24, height: visible.height - chrome.height - 24)
        var content: CGSize
        if isFirst {
            content = AVMakeRect(aspectRatio: size, insideRect: CGRect(origin: .zero, size: limit)).size
        } else if keepingArea {
            // いまの広さのまま形を変える（画面に収まらなければ、収まるいちばん大きな大きさ）
            let area = bounds.width * bounds.height
            content = CGSize(width: (area * aspect).squareRoot(), height: (area / aspect).squareRoot())
            if content.width > limit.width || content.height > limit.height {
                content = AVMakeRect(aspectRatio: size, insideRect: CGRect(origin: .zero, size: limit)).size
            }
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
            // 左上の位置を保つ。画面からはみ出す分だけ動かして、画面の中に収める（上下に並べて縦に伸びたときなど）
            frame.origin.y = window.frame.maxY - frame.height
            frame.origin.x = max(min(frame.minX, visible.maxX - frame.width), visible.minX)
            frame.origin.y = max(min(frame.minY, visible.maxY - frame.height), visible.minY)
        }
        window.setFrame(window.constrainFrameRect(frame, to: screen), display: true, animate: !isFirst)
    }

    /// 1枚で開いたときの大きさに、ウインドウを映像に合わせたことがあるか
    /// （ウインドウを分ける表示をやめたときに、分ける前の場所へ戻せるか）
    var hasFittedWindow: Bool { fittedAspect != nil && !fittedWhileSplit }

    /// タイトルバーとツールバーの分（全画面・最大化のときに映像の上へ出す操作バーは含めない）
    var windowChrome: CGSize? {
        guard let window, !window.styleMask.contains(.fullScreen) else { return nil }
        return CGSize(width: 0, height: max(window.frame.height - window.contentLayoutRect.height, 0))
    }

    /// ウインドウの形が映像の形と合っていなければ、幅と左上の位置を保って合わせ直す
    func refitWindowIfNeeded() {
        guard let size = contentSize, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let shown = bounds.width / bounds.height
        guard abs(shown - size.width / size.height) > 0.01 else { return }
        fittedAspect = shown
        fittedWhileSplit = false
        fitWindowToVideo()
    }

    /// 1枚で開いたときと同じように、画面に収まる最大の大きさで中央に置く
    func fitWindowFresh() {
        fittedAspect = nil
        fittedWhileSplit = false
        fitWindowToVideo()
    }
}

extension RemoteScreenView: NSViewToolTipOwner {
    /// 大小に並べているときの、小さく映しているディスプレイのツールチップ
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        "押すと、このディスプレイを大きく映します（ここへドラッグして離したときも）"
    }
}
