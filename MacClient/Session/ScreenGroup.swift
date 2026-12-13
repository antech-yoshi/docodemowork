import AppKit
import Combine
import RemoteCore
import SwiftUI

/// 接続先のディスプレイごとに開くウインドウの鍵（どの接続の、何番の映像か）
struct DisplayWindowKey: Codable, Hashable {
    var hostID: UUID
    /// 映像の番号（1 から。0 番は元のウインドウが映す）
    var stream: Int
}

/// 開いている接続を、接続先ごとに引けるようにする。
/// ディスプレイごとに開いたウインドウは、元のウインドウの接続をここから引いて、別の番号の映像を映す。
@MainActor
final class SessionDirectory: ObservableObject {
    static let shared = SessionDirectory()

    struct Entry {
        let session: RemoteSession
        let screens: ScreenGroup
    }

    @Published private(set) var entries: [UUID: Entry] = [:]

    func register(session: RemoteSession, screens: ScreenGroup) {
        entries[session.host.id] = Entry(session: session, screens: screens)
    }

    func unregister(_ session: RemoteSession) {
        guard entries[session.host.id]?.session === session else { return }
        entries[session.host.id] = nil
    }
}

/// 1つの接続のウインドウたち（元のウインドウと、ディスプレイごとに開いたウインドウ）をまとめて扱う。
///
/// - ウインドウをまたぐ操作：ポインターの下にどのウインドウの映像が見えているかを調べる。
///   同じ接続のウインドウを並べて置いてあれば、もう一方を押した最初のクリックもそのまま接続先へ届ける。
/// - ウインドウの置き方：分けたときに手元の画面へ置き、利用者が動かしたあとの場所を接続先ごとに覚え、
///   分けるのをやめたら元のウインドウを前の場所へ戻す。覚える場所は、手元の画面のつなぎ方ごと。
@MainActor
final class ScreenGroup: ObservableObject {
    private struct Slot {
        weak var view: RemoteScreenView?
        var observers: [NSObjectProtocol] = []
    }

    private weak var session: RemoteSession?
    private var subscription: AnyCancellable?
    private var slots: [Int: Slot] = [:]
    /// 「切断」：元のウインドウを閉じる（閉じると接続が終わり、ほかのウインドウも閉じる）
    private(set) var closeSession: () -> Void = {}

    /// ウインドウを分けて映しているか
    private(set) var isSplit = false
    /// 「並べる」で1つのウインドウに並べて映しているときの、実際の置き方（自動のときに左右・上下のどちらになったか。ツールバーに出す）
    @Published private(set) var canvasPlacement: DisplayCanvas.Placement?
    /// 分け始めたときに決めた置き場所（映像の番号ごと）
    private var plan: [Int: CGRect] = [:]
    /// 置き終えたウインドウ（そのあと利用者が動かした場所は、勝手に戻さない）
    private var placed: Set<Int> = []
    /// 分け始めに開いたウインドウを開いた時刻（開いた直後だけ、元のウインドウの後ろへ回す）
    private var openedAt: [Int: TimeInterval] = [:]
    /// 分ける前の元のウインドウの場所
    private var frameBeforeSplit: CGRect?
    private var pendingSaves: Set<Int> = []

    /// それぞれのウインドウがキーウインドウでなくなった時刻（クリックで前に出したウインドウへ、そのクリックを届けるかの判断に使う）
    private var resignedKeyAt: [Int: TimeInterval] = [:]
    private var becameActiveAt: TimeInterval = 0
    private var activeObserver: NSObjectProtocol?

