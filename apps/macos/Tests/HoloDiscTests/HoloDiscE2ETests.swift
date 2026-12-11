import CoreGraphics
import Foundation
import Testing
@testable import HoloDiscCore

/// End-to-end tests exercising every major HoloDisc subsystem without requiring
/// private credentials, third-party secret managers, or a physical optical drive.
@Suite("HoloDisc Open-Source E2E")
struct HoloDiscE2ETests {
    private static func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-e2e-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Local 0600 Secret Storage & Isolation

    @Test func localSecretStoreEnforces0600AndSupportDirIsolation() throws {
        let dir = try Self.makeTempDir("secrets")
        defer { try? FileManager.default.removeItem(at: dir) }

        let env = ["HOLODISC_SUPPORT_DIR": dir.path]
        let expectedFile = HoloDiscPaths.credentialsFile(environment: env)
        #expect(expectedFile.path == dir.appending(path: "credentials.json").path)

        let store = LocalSecretStore(environment: env)
        try store.write("  test-gemini-token\n", forKey: ImageGenCredentialStore.storageKey)
        try store.write("test-meshy-token", forKey: MeshyCredentialStore.storageKey)
        try store.write("test-gateway-token", forKey: AIGatewayCredentialStore.storageKey)

        // File exists with strict owner-only 0600 permissions.
        let attrs = try FileManager.default.attributesOfItem(atPath: expectedFile.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // All credential stores read back cleanly from the isolated file, and env vars override local storage.
        let gemini = ImageGenCredentialStore(environment: env, secretStore: store)
        #expect(try gemini.resolve().source == .saved)
        #expect(try gemini.key() == "test-gemini-token")

        let designGemini = GeminiCredentialStore(environment: env, secretStore: store)
        #expect(try designGemini.resolve().source == .saved)
        #expect(try designGemini.key() == "test-gemini-token")

        let envOverride = GeminiCredentialStore(
            environment: ["HOLODISC_SUPPORT_DIR": dir.path, "GEMINI_API_KEY": "env-wins"],
            secretStore: store
        )
        let resolvedEnv = try envOverride.resolve()
        #expect(resolvedEnv.key == "env-wins" && resolvedEnv.source == .environment)

        let meshy = MeshyCredentialStore(environment: env, secretStore: store)
        #expect(try meshy.key() == "test-meshy-token")

        let gateway = AIGatewayCredentialStore(environment: env, secretStore: store)
        #expect(try gateway.key() == "test-gateway-token")

        // ChatGPT session store persists host ID + JSON payloads in the same isolated file.
        let chatStore = ChatGPTPlanStore(fileURL: expectedFile)
        try chatStore.save("urn:uuid:test-host-id", account: "host-id")
        #expect(try chatStore.read(String.self, account: "host-id") == "urn:uuid:test-host-id")
        chatStore.delete(account: "host-id")
        #expect(try chatStore.read(String.self, account: "host-id") == nil)

        // Forgetting removes every secret cleanly.
        gemini.forget()
        meshy.forget()
        gateway.forget()
        #expect(!FileManager.default.fileExists(atPath: expectedFile.path))
    }

    // MARK: - 2. Multi-Layer 3D Stereo Composition + Depth Relief + Project Round-Trip

    @Test func stereoMultiTintCompositionProjectSaveAndReloadE2E() throws {
        let dir = try Self.makeTempDir("project")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build a synthetic depth map and sculpt a relief mesh.
        let w = 48, h = 48
        var depthVals = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let dx = (Float(x) - Float(w - 1) * 0.5) / Float(w * 2 / 5)
                let dy = (Float(y) - Float(h - 1) * 0.5) / Float(h * 2 / 5)
                let r2 = dx * dx + dy * dy
                depthVals[y * w + x] = r2 < 1 ? sqrt(max(0, 1 - r2)) : 0
            }
        }
        let depthMap = DepthMap(width: w, height: h, inverseDepth: depthVals)
        var reliefSettings = DepthReliefSettings()
        reliefSettings.resolution = 96
        reliefSettings.backgroundCutoff = 0.08
        let reliefMesh = try DepthReliefBuilder.buildMesh(depthMap, settings: reliefSettings)
        #expect(reliefMesh.triangleCount > 100)

        var project = DiscProject()
        project.title = "E2E Stereo Showcase"
        project.renderStyle = .stereoParallax3D
        project.stereoViewPreset = .continuousFullBand8
        project.discSpan = .quickRing
        project.mediaPreset = .cmcmagBA5
        project.spiralShearTrimDeg = -3.0

