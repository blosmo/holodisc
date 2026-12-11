import CoreGraphics
import Foundation
import ImageIO
import simd

// MARK: - Depth map

public enum DepthMapError: Error, LocalizedError, Equatable {
    case badMagic
    case invalidDimensions(width: Int, height: Int)
    case sizeMismatch(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .badMagic: "Not a HoloDisc depth map (missing “HDD1” header)."
        case .invalidDimensions(let w, let h): "The depth map has an invalid size (\(w) × \(h))."
        case .sizeMismatch(let expected, let actual):
            "The depth map is truncated or corrupt (\(actual) bytes, expected \(expected))."
        }
    }
}

/// Inverse depth of one image as produced by Depth Pro 2: row 0 is the top
/// row, larger values are nearer to the camera.
public struct DepthMap: Sendable, Hashable {
    public static let magic: [UInt8] = Array("HDD1".utf8)
    public static let headerSize = 12
    /// Largest side / sample count `decode` accepts (guards corrupt headers).
    public static let maxDimension = 8192
    public static let maxSamples = 1 << 24

    public var width: Int
    public var height: Int
    public var inverseDepth: [Float]

    public init(width: Int, height: Int, inverseDepth: [Float]) {
        self.width = width
        self.height = height
        self.inverseDepth = inverseDepth
    }

    /// Dimensions are positive and match the sample count.
    public var isValid: Bool {
        guard width > 0, height > 0 else { return false }
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && inverseDepth.count == count
    }

    /// Smallest and largest finite sample, nil when there is none.
    public var finiteRange: (min: Float, max: Float)? {
        var lo = Float.infinity, hi = -Float.infinity
        for v in inverseDepth where v.isFinite {
            lo = Swift.min(lo, v)
            hi = Swift.max(hi, v)
        }
        return lo <= hi ? (lo, hi) : nil
    }

    /// Lossless binary form: `"HDD1"`, `UInt32` width, `UInt32` height, then
    /// `width × height` little-endian `Float32` values (row-major).
    public func encoded() -> Data {
        var data = Data(capacity: Self.headerSize + inverseDepth.count * 4)
        data.append(contentsOf: Self.magic)
        for value in [UInt32(clamping: width), UInt32(clamping: height)] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        inverseDepth.map { $0.bitPattern.littleEndian }.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    public static func decode(_ data: Data) throws -> DepthMap {
        guard data.count >= headerSize else {
            throw DepthMapError.sizeMismatch(expected: headerSize, actual: data.count)
        }
        guard Array(data.prefix(4)) == magic else { throw DepthMapError.badMagic }
        let (w, h): (Int, Int) = data.withUnsafeBytes { raw in
            (Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))),
             Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))))
        }
        guard w > 0, h > 0, w <= maxDimension, h <= maxDimension, w * h <= maxSamples else {
            throw DepthMapError.invalidDimensions(width: w, height: h)
        }
        let expected = headerSize + w * h * 4
        guard data.count == expected else { throw DepthMapError.sizeMismatch(expected: expected, actual: data.count) }
        var bits = [UInt32](repeating: 0, count: w * h)
        bits.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: src[headerSize...]))
            }
        }
        return DepthMap(width: w, height: h, inverseDepth: bits.map { Float(bitPattern: UInt32(littleEndian: $0)) })
    }
}

// MARK: - Relief settings

/// How a depth map becomes a hologram relief.
public struct DepthReliefSettings: Sendable, Hashable, Codable {
    public static let reliefDepthRange = 0.08...1.0
    public static let backgroundCutoffRange = 0.0...0.85
    public static let gammaRange = 0.4...2.0
    public static let smoothingRange = 0.0...1.0
    public static let resolutionRange = 96...224
    public static let baseThicknessRange = 0.005...0.2
    public static let edgeFeatherRange = 0.0...0.4

    /// Height of the nearest point above the base plate, relative to the unit half-width.
    public var reliefDepth: Double
    /// Normalised depth below which the far background / sky is cut away, so
    /// the subject floats on the disc. 0 keeps the whole frame.
    public var backgroundCutoff: Double
    /// Depth curve: below 1 lifts mid-depths (rounder), above 1 flattens them.
    public var gamma: Double
    /// Gaussian smoothing of the relief surface, 0 (raw) … 1 (soft).
    public var smoothing: Double
    /// Grid cells along the long side of the subject.
    public var resolution: Int
    /// Base plate thickness relative to the unit half-width.
    public var baseThickness: Double
    /// Width of the fade to the base plate at the frame border, as a fraction
    /// of the short side (used when nothing is cut away, or along both annular rims).
    public var edgeFeather: Double
    /// Smoothly mask and cut away pixels inside the BD-R center hole
    /// (`r < 24/58 ≈ 0.4138`) and outside the outer perimeter (`r > 1.0`).
    public var annularMask: Bool

    public init(reliefDepth: Double = 0.45, backgroundCutoff: Double = 0.18, gamma: Double = 0.85,
                smoothing: Double = 0.35, resolution: Int = 160, baseThickness: Double = 0.03,
                edgeFeather: Double = 0.08, annularMask: Bool = false) {
        self.reliefDepth = reliefDepth
        self.backgroundCutoff = backgroundCutoff
        self.gamma = gamma
        self.smoothing = smoothing
        self.resolution = resolution
        self.baseThickness = baseThickness
        self.edgeFeather = edgeFeather
        self.annularMask = annularMask
    }

    /// Missing keys keep their defaults, so older `meta.json` files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DepthReliefSettings()
        reliefDepth = try c.decodeIfPresent(Double.self, forKey: .reliefDepth) ?? d.reliefDepth
        backgroundCutoff = try c.decodeIfPresent(Double.self, forKey: .backgroundCutoff) ?? d.backgroundCutoff
        gamma = try c.decodeIfPresent(Double.self, forKey: .gamma) ?? d.gamma
        smoothing = try c.decodeIfPresent(Double.self, forKey: .smoothing) ?? d.smoothing
        resolution = try c.decodeIfPresent(Int.self, forKey: .resolution) ?? d.resolution
        baseThickness = try c.decodeIfPresent(Double.self, forKey: .baseThickness) ?? d.baseThickness
        edgeFeather = try c.decodeIfPresent(Double.self, forKey: .edgeFeather) ?? d.edgeFeather
        annularMask = try c.decodeIfPresent(Bool.self, forKey: .annularMask) ?? d.annularMask
    }

    /// Every field pulled into its documented range; a non-finite value
    /// falls back to the default.
    public var clamped: DepthReliefSettings {
        let d = DepthReliefSettings()
        func fit(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        return DepthReliefSettings(
            reliefDepth: fit(reliefDepth, Self.reliefDepthRange, d.reliefDepth),
            backgroundCutoff: fit(backgroundCutoff, Self.backgroundCutoffRange, d.backgroundCutoff),
            gamma: fit(gamma, Self.gammaRange, d.gamma),
            smoothing: fit(smoothing, Self.smoothingRange, d.smoothing),
            resolution: min(Self.resolutionRange.upperBound, max(Self.resolutionRange.lowerBound, resolution)),
            baseThickness: fit(baseThickness, Self.baseThicknessRange, d.baseThickness),
            edgeFeather: fit(edgeFeather, Self.edgeFeatherRange, d.edgeFeather),
            annularMask: annularMask)
    }
}

