import CoreGraphics
import Foundation
import simd
import Testing
@testable import HoloDiscCore

@Suite("Nano Banana 3 perception: grayscale depth, 3D surface normals & prism layer decomposition (mocked)")
struct NanoBananaPerceptionTests {

    private static func makeRGBAImage(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) throws -> (CGImage, Data) {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = pixel(x, y)
                let o = (y * width + x) * 4
                bytes[o] = r; bytes[o + 1] = g; bytes[o + 2] = b; bytes[o + 3] = a
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let cg = try #require(bytes.withUnsafeMutableBytes { buf -> CGImage? in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: info.rawValue)
            else { return nil }
            return ctx.makeImage()
        })
        let png = try #require(DepthImageIO.pngData(cg))
        return (cg, png)
    }

    private static func gatewayResponse(png: Data) throws -> Data {
        let uri = "data:image/png;base64,\(png.base64EncodedString())"
        return try JSONSerialization.data(withJSONObject: [
            "choices": [[
                "finish_reason": "stop",
                "message": [
                    "role": "assistant",
                    "images": [["type": "image_url", "image_url": ["url": uri]]],
                ],
            ]],
        ])
    }

    @Test func normalMapBinaryAndOpenGLDecodingRoundTrip() throws {
        // Left half tilts left (-X), right half tilts right (+X), border is pure black background.
        let (cg, _) = try Self.makeRGBAImage(width: 24, height: 24) { x, y in
            if x < 2 || x >= 22 || y < 2 || y >= 22 { return (0, 0, 0, 255) }
            if x < 12 { return (38, 128, 218, 255) }   // nx ≈ -0.7, ny ≈ 0, nz ≈ +0.7
            return (218, 128, 218, 255)                // nx ≈ +0.7, ny ≈ 0, nz ≈ +0.7
        }
        let map = try NormalMap.decode(from: cg)
        #expect(map.isValid && map.width == 24 && map.height == 24)
        #expect(map.mask[0] == 0, "pure-black corner must be masked as background")
        let leftN = try #require(map.sample(u: 0.25, v: 0.5))
        let rightN = try #require(map.sample(u: 0.75, v: 0.5))
        #expect(leftN.x < -0.55 && leftN.z > 0.55)
        #expect(rightN.x > 0.55 && rightN.z > 0.55)

        // Binary HDN1 round-trip
        let decoded = try NormalMap.decode(map.encoded())
        #expect(decoded.width == map.width && decoded.height == map.height)
        #expect(decoded.mask == map.mask)
        let leftAfter = try #require(decoded.sample(u: 0.25, v: 0.5))
        #expect(simd_distance(leftN, leftAfter) < 0.03)
    }

    @Test func grayscaleDepthDecodingAndNormalBakedReliefPreserveCustomNormals() throws {
        // Flat constant-height plateau with distinct sculpted normal map -> proves normals come from
        // Nano Banana 3's NormalMap rather than height-field differentiation (which would be flat (0,0,1))!
        let (depthCG, depthPNG) = try Self.makeRGBAImage(width: 48, height: 48) { x, y in
            let dx = Float(x) - 24, dy = Float(y) - 24
            let r = hypot(dx, dy)
            if r > 18 { return (0, 0, 0, 255) }
            let lum = UInt8(min(255, max(80, Int(220 - r * 3))))
            return (lum, lum, lum, 255)
        }
        let (normCG, _) = try Self.makeRGBAImage(width: 48, height: 48) { x, y in
            let dx = Float(x) - 24, dy = Float(y) - 24
            if hypot(dx, dy) > 18 { return (0, 0, 0, 255) }
            // Tilt strongly toward +X (+0.75, 0, +0.66) across the whole foreground!
            return (224, 128, 212, 255)
        }

        let depth = try DepthMap.decodeGrayscale(from: depthCG)
        let normals = try NormalMap.decode(from: normCG)
        #expect(depth.isValid && normals.isValid)
        #expect(depth.inverseDepth[0] == 0, "black background must decode to 0")

        let mesh = try DepthReliefBuilder.buildMesh(
            depth,
            normalMap: normals,
            settings: DepthReliefSettings(reliefDepth: 0.35, backgroundCutoff: 0.05, smoothing: 0.1, resolution: 48)
        )
        #expect(mesh.isWatertight && mesh.hasValidIndices)
        // Top-surface vertices (even indices) carry the tilted +X camera-space normal!
        let topNormals = stride(from: 0, to: mesh.normals.count, by: 2).map { mesh.normals[$0] }
        let avgTopX = topNormals.reduce(Float(0)) { $0 + $1.x } / Float(max(1, topNormals.count))
        #expect(avgTopX > 0.55, "normal-baked top vertices must preserve Nano Banana 3 normal tilt (got \(avgTopX))")

        // Transforming the mesh (e.g. non-uniform cover scale) must preserve the baked normal tilt!
        let scaled = mesh.affine(scale: SIMD3(58, 58, 12), rotationZDeg: 0)
        let scaledTopX = stride(from: 0, to: scaled.normals.count, by: 2).map { scaled.normals[$0].x }
            .reduce(Float(0), +) / Float(max(1, topNormals.count))
        #expect(scaledTopX > 0.55, "transformed mesh must keep baked camera-space normals (got \(scaledTopX))")

        // DepthCacheStore saves and reloads normal.bin seamlessly alongside depth.bin.
        let tmpDir = FileManager.default.temporaryDirectory
            .appending(path: "nb3-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cache = DepthCacheStore(directory: tmpDir)
        let saved = try cache.save(
            sourcePNG: depthPNG, depth: depth, normalMap: normals,
            prompt: "crystal phoenix", settings: DepthReliefSettings(),
            imageModel: ImageGenModel.nanoBanana3.rawValue,
            depthModel: DepthEstimationBackend.nanoBanana3DepthModelID
        )
        #expect(saved.normalMapURL != nil)
        let reloadedNormals = try #require(cache.loadNormalMap(saved))
        #expect(reloadedNormals.width == normals.width && reloadedNormals.height == normals.height)
    }

    @Test func perceptionClientEstimatesDepthAndNormalsInParallelAndDecomposesPrismLayers() async throws {
        let (_, depthPNG) = try Self.makeRGBAImage(width: 64, height: 64) { x, y in
            let dx = Float(x) - 32, dy = Float(y) - 32
            let r = hypot(dx, dy)
            // Annular ring matching Blu-ray r in [14, 30] px
            if r < 14 || r > 30 { return (0, 0, 0, 255) }
            let v = UInt8(140 + Int(110 * (1.0 - abs(r - 22) / 9.0)))
            return (v, v, v, 255)
        }
        let (_, normalPNG) = try Self.makeRGBAImage(width: 64, height: 64) { x, y in
            let dx = Float(x) - 32, dy = Float(y) - 32
            let r = hypot(dx, dy)
            if r < 14 || r > 30 { return (0, 0, 0, 255) }
            let nx = dx / max(1, r) * 0.5, ny = -dy / max(1, r) * 0.5, nz: Float = 0.85
            return (UInt8((nx * 0.5 + 0.5) * 255), UInt8((ny * 0.5 + 0.5) * 255), UInt8((nz * 0.5 + 0.5) * 255), 255)
        }
        let depthResp = try Self.gatewayResponse(png: depthPNG)
        let normalResp = try Self.gatewayResponse(png: normalPNG)

        let (session, mockID) = MockURLProtocol.session { req in
            let bodyText = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if bodyText.contains("surface normal map") {
                return (200, normalResp, ["Content-Type": "application/json"])
            }
            return (200, depthResp, ["Content-Type": "application/json"])
        }

        let imgClient = ImageGenClient(
            session: session,
            apiKey: { throw ImageGenError.missingKey },
            gatewayAPIKey: { "vck_test_nb3_gateway_key_123456" },
            preferGateway: true
        )
        let nb3 = NanoBananaPerceptionClient(imageClient: imgClient)

        // 1. Parallel depth + normals estimation
        let perception = try await nb3.estimateDepthAndNormals(of: depthPNG, framing: .discMandala)
        #expect(perception.depth.width == 64 && perception.normalMap.width == 64)
        #expect(perception.provider == .vercelAIGateway)

        // 2. Multi-layer complementary prism decomposition (2 blueprints -> 2 isolations + 4 perception calls = 6 total)
        let layers = try await nb3.decomposeToPrismLayers(
            from: depthPNG,
            blueprints: Array(NanoBananaLayerBlueprint.standardPrismTrio.prefix(2)),
            framing: .discMandala,
            reliefSettings: DepthReliefSettings(reliefDepth: 0.4, backgroundCutoff: 0.08, smoothing: 0.2,
                                                resolution: 64, annularMask: true)
        )
        #expect(layers.count == 2)
        let discLayers = layers.map { $0.discLayer(fillMode: .cover) }
        #expect(discLayers[0].spectralTint == .neutral)
        #expect(discLayers[1].spectralTint == .prismSolar)

        // Verify all requests targeted google/gemini-nano-banana-3!
        let reqs = MockURLProtocol.requests(mockID)
        #expect(reqs.count == 8)
        for r in reqs {
            let body = try #require(r.httpBody)
            let obj = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(obj["model"] as? String == "google/gemini-nano-banana-3")
        }

        // Verify the decomposed normal-baked layers compose cleanly into a real full-band stereo HologramField!
        let project = DiscProject(
            title: "NB3_TEST",
            layers: discLayers,
            discSpan: .lab,
            renderStyle: .stereoParallax3D,
            stereoViewPreset: .continuousFullBand8,
            stereoProjectionMode: .uprightTopArc
        )
        let field = MultiviewProjector.project(project, options: .init(radialBins: 64, angularBins: 360, rasterSize: 256))
        #expect(field.meanCoverage > 0.1)
        #expect(field.animation != nil)
    }
}
