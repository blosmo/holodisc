import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import simd
@testable import HoloDiscCore

@Suite("Full-Disc CSS cover mode and Hole-Aware Mandala AI")
struct CoverAndMandalaTests {
    // MARK: - Helpers

    private static func planarQuad(minX: Float, maxX: Float, minY: Float, maxY: Float,
                                   zLow: Float = 0, zHigh: Float = 0.3) -> TriangleMesh {
        // Two-triangle sloped slab (front + back) with only 4 XY corners — maximally stresses subdivision + clipping.
        let p: [SIMD3<Float>] = [
            SIMD3(minX, minY, zHigh),
            SIMD3(maxX, minY, zHigh),
            SIMD3(maxX, maxY, zHigh),
            SIMD3(minX, maxY, zHigh),
            SIMD3(minX, minY, zLow),
            SIMD3(maxX, minY, zLow),
            SIMD3(maxX, maxY, zLow),
            SIMD3(minX, maxY, zLow),
        ]
        let idx: [UInt32] = [
            0, 1, 2, 0, 2, 3, // top
            4, 6, 5, 4, 7, 6, // bottom
        ]
        return TriangleMesh(positions: p, indices: idx)
    }

    private static func uniformDepthMap(size: Int = 128, value: Float = 1.0) -> DepthMap {
        DepthMap(width: size, height: size, inverseDepth: [Float](repeating: value, count: size * size))
    }

    private static func radialPeakDepthMap(size: Int = 128) -> DepthMap {
        var samples = [Float](repeating: 0.1, count: size * size)
        let c = Double(size) * 0.5
        let invR = 1.0 / (Double(size) * 0.5)
        for y in 0..<size {
            for x in 0..<size {
                let dx = (Double(x) + 0.5 - c) * invR
                let dy = (Double(y) + 0.5 - c) * invR
                let r = (dx * dx + dy * dy).squareRoot()
                // Bright sculpted peaks across the annulus plus deliberately bright decoy inside the hole.
                if r < 0.25 {
                    samples[y * size + x] = 1.0
                } else {
                    let wave = 0.5 + 0.5 * cos((r - 0.7) * 9.0)
                    samples[y * size + x] = Float(0.2 + 0.8 * wave)
                }
            }
        }
        return DepthMap(width: size, height: size, inverseDepth: samples)
    }

