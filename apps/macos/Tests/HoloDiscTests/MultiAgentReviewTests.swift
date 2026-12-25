import Foundation
import HoloDiscCore
import Testing

/// Deterministic mock CLI runner for testing Antigravity, Codex, and Claude subscription workflows
/// without spawning real network tools.
private final class MockAgentProcessRunner: AgentProcessRunner, @unchecked Sendable {
    struct RecordedCall: Sendable {
        let executablePath: String
        let arguments: [String]
    }

    private let lock = NSLock()
    private var _calls: [RecordedCall] = []
    private let handler: @Sendable (String, [String]) -> AgentProcessOutput

    init(handler: @escaping @Sendable (String, [String]) -> AgentProcessOutput) {
        self.handler = handler
    }

    var calls: [RecordedCall] { lock.withLock { _calls } }

    func run(
        executablePath: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        stdinText: String?,
        timeoutSeconds: Double
    ) async throws -> AgentProcessOutput {
        lock.withLock { _calls.append(RecordedCall(executablePath: executablePath, arguments: arguments)) }
        let out = handler(executablePath, arguments)
        // If Codex `-o <file>` was requested and exitCode == 0, write stdout to that file too.
        if out.exitCode == 0, let oIdx = arguments.firstIndex(of: "-o"), oIdx + 1 < arguments.count {
            try? out.stdout.write(toFile: arguments[oIdx + 1], atomically: true, encoding: .utf8)
        }
        return out
    }
}

@Suite("Multi-Agent Review & Subscription Connections")
struct MultiAgentReviewTests {

    @Test("Auth parsers decode Claude, Codex, and Antigravity subscription status cleanly")
    func authStatusParsers() {
        let claudeJSON = """
        {"loggedIn": true, "authMethod": "claude.ai", "subscriptionType": "max", "planTier": "max_5x"}
        """
        let claudeOK = AgentSubscriptionManager.parseClaudeAuthStatus(
            output: AgentProcessOutput(exitCode: 0, stdout: claudeJSON, stderr: ""),
            executablePath: "/usr/local/bin/claude"
        )
        #expect(claudeOK.isConnected)
        #expect(claudeOK.badgeText == "Connected · Max")

        let claudeOut = AgentSubscriptionManager.parseClaudeAuthStatus(
            output: AgentProcessOutput(exitCode: 1, stdout: "{\"loggedIn\": false}", stderr: ""),
            executablePath: "/usr/local/bin/claude"
        )
        #expect(!claudeOut.isConnected)

        let codexOK = AgentSubscriptionManager.parseCodexLoginStatus(
            output: AgentProcessOutput(exitCode: 0, stdout: "Logged in using ChatGPT\n", stderr: ""),
            executablePath: "/usr/local/bin/codex"
        )
        #expect(codexOK.isConnected)
        #expect(codexOK.badgeText == "Connected · ChatGPT")

        let agyRaw = "\r⠋ Fetching usage...\rQuota:\nGemini Models Weekly Limit Remaining 45%\n"
        let agyOK = AgentSubscriptionManager.parseAntigravityStatus(
            output: AgentProcessOutput(exitCode: 0, stdout: agyRaw, stderr: ""),
            executablePath: "/usr/local/bin/agy"
        )
        #expect(agyOK.isConnected)
        #expect(agyOK.badgeText.contains("45%"))
    }

    @Test("AgentSubscriptionStore isolates preferences in HOLODISC_SUPPORT_DIR")
    func subscriptionStorePersistence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-sub-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AgentSubscriptionStore(environment: [HoloDiscPaths.overrideEnvironmentKey: dir.path])
        let cfg = AgentSubscriptionConfig(
            enabledForReview: false,
            modelOverride: "opus",
            customExecutablePath: "/opt/custom/claude"
        )
        store.save(cfg, for: .claude)

