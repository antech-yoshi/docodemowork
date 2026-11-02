import Combine
import RemoteCore
import SwiftUI
import UIKit

/// Mac の映像を表示するビュー（受信側の AVSampleBufferDisplayLayer を載せる）
final class VideoView: UIView {
    var displayLayer: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let displayLayer { layer.addSublayer(displayLayer) }
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer?.frame = bounds
        CATransaction.commit()
    }
}

/// ほぼ全面をトラックパッドにするビュー。疑似カーソルは描かず、タッチを相対操作として送る。
final class TrackpadView: UIView {
    let engine = TrackpadGestureEngine()
    private var displayLink: CADisplayLink?
    private let hintLabel = UILabel()

    var showsScreenBehind = true {
        didSet { updateAppearance() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = true
        hintLabel.text = "TRACKPAD\n画面のどこでも指で操作"
        hintLabel.numberOfLines = 2
        hintLabel.textAlignment = .center
        hintLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        hintLabel.textColor = UIColor.secondaryLabel
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hintLabel)
        NSLayoutConstraint.activate([
            hintLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityLabel = "トラックパッド"
        accessibilityHint = "1本指でポインター移動、タップでクリック、2本指でスクロール、ピンチで表示の拡大縮小"
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateAppearance() {
        backgroundColor = showsScreenBehind ? UIColor.black.withAlphaComponent(0.001) : UIColor.secondarySystemBackground
        hintLabel.isHidden = showsScreenBehind
    }

    private func points(_ touches: Set<UITouch>) -> [TouchPoint] {
        touches.map { touch in
            let p = touch.location(in: self)
            return TouchPoint(id: ObjectIdentifier(touch).hashValue, x: Double(p.x), y: Double(p.y))
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        engine.touchesBegan(points(touches), at: CACurrentMediaTime())
        startTicking()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        engine.touchesMoved(points(touches), at: CACurrentMediaTime())
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        engine.touchesEnded(touches.map { ObjectIdentifier($0).hashValue }, at: CACurrentMediaTime())
        stopTickingIfIdle()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        engine.touchesCancelled(touches.map { ObjectIdentifier($0).hashValue }, at: CACurrentMediaTime())
        stopTickingIfIdle()
    }

    func reset() {
        engine.reset()
        displayLink?.invalidate()
        displayLink = nil
    }

    /// 長押しの判定のため、触れている間だけ画面更新ごとに時間を進める
    private func startTicking() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopTickingIfIdle() {
        guard engine.activeTouchCount == 0 else { return }
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        engine.tick(at: CACurrentMediaTime())
    }
}

/// セッション画面の UIKit 部分。映像（拡大・移動）、トラックパッド、ハードウェアキーボードの受け口。
final class SessionCanvasController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    let session: RemoteSession
    let inputState: InputState

    private let scrollView = UIScrollView()
    private let videoView = VideoView()
    private let trackpadView = TrackpadView()
    private var buttonModifiers: KeyModifiers = []
    private var cancellables = Set<AnyCancellable>()
    private var lastLaidOutSize: CGSize = .zero
    /// パッドモードのピンチ：始めたときの倍率と、指の下にあった映像上の点
    private var pinchStartZoom: CGFloat = 1
    private var pinchAnchor: CGPoint?

    /// 画面の向き（Dynamic Island がどちら側か）が変わったとき
    var onInterfaceOrientationChange: ((UIInterfaceOrientation) -> Void)?

    var mode: SessionMode = .screen {
        didSet {
            guard mode != oldValue else { return }
            applyMode()
        }
    }

    init(session: RemoteSession, inputState: InputState) {
        self.session = session
        self.inputState = inputState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 8
        scrollView.bouncesZoom = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delaysContentTouches = false
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scrollView)

        videoView.displayLayer = session.renderer.displayLayer
        videoView.backgroundColor = .black
        videoView.isAccessibilityElement = true
        videoView.accessibilityLabel = "Macの画面"
        scrollView.addSubview(videoView)

        trackpadView.frame = view.bounds
        trackpadView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(trackpadView)
        trackpadView.engine.onAction = { [weak self] action in self?.perform(action) }

        let tap = UITapGestureRecognizer(target: self, action: #selector(screenTapped(_:)))
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(screenTwoFingerTapped(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(screenLongPressed(_:)))
        longPress.minimumPressDuration = 0.5
        for recognizer in [tap, twoFingerTap, longPress] {
            recognizer.delegate = self
            scrollView.addGestureRecognizer(recognizer)
        }
        tap.require(toFail: twoFingerTap)

        session.$videoSize
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.layoutVideo(force: true) }
            .store(in: &cancellables)
        session.onCursor = { [weak self] point in self?.follow(point) }
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadPreferences() }
            .store(in: &cancellables)

        reloadPreferences()
        applyMode()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        claimKeyboardFocus()
        reportInterfaceOrientation()
    }

    /// 横向き同士の 180 度回転では画面の大きさが変わらないので、回転そのものを見て向きを知らせる
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.reportInterfaceOrientation()
        }, completion: { [weak self] _ in
            self?.reportInterfaceOrientation()
        })
    }

    private func reportInterfaceOrientation() {
        guard let scene = view.window?.windowScene else { return }
        onInterfaceOrientationChange?(scene.effectiveGeometry.interfaceOrientation)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutVideo(force: false)
    }

    // MARK: - キーボード（ハードウェア）

    override var canBecomeFirstResponder: Bool { true }

    /// 3本指の取り消し/やり直しなど、iOS の編集ジェスチャーをトラックパッド操作と競合させない
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    func claimKeyboardFocus() {
        if !isFirstResponder { becomeFirstResponder() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !sendHardwareKeys(presses, isDown: true) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !sendHardwareKeys(presses, isDown: false) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !sendHardwareKeys(presses, isDown: false) { super.pressesCancelled(presses, with: event) }
    }

    private func sendHardwareKeys(_ presses: Set<UIPress>, isDown: Bool) -> Bool {
        HardwareKeyForwarder.forward(presses, isDown: isDown, to: session)
    }

    // MARK: - モード

    private func applyMode() {
        trackpadView.reset()
        session.send(.releaseAll)
        switch mode {
        case .screen:
            trackpadView.isHidden = true
            scrollView.isUserInteractionEnabled = true
            videoView.isHidden = false
        case .pad:
            trackpadView.isHidden = false
            scrollView.isUserInteractionEnabled = false
            videoView.isHidden = !ClientPrefs.padShowsScreen
        }
    }

    private func reloadPreferences() {
        trackpadView.engine.configuration = ClientPrefs.trackpadConfiguration
        trackpadView.showsScreenBehind = ClientPrefs.padShowsScreen
        if mode == .pad { videoView.isHidden = !ClientPrefs.padShowsScreen }
    }

    // MARK: - トラックパッド操作 → Mac

    private func perform(_ action: TrackpadAction) {
        switch action {
        case let .move(dx, dy):
            session.send(.pointerMove(dx: Float(dx), dy: Float(dy)))
        case let .buttonDown(button):
            buttonModifiers = inputState.consume()
            session.send(.mouseButton(button, isDown: true, modifiers: buttonModifiers))
        case let .buttonUp(button):
            session.send(.mouseButton(button, isDown: false, modifiers: buttonModifiers))
            buttonModifiers = []
        case let .click(button):
            let modifiers = inputState.consume()
            session.send(.mouseButton(button, isDown: true, modifiers: modifiers))
            session.send(.mouseButton(button, isDown: false, modifiers: modifiers))
        case let .scroll(dx, dy, phase):
            session.send(.scroll(dx: Float(dx), dy: Float(dy), phase: phase))
        case let .fling(vx, vy):
            session.send(.scrollFling(vx: vx, vy: vy))
        case let .swipe(_, direction):
            handleSwipe(direction)
        case let .pinch(scale, centerX, centerY, phase):
            applyPinch(scale: CGFloat(scale), center: CGPoint(x: centerX, y: centerY), phase: phase)
        case let .haptic(kind):
            if kind == .dragStart { Haptics.strong() } else { Haptics.click() }
        }
    }

    private func handleSwipe(_ direction: SwipeDirection) {
        guard ClientPrefs.fourFingerSwipes else { return }
        let action: SystemAction?
        switch direction {
        // 指を左へ払う＝右隣の操作スペースへ（macOS のトラックパッドと同じ向き）
        case .left: action = .spaceRight
        case .right: action = .spaceLeft
        case .up: action = .missionControl
        case .down: action = ClientPrefs.fourFingerDownAction.systemAction
        }
        if let action { session.send(.systemAction(action)) }
    }

    // MARK: - 画面モードのタッチ操作（補助）

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func screenTapped(_ gesture: UITapGestureRecognizer) {
        guard ClientPrefs.screenTapToClick else { return }
        clickAbsolute(at: gesture.location(in: videoView), button: .left)
    }

    @objc private func screenTwoFingerTapped(_ gesture: UITapGestureRecognizer) {
        guard ClientPrefs.screenTapToClick else { return }
        clickAbsolute(at: gesture.location(in: videoView), button: .right)
    }

    @objc private func screenLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, ClientPrefs.screenTapToClick, scrollView.isZooming == false else { return }
        Haptics.strong()
        clickAbsolute(at: gesture.location(in: videoView), button: .right)
    }

    private func clickAbsolute(at point: CGPoint, button: MouseButton) {
        let bounds = videoView.bounds
        guard bounds.width > 0, bounds.height > 0, bounds.contains(point) else { return }
        session.send(.pointerAbsolute(x: Float(point.x / bounds.width), y: Float(point.y / bounds.height)))
        let modifiers = inputState.consume()
        session.send(.mouseButton(button, isDown: true, modifiers: modifiers))
        session.send(.mouseButton(button, isDown: false, modifiers: modifiers))
        Haptics.click()
    }

    // MARK: - 映像の配置・拡大

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { videoView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
    }

    private func layoutVideo(force: Bool) {
        let available = scrollView.bounds.size
        guard available.width > 0, available.height > 0 else { return }
        guard force || available != lastLaidOutSize else { return }
        lastLaidOutSize = available
        let video = session.videoSize ?? CGSize(width: 16, height: 10)
        let scale = min(available.width / video.width, available.height / video.height)
        let fitted = CGSize(width: floor(video.width * scale), height: floor(video.height * scale))
        scrollView.zoomScale = 1
        videoView.frame = CGRect(origin: .zero, size: fitted)
        scrollView.contentSize = fitted
        centerContent()
    }

    private func centerContent() {
        let insetX = max((scrollView.bounds.width - scrollView.contentSize.width) / 2, 0)
        let insetY = max((scrollView.bounds.height - scrollView.contentSize.height) / 2, 0)
        scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
    }

    /// パッドモードの2本指ピンチで iPhone 側の表示を拡大・縮小する（Mac には何も送らない）。
    /// 指の下にあった映像上の点が、指の中点に付いてくるように表示範囲も動かす。
    private func applyPinch(scale: CGFloat, center: CGPoint, phase: PinchPhase) {
        switch phase {
        case .began:
            pinchStartZoom = scrollView.zoomScale
            pinchAnchor = trackpadView.convert(center, to: videoView)
            Haptics.select()
        case .changed:
            guard let anchor = pinchAnchor else { return }
            let zoom = min(max(pinchStartZoom * scale, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
            if abs(zoom - scrollView.zoomScale) > 0.0001 {
                scrollView.zoomScale = zoom
            }
            let current = videoView.convert(anchor, to: trackpadView)
            var offset = scrollView.contentOffset
            offset.x -= center.x - current.x
            offset.y -= center.y - current.y
            scrollView.setContentOffset(clampedOffset(offset), animated: false)
        case .ended:
            pinchAnchor = nil
        }
    }

    private func clampedOffset(_ offset: CGPoint) -> CGPoint {
        let inset = scrollView.contentInset
        let visible = scrollView.bounds.size
        let content = scrollView.contentSize
        let minX = -inset.left
        let minY = -inset.top
        let maxX = max(minX, content.width - visible.width + inset.right)
        let maxY = max(minY, content.height - visible.height + inset.bottom)
        return CGPoint(x: min(max(offset.x, minX), maxX), y: min(max(offset.y, minY), maxY))
    }

    /// 拡大中のトラックパッド操作では、Mac のポインターが画面外に出ないよう表示範囲を追従させる
    private func follow(_ normalized: CGPoint) {
        guard mode == .pad, ClientPrefs.followPointer, scrollView.zoomScale > 1.01 else { return }
        let bounds = videoView.bounds
        let point = videoView.convert(CGPoint(x: normalized.x * bounds.width, y: normalized.y * bounds.height), to: scrollView)
        let visible = scrollView.bounds
        let margin: CGFloat = min(80, visible.width / 4)
        var offset = scrollView.contentOffset
        if point.x < visible.minX + margin { offset.x -= visible.minX + margin - point.x }
        if point.x > visible.maxX - margin { offset.x += point.x - (visible.maxX - margin) }
        if point.y < visible.minY + margin { offset.y -= visible.minY + margin - point.y }
        if point.y > visible.maxY - margin { offset.y += point.y - (visible.maxY - margin) }
        offset = clampedOffset(offset)
        if offset != scrollView.contentOffset {
            scrollView.setContentOffset(offset, animated: false)
        }
    }
}

/// 接続された Bluetooth キーボードのキーを、そのまま Mac のキーとして送る
@MainActor
enum HardwareKeyForwarder {
    static func forward(_ presses: Set<UIPress>, isDown: Bool, to session: RemoteSession) -> Bool {
        var handled = false
        for press in presses {
            guard let key = press.key, let code = MacKey.fromHIDUsage(key.keyCode.rawValue) else { continue }
            session.send(.key(code: code, isDown: isDown, modifiers: KeyModifiers(key.modifierFlags)))
            handled = true
        }
        return handled
    }
}

struct SessionCanvas: UIViewControllerRepresentable {
    let session: RemoteSession
    let inputState: InputState
    let router: InputRouter
    var mode: SessionMode
    var onInterfaceOrientationChange: (UIInterfaceOrientation) -> Void

    func makeUIViewController(context: Context) -> SessionCanvasController {
        let controller = SessionCanvasController(session: session, inputState: inputState)
        router.canvas = controller
        return controller
    }

    func updateUIViewController(_ controller: SessionCanvasController, context: Context) {
        controller.mode = mode
        controller.onInterfaceOrientationChange = onInterfaceOrientationChange
    }
}