// MARK: - Image helpers

/// ImageIO helpers shared by image generation, depth inference and the depth cache.
public enum DepthImageIO {
    /// Decode image data (PNG / JPEG / HEIC / WebP …) with its EXIF
    /// orientation applied, downsampled so the long side is at most `maxDimension`.
    public static func cgImage(from data: Data, maxDimension: Int = 2048) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return cgImage(source, maxDimension: maxDimension)
    }

    public static func cgImage(contentsOf url: URL, maxDimension: Int = 2048) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return cgImage(source, maxDimension: maxDimension)
    }

    private static func cgImage(_ source: CGImageSource, maxDimension: Int) -> CGImage? {
        guard CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxDimension),
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// True when ImageIO can decode at least one frame of `data`.
    public static func isDecodable(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            return false
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    public static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

// MARK: - Depth cache

/// One saved Depth Pro 2 generation: the source image, its depth map and the
/// relief settings it was last tuned with.
public struct SavedDepthAsset: Sendable, Hashable, Identifiable {
    /// Generation ID (the cache folder name).
    public var id: String
    /// Prompt the image was generated from; empty for an imported photo.
    public var prompt: String
    public var createdAt: Date
    public var directory: URL
    /// `source.png` — also the thumbnail.
    public var sourceImageURL: URL
    /// `depth.bin` — `DepthMap.encoded()`.
    public var depthMapURL: URL
    /// Optional `normal.bin` — `NormalMap.encoded()` (Nano Banana 3 camera-space 3D normals).
    public var normalMapURL: URL?
    public var settings: DepthReliefSettings
    /// Image model ID, nil for an imported photo.
    public var imageModel: String?
    /// Depth model ID (`DepthPro2Variant` or `DepthEstimationBackend.nanoBanana3DepthModelID`).
    public var depthModel: String?
    /// Original file name of an imported photo.
    public var sourceName: String?

    public init(id: String, prompt: String, createdAt: Date, directory: URL, sourceImageURL: URL, depthMapURL: URL,
                normalMapURL: URL? = nil, settings: DepthReliefSettings, imageModel: String? = nil,
                depthModel: String? = nil, sourceName: String? = nil) {
        self.id = id
        self.prompt = prompt
        self.createdAt = createdAt
        self.directory = directory
        self.sourceImageURL = sourceImageURL
        self.depthMapURL = depthMapURL
        self.normalMapURL = normalMapURL
        self.settings = settings
        self.imageModel = imageModel
        self.depthModel = depthModel
        self.sourceName = sourceName
    }

    /// Prompt, else the photo's file name.
    public var displayName: String {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let sourceName, !sourceName.isEmpty { return sourceName }
        return "Depth Hologram"
    }
}

/// Persists every generation under `DepthCache/<uuid>/` as `source.png`,
/// `depth.bin` and `meta.json`, so a hologram can be rebuilt or re-tuned
/// later without generating the image or running the model again.
public struct DepthCacheStore: Sendable {
    public static let sourceFileName = "source.png"
    public static let depthFileName = "depth.bin"
    public static let normalFileName = "normal.bin"
    public static let metaFileName = "meta.json"
    public static var defaultDirectory: URL { HoloDiscPaths.depthCache }

    public var directory: URL

    public init(directory: URL = DepthCacheStore.defaultDirectory) {
        self.directory = directory
    }

    struct Meta: Codable {
        var id: String
        var prompt: String
        var createdAt: Date
        var settings: DepthReliefSettings
        var imageModel: String?
        var depthModel: String?
        var sourceName: String?
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func asset(_ meta: Meta, in folder: URL) -> SavedDepthAsset {
        let normalURL = folder.appending(path: Self.normalFileName)
        let hasNormals = FileManager.default.fileExists(atPath: normalURL.path)
        return SavedDepthAsset(id: meta.id, prompt: meta.prompt, createdAt: meta.createdAt, directory: folder,
                               sourceImageURL: folder.appending(path: Self.sourceFileName),
                               depthMapURL: folder.appending(path: Self.depthFileName),
                               normalMapURL: hasNormals ? normalURL : nil,
                               settings: meta.settings, imageModel: meta.imageModel,
                               depthModel: meta.depthModel, sourceName: meta.sourceName)
    }

    /// Write one generation. The folder appears only once all files
    /// are complete (staged next to it, then renamed). `createdAt` is kept to
    /// the whole second `meta.json` stores, so the returned asset carries the
    /// same timestamp `entries()` lists.
    @discardableResult
    public func save(id: UUID = UUID(), sourcePNG: Data, depth: DepthMap, normalMap: NormalMap? = nil,
                     prompt: String, settings: DepthReliefSettings, imageModel: String? = nil,
                     depthModel: String? = nil, sourceName: String? = nil,
                     createdAt: Date = Date()) throws -> SavedDepthAsset {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let folder = directory.appending(path: id.uuidString, directoryHint: .isDirectory)
        let staging = directory.appending(path: ".tmp-\(UUID().uuidString)", directoryHint: .isDirectory)
        let stamp = Date(timeIntervalSinceReferenceDate: createdAt.timeIntervalSinceReferenceDate.rounded(.down))
        let meta = Meta(id: id.uuidString, prompt: prompt, createdAt: stamp, settings: settings,
                        imageModel: imageModel, depthModel: depthModel, sourceName: sourceName)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try sourcePNG.write(to: staging.appending(path: Self.sourceFileName))
            try depth.encoded().write(to: staging.appending(path: Self.depthFileName))
            if let normalMap, normalMap.isValid {
                try normalMap.encoded().write(to: staging.appending(path: Self.normalFileName))
            }
            try Self.encoder().encode(meta).write(to: staging.appending(path: Self.metaFileName))
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            try fm.moveItem(at: staging, to: folder)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return asset(meta, in: folder)
    }

    /// Remember the relief settings a generation was last tuned with.
    @discardableResult
    public func updateSettings(_ settings: DepthReliefSettings, for asset: SavedDepthAsset) throws -> SavedDepthAsset {
        let url = asset.directory.appending(path: Self.metaFileName)
        var meta = try Self.decoder().decode(Meta.self, from: Data(contentsOf: url))
        meta.settings = settings
        try Self.encoder().encode(meta).write(to: url, options: .atomic)
        return self.asset(meta, in: asset.directory)
    }

    public func loadDepth(_ asset: SavedDepthAsset) throws -> DepthMap {
        try DepthMap.decode(Data(contentsOf: asset.depthMapURL))
    }

    public func loadNormalMap(_ asset: SavedDepthAsset) -> NormalMap? {
        guard let url = asset.normalMapURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? NormalMap.decode(data)
    }

    /// Every complete generation, newest first. Unreadable or partial
    /// folders are skipped.
    public func entries() -> [SavedDepthAsset] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return [] }
        var out: [SavedDepthAsset] = []
        for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            guard let data = try? Data(contentsOf: folder.appending(path: Self.metaFileName)),
                  let meta = try? Self.decoder().decode(Meta.self, from: data) else { continue }
            let entry = asset(meta, in: folder)
            guard fm.fileExists(atPath: entry.sourceImageURL.path), fm.fileExists(atPath: entry.depthMapURL.path)
            else { continue }
            out.append(entry)
        }
        return out.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    public func remove(_ asset: SavedDepthAsset) throws {
        try FileManager.default.removeItem(at: asset.directory)
    }
}

