import CoreGraphics
import Foundation
import ImageIO
import os
import simd
import Testing
@testable import HoloDiscCore

// MARK: - Part 1: Vercel AI Gateway Image Generation & 429 Fallback

@Suite("Vercel AI Gateway image generation, credentials & 429 fallback")
struct VercelAIGatewayImageGenTests {
    private static let gatewayKey = "test-vercel-gateway-key-0123456789abcdef"
    private static let geminiKey = "test-direct-gemini-key-0123456789abcdef"

    private static func syntheticPNG(width: Int = 16, height: Int = 16, fill: UInt8 = 200) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            bytes[i * 4] = fill
            bytes[i * 4 + 1] = fill
            bytes[i * 4 + 2] = fill
            bytes[i * 4 + 3] = 255
        }
        let ctx = try #require(CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(ctx.makeImage())
        return try #require(DepthImageIO.pngData(image))
    }

    private static func gatewayDataURIResponse(image: Data, mimeType: String = "image/png",
                                               contentText: String = "Generated image.") throws -> Data {
        let dataURI = "data:\(mimeType);base64,\(image.base64EncodedString())"
        return try JSONSerialization.data(withJSONObject: [
            "id": "chatcmpl-test-1",
            "choices": [[
                "index": 0,
                "finish_reason": "stop",
                "message": [
                    "role": "assistant",
                    "content": contentText,
                    "images": [[
                        "type": "image_url",
                        "image_url": ["url": dataURI],
                    ]],
                ],
            ]],
        ])
    }

    @Test(arguments: [
        (ImageGenModel.nanoBanana3, "google/gemini-nano-banana-3"),
        (.fast, "google/gemini-3.1-flash-lite-image"),
        (.balanced, "google/gemini-3.1-flash-image"),
        (.pro, "google/gemini-3-pro-image"),
    ])
    func gatewayRequestFormatAndBase64DataURIDecoding(model: ImageGenModel, expectedGatewayModel: String) async throws {
        let png = try Self.syntheticPNG(width: 12, height: 10)
        let responseBody = try Self.gatewayDataURIResponse(image: png)
        let (session, mockID) = MockURLProtocol.session { _ in
            (200, responseBody, ["Content-Type": "application/json"])
        }

        // Direct Gemini key is intentionally absent: Gateway key alone must succeed.
        let client = ImageGenClient(
            session: session,
            apiKey: { throw ImageGenError.missingKey },
            gatewayAPIKey: { "  \(Self.gatewayKey)\n" },
            preferGateway: true
        )
        let generated = try await client.generate(prompt: "chrome lotus medallion", model: model)
        #expect(generated.data == png)
        #expect(generated.mimeType == "image/png")
        #expect(generated.prompt == "chrome lotus medallion")
        #expect(generated.model == model)
        #expect(generated.provider == .vercelAIGateway)

        let decoded = try #require(DepthImageIO.cgImage(from: generated.data))
        #expect(decoded.width == 12 && decoded.height == 10)

        let requests = MockURLProtocol.requests(mockID)
        #expect(requests.count == 1)
        let req = try #require(requests.first)
        #expect(req.url?.absoluteString == "https://ai-gateway.vercel.sh/v1/chat/completions")
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.gatewayKey)")
        #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == nil)
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(req.value(forHTTPHeaderField: "Accept") == "application/json")

        let reqBody = try #require(req.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: reqBody) as? [String: Any])
        #expect(json["model"] as? String == expectedGatewayModel)
        #expect(json["modalities"] as? [String] == ["image", "text"])
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == "chrome lotus medallion")
    }

    @Test func gatewaySupportsReferenceImagesAndRemoteURLFetchFallback() async throws {
        let reference = try Self.syntheticPNG(width: 8, height: 8, fill: 120)
        let outputPNG = try Self.syntheticPNG(width: 20, height: 20, fill: 240)
        let remoteURL = "https://cdn.example.com/generated/holodisc-relief.png"
        let gatewayJSON = try JSONSerialization.data(withJSONObject: [
            "choices": [[
                "finish_reason": "stop",
                "message": [
                    "role": "assistant",
                    "images": [[
                        "image_url": ["url": remoteURL],
                    ]],
                ],
            ]],
        ])

        let (session, mockID) = MockURLProtocol.session { req in
            if req.url?.host == "ai-gateway.vercel.sh" {
                return (200, gatewayJSON, ["Content-Type": "application/json"])
            }
            if req.url?.absoluteString == remoteURL {
                // Gateway Bearer token must NEVER leak to third-party CDN hosts.
                #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
                return (200, outputPNG, ["Content-Type": "image/png; charset=binary"])
            }
            return (404, Data(), [:])
        }

        let client = ImageGenClient(
            session: session,
            apiKey: { throw ImageGenError.missingKey },
            gatewayAPIKey: { Self.gatewayKey },
            preferGateway: true
        )
        let result = try await client.generate(
            prompt: "re-sculpt as a metallic mandala",
            model: .balanced,
            referenceImages: [ImageGenReferenceImage(data: reference, mimeType: "image/png")]
        )
        #expect(result.data == outputPNG)
        #expect(result.mimeType == "image/png")
        #expect(result.provider == .vercelAIGateway)

        let requests = MockURLProtocol.requests(mockID)
        #expect(requests.count == 2)
        let gwReqBody = try #require(requests[0].httpBody)
        let gwBody = try #require(try JSONSerialization.jsonObject(with: gwReqBody) as? [String: Any])
        let messages = try #require(gwBody["messages"] as? [[String: Any]])
        let contentParts = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(contentParts.count == 2)
        #expect(contentParts[0]["type"] as? String == "text")
        #expect(contentParts[0]["text"] as? String == "re-sculpt as a metallic mandala")
        #expect(contentParts[1]["type"] as? String == "image_url")
        let imgObj = try #require(contentParts[1]["image_url"] as? [String: Any])
        let refURI = try #require(imgObj["url"] as? String)
        #expect(refURI.hasPrefix("data:image/png;base64,"))
    }

    @Test func directGemini429AutomaticallyFallsBackToVercelAIGateway() async throws {
        let png = try Self.syntheticPNG(width: 14, height: 14)
        let gwBody = try Self.gatewayDataURIResponse(image: png)
        let quota429 = Data(#"{"error":{"code":429,"message":"Resource has been exhausted (e.g. check quota)."}}"#.utf8)

        let (session, mockID) = MockURLProtocol.session { req in
            switch req.url?.host {
            case "generativelanguage.googleapis.com":
                #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == Self.geminiKey)
                return (429, quota429, ["Content-Type": "application/json"])
            case "ai-gateway.vercel.sh":
                #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.gatewayKey)")
                return (200, gwBody, ["Content-Type": "application/json"])
            default:
                return (404, Data(), [:])
            }
        }

        // preferGateway == false: direct Gemini is tried first, hits 429, then transparently falls back to Gateway.
        let client = ImageGenClient(
            session: session,
            apiKey: { Self.geminiKey },
            gatewayAPIKey: { Self.gatewayKey },
            preferGateway: false
        )
        let result = try await client.generate(prompt: "crystal dragon", model: .balanced)
        #expect(result.data == png)
        #expect(result.provider == .vercelAIGateway)

        let requests = MockURLProtocol.requests(mockID)
        #expect(requests.count == 2)
        #expect(requests[0].url?.host == "generativelanguage.googleapis.com")
        #expect(requests[1].url?.host == "ai-gateway.vercel.sh")
    }

    @Test func directGemini429WithoutGatewayKeySurfacesActionableMessage() async throws {
        let quota429 = Data(#"{"error":{"code":429,"message":"You exceeded your current quota."}}"#.utf8)
        let (session, mockID) = MockURLProtocol.session { _ in
            (429, quota429, ["Content-Type": "application/json"])
        }
        let client = ImageGenClient(
            session: session,
            apiKey: { Self.geminiKey },
            gatewayAPIKey: { nil },
            preferGateway: false
        )
        do {
            _ = try await client.generate(prompt: "crystal dragon")
            Issue.record("Expected HTTP 429 failure when Gateway key is absent")
        } catch let error as ImageGenError {
            #expect(error == .http(429, "You exceeded your current quota."))
            let msg = try #require(error.errorDescription)
            #expect(msg.contains("Direct Gemini"))
            #expect(msg.contains("Vercel AI Gateway"))
            #expect(msg.contains("Settings (⌘,)"))
        }
        #expect(MockURLProtocol.requests(mockID).count == 1)
    }

    @Test func gatewayErrorsRedactSecretKeyAndReportAccurateDescriptions() async throws {
        let errorPayload = Data(#"{"error":{"message":"Unauthorized key \#(Self.gatewayKey) rejected"}}"#.utf8)
        let (session, _) = MockURLProtocol.session { _ in
            (401, errorPayload, ["Content-Type": "application/json"])
        }
        let client = ImageGenClient(
            session: session,
            apiKey: { throw ImageGenError.missingKey },
            gatewayAPIKey: { Self.gatewayKey },
            preferGateway: true
        )
        do {
            _ = try await client.generate(prompt: "koi")
            Issue.record("Expected gatewayHTTP 401")
        } catch let error as ImageGenError {
            #expect(error == .gatewayHTTP(401, "Unauthorized key [redacted] rejected"))
            let desc = try #require(error.errorDescription)
            #expect(desc.contains("Vercel AI Gateway rejected the API key (401)"))
            #expect(!desc.contains(Self.gatewayKey.prefix(10)))
        }

        let gw429 = try #require(ImageGenError.gatewayHTTP(429, "rate limited").errorDescription)
        #expect(gw429.contains("Vercel AI Gateway") && gw429.contains("rate limit"))
        #expect(gw429.hasSuffix(".") && !gw429.contains(".."))
    }

    @Test func gatewayCredentialStoreAndPreferenceStoreWorkLocally() throws {
        let savedItem = OSAllocatedUnfairLock<String?>(initialState: nil)
        let storage = AIGatewayCredentialStore.Storage(
            read: { savedItem.withLock { $0 } },
            write: { key in savedItem.withLock { $0 = key } },
            delete: { savedItem.withLock { $0 = nil } }
        )

        // Environment AI_GATEWAY_API_KEY takes precedence over saved local storage.
        let envStore = AIGatewayCredentialStore(
            environment: ["AI_GATEWAY_API_KEY": "  test-env-gateway-token  "],
            storage: storage
        )
        let resolvedEnv = try envStore.resolve()
        #expect(resolvedEnv.key == "test-env-gateway-token")
        #expect(resolvedEnv.source == .environment)
        #expect(AIGatewayCredentialSource.environment.label == "Environment (AI_GATEWAY_API_KEY)")

        // Local save, read, and forget.
        let localStore = AIGatewayCredentialStore(environment: [:], storage: storage)
        #expect(localStore.optionalKey() == nil)
        try localStore.save("  test-saved-gateway-token\n")
        #expect(try localStore.key() == "test-saved-gateway-token")
        #expect(localStore.cachedSource == .saved)
        localStore.forget()
        #expect(localStore.cachedSource == .missing)
        #expect(localStore.optionalKey() == nil)

        // Preference defaults to true and persists cleanly.
        let suite = "org.holodisc.test.gwpref.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ImageGenPreferenceStore.preferGateway(defaults: defaults) == true)
        ImageGenPreferenceStore.setPreferGateway(false, defaults: defaults)
        #expect(ImageGenPreferenceStore.preferGateway(defaults: defaults) == false)
    }

    @Test func designAgentDepth3DFallsBackToVercelAIGatewayOn429() async throws {
        // High-contrast white circle on black background so relief mesh builds cleanly.
        let width = 64, height = 64
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let dx = Double(x - width / 2)
                let dy = Double(y - height / 2)
                let bright: UInt8 = (dx * dx + dy * dy).squareRoot() < 18 ? 240 : 0
                let i = (y * width + x) * 4
                rgba[i] = bright; rgba[i + 1] = bright; rgba[i + 2] = bright; rgba[i + 3] = 255
            }
        }
        let ctx = try #require(CGContext(
            data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImg = try #require(ctx.makeImage())
        let png = try #require(DepthImageIO.pngData(cgImg))
        let gwBody = try Self.gatewayDataURIResponse(image: png)

        let (session, mockID) = MockURLProtocol.session { req in
            if req.url?.host == "generativelanguage.googleapis.com" {
                return (429, Data(#"{"error":{"message":"Quota exceeded"}}"#.utf8), [:])
            }
            if req.url?.host == "ai-gateway.vercel.sh" {
                return (200, gwBody, ["Content-Type": "application/json"])
            }
            return (404, Data(), [:])
        }

        let depthReq = DeferredAssetRequest.Depth3D(
            id: UUID(), name: "Solar Medallion", prompt: "carved sun medallion",
            studioHologramFraming: true, reliefDepth: 0.5, backgroundCutoff: 0.2,
            placement: .init(radiusMm: 41, angleDeg: 270, scale: 13), placeholderLayerID: nil
        )
        let client = DiscDesignAgentClient(
            geminiAPIKey: { Self.geminiKey },
            gatewayAPIKey: { Self.gatewayKey },
            preferGateway: false,
            session: session
        )
        let content = try await client.generateDepth3D(depthReq, resolution: 48)
        guard case .design2D(let bitmap, let settings) = content else {
            Issue.record("Expected design2D content after Gateway fallback"); return
        }
        let mesh = try DesignReliefImporter.reliefMesh(bitmap, settings: settings)
        #expect(mesh.triangleCount > 40 && mesh.isWatertight)
        #expect(MockURLProtocol.requests(mockID).map { $0.url?.host ?? "" }
            == ["generativelanguage.googleapis.com", "ai-gateway.vercel.sh"])
    }
}

// MARK: - Part 2: .cmcmagBA5 Media Preset & HOLODISC_CAL_V1 Diagnostic Pattern

@Suite("CMC Magnetics BA5 media preset & HOLODISC_CAL_V1 calibration diagnostic")
struct CMCMagBA5AndCalibrationDiagnosticTests {

    @Test func cmcmagBA5ParametersDefaultsAndSerializationRoundTrip() throws {
        // Exact fitted radii relative to Verbatim HTL from IMG_0818 polar analysis.
        #expect(BluRayMediaPreset.cmcmagBA5.innerRadiusMm == 23.986982)
        #expect(BluRayMediaPreset.cmcmagBA5.outerRadiusMm == 57.987900)
        #expect(BluRayMediaPreset.cmcmagBA5.rawValue == "cmcmagBA5")
        #expect(BluRayMediaPreset.allCases.contains(.cmcmagBA5))

        // Existing defaults remain safely on .verbatimHTL.
        #expect(DiscProject().mediaPreset == .verbatimHTL)
        #expect(DiscProject.starter().mediaPreset == .verbatimHTL)
        #expect(DiscProject.calibrationSpokes().mediaPreset == .verbatimHTL)

        // Spiral geometry spans exact r0..r1 across layer 0.
        let spiral = BluRaySpiralGeometry(preset: .cmcmagBA5)
        let start = spiral.point(atChannelBit: 0)
        #expect(abs(start.radiusMm - 23.986982) < 1e-9)
        let endBit = Double(BD.clustersPerLayer) * Double(BD.channelBitsPerRUB)
        let end = spiral.point(atChannelBit: endBit)
        #expect(abs(end.radiusMm - 57.987900) < 1e-6)
        #expect(abs(spiral.trackPitchUm - 0.32) < 0.01)

        // Codable JSON round-trip.
        let encoded = try JSONEncoder().encode(BluRayMediaPreset.cmcmagBA5)
        #expect(String(decoding: encoded, as: UTF8.self) == #""cmcmagBA5""#)
        #expect(try JSONDecoder().decode(BluRayMediaPreset.self, from: encoded) == .cmcmagBA5)

        // Full ProjectStore .holodisc package serialization round-trip.
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-cmcmagba5-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let packageURL = scratch.appending(path: "HOLODISC_CAL_V1.holodisc")
        let saved = try DiscProject.createCalibrationDiagnosticPackage(at: packageURL, preset: .cmcmagBA5, shearTrimDeg: 15.0)
        let loaded = try ProjectStore.load(from: packageURL).project
        #expect(loaded == saved)
        #expect(loaded.mediaPreset == .cmcmagBA5)
        #expect(loaded.spiralShearTrimDeg == 15.0)
        #expect(loaded.title == "HOLODISC_CAL_V1")
    }

    @Test func calibrationDiagnosticGeometrySpokesRingsLabelsAndISOPipeline() throws {
        let project = DiscProject.calibrationDiagnostic(preset: .cmcmagBA5)
        #expect(project.title == "HOLODISC_CAL_V1")
        #expect(project.mediaPreset == .cmcmagBA5)
        #expect(project.discSpan == .full)
        #expect(project.renderStyle == .crispHologram)
        #expect(project.views == 1)

        // Verify all 6 Vernier sectors & labels (-20, -10, 0, +10, +20, +30) are present.
        let sectors = DiscProject.calibrationDiagnosticVernierSectors
        #expect(sectors.map(\.shearDeg) == [-20, -10, 0, 10, 20, 30])
        #expect(sectors.map(\.label) == ["-20", "-10", "0", "+10", "+20", "+30"])

        let textLabels = Set(project.layers.compactMap { $0.textSpec?.text })
        #expect(textLabels.contains("HOLODISC_CAL_V1"))
        for label in ["-20", "-10", "0", "+10", "+20", "+30"] {
            #expect(textLabels.contains(label), "missing Vernier label \(label)")
        }

        // Every placed layer mesh must be non-empty, valid-indexed, finite, and watertight (for model3D).
        let placed = MultiviewProjector.placedMeshes(project)
        #expect(placed.count == project.layers.count)
        for (layer, mesh) in zip(project.layers, placed) {
            #expect(!mesh.isEmpty, "layer \(layer.name) mesh must not be empty")
            #expect(mesh.hasValidIndices, "layer \(layer.name) has invalid indices")
            #expect(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite },
                    "layer \(layer.name) has non-finite vertices")
            if layer.kind == .model3D {
                #expect(mesh.isWatertight, "model3D layer \(layer.name) must be watertight")
            }
        }

        // Verify 12 clock spokes (4 thicker cardinal spokes + 8 hour spokes).
        let cardinalLayer = try #require(project.layers.first { $0.name.contains("Cardinal Spokes") })
        let hourLayer = try #require(project.layers.first { $0.name.contains("Hour Spokes") })
        #expect(Set(cardinalLayer.arrayAnglesDeg.map { Int($0.rounded()) }) == Set([0, 90, 180, 270]))
        #expect(Set(hourLayer.arrayAnglesDeg.map { Int($0.rounded()) }) == Set([30, 60, 120, 150, 210, 240, 300, 330]))
        // Cardinal spokes are strictly wider than hour spokes.
        let cardinalWidth = cardinalLayer.localMesh().bounds.max.x - cardinalLayer.localMesh().bounds.min.x
        let hourWidth = hourLayer.localMesh().bounds.max.x - hourLayer.localMesh().bounds.min.x
        #expect(cardinalWidth > hourWidth * 1.5, "cardinal spokes (\(cardinalWidth)) must be thicker than hour spokes (\(hourWidth))")

        // Project onto HologramField and verify spokes, concentric target rings, and dark gaps.
        let field = MultiviewProjector.project(
            project,
            options: .init(radialBins: 160, angularBins: 720, rasterSize: 448)
        )
        #expect(field.meanCoverage > 0.05 && field.darkFieldRatio > 0.5)

        // All 12 straight clock spokes are lit at both inner (r = 29.5 mm) and mid-outer (r = 50.5 mm) radii.
        for k in 0..<12 {
            let deg = Double(k) * 30.0
            let rad = deg * .pi / 180.0
            #expect(field.sample(radiusMm: 29.5, thetaRad: rad).brightness > 0.5,
                    "spoke at \(deg)° should be lit at r = 29.5 mm")
            #expect(field.sample(radiusMm: 50.5, thetaRad: rad).brightness > 0.5,
                    "spoke at \(deg)° should be lit at r = 50.5 mm")
        }

        // All 5 concentric radius target rings (26, 33, 40, 47, 54 mm) are lit cleanly between spokes.
        for r in [26.0, 33.0, 40.0, 47.0, 54.0] {
            let sample = field.sample(radiusMm: r, thetaRad: 7.5 * .pi / 180.0)
            #expect(sample.brightness > 0.5, "target ring at r = \(r) mm should be lit at 7.5°")
        }

        // SVG rendering helper produces valid standalone SVG that rasterizes cleanly via DesignReliefImporter.
        let svg = DiscProject.calibrationDiagnosticSVG(preset: .cmcmagBA5)
        #expect(svg.contains("<svg") && svg.contains("</svg>"))
        #expect(svg.contains("HOLODISC_CAL_V1"))
        for label in ["-20", "-10", "0", "+10", "+20", "+30"] {
            #expect(svg.contains(">\(label)</text>"), "SVG missing Vernier label \(label)")
        }
        let svgBitmap = try DesignReliefImporter.loadBitmap(data: Data(svg.utf8), maxDimension: 256)
        #expect(svgBitmap.width == 256 && svgBitmap.height == 256)
        let svgMesh = try DesignReliefImporter.reliefMesh(svgBitmap, settings: ReliefSettings(resolution: 96))
        #expect(!svgMesh.isEmpty && svgMesh.hasValidIndices)

        // Verify HybridISOWriter + NEON ClusterStream accept the full-disc diagnostic cleanly.
        let writer = try HybridISOWriter(project: project, field: field)
        #expect(writer.plan.volumeId == "HOLODISC_CAL_V1")
        #expect(writer.plan.totalClusters == BD.clustersPerLayer)
        let stream = writer.makeClusterStream()
        let firstBatch = try #require(try stream.nextBatch(maxClusters: 4))
        #expect(firstBatch.clusterCount == 4 && firstBatch.byteCount == 4 * BD.payloadBytesPerCluster)
    }

    /// Helper: exact channel bit where `geom` hits `(radiusMm, targetThetaRad)` mod 2π.
    private func channelBit(on geom: BluRaySpiralGeometry, radiusMm: Double, targetThetaRad: Double) -> Double {
        let twoPi = 2.0 * Double.pi
        var normTarget = targetThetaRad.truncatingRemainder(dividingBy: twoPi)
        if normTarget < 0 { normTarget += twoPi }
        let approxTurns = ((radiusMm - geom.r0) / geom.b + normTarget) / twoPi
        let k = approxTurns.rounded()
        let exactR = geom.r0 + geom.b * (k * twoPi - normTarget)
        let arcMm = BluRaySpiralGeometry.primitive(exactR, b: geom.b) - geom.innerPrimitive
        return arcMm / BD.channelBitLengthMm
    }

    /// Measure the physical CW lean (degrees) of a Vernier tick layer when encoded with `encoderGeom`
    /// and physically written onto `physicalGeom`.
    private func physicalVernierTickLeanDeg(layer: DiscLayer,
                                            baseTickAngleDeg: Double,
                                            encoderGeom: BluRaySpiralGeometry,
                                            physicalGeom: BluRaySpiralGeometry) throws -> Double {
        let mesh = layer.placedMesh()
        let baseRad = baseTickAngleDeg * .pi / 180.0
        let twoPi = 2.0 * Double.pi

        func designCenterThetaRad(nearRadius targetR: Double) -> Double? {
            var sumOffset = 0.0
            var count = 0
            for p in mesh.positions {
                let r = hypot(Double(p.x), Double(p.y))
                guard abs(r - targetR) < 0.6 else { continue }
                let theta = atan2(Double(p.y), Double(p.x))
                let delta = wrapCentered(theta - baseRad, twoPi)
                // Isolate the specific tick near `baseTickAngleDeg` (ticks are 30° apart).
                guard abs(delta) < 10.0 * .pi / 180.0 else { continue }
                sumOffset += delta
                count += 1
            }
            guard count > 0 else { return nil }
            return baseRad + sumOffset / Double(count)
        }

        let thetaLoDesign = try #require(designCenterThetaRad(nearRadius: 35.0))
        let thetaHiDesign = try #require(designCenterThetaRad(nearRadius: 45.0))

        // Encode both points onto channel bits using `encoderGeom`, then land them on `physicalGeom`.
        let bitLo = channelBit(on: encoderGeom, radiusMm: 35.0, targetThetaRad: thetaLoDesign)
        let bitHi = channelBit(on: encoderGeom, radiusMm: 45.0, targetThetaRad: thetaHiDesign)
        let (_, thLoPhys) = physicalGeom.point(atChannelBit: bitLo)
        let (_, thHiPhys) = physicalGeom.point(atChannelBit: bitHi)

        let dThetaPhys = wrapCentered(thHiPhys - thLoPhys, twoPi)
        // Observed CW lean convention from BDParams: tan(S) = -rRef * dTheta / Δr.
        return atan(-(40.0 * dThetaPhys) / 10.0) * 180.0 / .pi
    }

    @Test(arguments: [-20.0, -10.0, 0.0, 10.0, 20.0, 30.0])
    func vernierShearSignMatchesPhysicalSpiralWarpAcrossAllSixSectors(trueSpindleWarpDeg: Double) throws {
        // Burn HOLODISC_CAL_V1 with nominal 0° trim onto a physical disc whose true CW warp is `trueSpindleWarpDeg`.
        let project = DiscProject.calibrationDiagnostic(preset: .cmcmagBA5, shearTrimDeg: 0)
        let encoderGeom = BluRaySpiralGeometry(preset: .cmcmagBA5, shearTrimDeg: 0)
        let physicalGeom = BluRaySpiralGeometry(preset: .cmcmagBA5, shearTrimDeg: trueSpindleWarpDeg)

        var bestSectorShear: Double?
        var bestAbsLean = Double.infinity

        for sector in DiscProject.calibrationDiagnosticVernierSectors {
            let layer = try #require(project.layers.first { $0.name == "Vernier \(sector.label)° Ticks" })
            let tickAngle = try #require(sector.tickAnglesDeg.first)
            let leanDeg = try physicalVernierTickLeanDeg(
                layer: layer,
                baseTickAngleDeg: tickAngle,
                encoderGeom: encoderGeom,
                physicalGeom: physicalGeom
            )
            if abs(leanDeg) < bestAbsLean {
                bestAbsLean = abs(leanDeg)
                bestSectorShear = sector.shearDeg
            }
            if abs(sector.shearDeg - trueSpindleWarpDeg) < 1e-6 {
                #expect(abs(leanDeg) < 0.75,
                        "sector \(sector.label)° should stand dead radial on a \(trueSpindleWarpDeg)° warped disc (got \(leanDeg)°)")
            }
        }
        #expect(bestSectorShear == trueSpindleWarpDeg,
                "straightest Vernier sector on \(trueSpindleWarpDeg)° warped disc must be \(trueSpindleWarpDeg)° (got \(String(describing: bestSectorShear)))")
    }
}
