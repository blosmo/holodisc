#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a 600x380 pt (1200x760 px @2x, 144 DPI) Retina Finder DMG background
// featuring deep Blu-ray TIR obsidian optics, directional spectral diffraction
// caustics across concentric spiral tracks, and a smoked-glass installer well.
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

func spectralColor(_ t: CGFloat, alpha: CGFloat) -> CGColor {
    // Smooth holographic diffraction spectrum: electric cyan -> cobalt -> violet -> magenta -> warm gold -> emerald
    let stops: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (0.00, 0.14, 0.85, 0.98), // cyan
        (0.22, 0.30, 0.48, 1.00), // sapphire
        (0.45, 0.66, 0.33, 0.98), // ultraviolet
        (0.68, 0.96, 0.30, 0.68), // prism magenta
        (0.86, 0.99, 0.72, 0.25), // warm gold
        (1.00, 0.20, 0.90, 0.72), // emerald
    ]
    let u = max(0, min(1, t))
    for i in 0..<(stops.count - 1) {
        let a = stops[i]
        let b = stops[i + 1]
        if u >= a.0 && u <= b.0 {
            let f = (u - a.0) / max(0.0001, b.0 - a.0)
            return CGColor(
                srgbRed: a.1 + (b.1 - a.1) * f,
                green: a.2 + (b.2 - a.2) * f,
                blue: a.3 + (b.3 - a.3) * f,
                alpha: alpha
            )
        }
    }
    return CGColor(srgbRed: 0.2, green: 0.85, blue: 0.98, alpha: alpha)
}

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
let iconCenter = CGPoint(x: 426, y: ptH - 174) // matches Finder Iloc (426, 174)
let cardCenter = iconCenter

// 1. Jet-black TIR obsidian dark field with subtle deep indigo corner lift
let baseGrad = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.031, green: 0.039, blue: 0.063, alpha: 1.0),
        CGColor(srgbRed: 0.016, green: 0.020, blue: 0.035, alpha: 1.0),
        CGColor(srgbRed: 0.024, green: 0.027, blue: 0.047, alpha: 1.0),
    ] as CFArray,
    locations: [0.0, 0.55, 1.0]
)!
ctx.drawLinearGradient(
    baseGrad,
    start: CGPoint(x: 0, y: ptH),
    end: CGPoint(x: ptW, y: 0),
    options: []
)

// 2. Volumetric diffraction blooms (cyan top-left of disc, violet-magenta lower-right of disc)
ctx.saveGState()
ctx.setBlendMode(.screen)

let cyanBloom = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.12, green: 0.78, blue: 0.98, alpha: 0.34),
        CGColor(srgbRed: 0.24, green: 0.44, blue: 0.98, alpha: 0.15),
        CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawRadialGradient(
    cyanBloom,
    startCenter: CGPoint(x: cardCenter.x - 86, y: cardCenter.y + 72),
    startRadius: 0,
    endCenter: CGPoint(x: cardCenter.x - 62, y: cardCenter.y + 52),
    endRadius: 235,
    options: [.drawsBeforeStartLocation]
)

let magentaBloom = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.78, green: 0.28, blue: 0.95, alpha: 0.30),
        CGColor(srgbRed: 0.96, green: 0.34, blue: 0.62, alpha: 0.12),
        CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawRadialGradient(
    magentaBloom,
    startCenter: CGPoint(x: cardCenter.x + 88, y: cardCenter.y - 76),
    startRadius: 0,
    endCenter: CGPoint(x: cardCenter.x + 68, y: cardCenter.y - 58),
    endRadius: 225,
    options: [.drawsBeforeStartLocation]
)

let amberAccent = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.98, green: 0.74, blue: 0.28, alpha: 0.16),
        CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawRadialGradient(
    amberAccent,
    startCenter: CGPoint(x: cardCenter.x + 115, y: cardCenter.y + 42),
    startRadius: 0,
    endCenter: CGPoint(x: cardCenter.x + 100, y: cardCenter.y + 34),
    endRadius: 150,
    options: [.drawsBeforeStartLocation]
)
ctx.restoreGState()

// 3. Precision optical Blu-ray diffraction tracks with directional rainbow caustic sheen
ctx.saveGState()
ctx.setBlendMode(.screen)
let beamAngle: CGFloat = 0.66 // ~38 deg diagonal point-LED diffraction axis
let segments = 120
let dTheta = (CGFloat.pi * 2.0) / CGFloat(segments)

