import AppKit
import CoreGraphics
import os
import RemoteCore

/// このMacの4本指スワイプ（Mission Control・アプリケーションExposé・操作スペース）を、
/// 接続ウインドウが前面のときだけ横取りして接続先へ送る（試験的）。
///
/// macOS はこれらのジェスチャーをアプリより先に Dock 向けのイベントとして処理するため、
/// セッションのイベントタップで Dock 向けのスワイプ（DockSwipe）を捕まえて止める。
/// イベントの種類と項目の番号は公開されていない値（macOS 26 での実例に基づく。27 以降は変わる可能性がある）。
/// 動かすにはアクセシビリティの許可が必要。
@MainActor
final class DockSwipeInterceptor {
    // 公開されていない値（CGSInternal 由来）
    private static let gestureType: UInt32 = 29 // kCGSEventGesture
    private static let dockControlType: UInt32 = 30 // kCGSEventDockControl
    private static let hidTypeField = CGEventField(rawValue: 110)! // ジェスチャーの種類
    private static let dockSwipe: Int64 = 23 // kIOHIDEventTypeDockSwipe
    private static let motionField = CGEventField(rawValue: 123)! // 1 = 横、2 = 縦
    private static let progressField = CGEventField(rawValue: 124)!
    private static let velocityXField = CGEventField(rawValue: 129)!
    private static let velocityYField = CGEventField(rawValue: 130)!
    private static let phaseField = CGEventField(rawValue: 132)! // 1 開始、2 変化、4 終了、8 取り消し

    private static let logger = Logger(subsystem: "technology.ansung.DocodemoWorkMac", category: "gesture")

    /// 横取りしたスワイプの向き（指を動かした向き）
    var onSwipe: ((SwipeDirection) -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var tracking = false
    private var fired = false

    static var isPermitted: Bool { AXIsProcessTrusted() }

    /// アクセシビリティの許可を求める（システムの確認が出る）
    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    var isRunning: Bool { tap != nil }

    func start() {
        guard tap == nil, Self.isPermitted else { return }
        let mask = CGEventMask(1) << CGEventMask(Self.gestureType) | CGEventMask(1) << CGEventMask(Self.dockControlType)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let interceptor = Unmanaged<DockSwipeInterceptor>.fromOpaque(info).takeUnretainedValue()
                // タップはメインスレッドの実行ループで動かしている
                return MainActor.assumeIsolated { interceptor.handle(type, event) }
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            Self.logger.error("イベントタップを作れませんでした")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        Self.logger.notice("4本指スワイプの横取りを開始")
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        tracking = false
        fired = false
        Self.logger.notice("4本指スワイプの横取りを終了")
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        // 処理が遅いとシステムがタップを止めるので、そのときは付け直す
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == Self.gestureType || type.rawValue == Self.dockControlType,
              event.getIntegerValueField(Self.hidTypeField) == Self.dockSwipe
        else { return Unmanaged.passUnretained(event) }

        // 向きと進み具合は Dock 向けのイベントで判断し、対になるジェスチャーのイベントも一緒に止める
        guard type.rawValue == Self.dockControlType else { return nil }
        let vertical = event.getIntegerValueField(Self.motionField) == 2
        let progress = event.getDoubleValueField(Self.progressField)
        switch event.getIntegerValueField(Self.phaseField) {
        case 1:
            tracking = true
            fired = false
        case 2:
            if !fired, progress != 0 {
                fire(vertical: vertical, sign: progress, source: "progress")
            }
        case 4:
            if !fired {
                let velocity = event.getDoubleValueField(vertical ? Self.velocityYField : Self.velocityXField)
                if velocity != 0 { fire(vertical: vertical, sign: velocity, source: "velocity") }
            }
            tracking = false
        case 8:
            tracking = false
        default:
            break
        }
        return nil
    }

    private func fire(vertical: Bool, sign: Double, source: String) {
        fired = true
        // macOS 26 の Dock 向けイベントでは、正の値が「上」「右」に指を動かした向き。
        // 上下は実機で確認済み（上に払うと正）。左右は iss の記述に合わせた（未確認のため値を記録する）
        let direction: SwipeDirection = vertical ? (sign > 0 ? .up : .down) : (sign > 0 ? .right : .left)
        Self.logger.notice("DockSwipe vertical=\(vertical) \(source, privacy: .public)=\(sign) → \(direction.rawValue, privacy: .public)")
        onSwipe?(direction)
    }
}
