import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt
import RemoteCore
import ServiceManagement

// MARK: - 権限

enum Permissions {
    /// 画面収録（ScreenCaptureKit）
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    /// 入力イベントの送信（システム設定の「アクセシビリティ」）
    static var accessibility: Bool { CGPreflightPostEventAccess() }

    static func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
    }

    static func requestAccessibility() {
        _ = CGRequestPostEventAccess()
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openKeyboardShortcutSettings() {
        open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }

    private static func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

// MARK: - 電源

/// スリープ抑止とディスプレイの復帰。
/// Mac がスリープするとネットワークから見えなくなるため、受付中は「自動スリープ」だけを止める（ディスプレイの消灯は許す）。
final class PowerManager {
    private var systemAssertion: IOPMAssertionID = 0
    private var displayAssertion: IOPMAssertionID = 0

    func setPreventSystemSleep(_ enabled: Bool) {
        if enabled, systemAssertion == 0 {
            IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "DocodemoWork: iPhoneからの接続を待っています" as CFString,
                &systemAssertion
            )
        } else if !enabled, systemAssertion != 0 {
            IOPMAssertionRelease(systemAssertion)
            systemAssertion = 0
        }
    }

    /// 接続中はディスプレイも消灯させない（消灯すると映像が止まるため）
    func setSessionActive(_ active: Bool) {
        if active, displayAssertion == 0 {
            Self.wakeDisplay()
            IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "DocodemoWork: iPhoneから操作中" as CFString,
                &displayAssertion
            )
        } else if !active, displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion)
            displayAssertion = 0
        }
    }

    var isPreventingSleep: Bool { systemAssertion != 0 }

    static func wakeDisplay() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("DocodemoWork: 画面を表示" as CFString, kIOPMUserActiveLocal, &id)
        if id != 0 {
            // ユーザー操作の宣言は一時的なものなので、少し後に解放する
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { IOPMAssertionRelease(id) }
        }
    }
}

// MARK: - ロック・ディスプレイ状態

enum LockMonitor {
    static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    static func isMainDisplayAsleep() -> Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    /// ロック・解除の通知を受け取る。戻り値は監視の解除に使う。
    static func observe(_ handler: @escaping () -> Void) -> [NSObjectProtocol] {
        let center = DistributedNotificationCenter.default()
        return ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"].map { name in
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in handler() }
        }
    }
}

// MARK: - ディスプレイ一覧（画面収録の許可がなくても取得できる）

enum DisplayCatalog {
    static func activeDisplays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        let names = screenNames()
        return ids.prefix(Int(count)).map { id in
            let bounds = CGDisplayBounds(id)
            let pixelWidth = CGDisplayCopyDisplayMode(id).map { Double($0.pixelWidth) } ?? bounds.width
            let scale = bounds.width > 0 ? pixelWidth / bounds.width : 1
            return DisplayInfo(
                id: id,
                name: names[id] ?? "ディスプレイ \(id)",
                width: Int(bounds.width),
                height: Int(bounds.height),
                scale: max(1, scale),
                isMain: CGDisplayIsMain(id) != 0,
                x: Int(bounds.minX),
                y: Int(bounds.minY)
            )
        }
    }

    private static func screenNames() -> [CGDirectDisplayID: String] {
        var result: [CGDirectDisplayID: String] = [:]
        let read = {
            for screen in NSScreen.screens {
                if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    result[number.uint32Value] = screen.localizedName
                }
            }
        }
        if Thread.isMainThread { read() } else { DispatchQueue.main.sync(execute: read) }
        return result
    }
}

// MARK: - この Mac の名前

enum MacModel {
    /// iPhone などの一覧に出す、この Mac の名前。「Mac mini」「MacBook Air」のような製品名だけにする。
    /// 製品名が分からない Mac（古い機種など）では、コンピュータ名を使う。
    static func productName() -> String {
        let marketing = marketingName()
        let identifier = modelIdentifier()
        // Host.current() は名前の解決で時間がかかることがあるので、製品名が分からないときだけ読む
        let needsComputerName = HostNaming.productName(marketingName: marketing, modelIdentifier: identifier, computerName: nil) == "Mac"
        return HostNaming.productName(
            marketingName: marketing,
            modelIdentifier: identifier,
            computerName: needsComputerName ? (Host.current().localizedName ?? ProcessInfo.processInfo.hostName) : nil
        )
    }

    /// Apple シリコンの Mac が持っている製品名（例: "Mac mini (M6)"）。Intel の Mac には無い。
    private static func marketingName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != MACH_PORT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data
        else { return nil }
        let name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        return name.isEmpty ? nil : name
    }

    /// 機種の ID（例: "Mac18,5"、"Macmini9,1"）
    private static func modelIdentifier() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var model = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0 else { return nil }
        let name = String(cString: model)
        return name.isEmpty ? nil : name
    }
}

// MARK: - ログイン時に起動

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

// MARK: - Tailscale

struct TailscaleSnapshot: Equatable {
    var addresses: [InterfaceAddress]
    var dnsName: String?

    var isConnected: Bool { !addresses.isEmpty }
    var ipv4: String? { addresses.first { !$0.isIPv6 }?.address }

    /// iPhone に伝える接続先候補（MagicDNS 名 → IPv4 → IPv6）
    var connectAddresses: [String] {
        var list: [String] = []
        if let dnsName { list.append(dnsName) }
        list += addresses.filter { !$0.isIPv6 }.map(\.address)
        list += addresses.filter(\.isIPv6).map(\.address)
        return list
    }
}

enum TailscaleInfo {
    private static let cliCandidates = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
    ]

    /// `tailscale status --json` から MagicDNS 名を読む（CLI が無ければ nil）
    static func fetchDNSName() async -> String? {
        guard let json = await runJSON(["status", "--json"]),
              let me = json["Self"] as? [String: Any],
              var name = me["DNSName"] as? String, !name.isEmpty
        else { return nil }
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }

    /// Tailscale の「Shields Up」（受信接続をすべて拒否）がオンか。読めなければ nil。
    /// オンだと iPhone からこの Mac に一切つながらない。
    static func fetchShieldsUp() async -> Bool? {
        guard let json = await runJSON(["debug", "prefs"]) else { return nil }
        return json["ShieldsUp"] as? Bool
    }

    private static func runJSON(_ arguments: [String]) async -> [String: Any]? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: run(arguments).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
            }
        }
    }

    private static func run(_ arguments: [String]) -> Data? {
        for path in cliCandidates where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            do {
                try process.run()
            } catch {
                continue
            }
            let deadline = Date().addingTimeInterval(4)
            while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning {
                process.terminate()
                continue
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if process.terminationStatus == 0, !data.isEmpty { return data }
        }
        return nil
    }
}
