import Foundation
import Testing
@testable import HoloDiscCore

private struct SpyAgentRunner: AgentProcessRunner {
    let capture: @Sendable (String, [String], [String: String]) -> Void

    func run(
        executablePath: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        stdinText: String?,
        timeoutSeconds: Double
    ) async throws -> AgentProcessOutput {
        capture(executablePath, arguments, environment)
        return AgentProcessOutput(exitCode: 0, stdout: "ok", stderr: "")
    }
}

@Suite("Security Hardening")
struct SecurityHardeningTests {
    @Test func localSecretStoreUses0600PermissionsAndExcludesFromBackup() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-sec-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let credsURL = dir.appending(path: "credentials.json")
        let store = LocalSecretStore(fileURL: credsURL)
        try store.write("super-secret-value-123456", forKey: "test_key")

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: credsURL.path)
        let fileMode = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(fileMode == 0o600)

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let dirMode = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(dirMode == 0o700)

        let resourceValues = try credsURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(resourceValues.isExcludedFromBackup == true)
    }

    @Test func agentSubscriptionManagerStripsSecretsAndRelativePathEntries() {
        let store = AgentSubscriptionStore(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "holodisc-sec-sub-\(UUID().uuidString).json"))
        let mgr = AgentSubscriptionManager(
            store: store,
            environment: [
                "PATH": ".:./bin:/usr/bin:/bin:relative/dir",
                "GEMINI_API_KEY": "AIza" + "SySecretKey12345678901234567890",
                "AI_GATEWAY_API_KEY": "vck_secret_gateway_token_1234567890",
                "MESHY_API_KEY": "msy_secret_meshy_token_1234567890",
                "OPENAI_API_KEY": "sk-secret-openai-token-1234567890",
                "HOME": "/Users/tester",
            ],
            homeDirectory: "/Users/tester"
        )
        let childEnv = mgr.childEnvironment
        #expect(childEnv["GEMINI_API_KEY"] == nil)
        #expect(childEnv["AI_GATEWAY_API_KEY"] == nil)
        #expect(childEnv["MESHY_API_KEY"] == nil)
        #expect(childEnv["OPENAI_API_KEY"] == nil)
        #expect(childEnv["HOME"] == "/Users/tester")
        #expect(mgr.searchDirectories.allSatisfy { $0.hasPrefix("/") })
        #expect(!mgr.searchDirectories.contains("."))
    }

    @Test func agentSubscriptionManagerValidatesModelAndUsesReadOnlySandboxFlags() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-sec-cli-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fakeBin = dir.appending(path: "fake-cli")
        try "#!/bin/sh\necho ok\n".write(to: fakeBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeBin.path)

        let store = AgentSubscriptionStore(fileURL: dir.appending(path: "subs.json"))
        store.save(AgentSubscriptionConfig(customExecutablePath: fakeBin.path), for: .codex)
        store.save(AgentSubscriptionConfig(customExecutablePath: fakeBin.path), for: .antigravity)

        // Reject flag-injection model names.
        #expect(!AgentSubscriptionManager.isValidModelIdentifier("--dangerously-skip-permissions"))
        #expect(!AgentSubscriptionManager.isValidModelIdentifier("model; rm -rf /"))
        #expect(AgentSubscriptionManager.isValidModelIdentifier("gpt-5.4"))
        #expect(AgentSubscriptionManager.isValidModelIdentifier("gemini-3.1-pro"))

        final class CaptureBox: @unchecked Sendable {
            var codexArgs: [String] = []
            var agyArgs: [String] = []
        }
        let box = CaptureBox()
        let runner = SpyAgentRunner { _, args, _ in
            if args.first == "exec" { box.codexArgs = args }
            else { box.agyArgs = args }
        }
        let mgr = AgentSubscriptionManager(store: store, runner: runner)

        _ = try await mgr.runPrompt(provider: .codex, prompt: "-p suspicious")
        #expect(box.codexArgs.contains("--sandbox"))
        #expect(box.codexArgs.contains("read-only"))
        #expect(box.codexArgs.contains("--"))

        _ = try await mgr.runPrompt(provider: .antigravity, prompt: "review disc")
        #expect(box.agyArgs.contains("--sandbox"))
        #expect(box.agyArgs.contains("--mode"))
        #expect(box.agyArgs.contains("plan"))

        await #expect(throws: AgentSubscriptionError.self) {
            _ = try await mgr.runPrompt(provider: .codex, prompt: "hi", modelOverride: "--bad-flag")
        }
    }

    @Test func hybridISOWriterRejectsNegativeSizeAndSensitivePaths() {
        var project = DiscProject()
        let field = AnimationComposer.compose(project, options: .init(radialBins: 16, angularBins: 32, rasterSize: 32))
        project.mediaFiles = [
            MediaFile(url: URL(fileURLWithPath: "/tmp/demo.bin"), discPath: "demo.bin", sizeBytes: -1024),
        ]
        #expect(throws: HybridISOError.self) {
            _ = try HybridISOWriter(project: project, field: field)
        }

        project.mediaFiles = [
            MediaFile(url: URL(fileURLWithPath: "/Users/alice/.ssh/id_rsa"), discPath: "key.txt", sizeBytes: 128),
        ]
        #expect(throws: HybridISOError.self) {
            _ = try HybridISOWriter(project: project, field: field)
        }

        project.mediaFiles = [
            MediaFile(url: URL(string: "https://example.com/file.bin")!, discPath: "remote.bin", sizeBytes: 128),
        ]
        #expect(throws: HybridISOError.self) {
            _ = try HybridISOWriter(project: project, field: field)
        }
    }

    @Test func parsersClampResolutionAndRejectOverflowOrNonFiniteGeometry() {
        let bitmap = DesignBitmap(width: 8, height: 8, luminance: [UInt8](repeating: 200, count: 64),
                                  alpha: [UInt8](repeating: 255, count: 64))
        var relief = ReliefSettings()
        relief.resolution = 100_000
        let field = DesignReliefImporter.heightField(bitmap, settings: relief)
        #expect(field.gw <= 1024 && field.gh <= 1024)

        // Binary PLY claiming 100,000,000 vertices on a 64-byte buffer must throw cleanly (no overflow/OOM).
        let hostilePLY = Data("ply\nformat binary_little_endian 1.0\nelement vertex 100000000\nproperty float x\nproperty float y\nproperty float z\nend_header\n0123456789".utf8)
        #expect(throws: Error.self) {
            _ = try GaussianSplatImporter.parsePLY(hostilePLY)
        }

        // OBJ with NaN vertex must be rejected.
        #expect(throws: Error.self) {
            _ = try ModelImporter.parseOBJ("v nan 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n")
        }
    }

    @Test func apiClientsValidateIDsAndRedactSecretsFromErrorMessages() {
        #expect(MeshyClient.isValidTaskID("018f1234-abcd-5678-ef90-123456789abc"))
        #expect(!MeshyClient.isValidTaskID("../admin"))
        #expect(!MeshyClient.isValidTaskID("abc?key=leak"))
        #expect(!MeshyClient.isValidTaskID(""))

        let fakeGeminiKey = "AIza" + "SyD1234567890ABCDEFGHIJKLMN"
        let echoed = Data(#"{"error":{"message":"Invalid key \#(fakeGeminiKey) for request"}}"#.utf8)
        let msg = DiscDesignAgentClient.geminiErrorMessage(from: echoed)
        #expect(!msg.contains(fakeGeminiKey))
        #expect(msg.contains("[redacted]"))
    }

    @Test func depthModelDownloadRejectsUnexpectedByteSizeWhenStrict() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-sec-depth-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let (session, _) = MockURLProtocol.session { _ in
            (200, Data(#"{"tampered":true}"#.utf8), [:])
        }
        let engine = DepthPro2Engine(modelsDirectory: dir, session: session, verifyExpectedFileSizes: true)
        await #expect(throws: DepthPro2Error.self) {
            _ = try await engine.download(.small) { _, _ in }
        }
    }
}
