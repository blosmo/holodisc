#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a 600x380 pt (1200x760 px @2x, 144 DPI) Retina Finder DMG background
// modeled on the single-icon double-click installer layout.
let outPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "dmg-background@2x.png"

let ptW: CGFloat = 600
let ptH: CGFloat = 380
let scale: CGFloat = 2
let pxW = Int(ptW * scale)
let pxH = Int(ptH * scale)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pxW,
    pixelsHigh: pxH,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to create bitmap rep\n", stderr)
    exit(1)
}
rep.size = NSSize(width: ptW, height: ptH)

NSGraphicsContext.saveGraphicsState()
guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
    fputs("Failed to create NSGraphicsContext\n", stderr)
    exit(1)
}
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.setShouldSmoothFonts(true)

let cs = CGColorSpaceCreateDeviceRGB()

// 1. Deep obsidian base gradient
let bgGrad = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.075, green: 0.086, blue: 0.122, alpha: 1.0),
        CGColor(srgbRed: 0.043, green: 0.048, blue: 0.071, alpha: 1.0),
    ] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawLinearGradient(
    bgGrad,
    start: CGPoint(x: 0, y: ptH),
    end: CGPoint(x: ptW, y: 0),
    options: []
)

// 2. Soft holographic diffraction ambient halo behind the installer card (x=426, y_cg=ptH-178=202)
let cardCenter = CGPoint(x: 426, y: ptH - 178)
let haloCyan = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.22),
        CGColor(srgbRed: 0.55, green: 0.36, blue: 0.96, alpha: 0.10),
        CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawRadialGradient(
    haloCyan,
    startCenter: CGPoint(x: cardCenter.x - 24, y: cardCenter.y + 20),
    startRadius: 0,
    endCenter: cardCenter,
    endRadius: 230,
    options: [.drawsBeforeStartLocation]
)

// 3. Subtle concentric optical track rings anchored behind the card
ctx.saveGState()
ctx.setLineWidth(0.75)
for i in 0..<18 {
    let r = CGFloat(126 + i * 11)
    let alpha = max(0.012, 0.055 - CGFloat(i) * 0.0025)
    ctx.setStrokeColor(CGColor(srgbRed: 0.65, green: 0.80, blue: 1.0, alpha: alpha))
    ctx.addArc(center: cardCenter, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
}
ctx.restoreGState()

// 4. Elevated obsidian rounded-square icon well framing Install HoloDisc.app (218x218 pt)
let cardSize: CGFloat = 218
let cardRect = CGRect(
    x: cardCenter.x - cardSize / 2,
    y: cardCenter.y - cardSize / 2,
    width: cardSize,
    height: cardSize
)
let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 34, cornerHeight: 34, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55))
ctx.addPath(cardPath)
ctx.setFillColor(CGColor(srgbRed: 0.115, green: 0.128, blue: 0.175, alpha: 0.82))
ctx.fillPath()
ctx.restoreGState()

// Subtle inner top highlight + crisp specular border
ctx.saveGState()
ctx.addPath(cardPath)
ctx.clip()
let cardSheen = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.09),
        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.55]
)!
ctx.drawLinearGradient(
    cardSheen,
    start: CGPoint(x: cardRect.midX, y: cardRect.maxY),
    end: CGPoint(x: cardRect.midX, y: cardRect.minY),
    options: []
)
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(cardPath)
ctx.setLineWidth(1.25)
ctx.setStrokeColor(CGColor(srgbRed: 0.80, green: 0.88, blue: 1.0, alpha: 0.20))
ctx.strokePath()
ctx.restoreGState()

// 5. Crisp left-side typography (matches Parallels left title + right icon card balance; zero eyebrow text)
let leftX: CGFloat = 56

let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 44, weight: .bold),
    .foregroundColor: NSColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1.0),
    .kern: -0.9,
]
NSAttributedString(string: "HoloDisc", attributes: titleAttrs)
    .draw(at: NSPoint(x: leftX, y: 206))

let subAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
    .foregroundColor: NSColor(srgbRed: 0.68, green: 0.74, blue: 0.84, alpha: 1.0),
    .kern: -0.3,
]
NSAttributedString(string: "for Mac", attributes: subAttrs)
    .draw(at: NSPoint(x: leftX + 2, y: 174))

let hintAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
    .foregroundColor: NSColor(srgbRed: 0.52, green: 0.58, blue: 0.69, alpha: 1.0),
]
NSAttributedString(string: "Double-click to install", attributes: hintAttrs)
    .draw(at: NSPoint(x: leftX + 2, y: 132))

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outPath))
print("Wrote Retina DMG background (\(pxW)x\(pxH) @2x) to \(outPath)")
