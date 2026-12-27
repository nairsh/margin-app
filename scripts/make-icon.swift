#!/usr/bin/env swift
// Draws the Margin app icon: a ruled page with a red margin line and one blue ink stroke.
// Writes App/Assets.xcassets/AppIcon.appiconset (iOS light, dark and tinted 1024 px, plus the macOS sizes).
//
//   swift scripts/make-icon.swift            # from the repo root
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Style { case light, dark, tinted }

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// Draws the artwork into `rect` (designed on a 1024 grid, origin top-left).
func drawArt(_ ctx: CGContext, in rect: CGRect, style: Style) {
    let (paper, rule, margin, ink): (CGColor, CGColor, CGColor, CGColor) = switch style {
    case .light: (rgb(0xFBF8F1), rgb(0xC9DAF0), rgb(0xE5484D), rgb(0x1F4FD1))
    case .dark: (rgb(0x1B1C20), rgb(0x34445C), rgb(0xE5484D), rgb(0x7FA7FF))
    case .tinted: (rgb(0x000000), rgb(0x3A3A3A), rgb(0x8C8C8C), rgb(0xFFFFFF))
    }
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.minY)
    ctx.scaleBy(x: rect.width / 1024, y: rect.height / 1024)
    ctx.setFillColor(paper)
    ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    // Ruled lines.
    ctx.setStrokeColor(rule)
    ctx.setLineWidth(10)
    for y in stride(from: 256, through: 896, by: 128) {
        ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: 1024, y: y))
    }
    ctx.strokePath()
    // Margin line.
    ctx.setStrokeColor(margin)
    ctx.setLineWidth(14)
    ctx.move(to: CGPoint(x: 268, y: 0)); ctx.addLine(to: CGPoint(x: 268, y: 1024))
    ctx.strokePath()
    // One ink stroke, like a quick handwritten flourish.
    ctx.setStrokeColor(ink)
    ctx.setLineWidth(46)
    ctx.move(to: CGPoint(x: 350, y: 630))
    ctx.addCurve(to: CGPoint(x: 560, y: 500), control1: CGPoint(x: 430, y: 370), control2: CGPoint(x: 540, y: 360))
    ctx.addCurve(to: CGPoint(x: 740, y: 540), control1: CGPoint(x: 580, y: 650), control2: CGPoint(x: 680, y: 700))
    ctx.addCurve(to: CGPoint(x: 870, y: 440), control1: CGPoint(x: 790, y: 410), control2: CGPoint(x: 830, y: 400))
    ctx.strokePath()
    ctx.restoreGState()
}

func image(size: Int, mac: Bool, style: Style) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        // App Store Connect rejects an iOS icon with alpha; the mac shape needs it for its corners.
                        bitmapInfo: (mac ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(size)) // top-left origin
    ctx.scaleBy(x: 1, y: -1)
    let s = CGFloat(size) / 1024
    if mac {
        // macOS shape: a rounded square inset on the 1024 grid, with a soft shadow.
        let body = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
        let path = CGPath(roundedRect: body, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 10 * s), blur: 24 * s, color: rgb(0x000000, 0.3))
        ctx.addPath(path); ctx.setFillColor(rgb(0xFBF8F1)); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path); ctx.clip()
        drawArt(ctx, in: body, style: style)
    } else {
        drawArt(ctx, in: CGRect(x: 0, y: 0, width: size, height: size), style: style)
    }
    return ctx.makeImage()!
}

func write(_ image: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(url.path)") }
}

let set = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
var entries: [[String: Any]] = []
for (style, name, appearance) in [(Style.light, "AppIcon.png", String?.none), (.dark, "AppIcon-Dark.png", "dark"), (.tinted, "AppIcon-Tinted.png", "tinted")] {
    write(image(size: 1024, mac: false, style: style), set.appending(path: name))
    var entry: [String: Any] = ["filename": name, "idiom": "universal", "platform": "ios", "size": "1024x1024"]
    if let appearance { entry["appearances"] = [["appearance": "luminosity", "value": appearance]] }
    entries.append(entry)
}
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "AppIcon-mac-\(points)@\(scale)x.png"
        write(image(size: points * scale, mac: true, style: .light), set.appending(path: name))
        entries.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let info = ["author": "xcode", "version": 1] as [String: Any]
let json = try JSONSerialization.data(withJSONObject: ["images": entries, "info": info], options: [.prettyPrinted, .sortedKeys])
try json.write(to: set.appending(path: "Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": info], options: [.prettyPrinted, .sortedKeys])
    .write(to: set.deletingLastPathComponent().appending(path: "Contents.json"))
print("wrote \(set.path)")
