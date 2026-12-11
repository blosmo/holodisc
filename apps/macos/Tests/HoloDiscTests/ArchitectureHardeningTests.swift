import Foundation
import Testing
@testable import HoloDiscCore

@Suite("Architecture Hardening (P0 Core Safeguards)")
struct ArchitectureHardeningTests {

    @Test("Concurrent LocalSecretStore instances sharing one file never lose keys")
    func concurrentSecretStoreWritesPreserveAllKeys() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-secret-race-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appending(path: "credentials.json")
        let keyCount = 24
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<keyCount {
                group.addTask {
                    let store = LocalSecretStore(fileURL: file)
                    try store.write("value_\(i)", forKey: "key_\(i)")
                }
            }
            try await group.waitForAll()
        }

        let reader = LocalSecretStore(fileURL: file)
        for i in 0..<keyCount {
            #expect(reader.read(key: "key_\(i)") == "value_\(i)")
        }
    }

    @Test("LocalSecretStore refuses to silently wipe a corrupt credentials file on write")
    func secretStoreRefusesToClobberCorruptFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-secret-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appending(path: "credentials.json")
        let corrupt = Data("{not valid json".utf8)
        try corrupt.write(to: file)

        let store = LocalSecretStore(fileURL: file)
        #expect(throws: LocalSecretStoreError.self) {
            try store.write("new_key", forKey: "gemini_api_key")
        }
        // Existing bytes remain intact so the user does not silently lose other secrets.
        #expect(try Data(contentsOf: file) == corrupt)
    }

    @Test("MediaPathGuard blocks symlinked parent directory pointing at sensitive path")
    func mediaPathGuardBlocksSymlinkBypass() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-symlink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fakeSensitiveDir = dir.appending(path: ".ssh")
        try FileManager.default.createDirectory(at: fakeSensitiveDir, withIntermediateDirectories: true)
        let secretFile = fakeSensitiveDir.appending(path: "id_rsa")
        try Data("dummy".utf8).write(to: secretFile)

        let aliasDir = dir.appending(path: "innocent")
        try FileManager.default.createSymbolicLink(at: aliasDir, withDestinationURL: fakeSensitiveDir)
        let bypassedURL = aliasDir.appending(path: "id_rsa")

        #expect(MediaPathGuard.isSensitiveURL(bypassedURL))
    }

    @Test("LayerContentFingerprint distinguishes interior bitmap and mesh edits")
    func contentFingerprintDetectsInteriorChanges() {
        var lumA = [UInt8](repeating: 0, count: 64 * 64)
        var lumB = lumA
        let alpha = [UInt8](repeating: 255, count: 64 * 64)
        // Both share identical 0, mid, and last pixels; only interior differs.
        lumA[17 * 64 + 19] = 255
        lumB[17 * 64 + 19] = 0
        lumB[23 * 64 + 29] = 255

        let bmpA = DesignBitmap(width: 64, height: 64, luminance: lumA, alpha: alpha)
        let bmpB = DesignBitmap(width: 64, height: 64, luminance: lumB, alpha: alpha)
        let fpA = MultiviewProjector.LayerContentFingerprint(.design2D(bmpA, ReliefSettings()))
        let fpB = MultiviewProjector.LayerContentFingerprint(.design2D(bmpB, ReliefSettings()))
        #expect(fpA != fpB)

        let meshA = ShapeLibrary.icosahedron()
        var meshB = meshA
        if meshB.positions.count > 4 {
            meshB.positions[2].x += 0.25
        }
        let mfpA = MultiviewProjector.LayerContentFingerprint(.model3D(meshA))
        let mfpB = MultiviewProjector.LayerContentFingerprint(.model3D(meshB))
        #expect(mfpA != mfpB)
    }

    @Test("CurvedText3D.clearFontCache flushes TextGeometryCache")
    func clearFontCacheFlushesGeometryCaches() {
        let spec = CurvedTextSpec(text: "TEST", fontFamily: "Helvetica", fontSizeMm: 6.0)
        _ = CurvedText3D.makeMesh(spec)
        #expect(TextGeometryCache.shared.counts.meshes > 0)
        CurvedText3D.clearFontCache()
        #expect(TextGeometryCache.shared.counts.meshes == 0)
        #expect(TextGeometryCache.shared.counts.widths == 0)
    }

    @Test("HologramField.sample and radialMap handle degenerate edge inputs safely")
    func degenerateFieldAndRadialMapDoNotTrap() {
        let empty = HologramField.blank(radialBins: 0, angularBins: 0)
        let sampled = empty.sample(radiusMm: 30, thetaRad: 0)
        #expect(sampled.brightness == 0)
        #expect(sampled.layer == 255)
        #expect(empty.cellIndex(radiusMm: 30, thetaRad: 0) == nil)

        let project = DiscProject.starter()
        let map = project.radialMap(metadataClusters: Int.max)
        #expect(map.metadataClusters == map.totalClusters)
        #expect(map.hologramClusters == 0)
    }

    @Test("ChatGPTPlanClient.Message encodes multimodal PNG parts when images are attached")
    func chatGPTMessageMultimodalEncoding() throws {
        let plain = ChatGPTPlanClient.Message(role: "user", content: "hello")
        let plainData = try JSONEncoder().encode(plain)
        let plainObj = try #require(JSONSerialization.jsonObject(with: plainData) as? [String: Any])
        #expect(plainObj["content"] as? String == "hello")

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let visual = ChatGPTPlanClient.Message(role: "user", content: "inspect", imagePNGs: [pngBytes])
        let visualData = try JSONEncoder().encode(visual)
        let visualObj = try #require(JSONSerialization.jsonObject(with: visualData) as? [String: Any])
        let parts = try #require(visualObj["content"] as? [[String: Any]])
        #expect(parts.count == 2)
        #expect(parts[0]["type"] as? String == "input_text")
        #expect(parts[1]["type"] as? String == "input_image")
        #expect((parts[1]["image_url"] as? String)?.hasPrefix("data:image/png;base64,") == true)
    }
}
