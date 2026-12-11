import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

// MARK: - Imported RGBA Color Frames

public enum ZoetropeImportError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): "Couldn’t decode color frames from “\(name)”."
        case .empty: "No readable image frames were found."
        }
    }
}

/// One full-color RGBA frame decoded for the spinning-disc zoetrope ring.
public struct ZoetropeImportedFrame: @unchecked Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let image: CGImage
    public var width: Int { image.width }
    public var height: Int { image.height }

    public init(id: UUID = UUID(), name: String, image: CGImage) {
        self.id = id
        self.name = name
        self.image = image
    }
}

/// Full-RGBA ImageIO loader for animated GIF / APNG / WebP files and naturally-sorted still sequences.
public enum ZoetropeSequenceImporter {
    public static let supportedExtensions: Set<String> = [
        "gif", "png", "apng", "jpg", "jpeg", "webp", "heic", "tif", "tiff",
    ]

    /// Evenly resample `sourceCount` frames to `targetCount` indices covering `[0, sourceCount - 1]`.
    public static func sampleIndices(sourceCount: Int, targetCount: Int) -> [Int] {
        guard sourceCount > 0, targetCount > 0 else { return [] }
        if sourceCount == targetCount { return Array(0..<sourceCount) }
        return (0..<targetCount).map { i in
            let raw = Int(floor(Double(i) * Double(sourceCount) / Double(targetCount)))
            return min(sourceCount - 1, max(0, raw))
        }
    }

    /// Evenly resample any non-empty array of frames to exact length `targetCount`.
    public static func sampleFrames<T>(_ frames: [T], targetCount: Int) -> [T] {
        sampleIndices(sourceCount: frames.count, targetCount: targetCount).map { frames[$0] }
    }

    /// Decode all full-color RGBA frames from an animated image file (GIF, APNG, WebP, or single still).
    public static func loadFrames(from url: URL, maxDimension: Int = 512) throws -> [ZoetropeImportedFrame] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ZoetropeImportError.unreadable(url.lastPathComponent)
        }
        return try decodeFrames(from: source, baseName: url.deletingPathExtension().lastPathComponent, maxDimension: maxDimension)
    }

    /// Decode all full-color RGBA frames from raw encoded image data (GIF, APNG, PNG, JPEG, WebP).
    public static func loadFrames(fromData data: Data, name: String = "animation", maxDimension: Int = 512) throws -> [ZoetropeImportedFrame] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ZoetropeImportError.unreadable(name)
        }
        return try decodeFrames(from: source, baseName: name, maxDimension: maxDimension)
    }

    /// Decode a multi-file still sequence naturally sorted by filename (`frame2.png` before `frame10.png`).
    public static func loadSequence(from urls: [URL], maxDimension: Int = 512) throws -> [ZoetropeImportedFrame] {
        let sorted = FlipbookImporter.naturalSort(urls)
        guard !sorted.isEmpty else { throw ZoetropeImportError.empty }
        var out: [ZoetropeImportedFrame] = []
        out.reserveCapacity(sorted.count)
        for url in sorted {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw ZoetropeImportError.unreadable(url.lastPathComponent)
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(32, maxDimension),
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            let raw = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
            guard let raw, let normalized = normalizeRGBA(raw, maxDimension: maxDimension) else {
                throw ZoetropeImportError.unreadable(url.lastPathComponent)
            }
            out.append(ZoetropeImportedFrame(name: url.lastPathComponent, image: normalized))
        }
        guard !out.isEmpty else { throw ZoetropeImportError.empty }
        return out
    }

    private static func decodeFrames(from source: CGImageSource, baseName: String, maxDimension: Int) throws -> [ZoetropeImportedFrame] {
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw ZoetropeImportError.empty }
        var out: [ZoetropeImportedFrame] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let opts: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let raw = CGImageSourceCreateImageAtIndex(source, i, opts as CFDictionary),
                  let normalized = normalizeRGBA(raw, maxDimension: maxDimension) else {
                throw ZoetropeImportError.unreadable(baseName)
            }
            out.append(ZoetropeImportedFrame(name: "\(baseName) #\(i)", image: normalized))
        }
        return out
    }

    /// Normalize any CGImage into an 8-bit sRGB premultiplied RGBA CGImage capped at `maxDimension`.
    public static func normalizeRGBA(_ image: CGImage, maxDimension: Int = 512) -> CGImage? {
        let cap = max(16, maxDimension)
        let scale = min(1.0, Double(cap) / Double(max(image.width, image.height, 1)))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

// MARK: - Print Sheet Layout Geometry

/// Exact 1:1 physical page layout in PostScript points (`72 pt / 25.4 mm`) shared by
/// PDF export, macOS `NSPrintOperation`, and unit tests.
public struct ZoetropePrintSheetLayout: Sendable, Hashable {
    public let pageRectPoints: CGRect
    public let discCentersPoints: [CGPoint]
    public let discOuterRadiusPoints: CGFloat
    public let printableOuterRadiusPoints: CGFloat
    public let printableInnerRadiusPoints: CGFloat
    public let inkOuterRadiusPoints: CGFloat
    public let inkInnerRadiusPoints: CGFloat
    public let spindleHoleRadiusPoints: CGFloat
    public let rulerRectPoints: CGRect
    public let captionBaselineYPoints: CGFloat

    public static func compute(for config: ZoetropeDecalConfig) -> ZoetropePrintSheetLayout {
        let pageSize = config.paperSize.sizePoints
        let pageRect = CGRect(origin: .zero, size: pageSize)
        let discR = ZoetropeUnits.points(fromMillimeters: ZoetropeUnits.discOuterRadiusMm)
        let printOutR = ZoetropeUnits.points(fromMillimeters: config.stock.printableOuterRadiusMm)
        let printInR = ZoetropeUnits.points(fromMillimeters: config.stock.printableInnerRadiusMm)
        let inkOutR = ZoetropeUnits.points(fromMillimeters: config.stock.inkOuterRadiusMm(includeBleed: config.includeBleed))
        let inkInR = ZoetropeUnits.points(fromMillimeters: config.stock.inkInnerRadiusMm(includeBleed: config.includeBleed))
        let spindleR = ZoetropeUnits.points(fromMillimeters: ZoetropeUnits.spindleHoleRadiusMm)

        let cx = pageSize.width * 0.5
        let rulerWidth = ZoetropeUnits.points(fromMillimeters: ZoetropeUnits.calibrationRulerLengthMm)
        let rulerHeight: CGFloat = 12.0

        let centers: [CGPoint]
        let rulerY: CGFloat
        let captionY: CGFloat

        switch config.sheetLayout {
        case .oneUp:
            let cy = pageSize.height * 0.54
            centers = [CGPoint(x: cx, y: cy)]
            rulerY = max(56.0, cy - discR - 56.0)
            captionY = rulerY - 26.0
        case .twoUp:
            // Center-to-center spacing: 124 mm (4 mm clean gap between two 120 mm discs).
            // Fits inside both US Letter (279.4 mm tall) and A4 (297.0 mm tall) with safe printer margins.
            let spacing = ZoetropeUnits.points(fromMillimeters: 124.0)
            let reservedBottom: CGFloat = 52.0
            let availableCenterY = reservedBottom + (pageSize.height - reservedBottom) * 0.5
            let bottomCenterY = availableCenterY - spacing * 0.5
            let topCenterY = availableCenterY + spacing * 0.5
            centers = [
                CGPoint(x: cx, y: topCenterY),
                CGPoint(x: cx, y: bottomCenterY),
            ]
            rulerY = 36.0
            captionY = 12.0
        }

        let rulerRect = CGRect(x: cx - rulerWidth * 0.5, y: rulerY, width: rulerWidth, height: rulerHeight)
        return ZoetropePrintSheetLayout(
            pageRectPoints: pageRect,
            discCentersPoints: centers,
            discOuterRadiusPoints: discR,
            printableOuterRadiusPoints: printOutR,
            printableInnerRadiusPoints: printInR,
            inkOuterRadiusPoints: inkOutR,
            inkInnerRadiusPoints: inkInR,
            spindleHoleRadiusPoints: spindleR,
            rulerRectPoints: rulerRect,
            captionBaselineYPoints: captionY
        )
    }
}

// MARK: - Palette Definition

struct ZoetropeRGBA: Sendable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat
    var a: CGFloat = 1.0

    var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
    }

    func withAlpha(_ alpha: CGFloat) -> ZoetropeRGBA {
        ZoetropeRGBA(r: r, g: g, b: b, a: alpha)
    }

    static func lerp(_ a: ZoetropeRGBA, _ b: ZoetropeRGBA, t: CGFloat) -> ZoetropeRGBA {
        let u = min(1, max(0, t))
        return ZoetropeRGBA(
            r: a.r + (b.r - a.r) * u,
            g: a.g + (b.g - a.g) * u,
            b: a.b + (b.b - a.b) * u,
            a: a.a + (b.a - a.a) * u
        )
    }

    static func hsv(h: CGFloat, s: CGFloat, v: CGFloat, a: CGFloat = 1.0) -> ZoetropeRGBA {
        let hue = (h.truncatingRemainder(dividingBy: 1.0) + 1.0).truncatingRemainder(dividingBy: 1.0) * 6.0
        let i = Int(floor(hue)) % 6
        let f = hue - floor(hue)
        let p = v * (1 - s)
        let q = v * (1 - f * s)
        let t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return ZoetropeRGBA(r: v, g: t, b: p, a: a)
        case 1: return ZoetropeRGBA(r: q, g: v, b: p, a: a)
        case 2: return ZoetropeRGBA(r: p, g: v, b: t, a: a)
        case 3: return ZoetropeRGBA(r: p, g: q, b: v, a: a)
        case 4: return ZoetropeRGBA(r: t, g: p, b: v, a: a)
        default: return ZoetropeRGBA(r: v, g: p, b: q, a: a)
        }
    }
}