for ring in 0..<30 {
    let radius = 104.0 + CGFloat(ring) * 7.5
    let radialFade = max(0.0, 1.0 - CGFloat(ring) / 31.0)
    let baseAlpha = 0.04 + 0.05 * radialFade

    for s in 0..<segments {
        let a0 = CGFloat(s) * dTheta
        let a1 = a0 + dTheta + 0.008
        let aMid = (a0 + a1) * 0.5

        // Two opposing diffraction glint wedges (+1 and -1 optical orders)
        let cosAlign = abs(cos(aMid - beamAngle))
        let glint = pow(cosAlign, 5.5)
        let secondary = pow(abs(sin(aMid - beamAngle + 0.25)), 8.0) * 0.35
        let intensity = min(1.0, glint + secondary)

        let alpha = (baseAlpha + intensity * 0.44 * radialFade)
        if alpha < 0.015 { continue }

        // Wavelength dispersion shifts smoothly across both azimuth and radius
        let spectrumPos = (sin(aMid * 1.5 + CGFloat(ring) * 0.055) * 0.5 + 0.5)
        ctx.setLineWidth(0.55 + intensity * 0.85 * radialFade)
        ctx.setStrokeColor(spectralColor(spectrumPos, alpha: alpha))
        ctx.addArc(center: cardCenter, radius: radius, startAngle: a0, endAngle: a1, clockwise: false)
        ctx.strokePath()
    }
}
ctx.restoreGState()

// 4. Subtle diagonal optical light sweep (single point-LED refraction beam)
ctx.saveGState()
ctx.setBlendMode(.screen)
ctx.translateBy(x: cardCenter.x, y: cardCenter.y)
ctx.rotate(by: beamAngle)
let beamGrad = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
        CGColor(srgbRed: 0.26, green: 0.82, blue: 1.0, alpha: 0.09),
        CGColor(srgbRed: 0.65, green: 0.42, blue: 1.0, alpha: 0.08),
        CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.42, 0.58, 1.0]
)!
ctx.drawLinearGradient(
    beamGrad,
    start: CGPoint(x: -260, y: -55),
    end: CGPoint(x: -260, y: 55),
    options: []
)
ctx.restoreGState()

// 5. Left vignette so typography remains razor-sharp and uncluttered
let leftVignette = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.020, green: 0.025, blue: 0.043, alpha: 0.88),
        CGColor(srgbRed: 0.020, green: 0.025, blue: 0.043, alpha: 0.55),
        CGColor(srgbRed: 0.020, green: 0.025, blue: 0.043, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.48, 1.0]
)!
ctx.drawLinearGradient(
    leftVignette,
    start: CGPoint(x: 0, y: ptH * 0.5),
    end: CGPoint(x: 315, y: ptH * 0.5),
    options: []
)

// 6. Seamless circular radial obsidian backdrop + optical halo behind the floating icon (Option A)
let centerWell = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.020, green: 0.025, blue: 0.045, alpha: 0.92),
        CGColor(srgbRed: 0.020, green: 0.025, blue: 0.045, alpha: 0.64),
        CGColor(srgbRed: 0.020, green: 0.025, blue: 0.045, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.56, 1.0]
)!
ctx.drawRadialGradient(
    centerWell,
    startCenter: CGPoint(x: iconCenter.x, y: iconCenter.y - 6),
    startRadius: 0,
    endCenter: CGPoint(x: iconCenter.x, y: iconCenter.y - 6),
    endRadius: 124,
    options: [.drawsBeforeStartLocation]
)

ctx.saveGState()
ctx.setBlendMode(.screen)
let iconHalo = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(srgbRed: 0.22, green: 0.80, blue: 1.0, alpha: 0.32),
        CGColor(srgbRed: 0.60, green: 0.34, blue: 1.0, alpha: 0.14),
        CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.48, 1.0]
)!
ctx.drawRadialGradient(
    iconHalo,
    startCenter: CGPoint(x: iconCenter.x, y: iconCenter.y + 4),
    startRadius: 24,
    endCenter: CGPoint(x: iconCenter.x, y: iconCenter.y + 4),
    endRadius: 120,
    options: [.drawsBeforeStartLocation]
)
ctx.restoreGState()

// 7. Minimal left typography: "HoloDisc" + website hero tagline
let leftX: CGFloat = 56

ctx.saveGState()
ctx.setShadow(
    offset: .zero,
    blur: 20,
    color: CGColor(srgbRed: 0.30, green: 0.80, blue: 1.0, alpha: 0.24)
)
let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 48, weight: .bold),
    .foregroundColor: NSColor(srgbRed: 0.98, green: 0.99, blue: 1.0, alpha: 1.0),
    .kern: -1.2,
]
NSAttributedString(string: "HoloDisc", attributes: titleAttrs)
    .draw(at: NSPoint(x: leftX, y: 198))
ctx.restoreGState()

let para = NSMutableParagraphStyle()
para.lineSpacing = 4
let taglineAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 16, weight: .medium),
    .foregroundColor: NSColor(srgbRed: 0.67, green: 0.75, blue: 0.87, alpha: 0.94),
    .paragraphStyle: para,
    .kern: -0.15,
]
NSAttributedString(string: "Print real 3D holograms\non Blu-ray discs.", attributes: taglineAttrs)
    .draw(in: NSRect(x: leftX + 2, y: 132, width: 220, height: 54))

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outPath))
print("Wrote futuristic Retina DMG background (\(pxW)x\(pxH) @2x) to \(outPath)")
