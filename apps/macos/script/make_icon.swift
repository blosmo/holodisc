// Renders the HoloDisc app icon (1024×1024 PNG): an obsidian BD-R disc with a
// CIE-spectral diffraction sweep, TIR-dark data band and cyan instrument ring.
import AppKit
import CoreGraphics
import Foundation

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let c = CGFloat(size) / 2

func hsv(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat, _ a: CGFloat = 1) -> CGColor {
    NSColor(calibratedHue: h, saturation: s, brightness: v, alpha: a).cgColor
}

// Rounded-square tile.
let tile = CGPath(roundedRect: CGRect(x: 40, y: 40, width: size - 80, height: size - 80), cornerWidth: 200, cornerHeight: 200,
                  transform: nil)
ctx.addPath(tile)
ctx.setFillColor(CGColor(red: 0x07 / 255, green: 0x08 / 255, blue: 0x0B / 255, alpha: 1))
ctx.fillPath()
ctx.addPath(tile)
ctx.setStrokeColor(CGColor(red: 0x22 / 255, green: 0x29 / 255, blue: 0x36 / 255, alpha: 1))
ctx.setLineWidth(6)
ctx.strokePath()

let rim: CGFloat = 400
// Disc body.
ctx.setFillColor(CGColor(red: 0.03, green: 0.035, blue: 0.05, alpha: 1))
ctx.fillEllipse(in: CGRect(x: c - rim, y: c - rim, width: 2 * rim, height: 2 * rim))
// Spectral diffraction wedges (+1 and −1 conjugate across the hub).
for wedge in [0.0, Double.pi] {
    for i in 0..<180 {
        let t = CGFloat(i) / 180
        let a0 = wedge + 0.35 + Double(t) * 0.9
        let a1 = a0 + 0.9 / 180 + 0.002
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: c, y: c), radius: rim * 0.96, startAngle: a0, endAngle: a1, clockwise: false)
        path.addArc(center: CGPoint(x: c, y: c), radius: rim * 0.42, startAngle: a1, endAngle: a0, clockwise: true)
        path.closeSubpath()
        ctx.addPath(path)
        let fade = sin(t * .pi)
        ctx.setFillColor(hsv(0.78 * (1 - t), 0.9, 0.95, 0.9 * fade))
        ctx.fillPath()
    }
}
// TIR dark band between the wedges is already obsidian; hairline track rings.
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.06))
ctx.setLineWidth(1.5)
for r in stride(from: rim * 0.42, through: rim * 0.96, by: 14) {
    ctx.strokeEllipse(in: CGRect(x: c - r, y: c - r, width: 2 * r, height: 2 * r))
}
// Cyan instrument ring at the data-zone edge.
ctx.setStrokeColor(CGColor(red: 0x38 / 255, green: 0xBD / 255, blue: 0xF8 / 255, alpha: 1))
ctx.setLineWidth(10)
ctx.strokeEllipse(in: CGRect(x: c - rim * 0.97, y: c - rim * 0.97, width: 2 * rim * 0.97, height: 2 * rim * 0.97))
// Clamp ring + hub hole.
ctx.setFillColor(CGColor(red: 0.07, green: 0.08, blue: 0.1, alpha: 1))
let clamp = rim * 0.275
ctx.fillEllipse(in: CGRect(x: c - clamp, y: c - clamp, width: 2 * clamp, height: 2 * clamp))
ctx.setFillColor(CGColor(red: 0x07 / 255, green: 0x08 / 255, blue: 0x0B / 255, alpha: 1))
let hub = rim * 0.125
ctx.fillEllipse(in: CGRect(x: c - hub, y: c - hub, width: 2 * hub, height: 2 * hub))

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