        // Layer 1: Background multi-tint parametric shape.
        var bg = DiscLayer(name: "Halo", content: .model3D(ParametricShape.torus.mesh))
        bg.radiusMm = 40
        bg.scale = 12
        bg.zOffsetMm = -6.0
        bg.spectralTint = .prismSolar
        bg.symmetryMode = .radial
        bg.repeatCount = 6

        // Layer 2: Foreground depth relief mesh.
        var hero = DiscLayer(name: "Dome Relief", content: .model3D(reliefMesh))
        hero.radiusMm = 40
        hero.angleDeg = 90
        hero.scale = 18
        hero.zOffsetMm = 6.0
        hero.spectralTint = .neutral

        // Layer 3: Curved 3D text.
        let textLayer = DiscLayer(
            name: "Title",
            content: .curvedText3D(CurvedTextSpec(text: "HOLODISC E2E", fontSizeMm: 4.5))
        )
        project.layers = [bg, hero, textLayer]

        // Save and reload via ProjectStore.
        let pkgURL = dir.appending(path: "Showcase.\(ProjectStore.fileExtension)", directoryHint: .isDirectory)
        try ProjectStore.save(project, to: pkgURL)
        let loaded = try ProjectStore.load(from: pkgURL)
        #expect(loaded.project.title == "E2E Stereo Showcase")
        #expect(loaded.project.layers.count == 3)
        #expect(loaded.project.renderStyle == .stereoParallax3D)
        #expect(loaded.project.stereoViewPreset == .continuousFullBand8)
        #expect(loaded.project.spiralShearTrimDeg == -3.0)

        // Project into optical field and verify overflow-safe UInt16 pattern table + tilt evaluation.
        let field = MultiviewProjector.project(
            loaded.project,
            options: .init(radialBins: 120, angularBins: 360)
        )
        #expect(field.radialBins == 120 && field.angularBins == 360)
        #expect((field.activeOuterRadiusMm() ?? 0) > BD.innerRadiusMm)
        let anim = try #require(field.animation)
        #expect(anim.patternWeights.count > 0 && anim.patternWeights.count <= Int(UInt16.max))

