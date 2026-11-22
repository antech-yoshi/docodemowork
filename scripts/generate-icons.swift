#!/usr/bin/env swift
// アプリアイコン（iPhone 用 1024px と、Mac のホスト・Mac 版クライアント用の各サイズ）を描いてアセットカタログに書き出す。
// 使い方: swift scripts/generate-icons.swift
import AppKit
import CoreGraphics
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

func makeContext(_ size: Int) -> CGContext {
    CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
}

/// 画面の下に描く「操作する側」の道具
enum Controller {
    /// iPhone 版とホスト：トラックパッドと指の軌跡
    case trackpad
    /// Mac 版：ノートブック
    case laptop
}

/// rect の中にアイコンの図柄を描く（rect は背景の角丸四角形）
func drawArtwork(in ctx: CGContext, rect: CGRect, cornerRadius: CGFloat, controller: Controller = .trackpad) {
    let s = rect.width
    let background = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.saveGState()
    ctx.addPath(background)
    ctx.clip()
    let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [
            CGColor(red: 0.22, green: 0.52, blue: 0.98, alpha: 1),
            CGColor(red: 0.10, green: 0.20, blue: 0.55, alpha: 1),
        ] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])

    // 画面（上）
    let screen = CGRect(x: rect.minX + s * 0.17, y: rect.minY + s * 0.40, width: s * 0.66, height: s * 0.42)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.addPath(CGPath(roundedRect: screen, cornerWidth: s * 0.05, cornerHeight: s * 0.05, transform: nil))
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setLineWidth(s * 0.035)
    ctx.addPath(CGPath(roundedRect: screen, cornerWidth: s * 0.05, cornerHeight: s * 0.05, transform: nil))
    ctx.strokePath()

    // 本物のポインター（矢印）
    let tip = CGPoint(x: screen.minX + screen.width * 0.42, y: screen.maxY - screen.height * 0.22)
    let u = s * 0.0042
    let arrow = CGMutablePath()
    arrow.move(to: tip)
    arrow.addLine(to: CGPoint(x: tip.x, y: tip.y - 40 * u))
    arrow.addLine(to: CGPoint(x: tip.x + 9.5 * u, y: tip.y - 31 * u))
    arrow.addLine(to: CGPoint(x: tip.x + 16 * u, y: tip.y - 45 * u))
    arrow.addLine(to: CGPoint(x: tip.x + 22 * u, y: tip.y - 42 * u))
    arrow.addLine(to: CGPoint(x: tip.x + 15.5 * u, y: tip.y - 28.5 * u))
    arrow.addLine(to: CGPoint(x: tip.x + 28 * u, y: tip.y - 28 * u))
    arrow.closeSubpath()
    ctx.addPath(arrow)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setStrokeColor(CGColor(red: 0.07, green: 0.12, blue: 0.3, alpha: 1))
    ctx.setLineWidth(s * 0.012)
    ctx.setLineJoin(.round)
    ctx.drawPath(using: .fillStroke)

    if controller == .laptop {
        // ノートブック（下）：ふたと本体、画面にポインターの点
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 0.92)
        let lid = CGRect(x: rect.minX + s * 0.33, y: rect.minY + s * 0.165, width: s * 0.34, height: s * 0.165)
        let base = CGRect(x: rect.minX + s * 0.26, y: rect.minY + s * 0.115, width: s * 0.48, height: s * 0.04)
        ctx.setFillColor(white)
        ctx.addPath(CGPath(roundedRect: lid, cornerWidth: s * 0.025, cornerHeight: s * 0.025, transform: nil))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: base, cornerWidth: s * 0.02, cornerHeight: s * 0.02, transform: nil))
        ctx.fillPath()
        ctx.setFillColor(CGColor(red: 0.22, green: 0.52, blue: 0.98, alpha: 1))
        let dot = s * 0.045
        ctx.fillEllipse(in: CGRect(x: lid.midX - dot / 2 + s * 0.05, y: lid.midY - dot / 2, width: dot, height: dot))
        ctx.restoreGState()
        return
    }

    // トラックパッド（下）と指の軌跡
    let pad = CGRect(x: rect.minX + s * 0.29, y: rect.minY + s * 0.12, width: s * 0.42, height: s * 0.2)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
    ctx.addPath(CGPath(roundedRect: pad, cornerWidth: s * 0.04, cornerHeight: s * 0.04, transform: nil))
    ctx.fillPath()
    ctx.setFillColor(CGColor(red: 0.22, green: 0.52, blue: 0.98, alpha: 1))
    let dot = s * 0.05
    ctx.fillEllipse(in: CGRect(x: pad.midX - dot / 2 + s * 0.06, y: pad.midY - dot / 2, width: dot, height: dot))
    ctx.setStrokeColor(CGColor(red: 0.22, green: 0.52, blue: 0.98, alpha: 0.45))
    ctx.setLineWidth(s * 0.018)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: pad.midX - s * 0.1, y: pad.midY - s * 0.02))
    ctx.addQuadCurve(to: CGPoint(x: pad.midX + s * 0.04, y: pad.midY), control: CGPoint(x: pad.midX - s * 0.03, y: pad.midY + s * 0.04))
    ctx.strokePath()
    ctx.restoreGState()
}

