import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Review Telemetry & Pack

/// Objective optical and geometric telemetry computed directly from the projected `HologramField`.
public struct HologramReviewMetrics: Codable, Sendable, Equatable {
    public var title: String
    public var renderStyle: String
    public var stereoViewPreset: String
    public var mediaPreset: String
    public var spiralShearTrimDeg: Double
    public var layerCount: Int
    public var visibleLayerCount: Int
    public var layerNames: [String]
    public var activeOuterRadiusMm: Double
    public var darkSpacePercent: Double
    public var zMinMm: Double
    public var zMaxMm: Double
    public var patternCount: Int
    public var hubClearanceWarning: Bool
    public var rimClearanceWarning: Bool

    public func jsonString() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(self), let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

/// Native pre-burn visual review pack generated from the current disc project and hologram field.
public struct HologramReviewPack: Sendable, Equatable {
    public var directoryURL: URL
    public var opticalMultiAngleURL: URL
    public var anaglyphDepthURL: URL
    public var opticalMultiAnglePNG: Data
    public var anaglyphDepthPNG: Data
    public var metrics: HologramReviewMetrics

    public init(
        directoryURL: URL,
        opticalMultiAngleURL: URL,
        anaglyphDepthURL: URL,
        opticalMultiAnglePNG: Data,
        anaglyphDepthPNG: Data,
        metrics: HologramReviewMetrics
    ) {
        self.directoryURL = directoryURL
        self.opticalMultiAngleURL = opticalMultiAngleURL
        self.anaglyphDepthURL = anaglyphDepthURL
        self.opticalMultiAnglePNG = opticalMultiAnglePNG
        self.anaglyphDepthPNG = anaglyphDepthPNG
        self.metrics = metrics
    }
}

public enum HologramReviewRendererError: Error, LocalizedError {
    case emptyField
    case pngEncodingFailed