// MARK: - Relief builder

/// A depth map after range normalisation, background cut-off, depth curve,
/// border feather and smoothing.
public struct NormalizedDepthField: Sendable, Hashable {
    public var width: Int
    public var height: Int
    /// Relief height 0 (base plate) … 1 (nearest point) per pixel, row 0 at
    /// the top; 0 wherever `mask` is 0.
    public var values: [Float]
    /// 1 where the pixel belongs to the subject, 0 where it was cut away.
    public var mask: [UInt8]

    public init(width: Int, height: Int, values: [Float], mask: [UInt8]) {
        self.width = width
        self.height = height
        self.values = values
        self.mask = mask
    }

    /// Pixels kept as foreground.
    public var activeCount: Int { mask.reduce(0) { $0 + Int($1) } }
    /// Fraction of the frame kept as foreground.
    public var coverage: Double { mask.isEmpty ? 0 : Double(activeCount) / Double(mask.count) }
}

public enum DepthReliefError: Error, LocalizedError, Equatable {
    case emptyDepthMap
    case noForeground

    public var errorDescription: String? {
        switch self {
        case .emptyDepthMap: "The depth map is empty."
        case .noForeground: "Nothing is left in front of the background cut-off. Lower Background Cutoff."
        }
    }
}

/// Turns a Depth Pro 2 inverse-depth map into a watertight hologram relief.
///
/// The three entry points are pure, synchronous and thread-safe, and clamp
/// `settings` first. They run on every slider tick, so the per-pixel and
/// per-cell loops are `while` loops over unsafe buffers: in a debug build a
/// `for … in` range or an `Array` subscript there costs ten times as much.
public enum DepthReliefBuilder {
    /// Share of the usable samples below the far / near end of the depth range.
    static let farPercentile = 0.02, nearPercentile = 0.985
    /// Gaussian sigma at `smoothing` 1, as a fraction of the map's long side.
    static let smoothingSpan = 0.012
    /// Below this cut-off nothing is cut away and the border feather applies.
    static let featherCutoffLimit = 0.02
    /// Share of a grid cell's footprint the subject must cover for the cell to be built.
    static let cellCoverage: Float = 0.5
    /// Normalized inner hole radius (`24 mm / 58 mm ≈ 0.4138`) for hole-aware annular masking.
    public static let annularInnerRadius: Double = BD.innerRadiusMm / BD.outerRadiusMm

    /// Height field of `map`: the 2nd … 98.5th percentile of its finite,
    /// non-negative samples stretched to 0 … 1, everything below
    /// `backgroundCutoff` cut away, then the `gamma` curve, the border feather
    /// (only when nothing is cut away) and Gaussian smoothing that leaves the
    /// mask alone. When `annularMask` is enabled, pixels inside `r < 24/58`
    /// and outside `r > 1.0` are masked to zero and both rims feather smoothly.
    /// An invalid map, or one without a usable sample, gives an all-zero field
    /// with an empty mask.
    public static func normalize(_ map: DepthMap, settings: DepthReliefSettings,
                                 annularMask: Bool? = nil) -> NormalizedDepthField {
        var s = settings.clamped
        if let annularMask { s.annularMask = annularMask }
        return analyse(map, settings: s).field
    }

    /// Watertight relief of the subject, ready for a `.model3D` layer: x / y
    /// centred with the long side spanning [-1, 1] (+Y up, row 0 at the top),
    /// flat back at z = 0, nearest point at `baseThickness + reliefDepth`,
    /// triangles wound outward. Throws `DepthReliefError.emptyDepthMap` when
    /// the map is invalid or has no usable sample, and `.noForeground` when the
    /// cut-off leaves nothing large enough to build.
    public static func buildMesh(_ map: DepthMap,
                                 normalMap: NormalMap? = nil,
                                 settings: DepthReliefSettings = DepthReliefSettings(),
                                 annularMask: Bool? = nil) throws -> TriangleMesh {
        var s = settings.clamped
        if let annularMask { s.annularMask = annularMask }
        let analysis = analyse(map, settings: s)
        guard analysis.hasSamples else { throw DepthReliefError.emptyDepthMap }
        guard let bounds = analysis.bounds,
              let mesh = reliefMesh(analysis.field, bounds: bounds, normalMap: normalMap, settings: s) else {
            throw DepthReliefError.noForeground
        }
        return mesh
    }

