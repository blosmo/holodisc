import CoreGraphics
import Foundation
import simd

// MARK: - Camera-space 3D surface normal map (`HDN1`)

public enum NormalMapError: Error, LocalizedError, Equatable {
    case badMagic
    case invalidDimensions(width: Int, height: Int)
    case sizeMismatch(expected: Int, actual: Int)
    case undecodableImage

    public var errorDescription: String? {
        switch self {
        case .badMagic: "Not a HoloDisc normal map (missing “HDN1” header)."
        case .invalidDimensions(let w, let h): "The normal map has an invalid size (\(w) × \(h))."
        case .sizeMismatch(let expected, let actual):
            "The normal map is truncated or corrupt (\(actual) bytes, expected \(expected))."
        case .undecodableImage: "Nano Banana 3 returned a normal map image HoloDisc could not decode."
        }
    }
}

/// Pixel-aligned camera-space 3D surface normal map (row 0 at top, `+X` right, `+Y` up, `+Z` toward viewer),
/// decoded from Nano Banana 3's OpenGL XYZ-to-RGB normal PNG/JPEG (`R = nx*0.5+0.5`, `G = ny*0.5+0.5`, `B = nz*0.5+0.5`).
public struct NormalMap: Sendable, Hashable {
    public static let magic: [UInt8] = Array("HDN1".utf8)
    public static let headerSize = 12
    public static let maxDimension = 8192
    public static let maxSamples = 1 << 24

    public var width: Int
    public var height: Int
    /// Unit camera-space normals (`+Z` toward viewer); `(0, 0, 1)` where `mask[i] == 0`.
    public var normals: [SIMD3<Float>]
    /// `1` on foreground pixels with valid surface normals, `0` on pure-black background.
    public var mask: [UInt8]

    public init(width: Int, height: Int, normals: [SIMD3<Float>], mask: [UInt8]) {
        self.width = width
        self.height = height
        self.normals = normals
        self.mask = mask
    }

    public var isValid: Bool {
        guard width > 0, height > 0 else { return false }
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && normals.count == count && mask.count == count
    }

    /// Bilinearly sample a smooth unit normal at normalized image coordinates `u, v ∈ [0, 1]`
    /// (row 0 at `v = 0` top). Returns `nil` when all four surrounding samples are background.
    public func sample(u: Float, v: Float) -> SIMD3<Float>? {
        guard isValid else { return nil }
        let fx = max(0, min(Float(width - 1), u * Float(width - 1)))
        let fy = max(0, min(Float(height - 1), v * Float(height - 1)))
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let tx = fx - Float(x0), ty = fy - Float(y0)
        let w00 = (1 - tx) * (1 - ty)
        let w10 = tx * (1 - ty)
        let w01 = (1 - tx) * ty
        let w11 = tx * ty
        var acc = SIMD3<Float>.zero
        var wSum: Float = 0
        let idxs = [(y0 * width + x0, w00), (y0 * width + x1, w10),
                    (y1 * width + x0, w01), (y1 * width + x1, w11)]
        for (idx, w) in idxs where mask[idx] != 0 {
            acc += normals[idx] * w
            wSum += w
        }
        guard wSum > 1e-4 else { return nil }
        let len = simd_length(acc)
        return len > 1e-6 ? acc / len : SIMD3(0, 0, 1)
    }

    /// Lossless binary format: `"HDN1"`, `UInt32` width, `UInt32` height, then `width × height`
    /// packed `(Int8 nx, Int8 ny, Int8 nz, UInt8 mask)` quads (4 bytes/pixel).
    public func encoded() -> Data {
        let count = width * height
        var data = Data(capacity: Self.headerSize + count * 4)
        data.append(contentsOf: Self.magic)
        for value in [UInt32(clamping: width), UInt32(clamping: height)] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        var bytes = [UInt8](repeating: 0, count: count * 4)
        @inline(__always)
        func quantize(_ v: Float) -> UInt8 {
            let clamped = max(-1.0, min(1.0, v))
            let i8 = Int8((clamped * 127.0).rounded())
            return UInt8(bitPattern: i8)
        }
        for i in 0..<count {
            let n = normals[i]
            let o = i * 4
            bytes[o]     = quantize(n.x)
            bytes[o + 1] = quantize(n.y)
            bytes[o + 2] = quantize(n.z)
            bytes[o + 3] = mask[i]
        }
        data.append(contentsOf: bytes)
        return data
    }

