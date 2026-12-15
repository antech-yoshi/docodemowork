import AppKit
import Combine
import Foundation
import RemoteCore
import os

/// アップデートの設定と、起動し直すときに引き継ぐもの（UserDefaults の鍵）
enum UpdateKey {
    /// 起動したときと1日1回、自分から確かめるか
    static let automatic = "update.automatic"
    static let lastChecked = "update.lastChecked"
    /// 「あとで」にした版と、そのとき
    static let remindBuild = "update.remindBuild"
    static let remindLater = "update.remindLater"
    /// 入れ替えて起動し直すところの版（起動し直したら「更新しました」を出す）
    static let installedBuild = "update.installedBuild"
    /// 入れ替える前に接続していた Mac（起動し直したら、つなぎ直す）
    static let reopenHosts = "update.reopenHosts"
}

/// Mac 版の新しい版を GitHub の Release から探して、入れ替える。
///
/// - 確かめる時：起動したとき、そのあとは1日1回（設定でオフにできる）。メニューの「アップデートを確認…」からも確かめられる。
/// - 新しい版があれば、画面の右上に小さく知らせる。「更新して再起動」で取ってきて確かめ、入れ替えて起動し直す。
///   接続していた Mac には、起動し直したあとでつなぎ直す。「あとで」にした版は、1日たつまで自分からは知らせない。
/// - 版の番号・更新先のリポジトリは、scripts/install-mac-client.sh が組み立てるときにアプリへ入れる（開発版には無い）。
/// - 公開のリポジトリならトークンなしで読む。非公開のときだけ、設定で入れたトークンか gh のログインを使う（UpdateToken）。
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseCandidate)
        case downloading(ReleaseCandidate)
        case installing(ReleaseCandidate)
        case failed(title: String, message: String)
        case updated
    }

    @Published private(set) var phase: Phase = .idle {
        didSet {
            #if DEBUG
            if phase != oldValue { MacTestHooks.log("update phase: \(phase.logText)") }
            #endif
        }
    }

    @Published private(set) var lastChecked: Date?
    /// 見つけた新しい版（「あとで」にしても覚えておき、設定に出す）
    @Published private(set) var available: ReleaseCandidate?

    let current: AppBuild?
    let commit: String?
    /// 新しい版を探しに行く GitHub のリポジトリ（owner/name）。開発版では nil
    let repository: String?
    private let api: URL
    /// 起動し直したら、つなぎ直す Mac
    private var hostsToReopen: [UUID] = []
    private var justUpdated = false
    private var checking = false
    private var showsNextResult = false
    /// 見つけた新しい版を取ってくるときに、トークンが要るか（確かめたときにトークンが要った＝非公開のリポジトリ）
    private var releaseNeedsToken = false
    private var timer: Timer?
    private let logger = Logger(subsystem: "technology.ansung.DocodemoWorkMac", category: "update")

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }()

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        current = (info["CFBundleVersion"] as? String).flatMap(AppBuild.init)
        commit = (info["DocodemoWorkCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var repository = (info["DocodemoWorkUpdateRepository"] as? String).flatMap { ReleaseFeed.isValidRepository($0) ? $0 : nil }
        var api = ReleaseFeed.defaultAPI
        #if DEBUG
        if let testAPI = MacTestHooks.updateAPI {
            api = testAPI
            repository = MacTestHooks.updateRepository ?? "example/docodemowork"
        }
        #endif
        self.repository = repository
        self.api = api

        let defaults = UserDefaults.standard
        lastChecked = defaults.object(forKey: UpdateKey.lastChecked) as? Date
        // 入れ替えて起動し直したところか（入れ替えた版で動いているときだけ、そう扱う）
        if let installed = defaults.string(forKey: UpdateKey.installedBuild) {
            if let current, AppBuild(installed) == current {
                justUpdated = true
                hostsToReopen = (defaults.stringArray(forKey: UpdateKey.reopenHosts) ?? []).compactMap(UUID.init(uuidString:))
            }
            defaults.removeObject(forKey: UpdateKey.installedBuild)
            defaults.removeObject(forKey: UpdateKey.reopenHosts)
        }
    }

    // MARK: - 表示用

    /// 版の番号を、人が読める形にする（コミットの日時の形なら日時、そうでなければ番号）
    static func label(for build: AppBuild) -> String {
        guard let date = build.date else { return "ビルド \(build.text)" }
        return dateFormatter.string(from: date) + " の版"
    }

    var currentLabel: String {
        let label = current.map(Self.label(for:)) ?? "開発版"
        return commit.map { "\(label)（\($0)）" } ?? label
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy年M月d日 H:mm"
        return formatter
    }()

    private var isBusy: Bool {
        switch phase {
        case .downloading, .installing: true
        default: false
        }
    }

    var canCheck: Bool { !isBusy }

    // MARK: - 確かめる

    /// 起動したときに呼ぶ
    func start() {
        #if DEBUG
        MacTestHooks.log("update: running build \(current?.text ?? "?") from \(Bundle.main.bundleURL.path)")
        #endif
        if justUpdated {
            justUpdated = false
            phase = .updated
            UpdatePanel.shared.show(activate: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self, self.phase == .updated else { return }
                self.close()
            }
        }
        #if DEBUG
        if let script = MacTestHooks.updateScript {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.runTestScript(script) }
            return
        }
        #endif
        guard repository != nil else { return }
        // 起動したとき（ウインドウが開いて落ち着いてから）
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.checkAutomatically(evenIfRecent: true)
        }
        // そのあとは1時間ごとに見て、最後に確かめてから1日たっていれば確かめる（スリープから戻ったあとも）
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAutomatically(evenIfRecent: false) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func checkAutomatically(evenIfRecent: Bool) {
        guard UserDefaults.standard.bool(forKey: UpdateKey.automatic), repository != nil, !checking, !isBusy else { return }
        if !evenIfRecent, let lastChecked, Date().timeIntervalSince(lastChecked) < 24 * 3600 - 60 { return }
        runCheck()
    }

    /// メニューの「アップデートを確認…」・設定の「今すぐ確かめる」
    func checkNow() {
        guard !isBusy else {
            UpdatePanel.shared.show(activate: true)
            return
        }
        guard repository != nil else {
            phase = .failed(title: "アップデートを確かめられません", message: UpdateError.noRepository.localizedDescription)
            UpdatePanel.shared.show(activate: true)
            return
        }
        showsNextResult = true
        phase = .checking
        UpdatePanel.shared.show(activate: activatesPanel)
        if !checking { runCheck() }
    }

    private func runCheck() {
        checking = true
        Task {
            let result: Result<ReleaseCandidate?, Error>
            do {
                result = .success(try await fetchUpdate())
            } catch {
                result = .failure(error)
            }
            checking = false
            let shows = showsNextResult
            showsNextResult = false
            handle(result, shows: shows)
        }
    }

    private func handle(_ result: Result<ReleaseCandidate?, Error>, shows: Bool) {
        switch result {
        case let .success(release):
            lastChecked = Date()
            UserDefaults.standard.set(lastChecked, forKey: UpdateKey.lastChecked)
            available = release
            guard let release else {
                logger.notice("いまの版がいちばん新しい版です（\(self.current?.text ?? "?", privacy: .public)）")
                if shows { phase = .upToDate }
                return
            }
            logger.notice("新しい版があります: \(release.tag, privacy: .public)")
            guard !isBusy, shows || shouldRemind(release) else { return }
            phase = .available(release)
            UpdatePanel.shared.show(activate: shows && activatesPanel)
        case let .failure(error):
            logger.error("新しい版を確かめられませんでした: \(error.localizedDescription, privacy: .public)")
            if shows { phase = .failed(title: "アップデートを確かめられませんでした", message: error.localizedDescription) }
        }
    }

    /// 「あとで」にした版は、1日たつまで自分からは知らせない
    private func shouldRemind(_ release: ReleaseCandidate) -> Bool {
        let defaults = UserDefaults.standard
        guard let build = defaults.string(forKey: UpdateKey.remindBuild), AppBuild(build) == release.build,
              let since = defaults.object(forKey: UpdateKey.remindLater) as? Date
        else { return true }
        return Date().timeIntervalSince(since) >= 24 * 3600 - 60
    }

    private func fetchUpdate() async throws -> ReleaseCandidate? {
        guard let repository, let url = ReleaseFeed.releasesURL(repository: repository, api: api) else {
            throw UpdateError.noRepository
        }
        // 公開のリポジトリなら、トークンなしで読める。断られたとき（非公開のリポジトリ・回数の上限）だけ、トークンを付けて聞き直す。
        // 保存したトークンが古くなっても、公開のリポジトリなら確かめ続けられる
        var (data, response) = try await fetchReleases(url, token: nil)
        var token: String?
        if Self.mayNeedToken(response) {
            token = await UpdateToken.resolve()?.token
            if let token { (data, response) = try await fetchReleases(url, token: token) }
        }
        try Self.checkStatus(response, withToken: token != nil)
        let release: ReleaseCandidate?
        do {
            release = try ReleaseFeed.update(inGitHubResponse: data, current: current)
        } catch {
            throw UpdateError.invalidResponse
        }
        releaseNeedsToken = token != nil
        return release
    }

    private func fetchReleases(_ url: URL, token: String?) async throws -> (Data, URLResponse) {
        let request = gitHubRequest(url, token: token, accept: "application/vnd.github+json")
        return try await load { try await self.session.data(for: request, delegate: RedirectGuard(origin: url)) }
    }

    private func gitHubRequest(_ url: URL, token: String?, accept: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("DocodemoWork-Mac", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// 通信の失敗を、利用者に見せる言葉に直す
    private func load<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as URLError {
            throw UpdateError.network(error.localizedDescription)
        }
    }

    /// トークンなしで聞いて断られたか（非公開のリポジトリは 404、回数の上限は 403・429 になる）
    private static func mayNeedToken(_ response: URLResponse) -> Bool {
        [401, 403, 404, 429].contains((response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func checkStatus(_ response: URLResponse, withToken: Bool) throws {
        guard let http = response as? HTTPURLResponse else { throw UpdateError.invalidResponse }
        switch http.statusCode {
        case 200..<300: return
        case 401: throw UpdateError.unauthorized
        case 404: throw withToken ? UpdateError.notFound : UpdateError.privateRepository
        case 403, 429: throw UpdateError.refused(http.statusCode)
        default: throw UpdateError.http(http.statusCode)
        }
    }

    // MARK: - 入れ替える

    /// 「更新して再起動」
    func install() {
        guard case let .available(release) = phase else { return }
        phase = .downloading(release)
        Task {
            do {
                let zip = try await download(release)
                let folder = zip.deletingLastPathComponent()
                phase = .installing(release)
                let appURL = Bundle.main.bundleURL
                let current = self.current
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try UpdateInstaller.install(zip: zip, expected: release.build, current: current, appURL: appURL)
                    }.value
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    throw error
                }
                try? FileManager.default.removeItem(at: folder)
                logger.notice("\(release.tag, privacy: .public) に入れ替えました。起動し直します")
                let defaults = UserDefaults.standard
                defaults.set(release.build.text, forKey: UpdateKey.installedBuild)
                defaults.set(SessionDirectory.shared.entries.keys.map(\.uuidString), forKey: UpdateKey.reopenHosts)
                defaults.removeObject(forKey: UpdateKey.remindBuild)
                defaults.removeObject(forKey: UpdateKey.remindLater)
                defaults.synchronize()
                let arguments = relaunchArguments
                // 試しの自動操作で起動し直すときは、前に出さない（同じ Mac を使っている人の邪魔をしないように）
                try UpdateInstaller.relaunch(appURL, arguments: arguments, inBackground: !arguments.isEmpty)
            } catch {
                logger.error("新しい版に入れ替えられませんでした: \(error.localizedDescription, privacy: .public)")
                phase = .failed(title: "新しい版に入れ替えられませんでした", message: error.localizedDescription)
                UpdatePanel.shared.show(activate: false)
            }
        }
    }

    private func download(_ release: ReleaseCandidate) async throws -> URL {
        // 確かめたときにトークンが要ったとき（非公開のリポジトリ）だけ、トークンを付ける
        let token: String?
        if releaseNeedsToken {
            guard let resolved = await UpdateToken.resolve()?.token else { throw UpdateError.privateRepository }
            token = resolved
        } else {
            token = nil
        }
        let request = gitHubRequest(release.assetURL, token: token, accept: "application/octet-stream")
        let (temporary, response) = try await load {
            try await self.session.download(for: request, delegate: RedirectGuard(origin: release.assetURL))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DocodemoWorkUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appendingPathComponent(ReleaseFeed.assetName)
        try FileManager.default.moveItem(at: temporary, to: zip)
        do {
            try Self.checkStatus(response, withToken: token != nil)
            let size = (try FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? NSNumber)?.intValue ?? -1
            if release.assetSize > 0, size != release.assetSize { throw UpdateError.incomplete }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return zip
    }

    /// 自分から確かめたときに、知らせを前に出して操作できるようにするか（試しの自動操作のときは前に出さない）
    private var activatesPanel: Bool {
        #if DEBUG
        return MacTestHooks.updateScript == nil
        #else
        return true
        #endif
    }

    /// 起動し直すときに渡す引数（開発版で、試しの更新サーバーとテスト用の画面の指定だけを引き継ぐ。
    /// 自動の接続は引き継がないので、起動し直したあとの接続は、つなぎ直しの働きだけで起きる）
    private var relaunchArguments: [String] {
        #if DEBUG
        let kept: Set<String> = ["-testWindowScreen", "-testUpdateAPI", "-testUpdateRepository", "-testUpdateToken"]
        var arguments: [String] = []
        var iterator = ProcessInfo.processInfo.arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            guard kept.contains(argument), let value = iterator.next() else { continue }
            arguments += [argument, value]
        }
        return arguments
        #else
        return []
        #endif
    }

    // MARK: - 知らせを閉じる

    /// 「あとで」
    func later() {
        if case let .available(release) = phase {
            UserDefaults.standard.set(release.build.text, forKey: UpdateKey.remindBuild)
            UserDefaults.standard.set(Date(), forKey: UpdateKey.remindLater)
        }
        close()
    }

    func close() {
        if !isBusy { phase = .idle }
        UpdatePanel.shared.hide()
    }

    /// 知らせの閉じるボタンで閉じたとき
    func panelClosed() {
        if case .available = phase {
            later()
        } else if !isBusy {
            phase = .idle
        }
    }

    /// 起動し直したあとでつなぎ直す Mac（1回だけ返す）
    func takeHostsToReopen() -> [UUID] {
        defer { hostsToReopen = [] }
        return hostsToReopen
    }

    #if DEBUG
    /// -testUpdateScript：起動したら確かめ、install を含めば新しい版に入れ替えるところまで進める。
    /// afterConnect を含めば、接続ウインドウが開いて接続が始まってから確かめる（起動し直したあとのつなぎ直しを確かめるため）
    private func runTestScript(_ script: String) {
        if script.contains("afterConnect"), SessionDirectory.shared.entries.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.runTestScript(script) }
            return
        }
        if script.contains("afterConnect") {
            MacTestHooks.log("update: connected to \(SessionDirectory.shared.entries.count) host(s), checking")
        }
        checkNow()
        guard script.contains("install") else { return }
        var observer: AnyCancellable?
        observer = $phase.sink { [weak self] phase in
            guard case .available = phase else { return }
            observer?.cancel()
            DispatchQueue.main.async { self?.install() }
        }
        testObserver = observer
    }

    private var testObserver: AnyCancellable?
    #endif
}