    /// Colour preview of the height field the mesh is built from:
    /// `map.width × map.height` opaque RGBA, row 0 at the top, indigo (base
    /// plate) → cyan → gold (nearest point) on the subject and a dark
    /// checkerboard where the background is cut away. Nil only for an invalid map.
    public static func renderPreviewCGImage(_ map: DepthMap, settings: DepthReliefSettings,
                                            annularMask: Bool? = nil) -> CGImage? {
        guard map.isValid else { return nil }
        var s = settings.clamped
        if let annularMask { s.annularMask = annularMask }
        let field = analyse(map, settings: s).field
        let w = map.width, h = map.height
        let pixels = [UInt32](unsafeUninitializedCapacity: w * h) { out, count in
            field.values.withUnsafeBufferPointer { values in
                field.mask.withUnsafeBufferPointer { mask in
                    previewRamp.withUnsafeBufferPointer { ramp in
                        let top = Float(ramp.count - 1)
                        var y = 0
                        while y < h {
                            let row = y * w, band = y >> 3
                            var x = 0
                            while x < w {
                                let k = row + x
                                if mask[k] != 0 {
                                    out[k] = ramp[Int(values[k] * top + 0.5)]
                                } else {
                                    out[k] = ((x >> 3) + band) & 1 == 0 ? previewBackdrop.0 : previewBackdrop.1
                                }
                                x &+= 1
                            }
                            y &+= 1
                        }
                    }
                }
            }
            count = w * h
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: Preview colours

    /// One opaque pixel whose bytes are R, G, B, A in memory order.
    private static func rgba(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> UInt32 {
        (UInt32(r) | UInt32(g) << 8 | UInt32(b) << 16 | 0xFF00_0000).littleEndian
    }

    /// Height 0 … 1 → colour: indigo `#312E81`, cyan `#38BDF8` at mid height, warm gold `#FBBF24`.
    private static let previewRamp: [UInt32] = {
        let indigo = SIMD3<Float>(0x31, 0x2E, 0x81), cyan = SIMD3<Float>(0x38, 0xBD, 0xF8)
        let gold = SIMD3<Float>(0xFB, 0xBF, 0x24)
        let steps = 1024
        return (0..<steps).map { k in
            let t = Float(k) / Float(steps - 1) * 2
            let c = (t <= 1 ? indigo + (cyan - indigo) * t : cyan + (gold - cyan) * (t - 1)).rounded(.toNearestOrEven)
            return rgba(UInt8(c.x), UInt8(c.y), UInt8(c.z))
        }
    }()

    /// The two tones of the 8-pixel checkerboard behind cut-away pixels (`#0B0D12`, `#11141B`).
    private static let previewBackdrop = (rgba(0x0B, 0x0D, 0x12), rgba(0x11, 0x14, 0x1B))

    // MARK: Height field

    /// Inclusive pixel bounds of the foreground.
    struct PixelBounds: Hashable {
        var minX: Int, maxX: Int, minY: Int, maxY: Int
        var width: Int { maxX - minX + 1 }
        var height: Int { maxY - minY + 1 }
    }

    /// A normalised field plus what the mesh needs to know about it.
    struct Analysis {
        var field: NormalizedDepthField
        /// Nil when no pixel is foreground.
        var bounds: PixelBounds?
        /// The map is valid and has at least one finite, non-negative sample.
        var hasSamples: Bool
    }

    /// `normalize` for already clamped settings.
    static func analyse(_ map: DepthMap, settings s: DepthReliefSettings) -> Analysis {
        guard map.isValid else {
            // Mirror the stated size when it is a storable frame, but never allocate from a corrupt one.
            let (count, overflow) = max(0, map.width).multipliedReportingOverflow(by: max(0, map.height))
            return blank(map, count: overflow || count > DepthMap.maxSamples ? 0 : count)
        }
        let w = map.width, h = map.height
        let range: (lo: Float, hi: Float)
        if s.annularMask {
            if let annular = map.inverseDepth.withUnsafeBufferPointer({
                robustRangeAnnular($0, width: w, height: h, innerRadius: annularInnerRadius, outerRadius: 1.0)
            }) {
                range = annular
            } else {
                let anyUsable = map.inverseDepth.withUnsafeBufferPointer(robustRange) != nil
                return Analysis(field: NormalizedDepthField(width: w, height: h,
                                                            values: [Float](repeating: 0, count: w * h),
                                                            mask: [UInt8](repeating: 0, count: w * h)),
                                bounds: nil, hasSamples: anyUsable)
            }
        } else {
            guard let full = map.inverseDepth.withUnsafeBufferPointer(robustRange) else { return blank(map, count: w * h) }
            range = full
        }
        var values = [Float](repeating: 0, count: w * h)
        var mask = [UInt8](repeating: 0, count: w * h)
        let fadePixels = (!s.annularMask && s.backgroundCutoff < featherCutoffLimit)
            ? s.edgeFeather * Double(min(w, h)) : 0
        let fade = fadePixels > 0 ? borderFade(w, over: fadePixels) + borderFade(h, over: fadePixels) : []
        let sigma = s.smoothing * smoothingSpan * Double(max(w, h))
        let bounds = map.inverseDepth.withUnsafeBufferPointer { samples in
            values.withUnsafeMutableBufferPointer { values in
                mask.withUnsafeMutableBufferPointer { mask in
                    fade.withUnsafeBufferPointer { fade in
                        let bounds = fillHeights(values, mask, from: samples, width: w, height: h, range: range,
                                                 fade: fade, settings: s)
                        if let bounds, sigma > 0 {
                            smooth(values, mask: UnsafeBufferPointer(mask), width: w, bounds: bounds, sigma: sigma)
                        }
                        return bounds
                    }
                }
            }
        }
        return Analysis(field: NormalizedDepthField(width: w, height: h, values: values, mask: mask), bounds: bounds,
                        hasSamples: true)
    }

    private static func blank(_ map: DepthMap, count: Int) -> Analysis {
        Analysis(field: NormalizedDepthField(width: map.width, height: map.height,
                                             values: [Float](repeating: 0, count: count),
                                             mask: [UInt8](repeating: 0, count: count)),
                 bounds: nil, hasSamples: false)
    }

    /// 2nd and 98.5th percentile (nearest rank) of the finite, non-negative
    /// samples; nil when there is none. Exact radix selection in two passes
    /// and no sort: non-negative floats order like their bit patterns, so a
    /// histogram of the high 16 bits finds the bucket holding each rank and a
    /// histogram of the low 16 bits inside that bucket finds the sample.
    /// Outliers cannot stretch the bins the way they would a value histogram.
    static func robustRange(_ samples: UnsafeBufferPointer<Float>) -> (lo: Float, hi: Float)? {
        var coarse = [Int](repeating: 0, count: 1 << 15)
        var usable = 0
        coarse.withUnsafeMutableBufferPointer { bins in
            var k = 0
            while k < samples.count {
                let v = samples[k]
                if v >= 0 && v < .infinity {
                    // Masking the sign bit files -0 under 0.
                    bins[Int(v.bitPattern & 0x7FFF_FFFF) >> 16] &+= 1
                    usable &+= 1
                }
                k &+= 1
            }
        }
        guard usable > 0 else { return nil }
        let farRank = Int((Double(usable - 1) * farPercentile).rounded())
        let nearRank = Int((Double(usable - 1) * nearPercentile).rounded())
        let far = bin(holding: farRank, in: coarse), near = bin(holding: nearRank, in: coarse)
        var farFine = [Int](repeating: 0, count: 1 << 16), nearFine = [Int](repeating: 0, count: 1 << 16)
        farFine.withUnsafeMutableBufferPointer { farBins in
            nearFine.withUnsafeMutableBufferPointer { nearBins in
                var k = 0
                while k < samples.count {
                    let v = samples[k]
                    if v >= 0 && v < .infinity {
                        let bits = Int(v.bitPattern & 0x7FFF_FFFF)
                        if bits >> 16 == far.index { farBins[bits & 0xFFFF] &+= 1 }
                        if bits >> 16 == near.index { nearBins[bits & 0xFFFF] &+= 1 }
                    }
                    k &+= 1
                }
            }
        }
        let lo = far.index << 16 | bin(holding: farRank - far.before, in: farFine).index
        let hi = near.index << 16 | bin(holding: nearRank - near.before, in: nearFine).index
        return (Float(bitPattern: UInt32(lo)), Float(bitPattern: UInt32(hi)))
    }

    /// 2nd and 98.5th percentile restricted to finite, non-negative samples inside
    /// the normalized annulus `r ∈ [innerRadius, outerRadius]` so the black center
    /// hole and outer corners do not crush the relief range.
    private static func robustRangeAnnular(_ samples: UnsafeBufferPointer<Float>, width w: Int, height h: Int,
                                           innerRadius: Double, outerRadius: Double) -> (lo: Float, hi: Float)? {
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let invR = 1.0 / max(1e-6, Double(min(w, h)) * 0.5)
        let innerSq = innerRadius * innerRadius
        let outerSq = outerRadius * outerRadius
        var coarse = [Int](repeating: 0, count: 1 << 15)
        var usable = 0
        coarse.withUnsafeMutableBufferPointer { bins in
            var y = 0
            while y < h {
                let dy = (Double(y) + 0.5 - cy) * invR
                let dySq = dy * dy
                let row = y * w
                var x = 0
                while x < w {
                    let dx = (Double(x) + 0.5 - cx) * invR
                    let rSq = dx * dx + dySq
                    if rSq >= innerSq && rSq <= outerSq {
                        let v = samples[row + x]
                        if v >= 0 && v < .infinity {
                            bins[Int(v.bitPattern & 0x7FFF_FFFF) >> 16] &+= 1
                            usable &+= 1
                        }
                    }
                    x &+= 1
                }
                y &+= 1
            }
        }
        guard usable > 0 else { return nil }
        let farRank = Int((Double(usable - 1) * farPercentile).rounded())
        let nearRank = Int((Double(usable - 1) * nearPercentile).rounded())
        let far = bin(holding: farRank, in: coarse), near = bin(holding: nearRank, in: coarse)
        var farFine = [Int](repeating: 0, count: 1 << 16), nearFine = [Int](repeating: 0, count: 1 << 16)
        farFine.withUnsafeMutableBufferPointer { farBins in
            nearFine.withUnsafeMutableBufferPointer { nearBins in
                var y = 0
                while y < h {
                    let dy = (Double(y) + 0.5 - cy) * invR
                    let dySq = dy * dy
                    let row = y * w
                    var x = 0
                    while x < w {
                        let dx = (Double(x) + 0.5 - cx) * invR
                        let rSq = dx * dx + dySq
                        if rSq >= innerSq && rSq <= outerSq {
                            let v = samples[row + x]
                            if v >= 0 && v < .infinity {
                                let bits = Int(v.bitPattern & 0x7FFF_FFFF)
                                if bits >> 16 == far.index { farBins[bits & 0xFFFF] &+= 1 }
                                if bits >> 16 == near.index { nearBins[bits & 0xFFFF] &+= 1 }
                            }
                        }
                        x &+= 1
                    }
                    y &+= 1
                }
            }
        }
        let lo = far.index << 16 | bin(holding: farRank - far.before, in: farFine).index
        let hi = near.index << 16 | bin(holding: nearRank - near.before, in: nearFine).index
        return (Float(bitPattern: UInt32(lo)), Float(bitPattern: UInt32(hi)))
    }

    /// Histogram bin holding the sample of 0-based `rank`, and how many samples lie in the bins before it.
    private static func bin(holding rank: Int, in histogram: [Int]) -> (index: Int, before: Int) {
        histogram.withUnsafeBufferPointer { bins in
            var index = 0, before = 0
            while index < bins.count - 1 && before + bins[index] <= rank {
                before += bins[index]
                index &+= 1
            }
            return (index, before)
        }
    }

    /// Smoothstep fade 0 → 1 over `pixels` pixels from either end of a `count`-pixel axis,
    /// measured from the frame edge to each pixel's centre.
    private static func borderFade(_ count: Int, over pixels: Double) -> [Float] {
        (0..<count).map { k in
            let t = Float(min(1, (Double(min(k, count - 1 - k)) + 0.5) / pixels))
            return t * t * (3 - 2 * t)
        }
    }

    /// Normalise the samples, cut the background away, and apply the depth
    /// curve and the border fade (`fade` holds one factor per column, then one
    /// per row; empty when off). Returns the foreground bounds.
    private static func fillHeights(_ values: UnsafeMutableBufferPointer<Float>,
                                    _ mask: UnsafeMutableBufferPointer<UInt8>,
                                    from samples: UnsafeBufferPointer<Float>, width w: Int, height h: Int,
                                    range: (lo: Float, hi: Float), fade: UnsafeBufferPointer<Float>,
                                    settings s: DepthReliefSettings) -> PixelBounds? {
        let lo = range.lo, span = range.hi - range.lo
        // A flat map has no depth to stretch: every usable pixel is the subject at full height.
        let flat = !(span > max(range.hi * 1e-5, .leastNormalMagnitude))
        let cutoff = Float(s.backgroundCutoff), kept = 1 - cutoff, gamma = Float(s.gamma)
        let fades = fade.count > 0
        let annular = s.annularMask
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let invR = 1.0 / max(1e-6, Double(min(w, h)) * 0.5)
        let innerR = annularInnerRadius
        let outerR = 1.0
        let innerSq = innerR * innerR
        let outerSq = outerR * outerR
        let radialFeather = annular ? s.edgeFeather * 0.5 : 0.0
        var bounds = PixelBounds(minX: w, maxX: -1, minY: h, maxY: -1)
        var y = 0
        while y < h {
            let row = y * w
            let rowFade: Float = fades ? fade[w + y] : 1
            let dy = (Double(y) + 0.5 - cy) * invR
            let dySq = dy * dy
            var first = -1, last = -1
            var x = 0
            while x < w {
                var rVal = 0.0
                if annular {
                    let dx = (Double(x) + 0.5 - cx) * invR
                    let rSq = dx * dx + dySq
                    if rSq < innerSq || rSq > outerSq {
                        x &+= 1
                        continue
                    }
                    if radialFeather > 0 { rVal = rSq.squareRoot() }
                }
                let v = samples[row + x]
                if v >= 0 && v < .infinity {
                    var n: Float = 1
                    if !flat {
                        n = (v - lo) / span
                        if n < 0 { n = 0 } else if n > 1 { n = 1 }
                    }
                    if n >= cutoff {
                        var height = (n - cutoff) / kept
                        if gamma != 1 { height = pow(height, gamma) }
                        if fades { height *= fade[x] < rowFade ? fade[x] : rowFade }
                        if radialFeather > 0 {
                            let tIn = min(1.0, max(0.0, (rVal - innerR) / radialFeather))
                            let tOut = min(1.0, max(0.0, (outerR - rVal) / radialFeather))
                            let t = Float(min(tIn, tOut))
                            height *= t * t * (3 - 2 * t)
                        }
                        values[row + x] = height
                        mask[row + x] = 1
                        if first < 0 { first = x }
                        last = x
                    }
                }
                x &+= 1
            }
            if first >= 0 {
                bounds.minX = min(bounds.minX, first)
                bounds.maxX = max(bounds.maxX, last)
                bounds.minY = min(bounds.minY, y)
                bounds.maxY = y
            }
            y &+= 1
        }
        return bounds.maxX >= 0 ? bounds : nil
    }

    /// Mask-normalised separable Gaussian over the foreground bounds: blurs
    /// height × mask and the mask with the same kernel and divides, so heights
    /// never bleed in from cut-away pixels and the silhouette stays where it is.
    private static func smooth(_ values: UnsafeMutableBufferPointer<Float>, mask: UnsafeBufferPointer<UInt8>,
                               width: Int, bounds: PixelBounds, sigma: Double) {
        let radius = max(1, Int((sigma * 3).rounded(.up)))
        let kernel = (0...radius).map { Float(exp(-Double($0 * $0) / (2 * sigma * sigma))) }
        let bw = bounds.width, bh = bounds.height, stride = bw * 2
        // Interleaved (height, mask) pairs. `radius` zero pixels / rows of padding
        // on every side stand in for bounds checks in the tap loops.
        let padded = zeroed((bw + 2 * radius) * 2), rows = zeroed((bh + 2 * radius) * stride), sum = zeroed(stride)
        defer {
            padded.deallocate()
            rows.deallocate()
            sum.deallocate()
        }
        guard let paddedStart = padded.baseAddress, let rowsStart = rows.baseAddress, let sumStart = sum.baseAddress
        else { return }
        var y = 0
        while y < bh {
            let source = (bounds.minY + y) * width + bounds.minX
            var x = 0
            while x < bw {
                padded[(radius + x) * 2] = values[source + x]
                padded[(radius + x) * 2 + 1] = mask[source + x] != 0 ? 1 : 0
                x &+= 1
            }
            let centre = paddedStart + radius * 2, out = rowsStart + (radius + y) * stride
            out.update(from: centre, count: stride)
            var k = 1
            while k <= radius {
                addPairs(centre - k * 2, centre + k * 2, weight: kernel[k], to: out, count: stride)
                k &+= 1
            }
            y &+= 1
        }
        y = 0
        while y < bh {
            let centre = rowsStart + (radius + y) * stride
            sumStart.update(from: centre, count: stride)
            var k = 1
            while k <= radius {
                addPairs(centre - k * stride, centre + k * stride, weight: kernel[k], to: sumStart, count: stride)
                k &+= 1
            }
            let target = (bounds.minY + y) * width + bounds.minX
            var x = 0
            while x < bw {
                if mask[target + x] != 0 {
                    // The pixel's own weight keeps the divisor at 1 or more.
                    let height = sum[x * 2] / sum[x * 2 + 1]
                    values[target + x] = height > 1 ? 1 : height
                }
                x &+= 1
            }
            y &+= 1
        }
    }

    private static func zeroed(_ count: Int) -> UnsafeMutableBufferPointer<Float> {
        let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: count)
        buffer.initialize(repeating: 0)
        return buffer
    }

    /// `destination[i] += weight × (a[i] + b[i])` — one symmetric pair of kernel taps.
    private static func addPairs(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, weight: Float,
                                 to destination: UnsafeMutablePointer<Float>, count: Int) {
        var i = 0
        while i < count {
            destination[i] += weight * (a[i] + b[i])
            i &+= 1
        }
    }

    /// `destination[i] += weight × source[i]`.
    private static func add(_ source: UnsafePointer<Float>, weight: Float, to destination: UnsafeMutablePointer<Float>,
                            count: Int) {
        var i = 0
        while i < count {
            destination[i] += weight * source[i]
            i &+= 1
        }
    }

    // MARK: Relief grid

    /// The pixels one grid cell or corner averages over along one axis of the
    /// foreground bounds: `first … last` (relative to the bounds), with the two
    /// end pixels weighted by the fraction of them the footprint covers.
    private struct Footprint {
        var first: Int, last: Int
        var firstWeight: Float, lastWeight: Float
    }

    /// Footprints of `cells` equal cells over `pixels` pixels, or with
    /// `aroundCorners` those of the `cells + 1` cell corners: one cell long and
    /// centred on the corner, but never shorter than a pixel, so a grid finer
    /// than the map interpolates between pixel centres instead of repeating
    /// the nearest pixel.
    private static func footprints(cells: Int, pixels: Int, aroundCorners: Bool) -> [Footprint] {
        let size = Double(pixels) / Double(cells), limit = Double(pixels)
        let reach = aroundCorners ? max(size, 1) / 2 : 0
        return (0..<(aroundCorners ? cells + 1 : cells)).map { k in
            let start = aroundCorners ? Double(k) * size - reach : Double(k) * size
            let end = aroundCorners ? Double(k) * size + reach : Double(k + 1) * size
            let a = min(max(start, 0), limit), b = min(max(end, a), limit)
            let first = min(pixels - 1, Int(a))
            let last = max(first, min(pixels - 1, Int(b.rounded(.up)) - 1))
            return Footprint(first: first, last: last, firstWeight: Float(min(b, Double(first + 1)) - a),
                             lastWeight: last > first ? Float(b - Double(last)) : 0)
        }
    }

    /// Σ weight × height and Σ weight × mask over every row × column
    /// footprint, as interleaved pairs in row-major order. Heights are already
    /// 0 outside the mask, so the first sum is mask-weighted too.
    private static func footprintSums(_ field: NormalizedDepthField, bounds: PixelBounds, columns: [Footprint],
                                      rows: [Footprint]) -> [Float] {
        let stride = columns.count * 2
        var sums = [Float](repeating: 0, count: rows.count * stride)
        let partial = zeroed(bounds.height * stride)
        defer { partial.deallocate() }
        field.values.withUnsafeBufferPointer { values in
            field.mask.withUnsafeBufferPointer { mask in
                columns.withUnsafeBufferPointer { columns in
                    // Horizontal: one partial sum per pixel row and column footprint.
                    var y = 0
                    while y < bounds.height {
                        let source = (bounds.minY + y) * field.width + bounds.minX
                        var i = 0
                        while i < columns.count {
                            let column = columns[i]
                            var p = source + column.first
                            let end = source + column.last
                            var height = column.firstWeight * values[p]
                            var weight: Float = mask[p] != 0 ? column.firstWeight : 0
                            p &+= 1
                            while p < end {
                                height += values[p]
                                if mask[p] != 0 { weight += 1 }
                                p &+= 1
                            }
                            if p == end {
                                height += column.lastWeight * values[p]
                                if mask[p] != 0 { weight += column.lastWeight }
                            }
                            partial[y * stride + i * 2] = height
                            partial[y * stride + i * 2 + 1] = weight
                            i &+= 1
                        }
                        y &+= 1
                    }
                }
            }
        }
        sums.withUnsafeMutableBufferPointer { sums in
            guard let out = sums.baseAddress, let source = partial.baseAddress else { return }
            // Vertical: fold the pixel rows of each row footprint.
            for (j, row) in rows.enumerated() {
                var y = row.first
                while y <= row.last {
                    let weight = y == row.first ? row.firstWeight : y == row.last ? row.lastWeight : 1
                    add(source + y * stride, weight: weight, to: out + j * stride, count: stride)
                    y &+= 1
                }
            }
        }
        return sums
    }

    /// Lay `resolution` cells along the longer side of the foreground bounds
    /// (the other side by aspect ratio, at least 2), sample the field onto
    /// them and build the relief. Nil when the subject covers no cell.
    /// When `annularMask` is enabled, the centered inscribed square frame is
    /// preserved so the inner hole stays aligned to the disc center.
    private static func reliefMesh(_ field: NormalizedDepthField, bounds: PixelBounds,
                                   normalMap: NormalMap? = nil,
                                   settings s: DepthReliefSettings) -> TriangleMesh? {
        let activeBounds: PixelBounds
        let gw: Int, gh: Int
        if s.annularMask {
            let side = min(field.width, field.height)
            let ox = (field.width - side) / 2
            let oy = (field.height - side) / 2
            activeBounds = PixelBounds(minX: ox, maxX: ox + side - 1, minY: oy, maxY: oy + side - 1)
            gw = s.resolution
            gh = s.resolution
        } else {
            activeBounds = bounds
            let bw = bounds.width, bh = bounds.height
            gw = bw >= bh ? s.resolution : max(2, Int((Double(s.resolution) * Double(bw) / Double(bh)).rounded()))
            gh = bw >= bh ? max(2, Int((Double(s.resolution) * Double(bh) / Double(bw)).rounded())) : s.resolution
        }
        let bw = activeBounds.width, bh = activeBounds.height
        let cellSums = footprintSums(field, bounds: activeBounds,
                                     columns: footprints(cells: gw, pixels: bw, aroundCorners: false),
                                     rows: footprints(cells: gh, pixels: bh, aroundCorners: false))
        let cornerSums = footprintSums(field, bounds: activeBounds,
                                       columns: footprints(cells: gw, pixels: bw, aroundCorners: true),
                                       rows: footprints(cells: gh, pixels: bh, aroundCorners: true))
        let cellArea = Float(Double(bw) / Double(gw) * Double(bh) / Double(gh))
        return cellSums.withUnsafeBufferPointer { cellSums in
            cornerSums.withUnsafeBufferPointer { cornerSums in
                assemble(gw: gw, gh: gh, cellSums: cellSums, cornerSums: cornerSums, cellArea: cellArea,
                         baseThickness: Float(s.baseThickness), reliefDepth: Float(s.reliefDepth),
                         annularMask: s.annularMask, normalMap: normalMap,
                         imageWidth: field.width, imageHeight: field.height, activeBounds: activeBounds)
            }
        }
    }

    /// Top surface over every covered cell, flat back at z = 0 and a wall on
    /// every edge towards an uncovered cell or the grid border — the axes,
    /// winding and wall construction of `DesignReliefImporter.reliefMesh`.
    /// `cellSums` and `cornerSums` hold (Σ weight × height, Σ weight × mask)
    /// per cell (`gh × gw`) and per cell corner (`(gh + 1) × (gw + 1)`).
    ///
    /// Unlike that mesh this one is watertight. Where only two diagonal cells
    /// meet at a corner (a pinch), one shared vertex would hang four walls on
    /// the same vertical edge, so each of the two cells gets its own copy of
    /// the corner. Every other corner is shared by all the cells around it.
    private static func assemble(gw: Int, gh: Int, cellSums: UnsafeBufferPointer<Float>,
                                 cornerSums: UnsafeBufferPointer<Float>, cellArea: Float, baseThickness: Float,
                                 reliefDepth: Float, annularMask: Bool = false,
                                 normalMap: NormalMap? = nil,
                                 imageWidth: Int = 1, imageHeight: Int = 1,
                                 activeBounds: PixelBounds? = nil) -> TriangleMesh? {
        // Covered cells, row-major with a one-cell uncovered border on every side so the
        // neighbour lookups below need no bounds checks: cell (i, j) is at (j + 1) × pitch + i + 1.
        let pitch = gw + 2, corners = gw + 1
        let covered = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: pitch * (gh + 2))
        // Index of each corner's top vertex (its bottom vertex follows it), as used by the cells
        // above the corner and by the cells below it. The two differ only at a pinch.
        let above = UnsafeMutableBufferPointer<Int32>.allocate(capacity: corners * (gh + 1))
        let below = UnsafeMutableBufferPointer<Int32>.allocate(capacity: corners * (gh + 1))
        covered.initialize(repeating: 0)
        above.initialize(repeating: -1)
        below.initialize(repeating: -1)
        defer {
            covered.deallocate()
            above.deallocate()
            below.deallocate()
        }

        // A cell is built when the subject covers at least half of its footprint (an exact half
        // counts, whatever the rounding), so thin features do not flicker with the resolution.
        let needed = cellArea * cellCoverage * 0.9999
        let innerSq = annularInnerRadius * annularInnerRadius
        @inline(__always)
        func cornerInAnnulus(_ ci: Int, _ cj: Int) -> Bool {
            let x = Double(ci) / Double(gw) * 2.0 - 1.0
            let y = 1.0 - Double(cj) / Double(gh) * 2.0
            let rSq = x * x + y * y
            return rSq >= innerSq && rSq <= 1.0
        }
        var minI = gw, maxI = -1, minJ = gh, maxJ = -1
        var j = 0
        while j < gh {
            var i = 0
            while i < gw {
                if cellSums[(j * gw + i) * 2 + 1] >= needed {
                    if annularMask {
                        guard cornerInAnnulus(i, j), cornerInAnnulus(i + 1, j),
                              cornerInAnnulus(i, j + 1), cornerInAnnulus(i + 1, j + 1) else {
                            i &+= 1
                            continue
                        }
                    }
                    covered[(j + 1) * pitch + i + 1] = 1
                    if i < minI { minI = i }
                    if i > maxI { maxI = i }
                    if j < minJ { minJ = j }
                    maxJ = j
                }
                i &+= 1
            }
            j &+= 1
        }
        guard maxI >= 0 else { return nil }

        var vertexCount = 0, cellCount = 0, wallCount = 0
        j = minJ
        while j <= maxJ + 1 {
            var i = minI
            while i <= maxI + 1 {
                let c = j * pitch + i
                let upLeft = covered[c], upRight = covered[c + 1]
                let downLeft = covered[c + pitch], downRight = covered[c + pitch + 1]
                let used = upLeft + upRight + downLeft + downRight
                if used != 0 {
                    above[j * corners + i] = Int32(vertexCount)
                    if used == 2 && upLeft == downRight { vertexCount += 2 }
                    below[j * corners + i] = Int32(vertexCount)
                    vertexCount += 2
                }
                if downRight != 0 {
                    cellCount += 1
                    wallCount += 4 - Int(downLeft + covered[c + pitch + 2] + upRight + covered[c + 2 * pitch + 1])
                }
                i &+= 1
            }
            j &+= 1
        }

        // The mesh is framed on the covered cells (or the full inscribed square when annularMask is on).
        let tw = maxI - minI + 1, th = maxJ - minJ + 1
        let sx = Float(tw) / Float(max(tw, th)), sy = Float(th) / Float(max(tw, th))
        let positions = [SIMD3<Float>](unsafeUninitializedCapacity: vertexCount) { out, count in
            var j = minJ
            while j <= maxJ + 1 {
                let y = annularMask ? (1 - Float(j) / Float(gh) * 2) : (1 - Float(j - minJ) / Float(th) * 2) * sy
                var i = minI
                while i <= maxI + 1 {
                    let k = j * corners + i
                    if above[k] >= 0 {
                        // Mask-weighted mean over the corner's footprint, so the cut-away pixels
                        // beside a silhouette corner do not drag it down.
                        var height = cornerSums[k * 2], weight = cornerSums[k * 2 + 1]
                        if weight < 1e-4 {
                            // No subject pixel in the footprint: average the covered cells that use the corner.
                            height = 0
                            weight = 0
                            var n = 0
                            while n < 4 {
                                let ci = i - 1 + n % 2, cj = j - 1 + n / 2
                                if covered[(cj + 1) * pitch + ci + 1] != 0 {
                                    height += cellSums[(cj * gw + ci) * 2]
                                    weight += cellSums[(cj * gw + ci) * 2 + 1]
                                }
                                n += 1
                            }
                        }
                        let relief: Float = weight > 0 ? (height < weight ? height / weight : 1) : 0
                        let x = annularMask ? (Float(i) / Float(gw) * 2 - 1) : (Float(i - minI) / Float(tw) * 2 - 1) * sx
                        let top = SIMD3(x, y, baseThickness + reliefDepth * relief), bottom = SIMD3(x, y, 0)
                        var v = Int(above[k])
                        while v <= Int(below[k]) {
                            out[v] = top
                            out[v + 1] = bottom
                            v += 2
                        }
                    }
                    i &+= 1
                }
                j &+= 1
            }
            count = vertexCount
        }
        let indices = [UInt32](unsafeUninitializedCapacity: (cellCount * 4 + wallCount * 2) * 3) { out, count in
            var n = 0
            // Outward wall under the top edge p → q of a cell walked counter-clockwise.
            func wall(_ p: UInt32, _ q: UInt32) {
                out[n] = p + 1; out[n + 1] = q + 1; out[n + 2] = q
                out[n + 3] = p + 1; out[n + 4] = q; out[n + 5] = p
                n += 6
            }
            var j = minJ
            while j <= maxJ {
                var i = minI
                while i <= maxI {
                    let c = (j + 1) * pitch + i + 1
                    if covered[c] != 0 {
                        // Top vertices counter-clockwise seen from +Z: bottom-left, bottom-right, top-right,
                        // top-left. The cell lies above its two lower corners and below its two upper ones.
                        let t0 = UInt32(above[(j + 1) * corners + i]), t1 = UInt32(above[(j + 1) * corners + i + 1])
                        let t2 = UInt32(below[j * corners + i + 1]), t3 = UInt32(below[j * corners + i])
                        out[n] = t0; out[n + 1] = t1; out[n + 2] = t2
                        out[n + 3] = t0; out[n + 4] = t2; out[n + 5] = t3
                        out[n + 6] = t0 + 1; out[n + 7] = t2 + 1; out[n + 8] = t1 + 1
                        out[n + 9] = t0 + 1; out[n + 10] = t3 + 1; out[n + 11] = t2 + 1
                        n += 12
                        if covered[c + pitch] == 0 { wall(t0, t1) }
                        if covered[c + 1] == 0 { wall(t1, t2) }
                        if covered[c - pitch] == 0 { wall(t2, t3) }
                        if covered[c - 1] == 0 { wall(t3, t0) }
                    }
                    i &+= 1
                }
                j &+= 1
            }
            count = n
        }
        let mesh = TriangleMesh(positions: positions, indices: indices)
        guard let normalMap, normalMap.isValid, let ab = activeBounds, imageWidth > 1, imageHeight > 1 else {
            return mesh
        }
        // Bake Nano Banana 3's crisp camera-space 3D surface normals onto every top-surface vertex
        // (even indices: top, odd indices: flat back plate `(0, 0, -1)`), replacing noisy height-gradient normals!
        var baked = mesh.normals
        let invW = 1.0 / Float(imageWidth - 1)
        let invH = 1.0 / Float(imageHeight - 1)
        let bwF = Float(ab.width)
        let bhF = Float(ab.height)
        j = minJ
        while j <= maxJ + 1 {
            let py = Float(ab.minY) + Float(j) / Float(gh) * bhF
            let vCoord = py * invH
            var i = minI
            while i <= maxI + 1 {
                let k = j * corners + i
                if above[k] >= 0 {
                    let px = Float(ab.minX) + Float(i) / Float(gw) * bwF
                    let uCoord = px * invW
                    if let sampled = normalMap.sample(u: uCoord, v: vCoord) {
                        var vIdx = Int(above[k])
                        while vIdx <= Int(below[k]) {
                            baked[vIdx] = sampled
                            baked[vIdx + 1] = SIMD3(0, 0, -1)
                            vIdx += 2
                        }
                    }
                }
                i &+= 1
            }
            j &+= 1
        }
        return TriangleMesh(positions: positions, normals: baked, indices: indices)
    }
}
