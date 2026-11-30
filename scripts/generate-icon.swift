#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics
import ImageIO

/// 使用苹果原生 CoreGraphics + ImageIO 直接生成全分辨率 macOS AppIcon.icns
let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: generate-icon.swift <output_icns_path>\n", stderr)
    exit(1)
}
let outputICNS = URL(fileURLWithPath: args[1])
try FileManager.default.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: nil)

func renderIconPNGData(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // 1. macOS 风格圆角矩形底板（留出约 9% 外边距以匹配系统 Dock 视觉大小）
    let inset = s * 0.09
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = bgRect.width * 0.225
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // 轻微底部阴影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(bgPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.62, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // 渐变背景（深海蓝 -> 靛蓝青）
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let bgColors = [
        NSColor(calibratedRed: 0.09, green: 0.16, blue: 0.42, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.12, green: 0.36, blue: 0.78, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.10, green: 0.56, blue: 0.88, alpha: 1.0).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: bgRect.minX, y: bgRect.minY),
            end: CGPoint(x: bgRect.maxX, y: bgRect.maxY),
            options: []
        )
    }

    // 顶部柔和光泽高光
    let highlightRect = CGRect(x: bgRect.minX, y: bgRect.midY, width: bgRect.width, height: bgRect.height * 0.6)
    let hlColors = [
        NSColor.white.withAlphaComponent(0.0).cgColor,
        NSColor.white.withAlphaComponent(0.16).cgColor
    ] as CFArray
    if let hlGrad = CGGradient(colorsSpace: colorSpace, colors: hlColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            hlGrad,
            start: CGPoint(x: highlightRect.midX, y: highlightRect.minY),
            end: CGPoint(x: highlightRect.midX, y: highlightRect.maxY),
            options: []
        )
    }

    // 2. 服务器托盘底座（底部白色圆角卡片）
    let driveW = bgRect.width * 0.68
    let driveH = bgRect.height * 0.22
    let driveRect = CGRect(
        x: bgRect.midX - driveW / 2,
        y: bgRect.minY + bgRect.height * 0.16,
        width: driveW,
        height: driveH
    )
    let drivePath = CGPath(roundedRect: driveRect, cornerWidth: driveH * 0.32, cornerHeight: driveH * 0.32, transform: nil)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    ctx.addPath(drivePath)
    ctx.fillPath()

    // 服务器指示灯（绿色活跃状态灯 + 两条接口槽）
    let dotR = driveH * 0.18
    let dotRect = CGRect(
        x: driveRect.minX + driveW * 0.12 - dotR,
        y: driveRect.midY - dotR,
        width: dotR * 2,
        height: dotR * 2
    )
    ctx.setFillColor(NSColor(calibratedRed: 0.16, green: 0.80, blue: 0.44, alpha: 1.0).cgColor)
    ctx.fillEllipse(in: dotRect)

    let slotH = driveH * 0.18
    let slotRect = CGRect(
        x: driveRect.maxX - driveW * 0.42,
        y: driveRect.midY - slotH / 2,
        width: driveW * 0.30,
        height: slotH
    )
    let slotPath = CGPath(roundedRect: slotRect, cornerWidth: slotH / 2, cornerHeight: slotH / 2, transform: nil)
    ctx.setFillColor(NSColor(calibratedRed: 0.14, green: 0.30, blue: 0.62, alpha: 0.30).cgColor)
    ctx.addPath(slotPath)
    ctx.fillPath()

    // 3. 双向高速传输箭头（左向上发送/下载箭头 + 右向下接收/上传箭头）
    let strokeW = max(s * 0.052, 1.5)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(strokeW)

    let arrowTop = bgRect.minY + bgRect.height * 0.78
    let arrowBot = bgRect.minY + bgRect.height * 0.48
    let headSize = bgRect.width * 0.11

    // 左箭头（向上，纯白）
    let leftX = bgRect.midX - bgRect.width * 0.14
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: leftX, y: arrowBot))
    ctx.addLine(to: CGPoint(x: leftX, y: arrowTop))
    ctx.move(to: CGPoint(x: leftX - headSize, y: arrowTop - headSize))
    ctx.addLine(to: CGPoint(x: leftX, y: arrowTop))
    ctx.addLine(to: CGPoint(x: leftX + headSize, y: arrowTop - headSize))
    ctx.strokePath()

    // 右箭头（向下，浅青白）
    let rightX = bgRect.midX + bgRect.width * 0.14
    ctx.setStrokeColor(NSColor(calibratedRed: 0.72, green: 0.96, blue: 1.0, alpha: 1.0).cgColor)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: rightX, y: arrowTop))
    ctx.addLine(to: CGPoint(x: rightX, y: arrowBot))
    ctx.move(to: CGPoint(x: rightX - headSize, y: arrowBot + headSize))
    ctx.addLine(to: CGPoint(x: rightX, y: arrowBot))
    ctx.addLine(to: CGPoint(x: rightX + headSize, y: arrowBot + headSize))
    ctx.strokePath()

    // 外描边增加玻璃质感
    ctx.addPath(bgPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(max(s * 0.012, 1.0))
    ctx.strokePath()

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { return nil }
    let mutableData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(mutableData, "public.png" as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return mutableData as Data
}

// Apple ICNS 块类型与对应像素尺寸
let icnsEntries: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("ic11", 32),
    ("icp6", 64),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

var pngCache: [Int: Data] = [:]
var body = Data()

for (chunkType, px) in icnsEntries {
    let png: Data
    if let cached = pngCache[px] {
        png = cached
    } else {
        guard let rendered = renderIconPNGData(pixelSize: px) else {
            fputs("Failed to render \(px)px icon\n", stderr)
            exit(1)
        }
        pngCache[px] = rendered
        png = rendered
    }
    body.append(contentsOf: chunkType.utf8)
    var chunkLen = UInt32(8 + png.count).bigEndian
    withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
    body.append(png)
}

var icnsData = Data()
icnsData.append(contentsOf: "icns".utf8)
var totalLen = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalLen) { icnsData.append(contentsOf: $0) }
icnsData.append(body)

try icnsData.write(to: outputICNS, options: .atomic)
print("Generated native AppIcon.icns (\(icnsData.count) bytes) at \(outputICNS.path)")