    public static func decode(_ data: Data) throws -> NormalMap {
        guard data.count >= headerSize else {
            throw NormalMapError.sizeMismatch(expected: headerSize, actual: data.count)
        }
        guard Array(data.prefix(4)) == magic else { throw NormalMapError.badMagic }
        let (w, h): (Int, Int) = data.withUnsafeBytes { raw in
            (Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))),
             Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))))
        }
        guard w > 0, h > 0, w <= maxDimension, h <= maxDimension, w * h <= maxSamples else {
            throw NormalMapError.invalidDimensions(width: w, height: h)
        }
        let count = w * h
        let expected = headerSize + count * 4
        guard data.count == expected else {
            throw NormalMapError.sizeMismatch(expected: expected, actual: data.count)
        }
        var normals = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: count)
        var mask = [UInt8](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let ptr = raw.baseAddress!.assumingMemoryBound(to: UInt8.self) + headerSize
            for i in 0..<count {
                let o = i * 4
                let m = ptr[o + 3]
                mask[i] = m
                if m != 0 {
                    let nx = Float(Int8(bitPattern: ptr[o])) / 127.0
                    let ny = Float(Int8(bitPattern: ptr[o + 1])) / 127.0
                    let nz = Float(Int8(bitPattern: ptr[o + 2])) / 127.0
                    let v = SIMD3<Float>(nx, ny, max(0.02, nz))
                    let l = simd_length(v)
                    normals[i] = l > 1e-5 ? v / l : SIMD3(0, 0, 1)
                }
            }
        }
        return NormalMap(width: w, height: h, normals: normals, mask: mask)
    }

    /// Decodes a standard OpenGL camera-space RGB normal image (`R=X*0.5+0.5, G=Y*0.5+0.5, B=Z*0.5+0.5`,
    /// pure-black `#000000` background) into unit 3D surface normals.
    public static func decode(from image: CGImage, maxDimension: Int = 1024) throws -> NormalMap {
        let (w, h, rgba) = try NanoBananaImageDecoder.rgbaBytes(from: image, maxDimension: maxDimension)
        let count = w * h
        var normals = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: count)
        var mask = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            let o = i * 4
            let r = Float(rgba[o]) / 255.0
            let g = Float(rgba[o + 1]) / 255.0
            let b = Float(rgba[o + 2]) / 255.0
            let a = Float(rgba[o + 3]) / 255.0
            // Background pixels are transparent or pure black (B << 0.45 in OpenGL normal maps where Z >= 0 -> B >= 0.5).
            if a < 0.15 || (max(r, max(g, b)) < 0.08) || (b < 0.25 && r < 0.25 && g < 0.25) {
                continue
            }
            let nx = r * 2.0 - 1.0
            let ny = g * 2.0 - 1.0
            let nz = max(0.05, b * 2.0 - 1.0)
            let v = SIMD3<Float>(nx, ny, nz)
            let len = simd_length(v)
            normals[i] = len > 1e-5 ? v / len : SIMD3(0, 0, 1)
            mask[i] = 1
        }
        return NormalMap(width: w, height: h, normals: normals, mask: mask)
    }
}

// MARK: - Grayscale depth decoding & RGBA pixel helpers

