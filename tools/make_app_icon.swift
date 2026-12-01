#!/usr/bin/env swift
// 程序化绘制「个人工作台」App 图标并生成 .icns。
// 用法：swift tools/make_app_icon.swift <输出目录>

import AppKit
import CoreGraphics
import Foundation

// MARK: - 绘制

/// 在 1024 单位坐标系内绘制，按目标像素等比缩放。
func drawIcon(into ctx: CGContext, pixels: Int) {
    let size = CGFloat(pixels)
    let unit = size / 1024.0

    ctx.saveGState()
    ctx.scaleBy(x: unit, y: unit)

    // 圆角方胶囊：macOS 图标安全区（内缩 ~9.8%）。
    let inset: CGFloat = 100
    let box = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let radius: CGFloat = box.width * 0.2237
    let squircle = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // 背景渐变
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let colors = [
        CGColor(red: 0.302, green: 0.361, blue: 0.961, alpha: 1), // 靛蓝
        CGColor(red: 0.169, green: 0.769, blue: 0.706, alpha: 1)  // 青绿
    ] as CFArray
    if let space = CGColorSpace(name: CGColorSpace.sRGB),
       let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: box.minX, y: box.maxY),
            end: CGPoint(x: box.maxX, y: box.minY),
            options: []
        )
    }

    // 顶部高光
    if let space = CGColorSpace(name: CGColorSpace.sRGB),
       let sheen = CGGradient(
        colorsSpace: space,
        colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 0.26),
                 CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)] as CFArray,
        locations: [0, 1]
       ) {
        ctx.drawRadialGradient(
            sheen,
            startCenter: CGPoint(x: box.midX, y: box.maxY + 40), startRadius: 0,
            endCenter: CGPoint(x: box.midX, y: box.maxY - 60), endRadius: box.width * 0.86,
            options: []
        )
    }
    ctx.restoreGState()

    // 对话气泡 + 尾巴（白色实心）
    let bubble = CGRect(x: 256, y: 300, width: 512, height: 360)
    let bubblePath = CGPath(
        roundedRect: bubble,
        cornerWidth: 104, cornerHeight: 104,
        transform: nil
    )
    // 尾巴在气泡左下角（CoreGraphics 原点在左下，y 越小越靠下）。
    let tail = CGMutablePath()
    tail.move(to: CGPoint(x: 352, y: 306))
    tail.addQuadCurve(to: CGPoint(x: 316, y: 172), control: CGPoint(x: 338, y: 236))
    tail.addQuadCurve(to: CGPoint(x: 512, y: 306), control: CGPoint(x: 420, y: 226))
    tail.closeSubpath()

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.97))
    ctx.addPath(bubblePath)
    ctx.fillPath()
    ctx.addPath(tail)
    ctx.fillPath()

    // 四宫格：用「再填一次渐变」制造镂空效果，让底色透出来。
    let dot: CGFloat = 78
    let gap: CGFloat = 42
    let blockW = dot * 2 + gap
    let originX = bubble.midX - blockW / 2
    let originY = bubble.midY - blockW / 2
    let dotRects = [
        CGRect(x: originX, y: originY + dot + gap, width: dot, height: dot),
        CGRect(x: originX + dot + gap, y: originY + dot + gap, width: dot, height: dot),
        CGRect(x: originX, y: originY, width: dot, height: dot),
        CGRect(x: originX + dot + gap, y: originY, width: dot, height: dot)
    ]

    ctx.saveGState()
    let dots = CGMutablePath()
    for r in dotRects {
        dots.addRoundedRect(in: r, cornerWidth: 22, cornerHeight: 22)
    }
    ctx.addPath(dots)
    ctx.clip()
    // 只在气泡范围内重绘渐变，视觉上等于把气泡挖了四个洞。
    ctx.addPath(bubblePath)
    ctx.clip()
    if let space = CGColorSpace(name: CGColorSpace.sRGB),
       let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: box.minX, y: box.maxY),
            end: CGPoint(x: box.maxX, y: box.minY),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.restoreGState()
}

// MARK: - 输出

func renderPNG(pixels: Int, to url: URL) {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: pixels, height: pixels,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
        print("创建上下文失败")
        return
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    drawIcon(into: ctx, pixels: pixels)

    guard let cg = ctx.makeImage(),
          let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
        print("编码 PNG 失败")
        return
    }
    try? data.write(to: url)
}

// MARK: - 主流程

let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "build/icon")
let iconset = outDir.appendingPathComponent("AppIcon.iconset")

try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let variants: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in variants {
    renderPNG(pixels: px, to: iconset.appendingPathComponent(name))
}
renderPNG(pixels: 1024, to: outDir.appendingPathComponent("AppIcon-1024.png"))

print("iconset: \(iconset.path)")
