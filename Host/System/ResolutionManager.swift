import CoreGraphics
import Foundation
import RemoteCore

/// 接続中だけ、表示中ディスプレイの解像度を下げる（iPhone で文字を大きく見せるため）。
///
/// CGDisplaySetDisplayMode で切り替えた解像度はこのアプリが動いている間だけ有効で、アプリが終了すると
/// （異常終了でも）macOS がシステム設定の解像度に戻す。切断したときはこちらで元に戻す。
@MainActor
final class ResolutionManager {
    enum ChangeError: Error {
        /// このディスプレイでは選べない解像度
        case unavailable
        case failed(CGError)
    }

    private struct Change {
        var displayID: CGDirectDisplayID
        /// 切り替える前のモード（元に戻すときに使う）
        var original: DisplayModeSummary
        var current: DisplayResolution
    }

    private var change: Change?
    private var restoreTask: Task<Void, Never>?
    /// 候補はディスプレイと元のモードが同じあいだは変わらないので使い回す（状態は 2 秒ごとに作り直すため）
    private var candidateCache: (displayID: CGDirectDisplayID, originalID: Int32, modes: [DisplayModeSummary])?

    /// テスト映像モードの仮のディスプレイ（実際の解像度は変えず、テスト映像の大きさだけを変えて再現する）
    private static let testModes: [DisplayModeSummary] = [(1920, 1080), (1600, 900), (1344, 756), (1280, 720), (1024, 576)]
        .enumerated()
        .map { DisplayModeSummary(id: Int32($0.offset), width: $0.element.0, height: $0.element.1, pixelWidth: $0.element.0, refreshRate: 60, usableForDesktop: true) }

    /// 解像度を切り替えているディスプレイ
    var changedDisplayID: CGDirectDisplayID? { change?.displayID }

    var testPatternSize: DisplayResolution { change?.current ?? Self.testModes[0].resolution }

    func choice(for displayID: CGDirectDisplayID) -> ResolutionChoice? {
        guard let original = originalMode(for: displayID) else { return nil }
        return ResolutionChoice(
            original: original.resolution,
            options: candidates(for: displayID, original: original).map(\.resolution),
            current: change?.displayID == displayID ? change?.current : nil
        )
    }

    /// 解像度を切り替える（nil または元の解像度なら元に戻す）。実際に変わったら true。
    func change(to target: DisplayResolution?, displayID: CGDirectDisplayID) throws -> Bool {
        cancelScheduledRestore()
        guard let original = originalMode(for: displayID) else { throw ChangeError.unavailable }
        guard let target, target != original.resolution else { return restore() }
        if change?.displayID == displayID, change?.current == target { return false }
        guard let mode = candidates(for: displayID, original: original).first(where: { $0.resolution == target }) else {
            throw ChangeError.unavailable
        }
        // 別のディスプレイを切り替えていたら、そちらは元に戻す
        if let change, change.displayID != displayID { restore() }
        let result = apply(mode, displayID: displayID)
        guard result == .success else { throw ChangeError.failed(result) }
        change = Change(displayID: displayID, original: original, current: target)
        return true
    }

    /// 元の解像度に戻す。戻したら true。
    @discardableResult
    func restore() -> Bool {
        cancelScheduledRestore()
        guard let change else { return false }
        self.change = nil
        if apply(change.original, displayID: change.displayID) != .success {
            // 元のモードに戻せないときは、システム設定の解像度に戻す
            CGRestorePermanentDisplayConfiguration()
        }
        return true
    }

    /// しばらく待ってから元に戻す（その間に再接続した iPhone が同じ解像度を選び直せば取り消される）
    func scheduleRestore(after seconds: Double, then completion: @escaping @MainActor () -> Void) {
        cancelScheduledRestore()
        guard change != nil else { return }
        restoreTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, restore() else { return }
            completion()
        }
    }

    private func cancelScheduledRestore() {
        restoreTask?.cancel()
        restoreTask = nil
    }

    // MARK: - モード

    private func originalMode(for displayID: CGDirectDisplayID) -> DisplayModeSummary? {
        if let change, change.displayID == displayID { return change.original }
        if HostSettings.testPattern { return Self.testModes[0] }
        return CGDisplayCopyDisplayMode(displayID).map(Self.summary)
    }

    private func candidates(for displayID: CGDirectDisplayID, original: DisplayModeSummary) -> [DisplayModeSummary] {
        if let cache = candidateCache, cache.displayID == displayID, cache.originalID == original.id { return cache.modes }
        let all = HostSettings.testPattern ? Self.testModes : Self.copyModes(displayID).map(Self.summary)
        let modes = ResolutionCandidates.select(from: all, original: original)
        candidateCache = (displayID, original.id, modes)
        return modes
    }

    private func apply(_ mode: DisplayModeSummary, displayID: CGDirectDisplayID) -> CGError {
        if HostSettings.testPattern { return .success }
        guard let target = Self.copyModes(displayID).first(where: { $0.ioDisplayModeID == mode.id }) else { return .illegalArgument }
        return CGDisplaySetDisplayMode(displayID, target, nil)
    }

    private static func copyModes(_ displayID: CGDirectDisplayID) -> [CGDisplayMode] {
        // Retina の「〜のように見える」解像度も含める
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] ?? []
    }

    private static func summary(_ mode: CGDisplayMode) -> DisplayModeSummary {
        DisplayModeSummary(
            id: mode.ioDisplayModeID, width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth,
            refreshRate: mode.refreshRate, usableForDesktop: mode.isUsableForDesktopGUI()
        )
    }
}