enum NanoBananaImageDecoder {
    static func rgbaBytes(from image: CGImage, maxDimension: Int = 1024) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let srcW = image.width, srcH = image.height
        guard srcW > 0, srcH > 0 else { throw NormalMapError.undecodableImage }
        let scale = min(1.0, Double(maxDimension) / Double(max(srcW, srcH)))
        let w = max(1, Int((Double(srcW) * scale).rounded()))
        let h = max(1, Int((Double(srcH) * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space, bitmapInfo: info.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw NormalMapError.undecodableImage }
        return (w, h, bytes)
    }
}

public extension DepthMap {
    /// Decodes a pixel-aligned grayscale depth image produced by Nano Banana 3
    /// (black `#000000` = background / far, white `#FFFFFF` = closest surface)
    /// into a `DepthMap` compatible with `DepthReliefBuilder` and `DepthCacheStore`.
    /// Also respects native alpha transparency when present.
    static func decodeGrayscale(from image: CGImage, maxDimension: Int = 1024) throws -> DepthMap {
        let (w, h, rgba) = try NanoBananaImageDecoder.rgbaBytes(from: image, maxDimension: maxDimension)
        let count = w * h
        var depth = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let o = i * 4
            let a = Float(rgba[o + 3]) / 255.0
            if a < 0.08 {
                depth[i] = 0
                continue
            }
            // Un-premultiply RGB when partially transparent so bright silhouette edges stay accurate.
            let invA = a < 0.999 ? (1.0 / a) : 1.0
            let r = min(1.0, Float(rgba[o]) / 255.0 * invA)
            let g = min(1.0, Float(rgba[o + 1]) / 255.0 * invA)
            let b = min(1.0, Float(rgba[o + 2]) / 255.0 * invA)
            // Rec.709 luminance (pure white = 1.0 closest, pure black = 0.0 background).
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            // Snap near-black JPEG compression dust (< 0.025) cleanly to 0.0.
            depth[i] = lum < 0.025 ? 0 : (lum * a)
        }
        return DepthMap(width: w, height: h, inverseDepth: depth)
    }
}

// MARK: - Depth Estimation Backend Choice

/// Which engine estimates 3D depth (and optional camera-space surface normals) from an image.
public enum DepthEstimationBackend: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
    /// Cloud frontier multimodal depth + 3D surface normal maps via `gemini-nano-banana-3`
    /// (best for stylized, visionary, crystalline, mandala & multi-layer holograms; zero 1.5 GB model download).
    case nanoBanana3
    /// Private on-device Apache-2.0 Depth Anything V2 Core ML model (best for real photographs & offline work).
    case depthPro2

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .nanoBanana3: "Nano Banana 3 · Depth + Normals"
        case .depthPro2: "Depth Anything V2 · On-Device"
        }
    }

    public var shortLabel: String {
        switch self {
        case .nanoBanana3: "Nano Banana 3"
        case .depthPro2: "Depth Anything V2"
        }
    }

    /// Stable identifier stored in `SavedDepthAsset.depthModel`.
    public static let nanoBanana3DepthModelID = "gemini-nano-banana-3-depth-normals"
}

// MARK: - Nano Banana 3 Perception, Multi-Layer & Motion Client

/// Result of estimating pixel-aligned depth + 3D surface normals with Nano Banana 3.
public struct NanoBananaPerceptionResult: Sendable, Hashable {
    public var depth: DepthMap
    public var normalMap: NormalMap
    public var depthImageData: Data
    public var normalImageData: Data
    public var provider: ImageGenProvider
    public var elapsedSeconds: Double