    private static func syntheticPNG(size: Int = 96, fill: UInt8 = 220) throws -> Data {
        var rgba = [UInt8](repeating: fill, count: size * size * 4)
        for i in 0..<(size * size) { rgba[i * 4 + 3] = 255 }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let image: CGImage = rgba.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                bytesPerRow: size * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return ctx.makeImage()!
        }
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private static func expectAnnularBounds(_ mesh: TriangleMesh,
                                            rMin: Float = Float(BD.innerRadiusMm),
                                            rMax: Float = Float(BD.outerRadiusMm),
                                            tolerance: Float = 1e-3,
                                            sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!mesh.isEmpty, "clipped mesh should not be empty", sourceLocation: sourceLocation)
        #expect(mesh.hasValidIndices, "clipped mesh must have valid indices", sourceLocation: sourceLocation)
        #expect(mesh.normals.count == mesh.positions.count, sourceLocation: sourceLocation)
        var minFound: Float = .infinity
        var maxFound: Float = 0
        for p in mesh.positions {
            #expect(p.x.isFinite && p.y.isFinite && p.z.isFinite, sourceLocation: sourceLocation)
            let r = hypot(p.x, p.y)
            minFound = min(minFound, r)
            maxFound = max(maxFound, r)
            #expect(r >= rMin - tolerance, "vertex radius \(r) fell inside inner hole \(rMin)",
                    sourceLocation: sourceLocation)
            #expect(r <= rMax + tolerance, "vertex radius \(r) exceeded outer edge \(rMax)",
                    sourceLocation: sourceLocation)
        }
        for n in mesh.normals {
            #expect(abs(simd_length(n) - 1) < 1e-2, "unit normal", sourceLocation: sourceLocation)
        }
        #expect(minFound <= rMax && maxFound >= rMin, sourceLocation: sourceLocation)
    }

    // MARK: - Full-Disc CSS cover mode & exact annular clipping

    @Test func coverModeCSSScalingAndExactAnnularClippingOnWideAndCoarseMeshes() {
        // 16:9 off-center coarse quad (only 4 XY corners, overhanging left/right after CSS cover scaling).
        let wide = Self.planarQuad(minX: -0.5, maxX: 1.5, minY: 0.2, maxY: 1.325, zLow: -0.2, zHigh: 0.4)
        let layer = DiscLayer(name: "Wide Cover", content: .model3D(wide), depthScale: 1.0,
                              repeatCount: 6, symmetryMode: .radial, fillMode: .cover, coverZoom: 1.0)
        let placed = layer.placedMesh()
        Self.expectAnnularBounds(placed)

        // Centered in XY and spans full outer diameter in all four directions.
        let (lo, hi) = placed.bounds
        #expect(abs(lo.z) < 1e-4, "rests cleanly on z = 0 (minZ = \(lo.z))")
        #expect(hi.z > 1.0, "preserves sculptural Z relief (maxZ = \(hi.z))")
        #expect(hi.x > 57.5 && lo.x < -57.5 && hi.y > 57.5 && lo.y < -57.5,
                "CSS cover spans full 116 mm outer diameter in both axes")

        // Inner boundary reaches right up to 24 mm and no triangle covers the center (0, 0).
        let radii = placed.positions.map { hypot($0.x, $0.y) }
        #expect((radii.min() ?? 99) < 24.5, "inner rim clipped cleanly around 24 mm")

        // Zooming out a Full Disc 3D model must scale Z proportionally so depth stays within
        // the sharp white-light stereo budget instead of inflating to 40+ mm.
        let fullZoomSpan = hi.z - lo.z
        let zoomedOutLayer = DiscLayer(
            name: "Zoomed Out Cover",
            content: .model3D(wide),
            depthScale: 1.0,
            fillMode: .cover,
            coverZoom: 0.45
        )
        let zoomedOutBounds = zoomedOutLayer.placedMesh().bounds
        let zoomedOutSpan = zoomedOutBounds.max.z - zoomedOutBounds.min.z
        #expect(zoomedOutSpan > 0.2)
        #expect(abs(zoomedOutSpan - fullZoomSpan * 0.45) < 0.25,
                "coverZoom 0.45 should scale Z span proportionally (\(zoomedOutSpan) vs \(fullZoomSpan * 0.45))")
        #expect((radii.max() ?? 0) > 57.5, "outer rim clipped cleanly around 58 mm")

        var coversOrigin = false
        var t = 0
        while t + 2 < placed.indices.count {
            let a = placed.positions[Int(placed.indices[t])]
            let b = placed.positions[Int(placed.indices[t + 1])]
            let c = placed.positions[Int(placed.indices[t + 2])]
            t += 3
            let d0 = a.x * b.y - a.y * b.x
            let d1 = b.x * c.y - b.y * c.x
            let d2 = c.x * a.y - c.y * a.x
            if abs(d0 + d1 + d2) > 1e-5, (d0 >= 0 && d1 >= 0 && d2 >= 0) || (d0 <= 0 && d1 <= 0 && d2 <= 0) {
                coversOrigin = true
                break
            }
        }
        #expect(!coversOrigin, "center hole must remain completely open")

        // Ring symmetry count does not multiply cover layers.
        var singleCopy = layer
        singleCopy.symmetryMode = .none
        singleCopy.repeatCount = 1
        #expect(placed.triangleCount == singleCopy.placedMesh().triangleCount)
    }

    @Test func exactCircleSegmentIntersectionInterpolatesZAndNormals() {
        // Single triangle straddling BOTH inner circle (r=24) and outer circle (r=58).
        let p0 = SIMD3<Float>(10, 0, 0)   // inside hole (r = 10)
        let p1 = SIMD3<Float>(40, 0, 3)   // inside annulus (r = 40)
        let p2 = SIMD3<Float>(70, 20, 6)  // outside rim (r ≈ 72.8)
        let n0 = simd_normalize(SIMD3<Float>(0, 0, 1))
        let n1 = simd_normalize(SIMD3<Float>(0.5, 0, 0.866))
        let n2 = simd_normalize(SIMD3<Float>(0, 0.5, 0.866))
        let tri = TriangleMesh(positions: [p0, p1, p2], normals: [n0, n1, n2], indices: [0, 1, 2])

        // Disable subdivision so we directly test exact circle-segment intersection on the 3 edges.
        let clipped = tri.clippedToAnnulus(innerRadius: 24, outerRadius: 58, maxBoundaryEdge: 200)
        Self.expectAnnularBounds(clipped, rMin: 24, rMax: 58)

        // Along p0(10,0,0) -> p1(40,0,3), intersection at r = 24 is t = 14/30, so z = 1.4.
        let innerHit = clipped.positions.first { abs($0.x - 24) < 0.05 && abs($0.y) < 0.05 }
        #expect(innerHit != nil, "expected exact intersection along inner edge p0->p1")
        if let innerHit {
            #expect(abs(innerHit.z - 1.4) < 1e-3, "Z interpolated linearly at t = 14/30 (got \(innerHit.z))")
        }

        // Outer boundary vertex sits cleanly on r = 58 with Z between 3 and 6.
        let outerHits = clipped.positions.filter { hypot($0.x, $0.y) > 57.95 }
        #expect(outerHits.count >= 2, "expected outer circle intersections")
        #expect(outerHits.allSatisfy { $0.z > 0 && $0.z < 6 })
    }

    @Test func coverZoomClampingRotationDesign2DHitTestingAndProjection() throws {
        var layer = DiscLayer(name: "Star Cover", content: .model3D(StarterModel.star.mesh),
                              fillMode: .cover, coverZoom: 5.0)
        #expect(layer.coverZoom == DiscLayer.coverZoomRange.upperBound)
        layer.coverZoom = 0.1
        #expect(layer.coverZoom == DiscLayer.coverZoomRange.lowerBound)
        layer.coverZoom = .nan
        #expect(layer.coverZoom == 1.0)

        // Hit testing selects cover layer inside [24, 58] mm and rejects hole & exterior.
        #expect(DiscHitTester.contains(layer, SIMD2(40, 0)))
        #expect(DiscHitTester.contains(layer, SIMD2(0, -45)))
        #expect(!DiscHitTester.contains(layer, SIMD2(10, 0)))
        #expect(!DiscHitTester.contains(layer, SIMD2(59, 0)))

        // Design2D SVG relief in cover mode clips strictly to [24, 58] mm and rotates cleanly.
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">
          <rect x="0" y="0" width="256" height="256" fill="#000000"/>
        </svg>
        """
        let bitmap = try DesignReliefImporter.loadBitmap(data: Data(svg.utf8), maxDimension: 128)
        let svgLayer = DiscLayer(name: "Full SVG", content: .design2D(bitmap, ReliefSettings(resolution: 48)),
                                 rotationDeg: 35, fillMode: .cover, coverZoom: 1.25)
        let svgPlaced = svgLayer.placedMesh()
        Self.expectAnnularBounds(svgPlaced)
        #expect(abs(svgPlaced.bounds.min.z) < 1e-4)

        // MultiviewProjector renders full-disc cover layer across the hologram band.
        let project = DiscProject(layers: [svgLayer], views: 8)
        let field = MultiviewProjector.project(project, options: .init(radialBins: 32, angularBins: 128, rasterSize: 128))
        #expect(field.meanCoverage > 0.75, "full-disc cover should fill the hologram band (got \(field.meanCoverage))")
    }

    // MARK: - Backward-compatible Codable persistence

    @Test func projectStoreLayerCodableBackwardCompatibilityAndRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "holodisc-cover-codable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appending(path: "Mandala.holodisc")
        let coverLayer = DiscLayer(name: "Mandala", content: .model3D(StarterModel.star.mesh),
                                   rotationDeg: 45, fillMode: .cover, coverZoom: 1.65,
                                   coverOffsetXMm: 11.5, coverOffsetYMm: -7.25)
        let ringLayer = DiscLayer(name: "Badge", content: .model3D(StarterModel.crystal.mesh),
                                  radiusMm: 42, angleDeg: 90, scale: 36, fillMode: .ring, coverZoom: 1.0)
        let project = DiscProject(title: "COVER_TEST", layers: [coverLayer, ringLayer])

        try ProjectStore.save(project, to: url)
        let loaded = try ProjectStore.load(from: url).project
        #expect(loaded == project)
        #expect(loaded.layers[0].fillMode == .cover)
        #expect(loaded.layers[0].coverZoom == 1.65)
        #expect(loaded.layers[0].coverOffsetXMm == 11.5)
        #expect(loaded.layers[0].coverOffsetYMm == -7.25)
        #expect(loaded.layers[1].fillMode == .ring)
        #expect(loaded.layers[1].scale == 36)

        // Panning shifts the placed mesh centroid while keeping every vertex inside [24, 58] mm.
        let centeredMesh = DiscLayer(name: "Centered", content: .model3D(StarterModel.star.mesh),
                                     fillMode: .cover, coverZoom: 0.65).placedMesh()
        let pannedMesh = DiscLayer(name: "Panned", content: .model3D(StarterModel.star.mesh),
                                   fillMode: .cover, coverZoom: 0.65,
                                   coverOffsetXMm: 14.0, coverOffsetYMm: -9.0).placedMesh()
        let cMeanX = centeredMesh.positions.reduce(Float(0)) { $0 + $1.x } / Float(max(1, centeredMesh.positions.count))
        let pMeanX = pannedMesh.positions.reduce(Float(0)) { $0 + $1.x } / Float(max(1, pannedMesh.positions.count))
        #expect(pMeanX > cMeanX + 4.0)
        for v in pannedMesh.positions {
            let r = hypot(Double(v.x), Double(v.y))
            #expect(r >= BD.innerRadiusMm - 0.15 && r <= BD.outerRadiusMm + 0.15)
        }

        // Legacy project.json without `fillMode`, `coverZoom`, or pan offsets decodes cleanly.
        let jsonURL = url.appending(path: "project.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any])
        var layersJSON = try #require(json["layers"] as? [[String: Any]])
        layersJSON[0].removeValue(forKey: "fillMode")
        layersJSON[0].removeValue(forKey: "coverZoom")
        layersJSON[0].removeValue(forKey: "coverOffsetXMm")
        layersJSON[0].removeValue(forKey: "coverOffsetYMm")
        // Unknown future fillMode & out-of-range coverZoom clamp safely.
        layersJSON[1]["fillMode"] = "futureMode"
        layersJSON[1]["coverZoom"] = 9.9
        layersJSON[1]["coverOffsetXMm"] = 120.0
        json["layers"] = layersJSON
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: jsonURL)

        let legacy = try ProjectStore.load(from: url).project
        #expect(legacy.layers[0].fillMode == .ring)
        #expect(legacy.layers[0].coverZoom == 1.0)
        #expect(legacy.layers[0].coverOffsetXMm == 0.0)
        #expect(legacy.layers[0].coverOffsetYMm == 0.0)
        #expect(legacy.layers[1].fillMode == .ring)
        #expect(legacy.layers[1].coverZoom == DiscLayer.coverZoomRange.upperBound)
        #expect(legacy.layers[1].coverOffsetXMm == DiscLayer.coverOffsetRange.upperBound)
    }

    // MARK: - Hole-Aware Mandala AI: ImageGenClient & DepthReliefBuilder

    @Test func imageGenClientBuildsHoleAwareMandalaPromptAndLocksSquareAspect() async throws {
        let prompt = ImageGenClient.buildPrompt("sacred celestial lotus filigree", framing: .discMandala)
        #expect(prompt.hasPrefix("sacred celestial lotus filigree. "))
        for phrase in ["mandala", "1:1", "41%", "24 mm", "58 mm", "central hole",
                       "zero foreground motifs inside the central hole", "pitch-black"] {
            #expect(prompt.contains(phrase), "missing phrase: \(phrase)")
        }
        // Idempotent when called again on an already-framed prompt.
        #expect(ImageGenClient.buildPrompt(prompt, framing: .discMandala) == prompt)
        // Default `.subject` remains untouched when studioHologramFraming == false.
        #expect(ImageGenClient.buildPrompt("koi", studioHologramFraming: false) == "koi")

        // Verify `.discMandala` locks aspectRatio to 1:1 on the wire and appends annular framing.
        let png = try Self.syntheticPNG(size: 16)
        let answer = try JSONSerialization.data(withJSONObject: [
            "candidates": [[
                "content": ["parts": [[
                    "inlineData": ["mimeType": "image/png", "data": png.base64EncodedString()],
                ]]],
                "finishReason": "STOP",
            ]],
        ])
        let (session, mockID) = MockURLProtocol.session { _ in
            (200, answer, ["Content-Type": "application/json"])
        }
        let client = ImageGenClient(session: session) { "test-gemini-key-1234567890" }
        let generated = try await client.generate(prompt: "art deco sunburst", aspectRatio: "16:9",
                                                  framing: .discMandala)
        #expect(generated.prompt.contains("41%"))

        let sent = try #require(MockURLProtocol.requests(mockID).first)
        let httpBody = try #require(sent.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: httpBody) as? [String: Any])
        let genConfig = try #require(body["generationConfig"] as? [String: Any])
        let imageConfig = try #require(genConfig["imageConfig"] as? [String: Any])
        #expect(imageConfig["aspectRatio"] as? String == "1:1")
        let contents = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(contents.first?["parts"] as? [[String: Any]])
        let wirePrompt = try #require(parts.first?["text"] as? String)
        #expect(wirePrompt.contains(ImageGenClient.discMandalaFraming))
    }

    @Test func depthReliefAnnularMaskSuppressesHoleAndCornersCleanly() throws {
        // Legacy DepthReliefSettings JSON without `annularMask` defaults to false.
        let legacySettings = try JSONDecoder().decode(DepthReliefSettings.self, from: Data(#"{"reliefDepth": 0.5}"#.utf8))
        #expect(!legacySettings.annularMask)
        let roundTripped = try JSONDecoder().decode(DepthReliefSettings.self,
                                                    from: JSONEncoder().encode(DepthReliefSettings(annularMask: true)))
        #expect(roundTripped.annularMask)

        let map = Self.radialPeakDepthMap(size: 128)
        let settings = DepthReliefSettings(reliefDepth: 0.45, backgroundCutoff: 0.0, gamma: 1.0,
                                           smoothing: 0.2, resolution: 128, baseThickness: 0.03,
                                           edgeFeather: 0.08, annularMask: true)
        let field = DepthReliefBuilder.normalize(map, settings: settings)
        let innerR = DepthReliefBuilder.annularInnerRadius

        var holeLeak = 0
        var cornerLeak = 0
        var ringActive = 0
        for y in 0..<128 {
            for x in 0..<128 {
                let dx = (Double(x) + 0.5 - 64.0) / 64.0
                let dy = (Double(y) + 0.5 - 64.0) / 64.0
                let r = (dx * dx + dy * dy).squareRoot()
                let k = y * 128 + x
                if r < innerR {
                    if field.mask[k] != 0 || field.values[k] != 0 { holeLeak += 1 }
                } else if r > 1.0 {
                    if field.mask[k] != 0 || field.values[k] != 0 { cornerLeak += 1 }
                } else if r > innerR + 0.08 && r < 0.92 {
                    if field.mask[k] != 0 && field.values[k] > 0 { ringActive += 1 }
                }
            }
        }
        #expect(holeLeak == 0, "all pixels inside r < 24/58 must be zeroed")
        #expect(cornerLeak == 0, "all pixels outside r > 1.0 must be zeroed")
        #expect(ringActive > 5000, "annular relief ring should retain active height")

        // Smooth edge feathering tapers heights near both rims compared to mid-annulus.
        let flat = DepthReliefBuilder.normalize(Self.uniformDepthMap(size: 128), settings: settings)
        let midVal = flat.values[64 * 128 + 109]  // r ≈ (109.5-64)/64 = 0.71
        let innerRimVal = flat.values[64 * 128 + 91] // r ≈ (91.5-64)/64 = 0.43 (just outside 0.4138)
        let outerRimVal = flat.values[64 * 128 + 127] // r ≈ (127.5-64)/64 = 0.992 (just inside 1.0)
        #expect(midVal > 0.95 && innerRimVal < midVal && outerRimVal < midVal)

        // Built mesh with annularMask: true is watertight and strictly inside r ∈ [24/58, 1.0].
        let mesh = try DepthReliefBuilder.buildMesh(map, settings: settings)
        #expect(!mesh.isEmpty && mesh.hasValidIndices && mesh.isWatertight)
        for p in mesh.positions {
            let r = hypot(Double(p.x), Double(p.y))
            #expect(r >= innerR - 1e-4, "vertex \(p) inside normalized hole \(innerR)")
            #expect(r <= 1.0 + 1e-4, "vertex \(p) outside normalized rim 1.0")
        }

        // Placing that annular relief in `.cover` mode maps cleanly onto [24, 58] mm.
        let layer = DiscLayer(name: "Mandala Relief", content: .model3D(mesh), fillMode: .cover, coverZoom: 1.0)
        Self.expectAnnularBounds(layer.placedMesh())
    }

    // MARK: - AI Disc Designer agent integration

    @Test func agentDecodesAndAppliesFillModeCoverZoomAndMandalaFraming() throws {
        let jsonReply = """
        {
          "summary": "Created a full-disc hole-aware mandala and annular SVG frame.",
          "operations": [
            {
              "op": "addCustomSVG",
              "name": "Annular Filigree",
              "fillMode": "cover",
              "coverZoom": 1.35,
              "rotationDeg": 30,
              "svgMarkup": "<svg xmlns=\\"http://www.w3.org/2000/svg\\" viewBox=\\"0 0 256 256\\"><circle cx=\\"128\\" cy=\\"128\\" r=\\"88\\" fill=\\"none\\" stroke=\\"#000000\\" stroke-width=\\"62\\"/></svg>"
            },
            {
              "op": "generateDepth3D",
              "name": "Sacred Lotus Mandala",
              "prompt": "intricate sacred lotus filigree mandala",
              "framing": "discMandala",
              "coverZoom": 1.15
            },
            {
              "op": "generateDepth3D",
              "name": "Raw Subject",
              "prompt": "chrome owl",
              "framing": false
            },
            {
              "op": "generateMeshy3D",
              "name": "Astrolabe Ring",
              "prompt": "ornate brass astrolabe medallion",
              "framing": "discMandala",
              "fillMode": "cover"
            }
          ]
        }
        """

        let plan = try DiscDesignPlan.decode(from: jsonReply)
        #expect(plan.operations.count == 4)

        var project = DiscProject(layers: [])
        let report = DiscDesignEngine.apply(plan, to: &project)
        #expect(report.didChange)
        #expect(project.layers.count == 4)

        // 1. Annular SVG placed in cover mode with coverZoom 1.35.
        let svgLayer = project.layers[0]
        #expect(svgLayer.fillMode == .cover)
        #expect(abs(svgLayer.coverZoom - 1.35) < 1e-9)
        #expect(svgLayer.rotationDeg == 30)
        Self.expectAnnularBounds(svgLayer.placedMesh())

        // 2. Depth3D with framing: "discMandala" auto-defaults fillMode to .cover and preserves framing.
        #expect(report.deferredAssets.count == 3)
        guard case .depth3D(let mandalaReq) = report.deferredAssets[0] else {
            Issue.record("Expected depth3D mandala request"); return
        }
        #expect(mandalaReq.framing == .discMandala)
        #expect(mandalaReq.placement.fillMode == .cover)
        #expect(abs(mandalaReq.placement.coverZoom - 1.15) < 1e-9)
        #expect(DiscDesignDepthRelief.framedPrompt(for: mandalaReq).contains("41%"))

        // 3. Legacy boolean `framing: false` stays backward-compatible.
        guard case .depth3D(let rawReq) = report.deferredAssets[1] else {
            Issue.record("Expected legacy depth3D request"); return
        }
        #expect(rawReq.framing == .subject)
        #expect(!rawReq.studioHologramFraming)
        #expect(rawReq.placement.fillMode == .ring)

        // 4. Meshy3D with framing: "discMandala".
        guard case .meshy3D(let meshyReq) = report.deferredAssets[2] else {
            Issue.record("Expected meshy3D mandala request"); return
        }
        #expect(meshyReq.framing == .discMandala)
        #expect(meshyReq.placement.fillMode == .cover)

        // Snapshot reports fillMode and coverZoom to the model.
        let snap = DiscProjectSnapshot(project)
        #expect(snap.layers[0].fillMode == "cover")
        #expect(snap.layers[0].coverZoom == 1.35)

        // updateLayer can toggle fillMode & coverZoom and rejects cover on curved text.
        project.layers.append(DiscLayer(name: "Rim Title", content: .curvedText3D(CurvedTextSpec(text: "TITLE"))))
        let updatePlan = DiscDesignPlan(operations: [
            .updateLayer(.init(layerName: "Raw Subject", placement: .init(fillMode: "cover", coverZoom: 2.0))),
            .updateLayer(.init(layerName: "Rim Title", placement: .init(fillMode: "cover"))),
        ])
        let updateReport = DiscDesignEngine.apply(updatePlan, to: &project)
        #expect(project.layers[2].fillMode == .cover && project.layers[2].coverZoom == 2.0)
        #expect(project.layers.last?.fillMode == .ring)
        #expect(updateReport.warnings.contains { $0.contains("Rim Title") })

        // DiscDesignDepthRelief.buildRelief applies annular hole suppression for `.discMandala`.
        let solidPNG = try Self.syntheticPNG(size: 96, fill: 230)
        let (maskedBitmap, _) = try DiscDesignDepthRelief.buildRelief(imageData: solidPNG, request: mandalaReq,
                                                                      resolution: 64)
        let centerIdx = (maskedBitmap.height / 2) * maskedBitmap.width + (maskedBitmap.width / 2)
        #expect(maskedBitmap.alpha[centerIdx] == 0, "central hole alpha suppressed")
        #expect(maskedBitmap.alpha[0] == 0, "outer corner alpha suppressed")
        let ringIdx = (maskedBitmap.height / 2) * maskedBitmap.width + Int(Double(maskedBitmap.width) * 0.85)
        #expect(maskedBitmap.alpha[ringIdx] > 200, "annular ring alpha preserved")

        // System instructions teach full-disc cover & hole-aware mandala design.
        let sys = DiscDesignAgentPrompt.systemInstructions
        #expect(sys.contains("fillMode"))
        #expect(sys.contains("coverZoom"))
        #expect(sys.contains("discMandala"))
        #expect(sys.contains("24") && sys.contains("58"))
    }
}