    public var errorDescription: String? {
        switch self {
        case .emptyField: "There is no projected hologram field to review yet."
        case .pngEncodingFailed: "Couldn’t encode the hologram review sheet as PNG."
        }
    }
}

// MARK: - Native Optical & Depth Sheet Renderer

/// Renders physically grounded multi-angle optical diffraction previews, L/R stereo anaglyphs,
/// and Z-depth heatmaps directly from `HologramField` using CoreGraphics (no Python required).
public enum HologramReviewRenderer {
    public static func renderReviewPack(
        project: DiscProject,
        field: HologramField,
        outputDirectory: URL? = nil,
        panelSize: Int = 420
    ) throws -> HologramReviewPack {
        guard field.radialBins > 0, field.angularBins > 0,
              field.brightness.count >= field.radialBins * field.angularBins else {
            throw HologramReviewRendererError.emptyField
        }

        let dir: URL
        if let outputDirectory {
            dir = outputDirectory
        } else {
            dir = FileManager.default.temporaryDirectory
                .appending(path: "holodisc-review-\(UUID().uuidString)", directoryHint: .isDirectory)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let metrics = computeMetrics(project: project, field: field)

        let tilts: [(d: Double, label: String)]
        if field.animation != nil {
            tilts = [
                (0.57, "Tilt 1 · d=0.57 (R / Warm)"),
                (0.62, "Tilt 2 · d=0.62 (L / Warm)"),
                (0.67, "Tilt 3 · d=0.67 (Peak A)"),
                (0.72, "Tilt 4 · d=0.72 (Transition)"),
                (0.84, "Tilt 5 · d=0.84 (R / Cool)"),
                (0.92, "Tilt 6 · d=0.92 (L / Cool)"),
            ]
        } else {
            tilts = [
                (0.54, "Angle 1 · d=0.54 (Short λ)"),
                (0.64, "Angle 2 · d=0.64 (Warm)"),
                (0.74, "Angle 3 · d=0.74 (Mid)"),
                (0.84, "Angle 4 · d=0.84 (Cool)"),
                (0.94, "Angle 5 · d=0.94 (Wide)"),
                (1.06, "Angle 6 · d=1.06 (Steep)"),
            ]
        }

        let multiImg = try renderMultiAngleSheet(field: field, tilts: tilts, panelSize: panelSize)
        let anaDepthImg = try renderAnaglyphAndDepthSheet(
            field: field,
            zMin: metrics.zMinMm,
            zMax: metrics.zMaxMm,
            panelSize: max(460, panelSize)
        )

        let multiData = try encodePNG(multiImg)
        let anaData = try encodePNG(anaDepthImg)

        let multiURL = dir.appending(path: "optical_multiangle.png")
        let anaURL = dir.appending(path: "anaglyph_depth.png")
        try multiData.write(to: multiURL, options: .atomic)
        try anaData.write(to: anaURL, options: .atomic)

        return HologramReviewPack(
            directoryURL: dir,
            opticalMultiAngleURL: multiURL,
            anaglyphDepthURL: anaURL,
            opticalMultiAnglePNG: multiData,
            anaglyphDepthPNG: anaData,
            metrics: metrics
        )
    }

    // MARK: Telemetry

    public static func computeMetrics(project: DiscProject, field: HologramField) -> HologramReviewMetrics {
        let R = field.radialBins, A = field.angularBins
        let total = max(1, R * A)
        var activeCells = 0
        var hubHits = 0
        var rimHits = 0
        var zMin = Double.infinity
        var zMax = -Double.infinity
        let hasDepth = field.depthMm.count == total
        let animIndices = field.animation?.patternIndex

        for ri in 0..<R {
            let rMm = field.rMinMm + (Double(ri) + 0.5) / Double(R) * (field.rMaxMm - field.rMinMm)
            let row = ri * A
            for ai in 0..<A {
                let k = row + ai
                let lit = field.brightness[k] >= 0.04 || (animIndices.map { k < $0.count && $0[k] != 0 } ?? false)
                if lit {
                    activeCells += 1
                    if rMm < BD.innerRadiusMm + 0.6 { hubHits += 1 }
                    if rMm > BD.outerRadiusMm - 0.5 { rimHits += 1 }
                    if hasDepth {
                        let z = Double(field.depthMm[k])
                        if z.isFinite {
                            if z < zMin { zMin = z }
                            if z > zMax { zMax = z }
                        }
                    }
                }
            }
        }
        if !zMin.isFinite || !zMax.isFinite { zMin = 0; zMax = 0 }
        let darkPct = max(0, min(100, (1.0 - Double(activeCells) / Double(total)) * 100.0))
        let visibleLayers = project.layers.filter(\.isVisible)

        return HologramReviewMetrics(
            title: project.title,
            renderStyle: project.renderStyle.label,
            stereoViewPreset: project.stereoViewPreset?.label ?? "Standard",
            mediaPreset: project.mediaPreset.label,
            spiralShearTrimDeg: project.spiralShearTrimDeg,
            layerCount: project.layers.count,
            visibleLayerCount: visibleLayers.count,
            layerNames: visibleLayers.map(\.name),
            activeOuterRadiusMm: (field.activeOuterRadiusMm() ?? BD.innerRadiusMm),
            darkSpacePercent: (darkPct * 10).rounded() / 10,
            zMinMm: (zMin * 100).rounded() / 100,
            zMaxMm: (zMax * 100).rounded() / 100,
            patternCount: field.animation?.patternWeights.count ?? field.cells.count,
            hubClearanceWarning: hubHits > max(4, A / 80),
            rimClearanceWarning: rimHits > max(4, A / 80)
        )
    }

    // MARK: Optical Diffraction Rendering

    /// Maps visible wavelength (380..720 nm) to linear sRGB using the same
    /// Wyman–Sloan–Shirley CIE 1931 CMF (`BDOptics.cie1931` + `xyzToLinearSrgb`)
    /// as the Metal bench renderer so AI review sheets match live preview colors.
    static func wavelengthRGB(_ nm: Double) -> (Double, Double, Double) {
        guard nm >= 380 && nm <= 720 else { return (0, 0, 0) }
        let rgb = xyzToLinearSrgb(cie1931(nm))
        return (max(0, rgb.x), max(0, rgb.y), max(0, rgb.z))
    }

    /// Evaluates one polar disc view at diffraction factor `d = sin(θ_i) + sin(θ_v)` into RGB8 bytes (`size × size × 3`).
    static func renderDiscPixels(field: HologramField, dFactor: Double, size: Int, gain: Double = 2.15) -> [UInt8] {
        let R = field.radialBins, A = field.angularBins
        let rMin = field.rMinMm, rMax = field.rMaxMm
        let rSpan = max(1e-6, rMax - rMin)
        let twoPi = 2.0 * Double.pi

        // Precompute linear RGB response per codebook pattern (or per layer cell for static fields).
        var patternRGB: [(Double, Double, Double)] = []
        let useAnimation: Bool
        if let anim = field.animation, !anim.carriers.isEmpty, !anim.patternWeights.isEmpty {
            useAnimation = true
            let C = anim.carriers.count
            var carrierRGB: [(Double, Double, Double)] = []
            carrierRGB.reserveCapacity(C)
            for c in anim.carriers {
                let pNm = c.periodUm * 1000.0
                let eff = max(0.05, c.purity)
                let baseNm = pNm * dFactor
                let (r1, g1, b1) = wavelengthRGB(baseNm)
                let (r2, g2, b2) = wavelengthRGB(baseNm * 0.5)
                let (r3, g3, b3) = wavelengthRGB(baseNm / 3.0)
                carrierRGB.append((
                    (r1 + 0.30 * r2 + 0.14 * r3) * eff,
                    (g1 + 0.30 * g2 + 0.14 * g3) * eff,
                    (b1 + 0.30 * b2 + 0.14 * b3) * eff
                ))
            }
            patternRGB.reserveCapacity(anim.patternWeights.count)
            for weights in anim.patternWeights {
                var sr = 0.0, sg = 0.0, sb = 0.0
                let count = min(C, weights.count)
                for ci in 0..<count {
                    let w = Double(weights[ci])
                    if w > 1e-4 {
                        sr += w * carrierRGB[ci].0
                        sg += w * carrierRGB[ci].1
                        sb += w * carrierRGB[ci].2
                    }
                }
                patternRGB.append((sr, sg, sb))
            }
        } else {
            useAnimation = false
            patternRGB.reserveCapacity(field.cells.count)
            for cell in field.cells {
                let pNm = cell.carrier.periodUm * 1000.0
                let baseNm = pNm * dFactor
                let (r1, g1, b1) = wavelengthRGB(baseNm)
                let (r2, g2, b2) = wavelengthRGB(baseNm * 0.5)
                patternRGB.append((r1 + 0.25 * r2, g1 + 0.25 * g2, b1 + 0.25 * b2))
            }
        }

        var out = [UInt8](repeating: 0, count: size * size * 3)
        let half = Double(size - 1) * 0.5
        let scale = Double(size) * 0.482
        let animIndices = field.animation?.patternIndex

        for py in 0..<size {
            let dy = -(Double(py) - half) / scale
            let rowOff = py * size * 3
            for px in 0..<size {
                let dx = (Double(px) - half) / scale
                let rMm = hypot(dx, dy) * 58.0
                var rr = 0.012, gg = 0.013, bb = 0.018
                if rMm >= 7.5 && rMm < 24.0 {
                    rr = 0.032; gg = 0.035; bb = 0.044
                    if rMm >= 16.0 && rMm < 22.8 { rr = 0.056; gg = 0.060; bb = 0.072 }
                } else if rMm >= 24.0 && rMm < 58.0 {
                    rr = 0.028; gg = 0.031; bb = 0.039
                    if abs(rMm - 24.0) < 0.45 || abs(rMm - 57.7) < 0.45 {
                        rr = 0.11; gg = 0.12; bb = 0.14
                    }
                    if rMm >= rMin && rMm < rMax {
                        var th = atan2(dy, dx)
                        if th < 0 { th += twoPi }
                        let ri = min(R - 1, max(0, Int((rMm - rMin) / rSpan * Double(R))))
                        let ai = min(A - 1, max(0, Int(th / twoPi * Double(A))))
                        let k = ri * A + ai
                        var dr = 0.0, dg = 0.0, db = 0.0
                        if useAnimation, let animIndices, k < animIndices.count {
                            let pid = Int(animIndices[k])
                            if pid < patternRGB.count {
                                (dr, dg, db) = patternRGB[pid]
                            }
                        } else {
                            let b = Double(field.brightness[k])
                            let li = Int(field.layerIndex[k])
                            if b > 0.01, li < patternRGB.count {
                                dr = patternRGB[li].0 * b
                                dg = patternRGB[li].1 * b
                                db = patternRGB[li].2 * b
                            }
                        }
                        dr *= gain; dg *= gain; db *= gain
                        let peak = max(dr, max(dg, db))
                        let tone = 1.0 / (1.0 + 0.28 * peak)
                        rr = min(1.0, rr + pow(min(2.6, dr), 1.1) * tone)
                        gg = min(1.0, gg + pow(min(2.6, dg), 1.1) * tone)
                        bb = min(1.0, bb + pow(min(2.6, db), 1.1) * tone)
                    }
                } else if rMm >= 58.0 && rMm < 59.4 {
                    rr = 0.09; gg = 0.10; bb = 0.12
                }
                let off = rowOff + px * 3
                out[off] = UInt8(min(255, max(0, Int((pow(rr, 1.0 / 2.2) * 255.0).rounded()))))
                out[off + 1] = UInt8(min(255, max(0, Int((pow(gg, 1.0 / 2.2) * 255.0).rounded()))))
                out[off + 2] = UInt8(min(255, max(0, Int((pow(bb, 1.0 / 2.2) * 255.0).rounded()))))
            }
        }
        return out
    }

    /// Renders a 2×3 multi-angle optical contact sheet with crisp titles.
    private static func renderMultiAngleSheet(
        field: HologramField,
        tilts: [(d: Double, label: String)],
        panelSize: Int
    ) throws -> CGImage {
        let headerH = 30
        let gap = 12
        let cols = 3
        let rows = 2
        let cellW = panelSize
        let cellH = panelSize + headerH
        let totalW = cols * cellW + (cols + 1) * gap
        let totalH = rows * cellH + (rows + 1) * gap

        guard let ctx = makeRGBContext(width: totalW, height: totalH) else {
            throw HologramReviewRendererError.pngEncodingFailed
        }
        ctx.setFillColor(CGColor(red: 0.025, green: 0.028, blue: 0.04, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        for (idx, item) in tilts.prefix(6).enumerated() {
            let col = idx % cols
            let row = idx / cols
            let x0 = gap + col * (cellW + gap)
            let yTop = gap + row * (cellH + gap)
            let cgYBottom = totalH - (yTop + cellH)

            let rgb = renderDiscPixels(field: field, dFactor: item.d, size: panelSize)
            if let tile = makeCGImage(rgb: rgb, width: panelSize, height: panelSize) {
                ctx.draw(tile, in: CGRect(x: x0, y: cgYBottom, width: panelSize, height: panelSize))
            }
            ctx.setFillColor(CGColor(red: 0.045, green: 0.050, blue: 0.068, alpha: 1))
            ctx.fill(CGRect(x: x0, y: cgYBottom + panelSize, width: panelSize, height: headerH))
            drawText(item.label, at: CGPoint(x: x0 + 10, y: cgYBottom + panelSize + 8), fontSize: 13, in: ctx)
        }

        guard let image = ctx.makeImage() else { throw HologramReviewRendererError.pngEncodingFailed }
        return image
    }

    /// Renders a 2-panel sheet: Stereo Red-Cyan Anaglyph (left) + Z-Depth Map with Colorbar (right).
    private static func renderAnaglyphAndDepthSheet(
        field: HologramField,
        zMin: Double,
        zMax: Double,
        panelSize: Int
    ) throws -> CGImage {
        let headerH = 30
        let gap = 14
        let totalW = panelSize * 2 + gap * 3
        let totalH = panelSize + headerH + gap * 2

        guard let ctx = makeRGBContext(width: totalW, height: totalH) else {
            throw HologramReviewRendererError.pngEncodingFailed
        }
        ctx.setFillColor(CGColor(red: 0.025, green: 0.028, blue: 0.04, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        // Left panel: Red/Cyan stereo anaglyph (R = d=0.57, L = d=0.62)
        let rightPx = renderDiscPixels(field: field, dFactor: 0.57, size: panelSize, gain: 2.3)
        let leftPx = renderDiscPixels(field: field, dFactor: 0.62, size: panelSize, gain: 2.3)
        var ana = [UInt8](repeating: 0, count: panelSize * panelSize * 3)
        for i in stride(from: 0, to: ana.count, by: 3) {
            let lR = Double(leftPx[i]), lG = Double(leftPx[i + 1]), lB = Double(leftPx[i + 2])
            let rR = Double(rightPx[i]), rG = Double(rightPx[i + 1]), rB = Double(rightPx[i + 2])
            let lumL = min(255.0, 0.72 * max(lR, max(lG, lB)) + 0.28 * (lR + lG + lB) / 3.0)
            let lumR = min(255.0, 0.72 * max(rR, max(rG, rB)) + 0.28 * (rR + rG + rB) / 3.0)
            ana[i] = UInt8(lumL)
            ana[i + 1] = UInt8(lumR)
            ana[i + 2] = UInt8(lumR)
        }
        let xLeft = gap
        let yBottom = gap
        if let tile = makeCGImage(rgb: ana, width: panelSize, height: panelSize) {
            ctx.draw(tile, in: CGRect(x: xLeft, y: yBottom, width: panelSize, height: panelSize))
        }
        ctx.setFillColor(CGColor(red: 0.045, green: 0.050, blue: 0.068, alpha: 1))
        ctx.fill(CGRect(x: xLeft, y: yBottom + panelSize, width: panelSize, height: headerH))
        drawText("Stereo Anaglyph (d=0.57 R / d=0.62 L)", at: CGPoint(x: xLeft + 10, y: yBottom + panelSize + 8), fontSize: 13, in: ctx)

        // Right panel: Z-depth map with hub & rim keep-out guides + bottom colorbar
        let xRight = gap * 2 + panelSize
        let depthPx = renderDepthPixels(field: field, zMin: zMin, zMax: zMax, size: panelSize)
        if let tile = makeCGImage(rgb: depthPx, width: panelSize, height: panelSize) {
            ctx.draw(tile, in: CGRect(x: xRight, y: yBottom, width: panelSize, height: panelSize))
        }
        // Colorbar at bottom of depth panel
        let barX0 = xRight + 30
        let barW = panelSize - 60
        let barY = yBottom + 14
        let barH = 12
        for x in 0..<barW {
            let t = Double(x) / Double(max(1, barW - 1))
            let (r, g, b) = depthRampColor(t)
            ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
            ctx.fill(CGRect(x: barX0 + x, y: barY, width: 1, height: barH))
        }
        let zLoLbl = String(format: "%+.1fmm", zMin)
        let zMidLbl = "0mm"
        let zHiLbl = String(format: "%+.1fmm", zMax)
        drawText(zLoLbl, at: CGPoint(x: barX0, y: barY + barH + 3), fontSize: 10.5, in: ctx)
        drawText(zMidLbl, at: CGPoint(x: barX0 + barW / 2 - 14, y: barY + barH + 3), fontSize: 10.5, in: ctx)
        drawText(zHiLbl, at: CGPoint(x: barX0 + barW - 44, y: barY + barH + 3), fontSize: 10.5, in: ctx)

        ctx.setFillColor(CGColor(red: 0.045, green: 0.050, blue: 0.068, alpha: 1))
        ctx.fill(CGRect(x: xRight, y: yBottom + panelSize, width: panelSize, height: headerH))
        drawText(
            String(format: "Z-Depth Elevation (%+.1f to %+.1f mm)", zMin, zMax),
            at: CGPoint(x: xRight + 10, y: yBottom + panelSize + 8),
            fontSize: 13,
            in: ctx
        )

        guard let image = ctx.makeImage() else { throw HologramReviewRendererError.pngEncodingFailed }
        return image
    }

    private static func depthRampColor(_ t: Double) -> (Double, Double, Double) {
        let c = min(1.0, max(0.0, t))
        let r = min(1.0, max(0.0, 2.1 * c - 0.55))
        let g = min(1.0, max(0.0, 1.35 * sin(c * .pi * 0.92)))
        let b = min(1.0, max(0.0, 1.0 - 1.35 * c))
        return (r, g, b)
    }

    private static func renderDepthPixels(field: HologramField, zMin: Double, zMax: Double, size: Int) -> [UInt8] {
        let R = field.radialBins, A = field.angularBins
        let rMin = field.rMinMm, rMax = field.rMaxMm
        let rSpan = max(1e-6, rMax - rMin)
        let zSpan = max(0.5, zMax - zMin)
        let hasDepth = field.depthMm.count == R * A
        let animIndices = field.animation?.patternIndex
        let twoPi = 2.0 * Double.pi

        var out = [UInt8](repeating: 0, count: size * size * 3)
        let cx = Double(size - 1) * 0.5
        let cy = Double(size) * 0.445
        let scale = Double(size) * 0.425

        for py in 0..<size {
            let dy = -(Double(py) - cy) / scale
            let rowOff = py * size * 3
            for px in 0..<size {
                let dx = (Double(px) - cx) / scale
                let rMm = hypot(dx, dy) * 58.0
                var rr = 0.025, gg = 0.028, bb = 0.042
                if abs(rMm - 24.0) < 0.48 || abs(rMm - 58.0) < 0.48 {
                    rr = 0.16; gg = 0.65; bb = 0.35
                } else if rMm >= rMin && rMm < rMax {
                    var th = atan2(dy, dx)
                    if th < 0 { th += twoPi }
                    let ri = min(R - 1, max(0, Int((rMm - rMin) / rSpan * Double(R))))
                    let ai = min(A - 1, max(0, Int(th / twoPi * Double(A))))
                    let k = ri * A + ai
                    let lit = field.brightness[k] >= 0.04 || (animIndices.map { k < $0.count && $0[k] != 0 } ?? false)
                    if lit {
                        let t: Double
                        if hasDepth {
                            t = (Double(field.depthMm[k]) - zMin) / zSpan
                        } else {
                            t = Double(field.brightness[k])
                        }
                        (rr, gg, bb) = depthRampColor(t)
                    }
                }
                let off = rowOff + px * 3
                out[off] = UInt8(min(255, max(0, Int((rr * 255.0).rounded()))))
                out[off + 1] = UInt8(min(255, max(0, Int((gg * 255.0).rounded()))))
                out[off + 2] = UInt8(min(255, max(0, Int((bb * 255.0).rounded()))))
            }
        }
        return out
    }

    // MARK: CoreGraphics Helpers

    private static func makeRGBContext(width: Int, height: Int) -> CGContext? {
        let cs = CGColorSpaceCreateDeviceRGB()
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func makeCGImage(rgb: [UInt8], width: Int, height: Int) -> CGImage? {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = rgb[i * 3]
            rgba[i * 4 + 1] = rgb[i * 3 + 1]
            rgba[i * 4 + 2] = rgb[i * 3 + 2]
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func drawText(_ text: String, at point: CGPoint, fontSize: CGFloat, in ctx: CGContext) {
        let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        let color = CGColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = point
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func encodePNG(_ image: CGImage) throws -> Data {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw HologramReviewRendererError.pngEncodingFailed
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw HologramReviewRendererError.pngEncodingFailed
        }
        return out as Data
    }
}