#if DEBUG
private extension Updater.Phase {
    var logText: String {
        switch self {
        case .idle: "idle"
        case .checking: "checking"
        case .upToDate: "upToDate"
        case let .available(release): "available \(release.tag)"
        case let .downloading(release): "downloading \(release.tag)"
        case let .installing(release): "installing \(release.tag)"
        case let .failed(title, message): "failed \(title): \(message)"
        case .updated: "updated"
        }
    }
}
#endif

enum UpdateError: LocalizedError {
    case noRepository
    case privateRepository
    case unauthorized
    case notFound
    case refused(Int)
    case http(Int)
    case network(String)
    case invalidResponse
    case incomplete

    var errorDescription: String? {
        switch self {
        case .noRepository:
            "このアプリには、新しい版を探しに行く先が入っていません（Xcode から動かした開発版など）。scripts/install-mac-client.sh で組み立てて入れたアプリで使えます。"
        case .privateRepository:
            "GitHub にリポジトリが見つかりません。非公開のリポジトリなら、設定（⌘,）の「アップデート」でトークンを入れるか、この Mac の gh（GitHub CLI）で gh auth login を実行してください。"
        case .unauthorized:
            "GitHub のトークンが使えません（期限切れか、打ち間違いかもしれません）。設定（⌘,）の「アップデート」で入れ直してください。"
        case .notFound:
            "リポジトリが見つかりません。トークンに、このリポジトリの「Contents」を読む権限があるか確かめてください。"
        case let .refused(code):
            "GitHub に断られました（\(code)）。しばらくしてから、もう一度お試しください。"
        case let .http(code):
            "GitHub から思わぬ返事がありました（\(code)）。"
        case let .network(message):
            "GitHub に接続できませんでした（\(message)）。"
        case .invalidResponse:
            "GitHub の返事を読めませんでした。"
        case .incomplete:
            "新しい版の zip を最後まで取れませんでした。もう一度お試しください。"
        }
    }
}

/// GitHub は zip を別の場所（署名付きの URL）へ転送して渡す。転送先には GitHub のトークンを送らない
private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    private let origin: URL

    init(origin: URL) {
        self.origin = origin
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        var next = request
        if !Self.sameOrigin(next.url, origin) {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return next
    }

    private static func sameOrigin(_ url: URL?, _ origin: URL) -> Bool {
        guard let url else { return false }
        return url.scheme?.lowercased() == origin.scheme?.lowercased()
            && url.host?.lowercased() == origin.host?.lowercased()
            && port(url) == port(origin)
    }

    private static func port(_ url: URL) -> Int? {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil)
    }
}