        let leftView = field.evaluated(atTiltDeg: loaded.project.stereoEyePreviewTiltDeg().left)
        let rightView = field.evaluated(atTiltDeg: loaded.project.stereoEyePreviewTiltDeg().right)
        #expect(leftView.brightness.contains { $0 > 0.05 })
        #expect(rightView.brightness.contains { $0 > 0.05 })
    }

    // MARK: - 3. Hybrid Playable Data ISO + Virtual BD-R Dry-Run Burn

    @Test func hybridPlayableISOAndVirtualBurnCompleteEndToEnd() async throws {
        let dir = try Self.makeTempDir("hybrid-burn")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create real payload files to pack into the playable ISO-9660 + Joliet filesystem.
        let noteURL = dir.appending(path: "LINER_NOTES.TXT")
        let trackURL = dir.appending(path: "01_DEMO_TRACK.BIN")
        let notePayload = Data("HoloDisc E2E hybrid playable disc verification.\n".utf8)
        let trackPayload = Data((0..<8192).map { UInt8(($0 * 37) & 0xFF) })
        try notePayload.write(to: noteURL)
        try trackPayload.write(to: trackURL)

        var project = DiscProject()
        project.title = "HOLODISC_MIX"
        project.renderStyle = .crispHologram
        project.discSpan = .quickRing
        project.mediaPreset = .verbatimHTL
        project.layers = [
            DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh)),
        ]
        project.mediaFiles = [
            MediaFile(url: noteURL, discPath: "LINER/LINER_NOTES.TXT", sizeBytes: Int64(notePayload.count)),
            MediaFile(url: trackURL, discPath: "AUDIO/01_DEMO_TRACK.BIN", sizeBytes: Int64(trackPayload.count)),
        ]

        let field = MultiviewProjector.project(project, options: .init(radialBins: 64, angularBins: 180))
        let writer = try HybridISOWriter(project: project, field: field)
        #expect(writer.plan.totalClusters > 0)
        let mediaEndLBA = try #require(writer.plan.mediaEndLBA)
        #expect(mediaEndLBA > writer.plan.dataStartLBA)

        // Verify ISO-9660 Primary Volume Descriptor at sector 16 carries CD001 signature and volume label.
        let pvd = try #require(writer.metadataSector(16))
        #expect(pvd[0] == 1)
        #expect(String(bytes: pvd[1...5], encoding: .ascii) == "CD001")
        let vol = String(bytes: pvd[40..<72], encoding: .ascii)?.trimmingCharacters(in: .whitespaces)
        #expect(vol == "HOLODISC_MIX")

        // Stream the data clusters and confirm our playable payload bytes are embedded verbatim.
        let stream = writer.makeClusterStream()
        var collected = Data()
        let mediaClusters = (mediaEndLBA / BD.sectorsPerCluster) + 2
        let inspectClusters = min(mediaClusters, writer.plan.totalClusters)
        for _ in 0..<inspectClusters {
            if let cluster = try stream.next() {
                collected.append(cluster.bytes)
            }
        }
        #expect(collected.range(of: notePayload) != nil, "LINER_NOTES.TXT payload must appear in hybrid ISO")
        #expect(collected.range(of: trackPayload) != nil, "01_DEMO_TRACK.BIN payload must appear in hybrid ISO")

        // Burn a compact ISO end-to-end via the Virtual BD-R burner.
        let isoURL = dir.appending(path: "e2e_quick.iso")
        let miniData = Data(repeating: 0xA5, count: BD.payloadBytesPerCluster * 4)
        try miniData.write(to: isoURL)

        let burner = OpticalBurner()
        let probe = try await burner.probe(.virtualDryRun)
        #expect(probe.ready && probe.isBlank)

        var stages: [BurnStage] = []
        for await progress in await burner.burn(.isoFile(isoURL), drive: .virtualDryRun, speed: .x4) {
            stages.append(progress.stage)
        }
        #expect(stages.contains(.completed), "Virtual dry-run burn should reach .completed")
    }

    // MARK: - 4. Zoetrope Decal Export (PDF + 600 DPI Direct-to-Disc PNG)

    @Test func zoetropeDecalPDFAndPNGExportE2E() throws {
        var config = ZoetropeDecalConfig()
        config.title = "E2E Spin Test"
        config.frameCount = 12

        let pdf = try ZoetropeDecalRenderer.renderPDFData(config: config)
        #expect(pdf.count > 1_000)
        #expect(String(decoding: pdf.prefix(5), as: UTF8.self) == "%PDF-")

        let png = try ZoetropeDecalRenderer.renderDirectDiscPNGData(config: config)
        #expect(png.count > 5_000)
        #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    // MARK: - 5. AI Disc Designer Default Gemini Model & Plan Application

    @Test func designAgentUsesGemini35FlashLiteAndAppliesPlanE2E() async throws {
        #expect(DiscDesignAgentClient.defaultGeminiModel == "gemini-3.5-flash-lite")

        let planJSON = """
        {
          "summary": "Built stereo ring showcase",
          "operations": [
            {"op": "setDisc", "title": "Prism Ring", "renderStyle": "stereoParallax3D"},
            {"op": "addShape", "name": "Crystal", "shape": "crystal", "radiusMm": 40, "scale": 10, "symmetryMode": "radial", "repeatCount": 6},
            {"op": "addCurvedText", "name": "Rim Title", "text": "HOLODISC", "arc": "top", "radiusMm": 51}
          ]
        }
        """
        let envelope = try JSONSerialization.data(withJSONObject: [
            "candidates": [[
                "content": ["parts": [["text": planJSON]]],
                "finishReason": "STOP",
            ]],
        ])

        let (session, mockID) = MockURLProtocol.session { _ in
            (200, envelope, ["Content-Type": "application/json"])
        }
        let client = DiscDesignAgentClient(geminiAPIKey: { "e2e-gemini-key" }, session: session)
        var project = DiscProject()
        let turn = try await client.plan(
            prompt: "Make a stereo crystal ring",
            snapshot: DiscProjectSnapshot(project),
            backend: .gemini
        )

        #expect(turn.model == "gemini-3.5-flash-lite")
        let req = try #require(MockURLProtocol.requests(mockID).first)
        #expect(req.url?.absoluteString.contains("gemini-3.5-flash-lite:generateContent") == true)

        let outcome = DiscDesignEngine.apply(turn.plan, to: &project)
        #expect(outcome.didChange)
        #expect(outcome.addedLayerIDs.count == 2)
        #expect(project.title == "Prism Ring")
        #expect(project.renderStyle == .stereoParallax3D)
        #expect(project.layers.count == 2)
    }
}