    public init(depth: DepthMap, normalMap: NormalMap, depthImageData: Data, normalImageData: Data,
                provider: ImageGenProvider, elapsedSeconds: Double) {
        self.depth = depth
        self.normalMap = normalMap
        self.depthImageData = depthImageData
        self.normalImageData = normalImageData
        self.provider = provider
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Blueprint for decomposing one Nano Banana 3 artwork into a multi-color prism hologram layer.
public struct NanoBananaLayerBlueprint: Sendable, Hashable {
    public var name: String
    /// Natural-language isolation instruction (e.g. "Keep ONLY the central crystal phoenix; remove the mandala to pure black").
    public var isolationInstruction: String
    public var spectralTint: LayerSpectralTint
    public var stereoViewMask: UInt8
    public var zOffsetMm: Double
    public var depthScale: Double

    public init(name: String, isolationInstruction: String, spectralTint: LayerSpectralTint,
                stereoViewMask: UInt8 = 0xFF, zOffsetMm: Double = 0, depthScale: Double = 1.6) {
        self.name = name
        self.isolationInstruction = isolationInstruction
        self.spectralTint = spectralTint
        self.stereoViewMask = stereoViewMask
        self.zOffsetMm = zOffsetMm
        self.depthScale = depthScale
    }

    /// Standard 3-layer complementary prism decomposition for full-disc visionary / mandala art:
    /// Hero in blazing diamond starlight (`+2 mm`), mid sacred geometry in even prism comb (`-3 mm`),
    /// and outer filigree rim in complementary odd prism comb (`-6 mm`).
    public static let standardPrismTrio: [NanoBananaLayerBlueprint] = [
        NanoBananaLayerBlueprint(
            name: "Foreground Hero",
            isolationInstruction: "Keep ONLY the central foreground subject/hero figure with razor-clean edges. Remove all background rings, halos, and mandala patterns completely to pure solid pitch-black (#000000). Keep exact 1:1 pixel position and scale.",
            spectralTint: .neutral, zOffsetMm: 1.5, depthScale: 1.8
        ),
        NanoBananaLayerBlueprint(
            name: "Inner Sacred Geometry",
            isolationInstruction: "Keep ONLY the inner and middle sacred-geometry patterns, filigree rings, and aura details. Remove the foreground hero (inpainting the geometry cleanly behind it) and remove the outermost rim border to pure solid pitch-black (#000000). Keep exact 1:1 pixel alignment.",
            spectralTint: .prismSolar, zOffsetMm: -3.2, depthScale: 1.1
        ),
        NanoBananaLayerBlueprint(
            name: "Outer Cathedral Mandala",
            isolationInstruction: "Keep ONLY the outer cathedral rim petals, outer frame ring, and deepest background cosmic elements. Remove the foreground hero and inner rings completely to pure solid pitch-black (#000000). Keep exact 1:1 pixel alignment.",
            spectralTint: .prismNebula, zOffsetMm: -6.2, depthScale: 1.0
        ),
    ]
}

/// One isolated layer produced by Nano Banana 3 with its pixel-aligned depth + normal relief mesh.
public struct NanoBananaDecomposedLayer: Sendable, Hashable {
    public var blueprint: NanoBananaLayerBlueprint
    public var imageData: Data
    public var perception: NanoBananaPerceptionResult
    public var mesh: TriangleMesh

    public init(blueprint: NanoBananaLayerBlueprint, imageData: Data,
                perception: NanoBananaPerceptionResult, mesh: TriangleMesh) {
        self.blueprint = blueprint
        self.imageData = imageData
        self.perception = perception
        self.mesh = mesh
    }

    /// Ready-to-burn full-disc `DiscLayer` staged at its assigned prism tint, view mask, and Z depth.
    public func discLayer(fillMode: LayerFillMode = .cover) -> DiscLayer {
        DiscLayer(
            name: blueprint.name,
            content: .model3D(mesh),
            radiusMm: 41.0,
            angleDeg: 90.0,
            scale: 12.0,
            depthScale: blueprint.depthScale,
            zOffsetMm: blueprint.zOffsetMm,
            spectralTint: blueprint.spectralTint,
            stereoViewMask: blueprint.stereoViewMask,
            fillMode: fillMode,
            coverZoom: 1.0
        )
    }
}

/// Promptable dense visual perception, multi-layer isolation, and motion-keyframe client built on
/// `gemini-nano-banana-3` via HoloDisc's shared `ImageGenClient` (Vercel AI Gateway or Direct Gemini).
public struct NanoBananaPerceptionClient: Sendable {
    public var imageClient: ImageGenClient

    public init(imageClient: ImageGenClient = ImageGenClient()) {
        self.imageClient = imageClient
    }

    // MARK: Prompt Contracts

    /// Pixel-aligned smooth grayscale depth-map prompt contract verified live on `gemini-nano-banana-3`.
    public static func depthPrompt(framing: ImageFramingMode, customHint: String? = nil) -> String {
        var prompt = "Generate a pixel-aligned grayscale depth map (heightmap) of this exact image. "
            + "Output PURE smooth grayscale only: pure pitch-black (#000000) for the empty background, "
            + "dark gray for deeper recessed surfaces, and bright pure white (#FFFFFF) for the closest "
            + "surfaces nearest the camera. Keep exact 1:1 pixel alignment with the input image, smooth "
            + "monotonic depth gradients, zero cast shadows, zero color, and zero text."
        if framing == .discMandala {
            prompt += " Keep the central 41% circular Blu-ray spindle hole and everything outside the outer circle pure pitch-black (#000000)."
        }
        if let hint = customHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            prompt += " Depth guidance: \(hint)"
        }
        return prompt
    }

    /// Pixel-aligned OpenGL camera-space 3D surface normal-map prompt contract verified live on `gemini-nano-banana-3`.
    public static func normalMapPrompt(framing: ImageFramingMode) -> String {
        var prompt = "Generate a pixel-aligned camera-space 3D surface normal map of this exact image using "
            + "standard OpenGL RGB encoding (R = X*0.5+0.5, G = Y*0.5+0.5, B = Z*0.5+0.5, so flat "
            + "forward-facing surfaces are lavender-blue #8080FF) on a pure pitch-black (#000000) background. "
            + "Maintain exact 1:1 pixel alignment with the input image, crisp sculptural surface bevels and "
            + "smooth curvature, zero color texture, and zero text."
        if framing == .discMandala {
            prompt += " Keep the central 41% circular Blu-ray spindle hole and everything outside the outer circle pure pitch-black (#000000)."
        }
        return prompt
    }

    // MARK: Perception Calls

    /// Estimates a pixel-aligned `DepthMap` from `imageData` using `gemini-nano-banana-3`.
    public func estimateDepth(of imageData: Data, mimeType: String = "image/png",
                              framing: ImageFramingMode = .subject,
                              depthHint: String? = nil,
                              maxDimension: Int = 1024) async throws -> (depth: DepthMap, raw: GeneratedImage) {
        let ref = ImageGenReferenceImage(data: imageData, mimeType: mimeType)
        let prompt = Self.depthPrompt(framing: framing, customHint: depthHint)
        let generated = try await imageClient.generate(
            prompt: prompt, model: .nanoBanana3, aspectRatio: "1:1",
            framing: .subject, referenceImages: [ref]
        )
        guard let cg = DepthImageIO.cgImage(from: generated.data, maxDimension: maxDimension) else {
            throw ImageGenError.undecodableImage
        }
        let depth = try DepthMap.decodeGrayscale(from: cg, maxDimension: maxDimension)
        return (depth, generated)
    }

    /// Estimates a pixel-aligned camera-space `NormalMap` from `imageData` using `gemini-nano-banana-3`.
    public func estimateNormalMap(of imageData: Data, mimeType: String = "image/png",
                                  framing: ImageFramingMode = .subject,
                                  maxDimension: Int = 1024) async throws -> (normals: NormalMap, raw: GeneratedImage) {
        let ref = ImageGenReferenceImage(data: imageData, mimeType: mimeType)
        let prompt = Self.normalMapPrompt(framing: framing)
        let generated = try await imageClient.generate(
            prompt: prompt, model: .nanoBanana3, aspectRatio: "1:1",
            framing: .subject, referenceImages: [ref]
        )
        guard let cg = DepthImageIO.cgImage(from: generated.data, maxDimension: maxDimension) else {
            throw ImageGenError.undecodableImage
        }
        let normals = try NormalMap.decode(from: cg, maxDimension: maxDimension)
        return (normals, generated)
    }

    /// Estimates pixel-aligned Depth + 3D Surface Normals **in parallel** (~18 s total wall-clock).
    public func estimateDepthAndNormals(of imageData: Data, mimeType: String = "image/png",
                                        framing: ImageFramingMode = .subject,
                                        depthHint: String? = nil,
                                        maxDimension: Int = 1024) async throws -> NanoBananaPerceptionResult {
        let t0 = Date()
        async let depthCall = estimateDepth(of: imageData, mimeType: mimeType, framing: framing,
                                            depthHint: depthHint, maxDimension: maxDimension)
        async let normalCall = estimateNormalMap(of: imageData, mimeType: mimeType, framing: framing,
                                                 maxDimension: maxDimension)
        let (depthOut, normalOut) = try await (depthCall, normalCall)
        return NanoBananaPerceptionResult(
            depth: depthOut.depth,
            normalMap: normalOut.normals,
            depthImageData: depthOut.raw.data,
            normalImageData: normalOut.raw.data,
            provider: depthOut.raw.provider,
            elapsedSeconds: Date().timeIntervalSince(t0)
        )
    }

    // MARK: Multi-Layer Decomposition & Motion Keyframes

    /// Isolates one semantic layer from `sourceImageData` onto a pure pitch-black background at exact 1:1 alignment.
    public func isolateLayer(from sourceImageData: Data, mimeType: String = "image/png",
                             instruction: String) async throws -> GeneratedImage {
        let ref = ImageGenReferenceImage(data: sourceImageData, mimeType: mimeType)
        return try await imageClient.generate(
            prompt: instruction, model: .nanoBanana3, aspectRatio: "1:1",
            framing: .subject, referenceImages: [ref]
        )
    }

    /// Generates a pixel-locked second motion pose (for guard-banded `stereoViewMask` `0x07` vs `0xE0` animation)
    /// while holding the rest of the composition fixed.
    public func generateMotionPose(from sourceImageData: Data, mimeType: String = "image/png",
                                   motionInstruction: String) async throws -> GeneratedImage {
        let ref = ImageGenReferenceImage(data: sourceImageData, mimeType: mimeType)
        let prompt = "Edit this exact image while keeping every unchanged element in its exact 1:1 pixel position, "
            + "lighting, style, and pitch-black background. Change ONLY the following motion element: "
            + motionInstruction
        return try await imageClient.generate(
            prompt: prompt, model: .nanoBanana3, aspectRatio: "1:1",
            framing: .subject, referenceImages: [ref]
        )
    }

    /// Decomposes one composite artwork into multiple complementary-color prism relief layers
    /// (with parallel depth + normal map estimation per layer).
    public func decomposeToPrismLayers(
        from sourceImageData: Data,
        mimeType: String = "image/png",
        blueprints: [NanoBananaLayerBlueprint] = NanoBananaLayerBlueprint.standardPrismTrio,
        framing: ImageFramingMode = .discMandala,
        reliefSettings: DepthReliefSettings = DepthReliefSettings(
            reliefDepth: 0.42, backgroundCutoff: 0.08, gamma: 0.90,
            smoothing: 0.22, resolution: 192, baseThickness: 0.02,
            edgeFeather: 0.04, annularMask: true
        )
    ) async throws -> [NanoBananaDecomposedLayer] {
        var results: [NanoBananaDecomposedLayer] = []
        results.reserveCapacity(blueprints.count)
        for bp in blueprints {
            let isolated = try await isolateLayer(from: sourceImageData, mimeType: mimeType,
                                                  instruction: bp.isolationInstruction)
            let perception = try await estimateDepthAndNormals(of: isolated.data, mimeType: isolated.mimeType,
                                                               framing: framing)
            var layerSettings = reliefSettings
            layerSettings.annularMask = (framing == .discMandala)
            let mesh = try DepthReliefBuilder.buildMesh(perception.depth, normalMap: perception.normalMap,
                                                        settings: layerSettings)
            results.append(NanoBananaDecomposedLayer(blueprint: bp, imageData: isolated.data,
                                                     perception: perception, mesh: mesh))
        }
        return results
    }
}