    init() {
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActiveAt = ProcessInfo.processInfo.systemUptime }
        }
    }

    deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    func bind(_ session: RemoteSession, closeSession: @escaping () -> Void) {
        self.closeSession = closeSession
        guard self.session !== session else { return }
        self.session = session
        // 値が書き換わったあとで受け取る（ウインドウを動かしているあいだに、画面の更新が割り込まないように）。
        // ディスプレイごとの映像は「並べる」でも受け取るので、ウインドウを分けるのは、分ける表示を選んでいるときだけ
        subscription = Publishers.CombineLatest(session.$separateDisplays, session.$preferredLayout)
            .map { displays, layout in layout == .separate ? displays : nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] displays in self?.splitChanged(displays) }
    }

    /// 元のウインドウの画面が、並べて映す置き方を決めた・やめたとき
    func noteCanvas(_ canvas: DisplayCanvas?) {
        let placement = canvas?.placement
        guard placement != canvasPlacement else { return }
        // 画面の更新の途中で知らせることがあるので、あとで書き換える
        DispatchQueue.main.async { [weak self] in self?.canvasPlacement = placement }
    }

    // MARK: - 画面の登録

    func register(_ view: RemoteScreenView) {
        guard let window = view.window else { return }
        let stream = view.stream
        prune()
        if let old = slots[stream] { old.observers.forEach(NotificationCenter.default.removeObserver) }
        var slot = Slot(view: view)
        // 利用者が動かした・大きさを変えたあとの場所を覚える
        // （大きさと一緒に場所が変わったときは「動いた」の通知が出ないので、大きさの変化も見る）
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification] {
            slot.observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleSave(stream) }
            })
        }
        // 閉じたウインドウは、すぐに数から外す
        slot.observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, let view, self.slots[stream]?.view === view else { return }
                self.remove(stream)
            }
        })
        // macOS が新しいウインドウを前面に出したら、元のウインドウの後ろへ回す（開いた直後だけ）
        slot.observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.keepPrimaryInFront(of: stream) }
        })
        slots[stream] = slot
        if isSplit, !placed.contains(stream) { arrange(stream) }
    }

    /// 分け始めに開いたウインドウを、決めた場所に置く。
    /// 開いた直後は macOS がウインドウの場所と重なり順を決め直すので、少しおいてやり直す。
    private func arrange(_ stream: Int) {
        guard stream != 0 else { return place(0, animated: true) }
        openedAt[stream] = ProcessInfo.processInfo.systemUptime
        place(stream, animated: false)
        for delay in [0, 0.15, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                place(stream, animated: false, force: true)
                keepPrimaryInFront(of: stream)
            }
        }
    }

    func unregister(_ view: RemoteScreenView) {
        guard let slot = slots[view.stream], slot.view === view || slot.view == nil else { return }
        remove(view.stream)
    }

    private func remove(_ stream: Int) {
        slots[stream]?.observers.forEach(NotificationCenter.default.removeObserver)
        slots[stream] = nil
        resignedKeyAt[stream] = nil
        openedAt[stream] = nil
    }

    /// 閉じたウインドウの画面を片づける
    private func prune() {
        for (stream, slot) in slots where slot.view == nil { remove(stream) }
    }

    /// 映像を映している画面（映像の番号の順）
    var screens: [RemoteScreenView] {
        slots.keys.sorted().compactMap { slots[$0]?.view }
    }

    func screen(forStream stream: Int) -> RemoteScreenView? {
        slots[stream]?.view
    }

    /// ウインドウが2枚以上あるか
    var hasSeveralWindows: Bool { slots.count > 1 }

    /// 接続先のディスプレイを映しているウインドウを前に出す
    func focus(displayID: UInt32) {
        guard let stream = session?.splitDisplays?.firstIndex(of: displayID) else { return }
        screen(forStream: stream)?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - ウインドウをまたぐ操作

    /// 画面上の点に、この接続のどれかの映像が（ほかのウインドウに隠れずに）見えていれば、その画面を返す
    func screen(atScreenPoint point: NSPoint) -> RemoteScreenView? {
        let topmost = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        for view in screens {
            guard let window = view.window, window.windowNumber == topmost, view.isLive else { continue }
            if view.bounds.contains(view.convert(window.convertPoint(fromScreen: point), from: nil)) { return view }
        }
        return nil
    }

    /// この接続のどれかのウインドウがキーウインドウか
    var containsKeyWindow: Bool {
        screens.contains { $0.window?.isKeyWindow == true }
    }

    func noteResignedKey(_ view: RemoteScreenView) {
        resignedKeyAt[view.stream] = ProcessInfo.processInfo.systemUptime
    }

    /// キーウインドウでないウインドウの映像を押したとき、その押下をそのまま接続先へ送るか。
    /// 同じ接続のほかのウインドウを使っている最中で、ウインドウを並べて置いてあるなら送る
    /// （ウインドウを行き来するたびに押し直さなくてよいように）。
    /// 重ねて置いてあるウインドウを押したときと、ほかのアプリやほかのウインドウから移ってきたときの最初のクリックは、
    /// これまでどおりウインドウを前に出すだけにする。
    func acceptsFirstMouse(for view: RemoteScreenView) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard NSApp.isActive, now - becameActiveAt > 0.5, let window = view.window else { return false }
        // 使っていたウインドウ（いまのキーウインドウか、このクリックでキーウインドウでなくなったばかりのウインドウ）
        let used = screens.filter { other in
            guard other !== view else { return false }
            if other.window?.isKeyWindow == true { return true }
            return resignedKeyAt[other.stream].map { now - $0 < 0.5 } ?? false
        }
        guard !used.isEmpty else { return false }
        // 使っていたウインドウの下に大きく重なっているなら、押したのは「前に出す」ため
        return !used.contains { other in
            other.window.map { Self.coverage(of: window.frame, by: $0.frame) > 0.25 } ?? false
        }
    }

    /// frame のうち、cover に重なっている割合
    private static func coverage(of frame: CGRect, by cover: CGRect) -> CGFloat {
        let common = frame.intersection(cover)
        guard !common.isNull, frame.width > 0, frame.height > 0 else { return 0 }
        return common.width * common.height / (frame.width * frame.height)
    }

    // MARK: - ウインドウの置き方

    private func splitChanged(_ displays: [UInt32]?) {
        prune()
        if let displays, displays.count > 1 {
            if isSplit {
                // ディスプレイが増えたときは、増えた分の置き場所だけを足す
                for (stream, frame) in makePlan(displays) where plan[stream] == nil { plan[stream] = frame }
            } else {
                beginSplit(displays)
            }
        } else if isSplit {
            endSplit()
        }
    }

    private func beginSplit(_ displays: [UInt32]) {
        isSplit = true
        placed = []
        openedAt = [:]
        let primary = screen(forStream: 0)
        // つないですぐに分けたとき（まだ1枚の大きさに合わせていない）は、戻す場所を覚えない
        frameBeforeSplit = primary.flatMap { view in
            guard view.hasFittedWindow, let window = view.window, !window.styleMask.contains(.fullScreen) else { return nil }
            return window.frame
        }
        plan = makePlan(displays)
        // 元のウインドウから（2枚目以降のウインドウが、この前に開き終えていることもある）
        for stream in slots.keys.sorted() { arrange(stream) }
    }

    private func endSplit() {
        isSplit = false
        plan = [:]
        placed = []
        openedAt = [:]
        defer { frameBeforeSplit = nil }
        guard let view = screen(forStream: 0), let window = view.window, !window.styleMask.contains(.fullScreen) else { return }
        guard let frame = frameBeforeSplit else {
            // 戻す場所がなければ、1枚で開いたときと同じ大きさにする
            return view.fitWindowFresh()
        }
        window.setFrame(frame, display: true, animate: true)
        // 並べる表示から分けていたときなど、戻した形と映像の形が合わなければ、映像に合わせ直す
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak view] in
            guard let self, !isSplit else { return }
            view?.refitWindowIfNeeded()
        }
    }

    /// 映像の番号ごとの置き場所を決める。
    /// 利用者が前に（いまと同じ画面のつなぎ方で）置いた場所を覚えていればそこへ。
    /// なければ、手元の画面がディスプレイの数だけあれば1枚ずつ、足りなければ元のウインドウがある画面の中に並べる。
    private func makePlan(_ displays: [UInt32]) -> [Int: CGRect] {
        guard let session else { return [:] }
        let saved = MacPrefs.splitFrames(for: session.host.id)
        let remembered = displays.map { saved[$0] }
        if remembered.allSatisfy({ $0.map(Self.isOnScreen) ?? false }) {
            return Dictionary(uniqueKeysWithValues: remembered.enumerated().map { ($0.offset, $0.element!) })
        }

        let primary = screen(forStream: 0)
        guard let home = primary?.window?.screen ?? NSScreen.main else { return [:] }
        let chrome = primary?.windowChrome ?? CGSize(width: 0, height: 52)
        let infos = displays.map { id in session.hostStatus?.displays.first { $0.id == id } }
        // 接続先のディスプレイの配置と同じ順（左から）に並べる
        let order = displays.indices.sorted { a, b in
            let (left, right) = (infos[a], infos[b])
            if let lx = left?.x, let rx = right?.x, lx != rx { return lx < rx }
            if let ly = left?.y, let ry = right?.y, ly != ry { return ly < ry }
            return a < b
        }
        let aspects = order.map { index -> CGFloat in
            guard let info = infos[index], info.width > 0, info.height > 0 else { return 16.0 / 9 }
            return CGFloat(info.width) / CGFloat(info.height)
        }

        var frames: [CGRect] = []
        let locals = Self.localScreens(around: home, count: order.count)
        if locals.count == order.count {
            // 手元の画面1枚につき1つ、その画面に収まる最大の大きさで
            frames = zip(aspects, locals).compactMap { aspect, screen in
                WindowTiling.frames(aspects: [aspect], visible: screen.visibleFrame, chrome: chrome).first
            }
        } else {
            frames = WindowTiling.frames(aspects: aspects, visible: home.visibleFrame, chrome: chrome)
        }
        guard frames.count == order.count else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(order, frames).map { ($0, $1) })
    }

    /// 手元の画面が count 枚以上あれば、home を含む隣り合った count 枚を左から順に返す（足りなければ空）
    private static func localScreens(around home: NSScreen, count: Int) -> [NSScreen] {
        #if DEBUG
        if MacTestHooks.singleScreen { return [] }
        #endif
        let all = NSScreen.screens.sorted { $0.frame.minX < $1.frame.minX }
        guard count > 1, all.count >= count, let index = all.firstIndex(of: home) else { return [] }
        // 画面が余るときは、home がなるべく左端になる並びを選ぶ
        let start = min(index, all.count - count)
        return Array(all[start..<start + count])
    }

    private func place(_ stream: Int, animated: Bool, force: Bool = false) {
        guard isSplit, force || !placed.contains(stream),
              let frame = plan[stream], let window = slots[stream]?.view?.window,
              !window.styleMask.contains(.fullScreen)
        else { return }
        placed.insert(stream)
        guard window.frame != frame else { return }
        window.setFrame(frame, display: true, animate: animated)
    }

    /// 分け始めに開いたウインドウは、元のウインドウのすぐ後ろに置く（見ていた画面が隠れないように）。
    /// macOS は新しいウインドウを前面に出すので、開いた直後に、前面に出たのを見てから回す。
    private func keepPrimaryInFront(of stream: Int) {
        guard isSplit, stream != 0, let opened = openedAt[stream] else { return }
        guard ProcessInfo.processInfo.systemUptime - opened < 1.5 else {
            openedAt[stream] = nil
            return
        }
        guard let primary = screen(forStream: 0)?.window, primary.isVisible,
              let window = screen(forStream: stream)?.window, window.isVisible
        else { return }
        window.order(.below, relativeTo: primary.windowNumber)
        if window.isKeyWindow {
            primary.makeKey()
            // 前面に出たあとで回し終えたので、このあと利用者が前に出したときは何もしない
            openedAt[stream] = nil
        }
    }

    private func scheduleSave(_ stream: Int) {
        guard isSplit, placed.contains(stream), pendingSaves.insert(stream).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.save(stream) }
    }

    /// 利用者がウインドウを動かしたら、すべてのウインドウのいまの場所を覚える（こちらで置いたままなら覚えない）
    private func save(_ stream: Int) {
        pendingSaves.remove(stream)
        guard isSplit, let session, let displays = session.splitDisplays,
              let window = slots[stream]?.view?.window, !window.styleMask.contains(.fullScreen)
        else { return }
        if let planned = plan[stream], Self.isClose(window.frame, planned) { return }
        var frames: [UInt32: CGRect] = [:]
        for (index, displayID) in displays.enumerated() {
            guard let window = slots[index]?.view?.window, !window.styleMask.contains(.fullScreen) else { return }
            frames[displayID] = window.frame
        }
        MacPrefs.setSplitFrames(frames, for: session.host.id)
    }

    private static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 && abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
    }

    /// 覚えていた場所が、いまつないでいる画面に十分かかっているか（外付けの画面を外したあとなど）
    private static func isOnScreen(_ frame: CGRect) -> Bool {
        guard frame.width >= 300, frame.height >= 200 else { return false }
        return NSScreen.screens.contains { screen in
            let visible = screen.visibleFrame.intersection(frame)
            return !visible.isNull && visible.width * visible.height >= frame.width * frame.height * 0.6
        }
    }
}