struct ZoetropePaletteSpec: Sendable {
    let backgroundInner: ZoetropeRGBA
    let backgroundOuter: ZoetropeRGBA
    let ringDivider: ZoetropeRGBA
    let strobeBand: ZoetropeRGBA
    let strobeTick: ZoetropeRGBA
    let strobeIndexMarker: ZoetropeRGBA
    let primary: ZoetropeRGBA
    let secondary: ZoetropeRGBA
    let accent: ZoetropeRGBA
    let highlight: ZoetropeRGBA
    let shadow: ZoetropeRGBA
    let text: ZoetropeRGBA
    let textMuted: ZoetropeRGBA
    let isLight: Bool
    let isPrismatic: Bool

    static func spec(for palette: ZoetropePrintPalette) -> ZoetropePaletteSpec {
        switch palette {
        case .obsidianGold:
            return ZoetropePaletteSpec(
                backgroundInner: ZoetropeRGBA(r: 0.045, g: 0.055, b: 0.088),
                backgroundOuter: ZoetropeRGBA(r: 0.082, g: 0.095, b: 0.145),
                ringDivider: ZoetropeRGBA(r: 0.85, g: 0.68, b: 0.30, a: 0.45),
                strobeBand: ZoetropeRGBA(r: 0.028, g: 0.032, b: 0.052),
                strobeTick: ZoetropeRGBA(r: 0.96, g: 0.82, b: 0.42),
                strobeIndexMarker: ZoetropeRGBA(r: 1.0, g: 0.96, b: 0.80),
                primary: ZoetropeRGBA(r: 0.95, g: 0.77, b: 0.32),
                secondary: ZoetropeRGBA(r: 0.88, g: 0.50, b: 0.22),
                accent: ZoetropeRGBA(r: 0.99, g: 0.92, b: 0.70),
                highlight: ZoetropeRGBA(r: 1.0, g: 0.98, b: 0.92),
                shadow: ZoetropeRGBA(r: 0.24, g: 0.18, b: 0.09),
                text: ZoetropeRGBA(r: 0.97, g: 0.88, b: 0.62),
                textMuted: ZoetropeRGBA(r: 0.76, g: 0.66, b: 0.45),
                isLight: false,
                isPrismatic: false
            )
        case .holographicPrism:
            return ZoetropePaletteSpec(
                backgroundInner: ZoetropeRGBA(r: 0.035, g: 0.042, b: 0.105),
                backgroundOuter: ZoetropeRGBA(r: 0.075, g: 0.052, b: 0.155),
                ringDivider: ZoetropeRGBA(r: 0.42, g: 0.86, b: 1.0, a: 0.42),
                strobeBand: ZoetropeRGBA(r: 0.022, g: 0.025, b: 0.068),
                strobeTick: ZoetropeRGBA(r: 0.88, g: 0.96, b: 1.0),
                strobeIndexMarker: ZoetropeRGBA(r: 1.0, g: 0.36, b: 0.76),
                primary: ZoetropeRGBA(r: 0.22, g: 0.86, b: 0.98),
                secondary: ZoetropeRGBA(r: 0.92, g: 0.34, b: 0.84),
                accent: ZoetropeRGBA(r: 0.98, g: 0.84, b: 0.30),
                highlight: ZoetropeRGBA(r: 0.96, g: 0.99, b: 1.0),
                shadow: ZoetropeRGBA(r: 0.14, g: 0.10, b: 0.32),
                text: ZoetropeRGBA(r: 0.92, g: 0.97, b: 1.0),
                textMuted: ZoetropeRGBA(r: 0.66, g: 0.76, b: 0.92),
                isLight: false,
                isPrismatic: true
            )
        case .highContrastInk:
            return ZoetropePaletteSpec(
                backgroundInner: ZoetropeRGBA(r: 0.035, g: 0.038, b: 0.045),
                backgroundOuter: ZoetropeRGBA(r: 0.062, g: 0.068, b: 0.082),
                ringDivider: ZoetropeRGBA(r: 1.0, g: 1.0, b: 1.0, a: 0.35),
                strobeBand: ZoetropeRGBA(r: 0.02, g: 0.02, b: 0.025),
                strobeTick: ZoetropeRGBA(r: 1.0, g: 1.0, b: 1.0),
                strobeIndexMarker: ZoetropeRGBA(r: 0.98, g: 0.28, b: 0.22),
                primary: ZoetropeRGBA(r: 0.98, g: 0.98, b: 0.99),
                secondary: ZoetropeRGBA(r: 0.96, g: 0.27, b: 0.21),
                accent: ZoetropeRGBA(r: 0.20, g: 0.82, b: 0.98),
                highlight: ZoetropeRGBA(r: 1.0, g: 1.0, b: 1.0),
                shadow: ZoetropeRGBA(r: 0.24, g: 0.26, b: 0.30),
                text: ZoetropeRGBA(r: 0.98, g: 0.98, b: 0.99),
                textMuted: ZoetropeRGBA(r: 0.72, g: 0.75, b: 0.80),
                isLight: false,
                isPrismatic: false
            )
        case .neonCyber:
            return ZoetropePaletteSpec(
                backgroundInner: ZoetropeRGBA(r: 0.025, g: 0.038, b: 0.115),
                backgroundOuter: ZoetropeRGBA(r: 0.055, g: 0.028, b: 0.145),
                ringDivider: ZoetropeRGBA(r: 0.08, g: 0.92, b: 0.98, a: 0.45),
                strobeBand: ZoetropeRGBA(r: 0.015, g: 0.022, b: 0.072),
                strobeTick: ZoetropeRGBA(r: 0.08, g: 0.94, b: 0.98),
                strobeIndexMarker: ZoetropeRGBA(r: 0.62, g: 1.0, b: 0.26),
                primary: ZoetropeRGBA(r: 0.08, g: 0.92, b: 0.98),
                secondary: ZoetropeRGBA(r: 0.98, g: 0.22, b: 0.68),
                accent: ZoetropeRGBA(r: 0.60, g: 0.98, b: 0.24),
                highlight: ZoetropeRGBA(r: 0.92, g: 0.99, b: 1.0),
                shadow: ZoetropeRGBA(r: 0.10, g: 0.14, b: 0.34),
                text: ZoetropeRGBA(r: 0.86, g: 0.99, b: 1.0),
                textMuted: ZoetropeRGBA(r: 0.56, g: 0.80, b: 0.92),
                isLight: false,
                isPrismatic: false
            )
        case .inkSaverMinimal:
            return ZoetropePaletteSpec(
                backgroundInner: ZoetropeRGBA(r: 1.0, g: 1.0, b: 1.0),
                backgroundOuter: ZoetropeRGBA(r: 0.975, g: 0.98, b: 0.99),
                ringDivider: ZoetropeRGBA(r: 0.12, g: 0.15, b: 0.22, a: 0.38),
                strobeBand: ZoetropeRGBA(r: 0.96, g: 0.965, b: 0.98),
                strobeTick: ZoetropeRGBA(r: 0.07, g: 0.08, b: 0.11),
                strobeIndexMarker: ZoetropeRGBA(r: 0.86, g: 0.22, b: 0.17),
                primary: ZoetropeRGBA(r: 0.10, g: 0.13, b: 0.20),
                secondary: ZoetropeRGBA(r: 0.84, g: 0.24, b: 0.18),
                accent: ZoetropeRGBA(r: 0.11, g: 0.44, b: 0.78),
                highlight: ZoetropeRGBA(r: 0.42, g: 0.48, b: 0.58),
                shadow: ZoetropeRGBA(r: 0.04, g: 0.05, b: 0.08),
                text: ZoetropeRGBA(r: 0.10, g: 0.12, b: 0.18),
                textMuted: ZoetropeRGBA(r: 0.34, g: 0.38, b: 0.46),
                isLight: true,
                isPrismatic: false
            )
        }
    }

    func phasePrimary(t: Double) -> ZoetropeRGBA {
        guard isPrismatic else { return primary }
        return ZoetropeRGBA.hsv(h: CGFloat(0.52 + t), s: 0.78, v: 0.98)
    }

    func phaseSecondary(t: Double) -> ZoetropeRGBA {
        guard isPrismatic else { return secondary }
        return ZoetropeRGBA.hsv(h: CGFloat(0.84 + t), s: 0.76, v: 0.96)
    }
}

// MARK: - Zoetrope Decal Renderer & Exporters

public enum ZoetropeExportError: Error, LocalizedError {
    case contextCreationFailed
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .contextCreationFailed: "Could not initialize CoreGraphics drawing context."
        case .encodingFailed: "Could not encode decal export data."
        }
    }
}

/// CoreGraphics + CoreText + 3D mesh zoetrope decal renderer, 1:1 PDF exporter, and 600 DPI PNG exporter.
public enum ZoetropeDecalRenderer {
    /// Additional overlays used for interactive preview inspection (never baked into 600 DPI tray prints).
    public struct RenderOptions: Sendable, Hashable {
        public var showFrameNumbers: Bool
        public var showCutGuides: Bool
        public var showDiscSilhouette: Bool

        public init(showFrameNumbers: Bool = false, showCutGuides: Bool = false, showDiscSilhouette: Bool = false) {
            self.showFrameNumbers = showFrameNumbers
            self.showCutGuides = showCutGuides
            self.showDiscSilhouette = showDiscSilhouette
        }
    }

    // MARK: High-Level Exports