        let reloaded = AgentSubscriptionStore(environment: [HoloDiscPaths.overrideEnvironmentKey: dir.path])
        #expect(reloaded.config(for: .claude) == cfg)
        #expect(reloaded.config(for: .codex).enabledForReview == true)
    }

    @Test("A saved older model moves to the current one", arguments: [
        (AgentSubscriptionProvider.codex, "gpt-6.2-astra", "gpt-6.3-astra"), (.codex, "gpt-6.2-sol", "gpt-6.2-sol"),
        (.claude, "claude-sonnet-5-5", "claude-sonnet-5-6"), (.claude, "claude-opus-5-5", "claude-opus-5-6"),
        (.claude, "claude-fable-5-2", "claude-fable-5-2"), (.claude, "", ""),
    ])
    func savedModelMovesToTheCurrentOne(_ provider: AgentSubscriptionProvider, _ old: String, _ new: String) {
        let url = FileManager.default.temporaryDirectory.appending(path: "holodisc-models-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AgentSubscriptionStore(fileURL: url)
        store.save(AgentSubscriptionConfig(modelOverride: old), for: provider)
        #expect(store.config(for: provider).modelOverride == new)
        #expect(store.allConfigs()[provider]?.modelOverride == new)
        #expect(provider.normalizedModelOverride(old) == new && provider.modelChoices.contains { $0.id == new })
        #expect(provider.modelChoices.first?.id == "")
    }

    @Test("HologramReviewRenderer generates valid multi-angle and anaglyph/depth PNG pack")
    func nativeReviewPackRendering() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-pack-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let project = DiscProject.starter()
        let field = MultiviewProjector.project(project, options: .interactive)
        let pack = try HologramReviewRenderer.renderReviewPack(
            project: project,
            field: field,
            outputDirectory: dir,
            panelSize: 220
        )

        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        #expect(Array(pack.opticalMultiAnglePNG.prefix(4)) == pngMagic)
        #expect(Array(pack.anaglyphDepthPNG.prefix(4)) == pngMagic)
        #expect(FileManager.default.fileExists(atPath: pack.opticalMultiAngleURL.path))
        #expect(FileManager.default.fileExists(atPath: pack.anaglyphDepthURL.path))
        #expect(pack.metrics.layerCount == project.layers.count)
        #expect(pack.metrics.darkSpacePercent >= 0 && pack.metrics.darkSpacePercent <= 100)
    }

    @Test("MultiAgentReviewer fans out across Antigravity, Codex, and Claude and synthesizes consensus")
    func parallelMultiAgentConsensus() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-council-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create tiny fake executable shims so `resolveExecutable` finds all 3 CLIs.
        let binDir = dir.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        for p in AgentSubscriptionProvider.allCases {
            let exe = binDir.appending(path: p.executableName)
            try "#!/bin/sh\nexit 0\n".write(to: exe, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        }

        let store = AgentSubscriptionStore(fileURL: dir.appending(path: "subs.json"))
        store.save(AgentSubscriptionConfig(enabledForReview: true, modelOverride: "opus"), for: .claude)

        let runner = MockAgentProcessRunner { execPath, _ in
            let name = URL(fileURLWithPath: execPath).lastPathComponent
            switch name {
            case "agy":
                return AgentProcessOutput(
                    exitCode: 0,
                    stdout: """
                    ```json
                    {"decision":"GO","score":9.0,"summary":"Clean radial balance and depth.","strengths":["Sharp rim text"],"blockers":[],"improvements":["Slightly wider dark halo"],"suggestedDesignPrompt":""}
                    ```
                    """,
                    stderr: ""
                )
            case "codex":
                return AgentProcessOutput(
                    exitCode: 0,
                    stdout: """
                    {"decision":"GO","score":8.5,"summary":"Good stereo fusion across views.","strengths":["Clean hub keep-out"],"blockers":[],"improvements":["Slightly wider dark halo"],"suggestedDesignPrompt":""}
                    """,
                    stderr: ""
                )
            default: // claude
                return AgentProcessOutput(
                    exitCode: 0,
                    stdout: """
                    {"decision":"NO-GO","score":6.5,"summary":"Inner ring sits too close to hub.","strengths":["Strong contrast"],"blockers":["Inner crest clips 24 mm hub ring"],"improvements":["Increase inner margin by 2 mm"],"suggestedDesignPrompt":"Move inner crest outward to radiusMm 32"}
                    """,
                    stderr: ""
                )
            }
        }

        let manager = AgentSubscriptionManager(
            store: store,
            runner: runner,
            environment: ["PATH": binDir.path],
            homeDirectory: dir.path
        )
        let project = DiscProject.starter()
        let field = MultiviewProjector.project(project, options: .interactive)
        let pack = try HologramReviewRenderer.renderReviewPack(
            project: project,
            field: field,
            outputDirectory: dir.appending(path: "pack", directoryHint: .isDirectory),
            panelSize: 160
        )

        let reviewer = MultiAgentReviewer(subscriptions: manager, chatGPT: nil, geminiAPIKey: nil)
        let results = await reviewer.review(
            pack: pack,
            reviewers: [.subscription(.antigravity), .subscription(.codex), .subscription(.claude)],
            focusNote: "Check hub clearance"
        )

        #expect(results.count == 3)
        let verdicts = try ReviewAgentKind.allOrdered.compactMap { kind -> AgentReviewVerdict? in
            guard let r = results[kind] else { return nil }
            return try r.get()
        }
        #expect(verdicts.count == 3)

        let consensus = CouncilConsensus.synthesize(from: verdicts)
        #expect(consensus.decision == .noGo)
        #expect(consensus.goCount == 2)
        #expect(consensus.noGoCount == 1)
        #expect(consensus.averageScore == 8.0)
        #expect(consensus.mergedBlockers == ["Inner crest clips 24 mm hub ring"])
        // Duplicate improvement across Antigravity and Codex is deduplicated.
        #expect(consensus.mergedImprovements.count == 2)
        #expect(consensus.suggestedFixPrompt?.contains("Inner crest clips 24 mm hub ring") == true)

        // Verify provider-specific CLI flags were passed cleanly.
        let codexCall = runner.calls.first { $0.executablePath.hasSuffix("/codex") }
        #expect(codexCall?.arguments.contains("-i") == true)
        #expect(codexCall?.arguments.contains("--output-schema") == true)

        let claudeCall = runner.calls.first { $0.executablePath.hasSuffix("/claude") }
        #expect(claudeCall?.arguments.contains("--allowedTools") == true)
        #expect(claudeCall?.arguments.contains("--model") == true)
        #expect(claudeCall?.arguments.contains("opus") == true)

        let agyCall = runner.calls.first { $0.executablePath.hasSuffix("/agy") }
        let agyArgs = agyCall?.arguments ?? []
        let printIdx = agyArgs.firstIndex(of: "--print")
        #expect(printIdx != nil)
        if let printIdx {
            #expect(printIdx + 1 == agyArgs.count - 1, "`--print` must immediately precede the prompt argument")
            #expect(!agyArgs[printIdx + 1].hasPrefix("-"))
        }
        #expect(agyArgs.contains("--add-dir"))
    }

    @Test("DiscDesignAgentClient can route planning turns through a connected subscription CLI")
    func designAgentRoutesViaSubscription() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-sub-design-\(UUID().uuidString)", directoryHint: .isDirectory)
        let binDir = dir.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let exe = binDir.appending(path: "claude")
        try "#!/bin/sh\nexit 0\n".write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)

        let runner = MockAgentProcessRunner { _, _ in
            AgentProcessOutput(
                exitCode: 0,
                stdout: """
                {"summary":"Added a curved title.","operations":[{"op":"addCurvedText","name":"Title","text":"COSMO","arc":"top","radiusMm":50}]}
                """,
                stderr: ""
            )
        }
        let manager = AgentSubscriptionManager(
            store: AgentSubscriptionStore(fileURL: dir.appending(path: "subs.json")),
            runner: runner,
            environment: ["PATH": binDir.path],
            homeDirectory: dir.path
        )
        let client = DiscDesignAgentClient(
            subscriptions: manager,
            isSubscriptionConnected: { $0 == .claude },
            geminiAPIKey: { throw DiscDesignAgentError.geminiKeyMissing }
        )
        let turn = try await client.plan(
            prompt: "Add COSMO curved title at top",
            snapshot: DiscProjectSnapshot(DiscProject.starter()),
            backend: .auto
        )
        #expect(turn.backend == .claude)
        #expect(turn.plan.operations.count == 1)
    }

    @Test("Agent full design toolset: 3D stereo controls, duplicate/mirror/reorder, viewing setup, and visual analysis")
    func fullAgentToolsetAndVisualAnalysis() async throws {
        var project = DiscProject.starter()
        let planJSON = """
        {
          "summary": "Configured stereo hologram with dual-state layers and BD Wide Stereo viewing.",
          "operations": [
            { "op": "setProject", "title": "COSMO_STEREO", "renderStyle": "stereoParallax3D", "stereoViewPreset": "continuousFullBand8", "viewingPreset": "bdWideStereo", "clearExisting": true },
            { "op": "addShape", "name": "Hero Star", "shape": "star", "radiusMm": 42, "angleDeg": 90, "scale": 10, "zOffsetMm": 3.5, "yaw3DDeg": 15, "pitch3DDeg": -10, "spectralTint": "neutral", "stereoViewMask": "0xFF" },
            { "op": "duplicateLayer", "layerName": "Hero Star", "newName": "Warm Aura", "angleDeg": 90, "zOffsetMm": 1.2, "spectralTint": "prismMotion", "stereoViewMask": "0x03" },
            { "op": "duplicateLayer", "layerName": "Hero Star", "newName": "Cool Aura", "angleDeg": 270, "zOffsetMm": -2.0, "spectralTint": "prismMotion", "stereoViewMask": "0xC0" },
            { "op": "mirrorLayer", "layerName": "Hero Star" },
            { "op": "reorderLayer", "layerName": "Cool Aura", "position": "back" }
          ]
        }
        """
        let plan = try DiscDesignPlan.decode(from: planJSON)
        let report = DiscDesignEngine.apply(plan, to: &project)

        #expect(report.didChange)
        #expect(report.viewingPreset == .bdWideStereo)
        #expect(project.renderStyle == .stereoParallax3D)
        #expect(project.stereoViewPreset == .continuousFullBand8)
        #expect(project.layers.count == 3)
        #expect(project.layers[0].name == "Cool Aura")
        #expect(project.layers[0].stereoViewMask == 0xC0)
        #expect(project.layers[0].zOffsetMm == -2.0)

        let warm = try #require(project.layers.first { $0.name == "Warm Aura" })
        #expect(warm.stereoViewMask == 0x03)
        #expect(warm.spectralTint == .prismMotion)

        let hero = try #require(project.layers.first { $0.name == "Hero Star" })
        #expect(hero.zOffsetMm == 3.5)
        #expect(hero.yaw3DDeg == 15)
        #expect(hero.pitch3DDeg == -10)

        // Verify Hans Chiu viewing presets configure expected lamp/eye geometry.
        var bench = DiscRenderSettings()
        ViewingConfigurationPreset.bdWideStereo.apply(to: &bench)
        #expect(bench.lightAzimuthDeg == 0)
        #expect(abs(bench.lightElevationDeg - 28.1) < 0.2)
        #expect(ViewingConfigurationPreset.bdWideStereo.showsBowtieGuide)

        var turntable = DiscRenderSettings()
        ViewingConfigurationPreset.bdTurntable360.apply(to: &turntable)
        #expect(abs(turntable.lightAzimuthDeg - 178) < 1)
        #expect(!ViewingConfigurationPreset.bdTurntable360.showsBowtieGuide)

        var nearAxis = DiscRenderSettings()
        ViewingConfigurationPreset.bdNearAxis360.apply(to: &nearAxis)
        #expect(nearAxis.lightElevationDeg >= 75)
        #expect(!ViewingConfigurationPreset.bdNearAxis360.showsBowtieGuide)
        #expect(ViewingConfigurationPreset.bdNearAxis360.viewingGuide.contains("rotation axis"))
    }

    @Test("GaussianSplatImporter loads 3DGS .ply and .splat files into printable hologram meshes")
    func gaussianSplatImportAndProjection() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-splat-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Synthetic 32-byte-per-record `.splat` file (24 valid splats + 2 transparent floaters + 1 far outlier).
        var splatBytes = Data()
        func appendSplat(x: Float, y: Float, z: Float, s: Float, r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let vals: [UInt32] = [x.bitPattern.littleEndian, y.bitPattern.littleEndian, z.bitPattern.littleEndian,
                                  s.bitPattern.littleEndian, s.bitPattern.littleEndian, s.bitPattern.littleEndian]
            vals.withUnsafeBytes { splatBytes.append(contentsOf: $0) }
            splatBytes.append(contentsOf: [r, g, b, a, 255, 128, 128, 128])
        }
        for i in 0..<24 {
            let ang = Float(i) / 24.0 * 2 * .pi
            appendSplat(x: cos(ang), y: sin(ang), z: 0.2 * sin(ang * 2), s: 0.12, r: 230, g: 230, b: 230, a: 230)
        }
        appendSplat(x: 0, y: 0, z: 0, s: 0.1, r: 255, g: 255, b: 255, a: 10)     // transparent — filtered out
        appendSplat(x: 900, y: 900, z: 900, s: 0.1, r: 255, g: 255, b: 255, a: 240) // outlier — trimmed

        let splatURL = dir.appending(path: "test_sculpture.splat")
        try splatBytes.write(to: splatURL)
        #expect(ModelImporter.canImport(splatURL))
        #expect(GaussianSplatImporter.isGaussianSplatFile(splatURL))

        let splatMesh = try ModelImporter.load(splatURL)
        #expect(splatMesh.triangleCount >= 40)
        #expect(abs(splatMesh.bounds.max.x) <= 1.05 && abs(splatMesh.bounds.min.x) <= 1.05)

        // 2. Synthetic binary little-endian 3DGS `.ply` file (Polycam / Luma / Postshot layout).
        let header = """
        ply
        format binary_little_endian 1.0
        element vertex 12
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        property float opacity
        property float scale_0
        property float scale_1
        property float scale_2
        property float rot_0
        property float rot_1
        property float rot_2
        property float rot_3
        end_header
        """
        var plyBytes = Data((header + "\n").utf8)
        for i in 0..<12 {
            let a = Float(i) / 12.0 * 2 * .pi
            let row: [Float] = [cos(a), sin(a), 0.15 * cos(a), 1.2, 1.1, 1.0, 2.5, -2.1, -2.1, -3.5, 1, 0, 0, 0]
            for v in row {
                var le = v.bitPattern.littleEndian
                withUnsafeBytes(of: &le) { plyBytes.append(contentsOf: $0) }
            }
        }
        let plyURL = dir.appending(path: "test_3dgs.ply")
        try plyBytes.write(to: plyURL)
        #expect(GaussianSplatImporter.isGaussianSplatFile(plyURL))

        let plyMesh = try ModelImporter.load(plyURL)
        #expect(plyMesh.triangleCount == 24)

        // 3. Project the imported Gaussian splat onto a hologram field and confirm lit diffraction cells!
        var proj = DiscProject.starter()
        proj.layers = [DiscLayer(name: "Splat Hero", content: .model3D(plyMesh), radiusMm: 41, angleDeg: 90, scale: 12)]
        let field = MultiviewProjector.project(proj, options: .interactive)
        #expect(field.activeOuterRadiusMm() != nil)
        #expect(field.meanCoverage > 0)
    }
}
