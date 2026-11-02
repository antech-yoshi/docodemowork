import Foundation

/// 画面の解像度（ポイント単位。Retina 表示では実際のピクセル数はこの 2 倍）
public struct DisplayResolution: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var label: String { "\(width)×\(height)" }
}

/// 接続中だけ下げられる解像度（Mac → iPhone）
public struct ResolutionChoice: Codable, Equatable, Sendable {
    /// 元の解像度（Mac のシステム設定で選んでいるもの）
    public var original: DisplayResolution
    /// 切り替えられる解像度（大きい順）
    public var options: [DisplayResolution]
    /// 接続中だけ切り替えている解像度（nil なら元のまま）
    public var current: DisplayResolution?

    public init(original: DisplayResolution, options: [DisplayResolution], current: DisplayResolution?) {
        self.original = original
        self.options = options
        self.current = current
    }
}

/// ディスプレイモードの要約（Mac 側で CGDisplayMode から作る）。候補選びをテストできるように値だけを持つ。
public struct DisplayModeSummary: Hashable, Sendable {
    /// Mac 側でモードを探し直すための識別子（ioDisplayModeID）
    public var id: Int32
    /// ポイント単位の大きさ
    public var width: Int
    public var height: Int
    /// 実際に描くピクセル数（Retina 表示なら width の 2 倍）
    public var pixelWidth: Int
    public var refreshRate: Double
    public var usableForDesktop: Bool

    public init(id: Int32, width: Int, height: Int, pixelWidth: Int, refreshRate: Double, usableForDesktop: Bool) {
        self.id = id
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.refreshRate = refreshRate
        self.usableForDesktop = usableForDesktop
    }

    public var resolution: DisplayResolution { DisplayResolution(width: width, height: height) }
}

public enum ResolutionCandidates {
    /// これより狭いと、ウインドウや設定画面が画面に収まらなくなりやすい
    public static let minimumWidth = 1024

    /// 接続中に切り替えられる解像度を選ぶ：元より幅が小さく、縦横比が同じもの（大きい順）。
    /// 同じ大きさが複数あるときは、細かく描ける（ピクセル数が多い）もの、次に元とリフレッシュレートが近いものを使う。
    public static func select(from modes: [DisplayModeSummary], original: DisplayModeSummary) -> [DisplayModeSummary] {
        let aspect = Double(original.width) / Double(max(original.height, 1))
        var best: [DisplayResolution: DisplayModeSummary] = [:]
        for mode in modes where mode.usableForDesktop && mode.width < original.width && mode.width >= minimumWidth {
            guard abs(Double(mode.width) / Double(max(mode.height, 1)) - aspect) < 0.02 else { continue }
            if let chosen = best[mode.resolution], !isPreferred(mode, over: chosen, original: original) { continue }
            best[mode.resolution] = mode
        }
        return best.values.sorted { $0.width > $1.width }
    }

    private static func isPreferred(_ a: DisplayModeSummary, over b: DisplayModeSummary, original: DisplayModeSummary) -> Bool {
        if a.pixelWidth != b.pixelWidth { return a.pixelWidth > b.pixelWidth }
        return abs(a.refreshRate - original.refreshRate) < abs(b.refreshRate - original.refreshRate)
    }
}