    /// Render a square high-DPI preview `CGImage` (`sizePx × sizePx`, representing a 120 mm disc).
    public static func renderPreviewImage(
        sizePx: Int = 1024,
        config: ZoetropeDecalConfig,
        project: DiscProject? = nil,
        importedFrames: [ZoetropeImportedFrame] = [],
        options: RenderOptions = RenderOptions()
    ) -> CGImage? {
        let dim = max(64, sizePx)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: dim,
                  height: dim,
                  bitsPerComponent: 8,
                  bytesPerRow: dim * 4,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        let center = CGPoint(x: CGFloat(dim) * 0.5, y: CGFloat(dim) * 0.5)
        let ppm = CGFloat(dim) / CGFloat(ZoetropeUnits.discOuterDiameterMm)
        drawDisc(
            in: ctx,
            center: center,
            pointsPerMm: ppm,
            config: config,
            project: project,
            importedFrames: importedFrames,
            options: options
        )
        return ctx.makeImage()
    }

    /// Render exact `2835 × 2835 px` (`round(120 / 25.4 * 600)`) 600 DPI direct-to-disc PNG with transparent
    /// outside-rim & center-spindle mask and 600 DPI PNG physical metadata for Canon/Epson CD/BD trays.
    public static func renderDirectDiscPNGData(
        config: ZoetropeDecalConfig,
        project: DiscProject? = nil,
        importedFrames: [ZoetropeImportedFrame] = []
    ) throws -> Data {
        let dim = ZoetropeUnits.directDiscPixelSize
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: dim,
                  height: dim,
                  bitsPerComponent: 8,
                  bytesPerRow: dim * 4,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { throw ZoetropeExportError.contextCreationFailed }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        let center = CGPoint(x: CGFloat(dim) * 0.5, y: CGFloat(dim) * 0.5)
        let ppm = CGFloat(ZoetropeUnits.directDiscDPI / 25.4)
        drawDisc(
            in: ctx,
            center: center,
            pointsPerMm: ppm,
            config: config,
            project: project,
            importedFrames: importedFrames,
            options: RenderOptions(showFrameNumbers: false, showCutGuides: false, showDiscSilhouette: false)
        )
        guard let cgImage = ctx.makeImage() else { throw ZoetropeExportError.encodingFailed }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ZoetropeExportError.encodingFailed
        }
        let pixelsPerMeter = Int((ZoetropeUnits.directDiscDPI / 0.0254).rounded())
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: ZoetropeUnits.directDiscDPI,
            kCGImagePropertyDPIHeight: ZoetropeUnits.directDiscDPI,
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyPNGXPixelsPerMeter: pixelsPerMeter,
                kCGImagePropertyPNGYPixelsPerMeter: pixelsPerMeter,
            ],
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ZoetropeExportError.encodingFailed }
        return data as Data
    }

    /// Render a true 1:1 vector PDF (`72 pt / 25.4 mm`) for US Letter or A4 in 1-up or 2-up layout.
    public static func renderPDFData(
        config: ZoetropeDecalConfig,
        project: DiscProject? = nil,
        importedFrames: [ZoetropeImportedFrame] = []
    ) throws -> Data {
        let layout = ZoetropePrintSheetLayout.compute(for: config)
        var mediaBox = layout.pageRectPoints
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw ZoetropeExportError.contextCreationFailed
        }
        let info: [CFString: Any] = [
            kCGPDFContextTitle: "HoloDisc Zoetrope Decal — \(config.title)",
            kCGPDFContextCreator: "HoloDisc Zoetrope Decal Studio",
        ]
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else {
            throw ZoetropeExportError.contextCreationFailed
        }
        ctx.beginPDFPage(nil)
        drawPrintSheet(
            in: ctx,
            pageRect: mediaBox,
            config: config,
            project: project,
            importedFrames: importedFrames
        )
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    /// Draw a complete 1:1 physical print page (`72 pt / 25.4 mm`) — shared by PDF export and macOS `NSPrintOperation`.
    public static func drawPrintSheet(
        in ctx: CGContext,
        pageRect: CGRect,
        config: ZoetropeDecalConfig,
        project: DiscProject? = nil,
        importedFrames: [ZoetropeImportedFrame] = []
    ) {
        let layout = ZoetropePrintSheetLayout.compute(for: config)
        let ppm = CGFloat(ZoetropeUnits.pointsPerMillimeter)

        ctx.saveGState()
        // Crisp white paper page ground.
        ctx.setFillColor(ZoetropeRGBA(r: 1, g: 1, b: 1).cgColor)
        ctx.fill(pageRect)

        // Draw 1-up or 2-up discs at exact 1:1 physical scale.
        for center in layout.discCentersPoints {
            drawDisc(
                in: ctx,
                center: center,
                pointsPerMm: ppm,
                config: config,
                project: project,
                importedFrames: importedFrames,
                options: RenderOptions(
                    showFrameNumbers: false,
                    showCutGuides: config.includeCutGuides,
                    showDiscSilhouette: false
                )
            )
            if config.includeCutGuides {
                drawPrintCutGuides(in: ctx, center: center, pointsPerMm: ppm, config: config)
            }
        }

        if config.includeCalibrationRuler {
            drawCalibrationRuler(in: ctx, rect: layout.rulerRectPoints)
        }

        if config.includeTechnicalCaption {
            drawCenteredText(
                config.technicalCaption,
                in: ctx,
                centerX: pageRect.midX,
                baselineY: layout.captionBaselineYPoints,
                fontSize: 8.5,
                weight: .medium,
                color: ZoetropeRGBA(r: 0.22, g: 0.25, b: 0.30).cgColor
            )
        }
        ctx.restoreGState()
    }

    // MARK: Core Disc Drawing Pipeline

    /// Vector-native CoreGraphics drawing of the complete spinning-disc zoetrope artwork.
    public static func drawDisc(
        in ctx: CGContext,
        center: CGPoint,
        pointsPerMm ppm: CGFloat,
        config: ZoetropeDecalConfig,
        project: DiscProject? = nil,
        importedFrames: [ZoetropeImportedFrame] = [],
        options: RenderOptions = RenderOptions()
    ) {
        let palette = ZoetropePaletteSpec.spec(for: config.palette)
        let bands = config.trackBands
        let n = config.clampedFrameCount

        let discOuterR = CGFloat(ZoetropeUnits.discOuterRadiusMm) * ppm
        let spindleR = CGFloat(ZoetropeUnits.spindleHoleRadiusMm) * ppm
        let inkOuterR = CGFloat(config.stock.inkOuterRadiusMm(includeBleed: config.includeBleed)) * ppm
        let inkInnerR = CGFloat(config.stock.inkInnerRadiusMm(includeBleed: config.includeBleed)) * ppm

        ctx.saveGState()

        // Optional preview polycarbonate disc silhouette (outer rim & translucent clear inner hub).
        if options.showDiscSilhouette {
            drawPolycarbonateDiscBase(in: ctx, center: center, outerR: discOuterR, spindleR: spindleR, ppm: ppm)
        }

        // Clip all decal ink strictly to the printable annulus (with optional 1.0 mm bleed).
        ctx.saveGState()
        let clipPath = CGMutablePath()
        clipPath.addEllipse(in: CGRect(x: center.x - inkOuterR, y: center.y - inkOuterR, width: inkOuterR * 2, height: inkOuterR * 2))
        clipPath.addEllipse(in: CGRect(x: center.x - inkInnerR, y: center.y - inkInnerR, width: inkInnerR * 2, height: inkInnerR * 2))
        ctx.addPath(clipPath)
        ctx.clip(using: .evenOdd)

        // 1. Disc background radial gradient.
        drawDiscBackground(in: ctx, center: center, innerR: inkInnerR, outerR: inkOuterR, palette: palette)

        // 2. Subtle concentric track dividers.
        drawTrackDividers(in: ctx, center: center, bands: bands, ppm: ppm, palette: palette)

        // 3. Outer Technics-style strobe calibration rim.
        if let strobeBand = bands.strobeRimMm {
            drawStrobeCalibrationRim(
                in: ctx,
                center: center,
                bandMm: strobeBand,
                ppm: ppm,
                frameCount: n,
                spinDirection: config.spinDirection,
                palette: palette
            )
        }

        // 4. Primary outer animation track + optional middle track.
        let preparedSource = prepareSource(config: config, project: project, importedFrames: importedFrames, palette: palette)

        drawOuterAnimationTrack(
            in: ctx,
            center: center,
            bandMm: bands.outerTrackMm,
            ppm: ppm,
            config: config,
            source: preparedSource,
            palette: palette
        )

        if let midBand = bands.middleTrackMm {
            drawMiddleTrack(
                in: ctx,
                center: center,
                bandMm: midBand,
                ppm: ppm,
                config: config,
                palette: palette
            )
        }

        // 5. Hub inner title / RPM / FPS badge.
        if let hubBand = bands.hubBadgeMm {
            drawHubBadge(
                in: ctx,
                center: center,
                bandMm: hubBand,
                ppm: ppm,
                config: config,
                palette: palette
            )
        }

        // 6. Optional preview frame numbers (0 .. N-1) placed along the outer track perimeter.
        if options.showFrameNumbers {
            drawFrameNumbers(
                in: ctx,
                center: center,
                bandMm: bands.outerTrackMm,
                ppm: ppm,
                frameCount: n,
                spinDirection: config.spinDirection,
                palette: palette
            )
        }

        ctx.restoreGState() // end printable annulus clip

        // Optional preview cut rings (lightweight cyan/dashed rings for Static + Guides preview).
        if options.showCutGuides && options.showDiscSilhouette {
            drawPreviewCutOverlay(in: ctx, center: center, ppm: ppm, config: config)
        }

        ctx.restoreGState()
    }

    // MARK: Prepared Source Representation

    private enum PreparedSource {
        case preset(ZoetropeArtPreset, TriangleMesh?)
        case flipbookBitmaps([CGImage])
        case projectMesh(TriangleMesh, MotionPreset)
        case importedImages([CGImage])
        case projectTitleFallback(String)
    }

    private static func prepareSource(
        config: ZoetropeDecalConfig,
        project: DiscProject?,
        importedFrames: [ZoetropeImportedFrame],
        palette: ZoetropePaletteSpec
    ) -> PreparedSource {
        switch config.sourceKind {
        case .preset:
            if config.artPreset == .sculpted3DSpin {
                return .preset(.sculpted3DSpin, config.sculptedShape.mesh.normalized())
            }
            return .preset(config.artPreset, nil)

        case .activeProject:
            let proj = project ?? DiscProject.starter()
            if let book = proj.animation.flipbook, !book.frames.isEmpty {
                let imgs = book.frames.compactMap { rasterizeDesignBitmap($0, palette: palette) }
                if !imgs.isEmpty { return .flipbookBitmaps(imgs) }
            }
            let visible = proj.layers.filter(\.isVisible)
            let heroLayers = visible.filter { $0.kind != .curvedText3D }
            let chosen = heroLayers.isEmpty ? visible : heroLayers
            let combined: TriangleMesh
            if chosen.count == 1 {
                combined = chosen[0].localMesh().normalized()
            } else {
                let merged = TriangleMesh.merged(chosen.map { $0.placedMesh() })
                combined = merged.normalized()
            }
            if !combined.isEmpty {
                return .projectMesh(combined, proj.animation.preset ?? .spin)
            }
            let title = proj.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return .projectTitleFallback(title.isEmpty ? config.title : title)

        case .importedSequence:
            let images = importedFrames.map(\.image)
            if !images.isEmpty {
                return .importedImages(images)
            }
            return .preset(.cosmicOrbit, nil)
        }
    }

    /// Convert a grayscale `DesignBitmap` (from a HoloDisc flipbook) into a palette-colored RGBA `CGImage`.
    private static func rasterizeDesignBitmap(_ bitmap: DesignBitmap, palette: ZoetropePaletteSpec) -> CGImage? {
        let w = bitmap.width, h = bitmap.height
        guard w > 0, h > 0, bitmap.luminance.count == w * h, bitmap.alpha.count == w * h else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let fg = palette.primary
        let hi = palette.accent
        for i in 0..<(w * h) {
            let a = Double(bitmap.alpha[i]) / 255.0
            let lum = Double(bitmap.luminance[i]) / 255.0
            // Ink intensity: dark pixels in typical artwork represent foreground ink.
            let ink = (1.0 - lum) * a
            guard ink > 0.04 else { continue }
            let c = ZoetropeRGBA.lerp(fg, hi, t: CGFloat(ink))
            let alpha = min(1.0, ink * 1.15)
            rgba[i * 4] = UInt8(min(255, max(0, (c.r * alpha * 255).rounded())))
            rgba[i * 4 + 1] = UInt8(min(255, max(0, (c.g * alpha * 255).rounded())))
            rgba[i * 4 + 2] = UInt8(min(255, max(0, (c.b * alpha * 255).rounded())))
            rgba[i * 4 + 3] = UInt8(min(255, max(0, (alpha * 255).rounded())))
        }
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: Disc Layers

    private static func drawPolycarbonateDiscBase(
        in ctx: CGContext,
        center: CGPoint,
        outerR: CGFloat,
        spindleR: CGFloat,
        ppm: CGFloat
    ) {
        ctx.saveGState()
        let discPath = CGMutablePath()
        discPath.addEllipse(in: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
        discPath.addEllipse(in: CGRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2))
        ctx.addPath(discPath)
        ctx.clip(using: .evenOdd)

        if let grad = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            colors: [
                ZoetropeRGBA(r: 0.24, g: 0.28, b: 0.36, a: 0.45).cgColor,
                ZoetropeRGBA(r: 0.14, g: 0.17, b: 0.22, a: 0.65).cgColor,
                ZoetropeRGBA(r: 0.22, g: 0.26, b: 0.34, a: 0.55).cgColor,
            ] as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: spindleR, endCenter: center, endRadius: outerR, options: [.drawsAfterEndLocation])
        }

        // Clamping hub ring & rim bevel.
        let clampR = 10.5 * ppm
        ctx.setStrokeColor(ZoetropeRGBA(r: 0.72, g: 0.78, b: 0.88, a: 0.25).cgColor)
        ctx.setLineWidth(max(0.6, 0.35 * ppm))
        ctx.strokeEllipse(in: CGRect(x: center.x - clampR, y: center.y - clampR, width: clampR * 2, height: clampR * 2))
        ctx.strokeEllipse(in: CGRect(x: center.x - outerR + 0.5, y: center.y - outerR + 0.5, width: (outerR - 0.5) * 2, height: (outerR - 0.5) * 2))
        ctx.strokeEllipse(in: CGRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2))
        ctx.restoreGState()
    }

    private static func drawDiscBackground(
        in ctx: CGContext,
        center: CGPoint,
        innerR: CGFloat,
        outerR: CGFloat,
        palette: ZoetropePaletteSpec
    ) {
        if let grad = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            colors: [palette.backgroundInner.cgColor, palette.backgroundOuter.cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawRadialGradient(
                grad,
                startCenter: center,
                startRadius: innerR,
                endCenter: center,
                endRadius: outerR,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        } else {
            ctx.setFillColor(palette.backgroundInner.cgColor)
            ctx.fill(CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
        }
    }

    private static func drawTrackDividers(
        in ctx: CGContext,
        center: CGPoint,
        bands: ZoetropeTrackBands,
        ppm: CGFloat,
        palette: ZoetropePaletteSpec
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(palette.ringDivider.cgColor)
        ctx.setLineWidth(max(0.45, 0.22 * ppm))

        var ringRadiiMm: [Double] = [bands.outerTrackMm.lowerBound, bands.outerTrackMm.upperBound]
        if let mid = bands.middleTrackMm {
            ringRadiiMm.append(mid.lowerBound)
        }
        if let hub = bands.hubBadgeMm {
            ringRadiiMm.append(hub.lowerBound)
            ringRadiiMm.append(hub.upperBound)
        }
        for rMm in ringRadiiMm {
            let r = CGFloat(rMm) * ppm
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
        ctx.restoreGState()
    }

    /// Technics-style strobe calibration dots/ticks around the outermost margin.
    /// Places `N` primary timing ticks at exact frame angles plus `2N` fine sub-ticks so
    /// phone cameras and strobe lamps can visually lock RPM stability cleanly.
    private static func drawStrobeCalibrationRim(
        in ctx: CGContext,
        center: CGPoint,
        bandMm: ClosedRange<Double>,
        ppm: CGFloat,
        frameCount n: Int,
        spinDirection: ZoetropeSpinDirection,
        palette: ZoetropePaletteSpec
    ) {
        let rIn = CGFloat(bandMm.lowerBound) * ppm
        let rOut = CGFloat(bandMm.upperBound) * ppm
        let bandW = rOut - rIn
        let rMid = (rIn + rOut) * 0.5

        ctx.saveGState()
        // Dedicated high-contrast strobe track backdrop.
        ctx.setStrokeColor(palette.strobeBand.cgColor)
        ctx.setLineWidth(bandW)
        ctx.strokeEllipse(in: CGRect(x: center.x - rMid, y: center.y - rMid, width: rMid * 2, height: rMid * 2))

        // Primary Technics-style dots/bars at exact frame angles.
        let primaryDotR = max(0.55 * ppm, min(bandW * 0.28, CGFloat(2.0 * .pi * bandMm.upperBound / Double(max(4, n))) * ppm * 0.16))
        let tickHeight = bandW * 0.56
        let tickWidth = max(0.5 * ppm, primaryDotR * 1.15)

        for k in 0..<n {
            let bearing = ZoetropeTiming.frameAngleRadians(index: k, frameCount: n, spinDirection: spinDirection)
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(-bearing))

            if k == 0 {
                // Distinct 12 o'clock index chevron marker for revolution phase reference.
                ctx.setFillColor(palette.strobeIndexMarker.cgColor)
                let tipY = rOut - bandW * 0.12
                let baseY = rIn + bandW * 0.14
                let halfW = tickWidth * 1.05
                ctx.beginPath()
                ctx.move(to: CGPoint(x: 0, y: tipY))
                ctx.addLine(to: CGPoint(x: -halfW, y: baseY))
                ctx.addLine(to: CGPoint(x: halfW, y: baseY))
                ctx.closePath()
                ctx.fillPath()
            } else {
                // Crisp pill-shaped timing bar.
                ctx.setFillColor(palette.strobeTick.cgColor)
                let rect = CGRect(x: -tickWidth * 0.5, y: rMid - tickHeight * 0.5, width: tickWidth, height: tickHeight)
                let path = CGPath(roundedRect: rect, cornerWidth: tickWidth * 0.4, cornerHeight: tickWidth * 0.4, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
            }

            // Half-step fine Technics micro-dot between frames.
            let halfStepBearing = bearing + (spinDirection == .clockwise ? -1.0 : 1.0) * (.pi / Double(n))
            ctx.restoreGState()

            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(-halfStepBearing))
            ctx.setFillColor(palette.strobeTick.withAlpha(0.68).cgColor)
            let dotR = primaryDotR * 0.48
            ctx.fillEllipse(in: CGRect(x: -dotR, y: rMid - dotR, width: dotR * 2, height: dotR * 2))
            ctx.restoreGState()
        }

        ctx.restoreGState()
    }

    // MARK: Primary Outer Animation Track

    private static func drawOuterAnimationTrack(
        in ctx: CGContext,
        center: CGPoint,
        bandMm: ClosedRange<Double>,
        ppm: CGFloat,
        config: ZoetropeDecalConfig,
        source: PreparedSource,
        palette: ZoetropePaletteSpec
    ) {
        let n = config.clampedFrameCount
        let rInMm = bandMm.lowerBound
        let rOutMm = bandMm.upperBound
        let rMidMm = (rInMm + rOutMm) * 0.5
        let radialH = (rOutMm - rInMm) * Double(ppm)
        let sectorArcAtMid = (2.0 * .pi * rMidMm / Double(n)) * Double(ppm)
        let sectorChordInner = (2.0 * rInMm * sin(.pi / Double(n))) * Double(ppm)

        let cellW = CGFloat(min(sectorArcAtMid * 0.86, max(sectorChordInner * 0.96, radialH * 0.65)))
        let cellH = CGFloat(min(radialH * 0.84, Double(cellW) * 1.45))
        let cellRect = CGRect(x: -cellW * 0.5, y: -cellH * 0.5, width: cellW, height: cellH)

        let halfSectorAngle = CGFloat(.pi / Double(n) * 0.96)
        let rInPt = CGFloat(rInMm) * ppm
        let rOutPt = CGFloat(rOutMm) * ppm
        let rMidPt = CGFloat(rMidMm) * ppm

        let sampledImported: [CGImage]
        switch source {
        case .importedImages(let imgs):
            sampledImported = ZoetropeSequenceImporter.sampleFrames(imgs, targetCount: n)
        case .flipbookBitmaps(let imgs):
            sampledImported = ZoetropeSequenceImporter.sampleFrames(imgs, targetCount: n)
        default:
            sampledImported = []
        }

        for k in 0..<n {
            let t = Double(k) / Double(n)
            let bearing = ZoetropeTiming.frameAngleRadians(index: k, frameCount: n, spinDirection: config.spinDirection)

            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(-bearing))

            // Clip strictly to this frame's wedge so neighboring frames never overlap.
            let wedge = CGMutablePath()
            let startA = CGFloat.pi * 0.5 - halfSectorAngle
            let endA = CGFloat.pi * 0.5 + halfSectorAngle
            wedge.addArc(center: .zero, radius: rOutPt, startAngle: startA, endAngle: endA, clockwise: false)
            wedge.addArc(center: .zero, radius: rInPt, startAngle: endA, endAngle: startA, clockwise: true)
            wedge.closeSubpath()
            ctx.addPath(wedge)
            ctx.clip()

            // Subtle radial spoke hairline framing each cell.
            ctx.setStrokeColor(palette.ringDivider.withAlpha(0.20).cgColor)
            ctx.setLineWidth(max(0.3, 0.14 * ppm))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: rInPt * sin(-halfSectorAngle), y: rInPt * cos(-halfSectorAngle)))
            ctx.addLine(to: CGPoint(x: rOutPt * sin(-halfSectorAngle), y: rOutPt * cos(-halfSectorAngle)))
            ctx.strokePath()

            // Move to frame cell center at 12 o'clock in rotated frame.
            ctx.translateBy(x: 0, y: rMidPt)
            if config.frameOrientation == .uprightInward {
                ctx.rotate(by: .pi)
            }

            switch source {
            case .preset(let preset, let mesh):
                switch preset {
                case .cosmicOrbit:
                    drawCosmicOrbitFrame(in: ctx, rect: cellRect, t: t, palette: palette)
                case .sacredMandala:
                    drawSacredMandalaFrame(in: ctx, rect: cellRect, t: t, palette: palette)
                case .sculpted3DSpin:
                    drawSculpted3DFrame(in: ctx, rect: cellRect, mesh: mesh ?? config.sculptedShape.mesh.normalized(), t: t, motion: .spin, palette: palette)
                case .wavePulse:
                    drawWavePulseFrame(in: ctx, rect: cellRect, t: t, palette: palette)
                }

            case .projectMesh(let mesh, let motion):
                drawSculpted3DFrame(in: ctx, rect: cellRect, mesh: mesh, t: t, motion: motion, palette: palette)

            case .flipbookBitmaps, .importedImages:
                if k < sampledImported.count {
                    drawImageFrame(in: ctx, image: sampledImported[k], rect: cellRect, palette: palette)
                }

            case .projectTitleFallback(let title):
                drawFallbackEmblemFrame(in: ctx, title: title, rect: cellRect, t: t, palette: palette)
            }

            ctx.restoreGState()
        }
    }

    // MARK: Built-In Preset Frame Renderers

    /// Preset 1: Counter-rotating crescents, twin orbiting stars & pulsing orbital halos.
    private static func drawCosmicOrbitFrame(
        in ctx: CGContext,
        rect: CGRect,
        t: Double,
        palette: ZoetropePaletteSpec
    ) {
        let s = min(rect.width, rect.height) * 0.48
        let tau = 2.0 * Double.pi * t
        let col1 = palette.phasePrimary(t: t)
        let col2 = palette.phaseSecondary(t: t)
        let pulse = 1.0 + 0.14 * sin(tau)

        // Outer pulsing orbital halo.
        let haloR = s * CGFloat(0.84 * pulse)
        ctx.saveGState()
        ctx.setStrokeColor(col1.withAlpha(0.45).cgColor)
        ctx.setLineWidth(max(0.7, s * 0.055))
        ctx.strokeEllipse(in: CGRect(x: -haloR, y: -haloR, width: haloR * 2, height: haloR * 2))

        // Tilted planetary ring rotating in phase.
        ctx.saveGState()
        ctx.rotate(by: CGFloat(0.42 * sin(tau)))
        let ringW = s * 1.52
        let ringH = s * CGFloat(0.42 + 0.12 * cos(tau))
        ctx.setStrokeColor(col2.withAlpha(0.85).cgColor)
        ctx.setLineWidth(max(0.8, s * 0.065))
        ctx.strokeEllipse(in: CGRect(x: -ringW * 0.5, y: -ringH * 0.5, width: ringW, height: ringH))
        ctx.restoreGState()

        // Counter-rotating crescent core.
        ctx.saveGState()
        ctx.rotate(by: CGFloat(-tau))
        let moonR = s * 0.44
        let moonPath = CGMutablePath()
        moonPath.addArc(center: .zero, radius: moonR, startAngle: 0.35, endAngle: .pi * 2 - 0.35, clockwise: false)
        moonPath.addArc(center: CGPoint(x: moonR * 0.38, y: 0), radius: moonR * 0.78, startAngle: -.pi * 0.65, endAngle: .pi * 0.65, clockwise: true)
        moonPath.closeSubpath()
        ctx.setFillColor(col1.cgColor)
        ctx.addPath(moonPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Primary orbiting 4-point star satellite.
        let orbR = s * 0.76
        let sx = orbR * CGFloat(cos(tau))
        let sy = orbR * CGFloat(sin(tau))
        drawFourPointStar(in: ctx, center: CGPoint(x: sx, y: sy), radius: s * CGFloat(0.22 + 0.05 * cos(2 * tau)), color: palette.highlight.cgColor)

        // Opposite twin companion spark.
        let sx2 = -orbR * 0.68 * CGFloat(cos(tau + 0.6))
        let sy2 = -orbR * 0.68 * CGFloat(sin(tau + 0.6))
        drawFourPointStar(in: ctx, center: CGPoint(x: sx2, y: sy2), radius: s * CGFloat(0.14 + 0.04 * sin(2 * tau)), color: palette.accent.cgColor)

        ctx.restoreGState()
    }

    /// Preset 2: Blooming geometric lotus mandala with rotating inner rosette.
    private static func drawSacredMandalaFrame(
        in ctx: CGContext,
        rect: CGRect,
        t: Double,
        palette: ZoetropePaletteSpec
    ) {
        let s = min(rect.width, rect.height) * 0.48
        let tau = 2.0 * Double.pi * t
        let bloom = CGFloat(0.62 + 0.36 * (0.5 - 0.5 * cos(tau)))
        let col1 = palette.phasePrimary(t: t)
        let col2 = palette.phaseSecondary(t: t)

        ctx.saveGState()

        // 6 outer blooming lotus petals (seamless 60° symmetry rotation).
        let petals = 6
        let rotOuter = CGFloat(t * (.pi / 3.0))
        for p in 0..<petals {
            let a = rotOuter + CGFloat(p) * (.pi * 2.0 / CGFloat(petals))
            ctx.saveGState()
            ctx.rotate(by: a)
            let len = s * (0.55 + 0.42 * bloom)
            let w = s * (0.20 + 0.09 * bloom)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: s * 0.12))
            path.addQuadCurve(to: CGPoint(x: 0, y: len), control: CGPoint(x: w, y: len * 0.55))
            path.addQuadCurve(to: CGPoint(x: 0, y: s * 0.12), control: CGPoint(x: -w, y: len * 0.55))
            path.closeSubpath()
            ctx.setFillColor(col1.withAlpha(palette.isLight ? 0.85 : 0.78).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(palette.highlight.withAlpha(0.75).cgColor)
            ctx.setLineWidth(max(0.45, s * 0.032))
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Counter-rotating inner star-diamond rosette.
        ctx.saveGState()
        ctx.rotate(by: -rotOuter * 2.0 + .pi / 6.0)
        let innerR = s * (0.28 + 0.22 * (1.0 - bloom * 0.4))
        let starPath = CGMutablePath()
        for i in 0..<(petals * 2) {
            let a = CGFloat(i) * .pi / CGFloat(petals)
            let r = (i % 2 == 0) ? innerR : innerR * 0.48
            let pt = CGPoint(x: r * cos(a), y: r * sin(a))
            if i == 0 { starPath.move(to: pt) } else { starPath.addLine(to: pt) }
        }
        starPath.closeSubpath()
        ctx.setFillColor(col2.cgColor)
        ctx.addPath(starPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Pulsing central jewel.
        let jewelR = s * CGFloat(0.14 + 0.05 * sin(tau))
        ctx.setFillColor(palette.highlight.cgColor)
        ctx.fillEllipse(in: CGRect(x: -jewelR, y: -jewelR, width: jewelR * 2, height: jewelR * 2))

        ctx.restoreGState()
    }

    /// Preset 3 (and Active Project 3D): Lit faceted + wireframe 3D mesh snapshot.
    private static func drawSculpted3DFrame(
        in ctx: CGContext,
        rect: CGRect,
        mesh: TriangleMesh,
        t: Double,
        motion: MotionPreset,
        palette: ZoetropePaletteSpec
    ) {
        let tau = Float(2.0 * Double.pi * t)
        let matrix: simd_float4x4
        switch motion {
        case .spin:
            let yaw = simd_float4x4.rotationY(tau)
            let pitch = simd_float4x4.rotationX(0.32 + 0.22 * sin(tau))
            let roll = simd_float4x4.rotationZ(0.14 * cos(tau))
            matrix = roll * pitch * yaw
        case .pulse:
            let sc = 0.76 + 0.24 * (0.5 + 0.5 * sin(tau))
            matrix = simd_float4x4.rotationX(0.28 * cos(tau))
                * simd_float4x4.rotationY(0.55 * sin(tau))
                * simd_float4x4.scale(SIMD3(repeating: sc))
        case .orbit:
            let orbitX = 0.22 * cos(tau)
            let orbitY = 0.22 * sin(tau)
            matrix = simd_float4x4.translation(SIMD3(orbitX, orbitY, 0))
                * simd_float4x4.rotationY(tau)
                * simd_float4x4.rotationX(0.3)
                * simd_float4x4.scale(SIMD3(repeating: 0.78))
        case .wave:
            matrix = simd_float4x4.rotationX(0.52 * sin(tau))
                * simd_float4x4.rotationY(0.45 * cos(tau))
                * simd_float4x4.rotationZ(0.25 * sin(2 * tau))
        case .flip:
            matrix = simd_float4x4.rotationX(tau)
                * simd_float4x4.rotationY(0.35 * sin(tau))
        case .turn3D:
            matrix = simd_float4x4.rotationX(0.38)
                * simd_float4x4.rotationY(tau)
        }

        // Subtle grounded pedestal shadow ellipse underneath.
        ctx.saveGState()
        let shadowW = rect.width * 0.58
        let shadowH = rect.height * 0.12
        let shadowColor = palette.isLight
            ? ZoetropeRGBA(r: 0.10, g: 0.12, b: 0.18, a: 0.14).cgColor
            : ZoetropeRGBA(r: 0, g: 0, b: 0, a: 0.38).cgColor
        ctx.setFillColor(shadowColor)
        ctx.fillEllipse(in: CGRect(x: -shadowW * 0.5, y: -rect.height * 0.44 - shadowH * 0.5, width: shadowW, height: shadowH))
        ctx.restoreGState()

        drawMesh3D(
            in: ctx,
            mesh: mesh,
            bounds: rect.insetBy(dx: rect.width * 0.04, dy: rect.height * 0.04),
            transform: matrix,
            palette: palette,
            phase: t
        )
    }

    /// Preset 4: Radial harmonic equalizer + orbiting lissajous spark.
    private static func drawWavePulseFrame(
        in ctx: CGContext,
        rect: CGRect,
        t: Double,
        palette: ZoetropePaletteSpec
    ) {
        let w = rect.width * 0.88
        let h = rect.height * 0.86
        let tau = 2.0 * Double.pi * t
        let barCount = 7
        let gap = w * 0.055
        let barW = (w - gap * CGFloat(barCount - 1)) / CGFloat(barCount)
        let baseY = -h * 0.34

        ctx.saveGState()
        // Baseline track bar.
        ctx.setStrokeColor(palette.ringDivider.cgColor)
        ctx.setLineWidth(max(0.5, h * 0.025))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: -w * 0.5, y: baseY))
        ctx.addLine(to: CGPoint(x: w * 0.5, y: baseY))
        ctx.strokePath()

        for b in 0..<barCount {
            let u = Double(b) / Double(barCount - 1)
            let wave = 0.5 + 0.5 * sin(tau - u * 2.0 * .pi)
            let harmonic = 0.5 + 0.5 * sin(2.0 * tau + u * .pi)
            let level = 0.22 + 0.62 * wave + 0.16 * harmonic
            let barH = h * 0.58 * CGFloat(min(1.0, level))
            let x = -w * 0.5 + CGFloat(b) * (barW + gap)

            let barColor = ZoetropeRGBA.lerp(palette.phasePrimary(t: t + u * 0.15), palette.phaseSecondary(t: t), t: CGFloat(u))
            let barRect = CGRect(x: x, y: baseY, width: barW, height: barH)
            let barPath = CGPath(roundedRect: barRect, cornerWidth: barW * 0.35, cornerHeight: barW * 0.35, transform: nil)
            ctx.setFillColor(barColor.cgColor)
            ctx.addPath(barPath)
            ctx.fillPath()

            // Floating peak cap dot.
            let capY = baseY + barH + h * 0.055
            let capR = barW * 0.36
            ctx.setFillColor(palette.highlight.cgColor)
            ctx.fillEllipse(in: CGRect(x: x + barW * 0.5 - capR, y: capY - capR, width: capR * 2, height: capR * 2))
        }

        // Orbiting figure-8 spark above the equalizer.
        let lx = w * 0.34 * CGFloat(sin(tau))
        let ly = h * 0.34 + h * 0.08 * CGFloat(sin(2.0 * tau))
        drawFourPointStar(in: ctx, center: CGPoint(x: lx, y: ly), radius: min(w, h) * 0.12, color: palette.accent.cgColor)
        ctx.restoreGState()
    }

    private static func drawImageFrame(
        in ctx: CGContext,
        image: CGImage,
        rect: CGRect,
        palette: ZoetropePaletteSpec
    ) {
        let imgW = CGFloat(max(1, image.width))
        let imgH = CGFloat(max(1, image.height))
        let scale = min(rect.width / imgW, rect.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(x: -drawW * 0.5, y: -drawH * 0.5, width: drawW, height: drawH)

        ctx.saveGState()
        let corner = min(drawW, drawH) * 0.08
        let clip = CGPath(roundedRect: drawRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.addPath(clip)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: drawRect)
        ctx.restoreGState()

        // Crisp subtle frame outline.
        ctx.saveGState()
        ctx.setStrokeColor(palette.ringDivider.withAlpha(0.35).cgColor)
        ctx.setLineWidth(max(0.4, min(drawW, drawH) * 0.015))
        ctx.addPath(clip)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawFallbackEmblemFrame(
        in ctx: CGContext,
        title: String,
        rect: CGRect,
        t: Double,
        palette: ZoetropePaletteSpec
    ) {
        let s = min(rect.width, rect.height) * 0.44
        let tau = 2.0 * Double.pi * t
        let r = s * CGFloat(0.75 + 0.2 * sin(tau))
        ctx.saveGState()
        ctx.setStrokeColor(palette.phasePrimary(t: t).cgColor)
        ctx.setLineWidth(max(0.8, s * 0.08))
        ctx.strokeEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        let glyph = String(title.prefix(2)).uppercased()
        drawCenteredText(glyph, in: ctx, centerX: 0, baselineY: -s * 0.22, fontSize: s * 0.72, weight: .bold, color: palette.highlight.cgColor)
        ctx.restoreGState()
    }

    // MARK: Middle Counter-Rotating Secondary Track

    private static func drawMiddleTrack(
        in ctx: CGContext,
        center: CGPoint,
        bandMm: ClosedRange<Double>,
        ppm: CGFloat,
        config: ZoetropeDecalConfig,
        palette: ZoetropePaletteSpec
    ) {
        let n = config.clampedFrameCount
        let rIn = CGFloat(bandMm.lowerBound) * ppm
        let rOut = CGFloat(bandMm.upperBound) * ppm
        let rMid = (rIn + rOut) * 0.5
        let h = rOut - rIn

        // Counter-rotating track uses N ± 1 offset (or opposite internal animation phase) for vivid depth!
        let midCount = n
        for k in 0..<midCount {
            // Reversed phase `1 - t` creates eye-catching counter-motion against the outer ring!
            let t = 1.0 - Double(k) / Double(midCount)
            let tau = 2.0 * Double.pi * t
            let bearing = ZoetropeTiming.frameAngleRadians(index: k, frameCount: midCount, spinDirection: config.spinDirection)

            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(-bearing))
            ctx.translateBy(x: 0, y: rMid)

            let s = min(h * 0.40, CGFloat(2.0 * .pi * ((bandMm.lowerBound + bandMm.upperBound) * 0.5) / Double(midCount)) * ppm * 0.36)
            let col = palette.phaseSecondary(t: t)

            switch config.artPreset {
            case .cosmicOrbit:
                // Counter-rotating lunar phase dot + directional chevron.
                let orbY = s * CGFloat(0.45 * sin(tau))
                ctx.setFillColor(col.cgColor)
                let dotR = s * CGFloat(0.32 + 0.14 * cos(tau))
                ctx.fillEllipse(in: CGRect(x: -dotR, y: orbY - dotR, width: dotR * 2, height: dotR * 2))
                ctx.setStrokeColor(palette.accent.withAlpha(0.75).cgColor)
                ctx.setLineWidth(max(0.5, s * 0.14))
                ctx.beginPath()
                ctx.move(to: CGPoint(x: -s * 0.55, y: -s * 0.35))
                ctx.addLine(to: CGPoint(x: 0, y: s * 0.35))
                ctx.addLine(to: CGPoint(x: s * 0.55, y: -s * 0.35))
                ctx.strokePath()

            case .sacredMandala:
                // Out-of-phase blooming diamond kite.
                let bloom = CGFloat(0.45 + 0.55 * (0.5 + 0.5 * sin(tau)))
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: s * bloom))
                path.addLine(to: CGPoint(x: s * 0.58, y: 0))
                path.addLine(to: CGPoint(x: 0, y: -s * bloom))
                path.addLine(to: CGPoint(x: -s * 0.58, y: 0))
                path.closeSubpath()
                ctx.setFillColor(col.withAlpha(0.85).cgColor)
                ctx.addPath(path)
                ctx.fillPath()

            case .sculpted3DSpin:
                // Orbiting faceted energy pips & radial tick pulses.
                ctx.rotate(by: CGFloat(-tau))
                let path = CGMutablePath()
                for i in 0..<4 {
                    let a = CGFloat(i) * .pi * 0.5
                    let r = (i % 2 == 0) ? s * 0.82 : s * 0.44
                    let pt = CGPoint(x: r * cos(a), y: r * sin(a))
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.closeSubpath()
                ctx.setFillColor(col.cgColor)
                ctx.addPath(path)
                ctx.fillPath()

            case .wavePulse:
                // Continuous outward-expanding concentric ripple arc.
                let frac = CGFloat(t)
                let arcY = -h * 0.36 + h * 0.72 * frac
                let spanX = s * (0.55 + 0.45 * frac)
                ctx.setStrokeColor(col.withAlpha(0.35 + 0.65 * (1.0 - abs(frac - 0.5) * 1.6)).cgColor)
                ctx.setLineWidth(max(0.6, s * 0.18))
                ctx.beginPath()
                ctx.move(to: CGPoint(x: -spanX, y: arcY - s * 0.18))
                ctx.addQuadCurve(to: CGPoint(x: spanX, y: arcY - s * 0.18), control: CGPoint(x: 0, y: arcY + s * 0.24))
                ctx.strokePath()
            }

            ctx.restoreGState()
        }
    }

    // MARK: 3D Faceted + Wireframe Software Mesh Renderer

    private static func drawMesh3D(
        in ctx: CGContext,
        mesh: TriangleMesh,
        bounds: CGRect,
        transform: simd_float4x4,
        palette: ZoetropePaletteSpec,
        phase: Double
    ) {
        guard !mesh.isEmpty else { return }
        let pos = mesh.positions
        let idx = mesh.indices

        // Transform vertices once into view space.
        var transformed = [SIMD3<Float>](repeating: .zero, count: pos.count)
        for i in pos.indices {
            let v = transform * SIMD4(pos[i], 1.0)
            transformed[i] = SIMD3(v.x, v.y, v.z)
        }

        let lightDir = simd_normalize(SIMD3<Float>(0.42, 0.58, 0.70))
        let viewDir = SIMD3<Float>(0, 0, 1)
        let halfVec = simd_normalize(lightDir + viewDir)
        let cameraZ: Float = 3.6
        let projScale = Float(min(bounds.width, bounds.height)) * 0.45 * (cameraZ - 0.8)

        struct ProjectedTri {
            var p0: CGPoint
            var p1: CGPoint
            var p2: CGPoint
            var depth: Float
            var diffuse: Float
            var specular: Float
            var rim: Float
        }

        var tris: [ProjectedTri] = []
        tris.reserveCapacity(idx.count / 3)

        var t = 0
        while t + 2 < idx.count {
            let a = transformed[Int(idx[t])]
            let b = transformed[Int(idx[t + 1])]
            let c = transformed[Int(idx[t + 2])]
            t += 3

            let crossN = simd_cross(b - a, c - a)
            let len = simd_length(crossN)
            guard len > 1e-6 else { continue }
            var n = crossN / len
            // Backface culling for closed solids (keep thin/double-sided faces gently shaded if small mesh).
            if n.z < -0.05 && idx.count > 48 { continue }
            if n.z < 0 { n = -n }

            func project(_ p: SIMD3<Float>) -> CGPoint {
                let invZ = 1.0 / max(0.6, cameraZ - p.z)
                return CGPoint(
                    x: bounds.midX + CGFloat(p.x * invZ * projScale),
                    y: bounds.midY + CGFloat(p.y * invZ * projScale)
                )
            }

            let diff = max(0.0, simd_dot(n, lightDir))
            let spec = pow(max(0.0, simd_dot(n, halfVec)), 22.0)
            let rim = pow(max(0.0, 1.0 - abs(n.z)), 2.2)
            let depth = (a.z + b.z + c.z) / 3.0

            tris.append(ProjectedTri(
                p0: project(a),
                p1: project(b),
                p2: project(c),
                depth: depth,
                diffuse: diff,
                specular: spec,
                rim: rim
            ))
        }

        // Painter's algorithm back-to-front sort.
        tris.sort { $0.depth < $1.depth }

        let baseCol = palette.phasePrimary(t: phase)
        let secCol = palette.phaseSecondary(t: phase)
        let edgeWidth = max(0.22, min(bounds.width, bounds.height) * 0.0085)

        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineWidth(edgeWidth)

        for tri in tris {
            let fillRGBA: ZoetropeRGBA
            let edgeRGBA: ZoetropeRGBA
            if palette.isLight {
                // Architectural print engraving style on white ink-saver paper.
                let litTone = ZoetropeRGBA.lerp(palette.primary, ZoetropeRGBA(r: 0.78, g: 0.82, b: 0.88), t: CGFloat(0.22 + 0.68 * tri.diffuse))
                fillRGBA = ZoetropeRGBA.lerp(litTone, secCol, t: CGFloat(tri.rim * 0.35))
                edgeRGBA = palette.primary.withAlpha(0.70)
            } else {
                let mid = ZoetropeRGBA.lerp(palette.shadow, baseCol, t: CGFloat(0.22 + 0.78 * tri.diffuse))
                let withRim = ZoetropeRGBA.lerp(mid, secCol, t: CGFloat(tri.rim * 0.42))
                fillRGBA = ZoetropeRGBA.lerp(withRim, palette.highlight, t: CGFloat(min(1.0, tri.specular * 0.85)))
                edgeRGBA = ZoetropeRGBA.lerp(baseCol, palette.highlight, t: 0.55).withAlpha(0.50)
            }

            ctx.beginPath()
            ctx.move(to: tri.p0)
            ctx.addLine(to: tri.p1)
            ctx.addLine(to: tri.p2)
            ctx.closePath()
            ctx.setFillColor(fillRGBA.cgColor)
            ctx.fillPath()

            ctx.beginPath()
            ctx.move(to: tri.p0)
            ctx.addLine(to: tri.p1)
            ctx.addLine(to: tri.p2)
            ctx.closePath()
            ctx.setStrokeColor(edgeRGBA.cgColor)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    // MARK: Hub Badge, Curved Arc Text & Frame Number Overlays

    private static func drawHubBadge(
        in ctx: CGContext,
        center: CGPoint,
        bandMm: ClosedRange<Double>,
        ppm: CGFloat,
        config: ZoetropeDecalConfig,
        palette: ZoetropePaletteSpec
    ) {
        let rMid = CGFloat((bandMm.lowerBound + bandMm.upperBound) * 0.5) * ppm
        let bandH = CGFloat(bandMm.upperBound - bandMm.lowerBound) * ppm
        let titleFontSize = max(4.5, min(bandH * 0.56, 3.2 * ppm))
        let specsFontSize = max(4.0, min(bandH * 0.44, 2.5 * ppm))

        let cleanTitle = config.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let topText = (cleanTitle.isEmpty ? "HOLODISC ZOETROPE" : cleanTitle).uppercased()
        drawCurvedArcText(
            topText,
            in: ctx,
            center: center,
            radius: rMid,
            isBottomArc: false,
            fontSize: titleFontSize,
            weight: .semibold,
            color: palette.text.cgColor,
            tracking: 1.25
        )
        drawCurvedArcText(
            config.hubSpecsText,
            in: ctx,
            center: center,
            radius: rMid,
            isBottomArc: true,
            fontSize: specsFontSize,
            weight: .medium,
            color: palette.textMuted.cgColor,
            tracking: 1.12
        )
    }

    /// Vector-native CoreText glyph placement along a top or bottom circular arc.
    private static func drawCurvedArcText(
        _ text: String,
        in ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        isBottomArc: Bool,
        fontSize: CGFloat,
        weight: FontWeight,
        color: CGColor,
        tracking: CGFloat = 1.1
    ) {
        guard !text.isEmpty, radius > 4 else { return }
        let font = makeCTFont(size: fontSize, weight: weight)
        let chars = Array(text)
        var lines: [CTLine] = []
        var widths: [CGFloat] = []
        lines.reserveCapacity(chars.count)
        widths.reserveCapacity(chars.count)

        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]

        var totalWidth: CGFloat = 0
        for ch in chars {
            let attrStr = CFAttributedStringCreate(nil, String(ch) as CFString, attrs as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attrStr)
            let adv = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) * tracking
            lines.append(line)
            widths.append(max(adv, fontSize * 0.28))
            totalWidth += max(adv, fontSize * 0.28)
        }

        // Clamp total arc span to 150° so top & bottom hub labels never collide at 3 & 9 o'clock.
        let maxArcLen = radius * (.pi * 0.82)
        let squeeze = totalWidth > maxArcLen ? (maxArcLen / totalWidth) : 1.0
        let totalAngle = (totalWidth * squeeze) / radius

        ctx.saveGState()
        let baselineShift = -fontSize * 0.34
        var cursorAngle = -totalAngle * 0.5

        for i in chars.indices {
            let w = widths[i] * squeeze
            let charAngle = w / radius
            let midAngle = cursorAngle + charAngle * 0.5
            cursorAngle += charAngle

            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            if isBottomArc {
                // Bottom arc centered at 6 o'clock (-π/2), reading left -> right CCW.
                ctx.rotate(by: midAngle)
                ctx.translateBy(x: 0, y: -radius + baselineShift)
            } else {
                // Top arc centered at 12 o'clock (+π/2), reading left -> right CW.
                ctx.rotate(by: -midAngle)
                ctx.translateBy(x: 0, y: radius + baselineShift)
            }
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: -widths[i] * 0.5 / tracking, y: 0)
            CTLineDraw(lines[i], ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    private static func drawFrameNumbers(
        in ctx: CGContext,
        center: CGPoint,
        bandMm: ClosedRange<Double>,
        ppm: CGFloat,
        frameCount n: Int,
        spinDirection: ZoetropeSpinDirection,
        palette: ZoetropePaletteSpec
    ) {
        let labelR = CGFloat(bandMm.upperBound - 1.5) * ppm
        let fontSize = max(5.0, min(2.3 * ppm, CGFloat(2.0 * .pi * bandMm.upperBound / Double(n)) * ppm * 0.26))
        let bgCol = palette.isLight
            ? ZoetropeRGBA(r: 0.08, g: 0.12, b: 0.20, a: 0.82).cgColor
            : ZoetropeRGBA(r: 0.03, g: 0.05, b: 0.09, a: 0.82).cgColor
        let fgCol = ZoetropeRGBA(r: 0.22, g: 0.86, b: 0.98, a: 1.0).cgColor

        for k in 0..<n {
            let bearing = ZoetropeTiming.frameAngleRadians(index: k, frameCount: n, spinDirection: spinDirection)
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(-bearing))
            ctx.translateBy(x: 0, y: labelR)
            let pillR = fontSize * 0.72
            ctx.setFillColor(bgCol)
            ctx.fillEllipse(in: CGRect(x: -pillR, y: -pillR, width: pillR * 2, height: pillR * 2))
            drawCenteredText("\(k)", in: ctx, centerX: 0, baselineY: -fontSize * 0.34, fontSize: fontSize, weight: .bold, color: fgCol)
            ctx.restoreGState()
        }
    }

    // MARK: Print Cut Guides & 50 mm Physical Calibration Ruler

    private static func drawPrintCutGuides(
        in ctx: CGContext,
        center: CGPoint,
        pointsPerMm ppm: CGFloat,
        config: ZoetropeDecalConfig
    ) {
        let discR = CGFloat(ZoetropeUnits.discOuterRadiusMm) * ppm
        let printOutR = CGFloat(config.stock.printableOuterRadiusMm) * ppm
        let printInR = CGFloat(config.stock.printableInnerRadiusMm) * ppm
        let spindleR = CGFloat(ZoetropeUnits.spindleHoleRadiusMm) * ppm

        ctx.saveGState()

        // 120 mm physical disc reference outline (very light dashed gray).
        ctx.setStrokeColor(ZoetropeRGBA(r: 0.55, g: 0.58, b: 0.64, a: 0.75).cgColor)
        ctx.setLineWidth(0.35)
        ctx.setLineDash(phase: 0, lengths: [3.0, 3.0])
        ctx.strokeEllipse(in: CGRect(x: center.x - discR, y: center.y - discR, width: discR * 2, height: discR * 2))

        // Printable outer cut circle (e.g. 118 mm — crisp hairline).
        ctx.setStrokeColor(ZoetropeRGBA(r: 0.12, g: 0.56, b: 0.78, a: 0.90).cgColor)
        ctx.setLineWidth(0.45)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.strokeEllipse(in: CGRect(x: center.x - printOutR, y: center.y - printOutR, width: printOutR * 2, height: printOutR * 2))

        // Printable inner cut ring (22 mm Verbatim / 40 mm Standard / 15 mm Sticker).
        ctx.strokeEllipse(in: CGRect(x: center.x - printInR, y: center.y - printInR, width: printInR * 2, height: printInR * 2))

        // 15 mm spindle cutout circle + center alignment crosshair.
        ctx.setStrokeColor(ZoetropeRGBA(r: 0.15, g: 0.18, b: 0.24, a: 0.88).cgColor)
        ctx.setLineWidth(0.45)
        ctx.strokeEllipse(in: CGRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2))

        let crossHalf = 4.5 * ppm
        ctx.setLineWidth(0.35)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: center.x - crossHalf, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x + crossHalf, y: center.y))
        ctx.move(to: CGPoint(x: center.x, y: center.y - crossHalf))
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + crossHalf))
        ctx.strokePath()

        // Outer crop registration ticks at 12, 3, 6, 9 o'clock outside the 120 mm rim.
        let tickIn = discR + 2.0 * ppm
        let tickOut = discR + 5.0 * ppm
        ctx.setStrokeColor(ZoetropeRGBA(r: 0.25, g: 0.28, b: 0.34, a: 0.75).cgColor)
        ctx.setLineWidth(0.4)
        for angle in [0.0, Double.pi * 0.5, Double.pi, Double.pi * 1.5] {
            let ca = CGFloat(cos(angle)), sa = CGFloat(sin(angle))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x + tickIn * ca, y: center.y + tickIn * sa))
            ctx.addLine(to: CGPoint(x: center.x + tickOut * ca, y: center.y + tickOut * sa))
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    private static func drawPreviewCutOverlay(
        in ctx: CGContext,
        center: CGPoint,
        ppm: CGFloat,
        config: ZoetropeDecalConfig
    ) {
        let printOutR = CGFloat(config.stock.printableOuterRadiusMm) * ppm
        let printInR = CGFloat(config.stock.printableInnerRadiusMm) * ppm
        let spindleR = CGFloat(ZoetropeUnits.spindleHoleRadiusMm) * ppm

        ctx.saveGState()
        ctx.setStrokeColor(ZoetropeRGBA(r: 0.22, g: 0.86, b: 0.98, a: 0.85).cgColor)
        ctx.setLineWidth(max(0.8, 0.35 * ppm))
        ctx.setLineDash(phase: 0, lengths: [4.0, 3.0])
        ctx.strokeEllipse(in: CGRect(x: center.x - printOutR, y: center.y - printOutR, width: printOutR * 2, height: printOutR * 2))
        ctx.strokeEllipse(in: CGRect(x: center.x - printInR, y: center.y - printInR, width: printInR * 2, height: printInR * 2))

        ctx.setStrokeColor(ZoetropeRGBA(r: 0.98, g: 0.45, b: 0.68, a: 0.85).cgColor)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.strokeEllipse(in: CGRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2))
        ctx.restoreGState()
    }

    /// Physical 50.0 mm verification ruler (`141.732 pt`) with 1 / 5 / 10 mm graduations.
    private static func drawCalibrationRuler(in ctx: CGContext, rect: CGRect) {
        let ppm = CGFloat(ZoetropeUnits.pointsPerMillimeter)
        let ink = ZoetropeRGBA(r: 0.10, g: 0.12, b: 0.16).cgColor

        ctx.saveGState()
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(0.75)

        // Baseline of the exact 50.0 mm bar.
        let y0 = rect.minY
        ctx.beginPath()
        ctx.move(to: CGPoint(x: rect.minX, y: y0))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: y0))
        ctx.strokePath()

        for mm in 0...50 {
            let x = rect.minX + CGFloat(mm) * ppm
            let h: CGFloat
            if mm % 10 == 0 {
                h = 8.5
                ctx.setLineWidth(0.75)
            } else if mm % 5 == 0 {
                h = 6.0
                ctx.setLineWidth(0.55)
            } else {
                h = 3.5
                ctx.setLineWidth(0.35)
            }
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: y0))
            ctx.addLine(to: CGPoint(x: x, y: y0 + h))
            ctx.strokePath()

            if mm % 10 == 0 {
                let label = mm == 50 ? "50 mm" : "\(mm)"
                drawCenteredText(label, in: ctx, centerX: x, baselineY: y0 + 10.2, fontSize: 6.2, weight: .semibold, color: ink)
            }
        }

        drawCenteredText(
            "Scale Check: 50 mm — Print at 100% Actual Size, NO Fit-to-Page",
            in: ctx,
            centerX: rect.midX,
            baselineY: y0 - 10.0,
            fontSize: 7.2,
            weight: .semibold,
            color: ink
        )
        ctx.restoreGState()
    }

    // MARK: Drawing Helpers

    private enum FontWeight {
        case medium, semibold, bold
    }

    private static func makeCTFont(size: CGFloat, weight: FontWeight) -> CTFont {
        let name: CFString
        switch weight {
        case .medium: name = "HelveticaNeue-Medium" as CFString
        case .semibold, .bold: name = "HelveticaNeue-Bold" as CFString
        }
        return CTFontCreateWithName(name, max(3.0, size), nil)
    }

    private static func drawCenteredText(
        _ text: String,
        in ctx: CGContext,
        centerX: CGFloat,
        baselineY: CGFloat,
        fontSize: CGFloat,
        weight: FontWeight,
        color: CGColor
    ) {
        let font = makeCTFont(size: fontSize, weight: weight)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: centerX - width * 0.5, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawFourPointStar(in ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
        let inner = radius * 0.28
        let path = CGMutablePath()
        for i in 0..<8 {
            let a = CGFloat(i) * .pi / 4.0
            let r = (i % 2 == 0) ? radius : inner
            let pt = CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
    }
}
