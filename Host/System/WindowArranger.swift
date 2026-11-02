import AppKit
import ApplicationServices

/// 前面のウインドウを、表示中ディスプレイの画面いっぱい（メニューバーと Dock を除く）に広げる。
/// アクセシビリティ API でウインドウの位置と大きさを書き換える。
enum WindowArranger {
    enum Failure: Error {
        case notPermitted
        case noWindow
        case fullScreen
        case notResizable

        var message: String {
            switch self {
            case .notPermitted: "Macでアクセシビリティが許可されていないため、ウインドウを動かせません。"
            case .noWindow: "前面にウインドウがありません。"
            case .fullScreen: "フルスクリーン表示のウインドウは最大化できません。"
            case .notResizable: "このウインドウは大きさを変えられません。"
            }
        }
    }

    static func maximizeFrontWindow(on displayID: CGDirectDisplayID) throws {
        guard AXIsProcessTrusted() else { throw Failure.notPermitted }
        guard let pid = onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) else { throw Failure.noWindow }
        let app = AXUIElementCreateApplication(pid)
        // 応答しないアプリを待ち続けないようにする
        AXUIElementSetMessagingTimeout(app, 1)
        guard let window = frontWindow(of: app) else { throw Failure.noWindow }
        if bool(window, "AXFullScreen") == true { throw Failure.fullScreen }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &settable) == .success, settable.boolValue else {
            throw Failure.notResizable
        }
        let frame = usableFrame(of: displayID)
        // 支援機能向けの拡張表示がオンのアプリでは大きさの変更が途中で止まることがあるため、その間だけ切る
        let enhanced = bool(app, "AXEnhancedUserInterface") == true
        if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, false as CFTypeRef) }
        defer {
            if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, true as CFTypeRef) }
        }
        setPosition(window, frame.origin)
        setSize(window, frame.size)
        // 大きさに合わせて位置を直すアプリがあるので、もう一度合わせる
        setPosition(window, frame.origin)
    }

    private static func frontWindow(of app: AXUIElement) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                return (value as! AXUIElement)
            }
        }
        return nil
    }

    /// メニューバーと Dock を除いた範囲（アクセシビリティ API と同じ、左上が原点の座標）
    private static func usableFrame(of displayID: CGDirectDisplayID) -> CGRect {
        let bounds = CGDisplayBounds(displayID)
        let insets: NSEdgeInsets? = onMain {
            guard let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
            }) else { return nil }
            let full = screen.frame
            let visible = screen.visibleFrame
            return NSEdgeInsets(top: full.maxY - visible.maxY, left: visible.minX - full.minX, bottom: visible.minY - full.minY, right: full.maxX - visible.maxX)
        }
        guard let insets else { return bounds }
        return CGRect(
            x: bounds.minX + insets.left,
            y: bounds.minY + insets.top,
            width: bounds.width - insets.left - insets.right,
            height: bounds.height - insets.top - insets.bottom
        )
    }

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func setPosition(_ element: AXUIElement, _ point: CGPoint) {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    private static func setSize(_ element: AXUIElement, _ size: CGSize) {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
    }

    private static func onMain<T>(_ body: () -> T) -> T {
        Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
    }
}