func writePNG(_ ctx: CGContext, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

func ensureDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

// iPhone（全面を塗る。角丸はOSが付ける）
let iosDir = root.appendingPathComponent("Client/Resources/Assets.xcassets/AppIcon.appiconset")
try ensureDirectory(iosDir)
let ios = makeContext(1024)
drawArtwork(in: ios, rect: CGRect(x: 0, y: 0, width: 1024, height: 1024), cornerRadius: 0)
try writePNG(ios, to: iosDir.appendingPathComponent("icon-1024.png"))
try """
{
  "images" : [
    { "filename" : "icon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
""".write(to: iosDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

// Mac（余白付きの角丸四角形）
func writeMacIcons(to path: String, controller: Controller) throws {
    let macDir = root.appendingPathComponent(path)
    try ensureDirectory(macDir)
    var entries: [String] = []
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = base * scale
            let ctx = makeContext(px)
            let inset = CGFloat(px) * 0.1
            let rect = CGRect(x: inset, y: inset, width: CGFloat(px) - inset * 2, height: CGFloat(px) - inset * 2)
            drawArtwork(in: ctx, rect: rect, cornerRadius: rect.width * 0.225, controller: controller)
            let name = "mac-\(base)@\(scale)x.png"
            try writePNG(ctx, to: macDir.appendingPathComponent(name))
            entries.append("    { \"filename\" : \"\(name)\", \"idiom\" : \"mac\", \"scale\" : \"\(scale)x\", \"size\" : \"\(base)x\(base)\" }")
        }
    }
    try """
    {
      "images" : [
    \(entries.joined(separator: ",\n"))
      ],
      "info" : { "author" : "xcode", "version" : 1 }
    }
    """.write(to: macDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}

try writeMacIcons(to: "Host/Resources/Assets.xcassets/AppIcon.appiconset", controller: .trackpad)
try writeMacIcons(to: "MacClient/Resources/Assets.xcassets/AppIcon.appiconset", controller: .laptop)

// 共通: カタログ本体とアクセントカラー
for catalog in ["Client/Resources/Assets.xcassets", "Host/Resources/Assets.xcassets", "MacClient/Resources/Assets.xcassets"] {
    let dir = root.appendingPathComponent(catalog)
    try """
    { "info" : { "author" : "xcode", "version" : 1 } }
    """.write(to: dir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
    let accent = dir.appendingPathComponent("AccentColor.colorset")
    try ensureDirectory(accent)
    try """
    {
      "colors" : [
        { "color" : { "color-space" : "srgb", "components" : { "alpha" : "1.000", "blue" : "0.922", "green" : "0.388", "red" : "0.145" } }, "idiom" : "universal" }
      ],
      "info" : { "author" : "xcode", "version" : 1 }
    }
    """.write(to: accent.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}
print("アイコンを書き出しました")
