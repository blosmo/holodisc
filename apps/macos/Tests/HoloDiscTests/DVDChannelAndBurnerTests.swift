import Foundation
import Testing
@testable import HoloDiscCore

@Suite("DVD-R / DVD+R ECMA-267 Channel, ISO Writer & MMC-5 Burner")
struct DVDChannelAndBurnerTests {
    @Test("ECMA-267 15-bit LFSR reproduces all 16 Table 3 initial presets")
    func scramblerPresetsMatchECMA267() {
        var state: UInt16 = 0x0001
        for preset in 0..<16 {
            #expect(state == DVD.scramblerPresets[preset])
            for _ in 0..<(DVD.bytesPerSector * 8) {
                state = dvdScramblerStep(state)
            }
        }
        #expect(dvdScramblerPresetIndex(psn: DVD.firstLayer0PSN) == 0)
        #expect(dvdScramblerPresetIndex(psn: DVD.firstLayer0PSN + 15) == 0)
        #expect(dvdScramblerPresetIndex(psn: DVD.firstLayer0PSN + 16) == 1)
    }

    @Test("DVD-R 4.7 GB spiral geometry spans 24.0 mm to ~58.0 mm with 0.74 um pitch")
    func dvdSpiralGeometryBounds() {
        #expect(abs(DVD.geometry.radiusAfterClusters(0) - 24.0) < 1e-6)
        let outer = DVD.geometry.radiusAfterClusters(DVD.clustersPerLayer)
        #expect(outer > 57.85 && outer < 58.15)

        let fitted = BluRaySpiralGeometry(preset: .dvdR47, shearTrimDeg: 0)
        #expect(abs(fitted.trackPitchUm - 0.740) < 0.005)
        #expect(BluRayMediaPreset.dvdR47.discFormat == .dvdr47)
    }

    @Test("HybridISOWriter generates valid ECMA-267 DVD-R ISO with 0x030000 PSN base")
    func dvdHybridISOWriterGeneratesValidImage() throws {
        var project = DiscProject.starter()
        project.mediaPreset = .dvdR47
        project.discSpan = .band
        let field = AnimationComposer.compose(project, options: .init(radialBins: 16, angularBins: 32, rasterSize: 32))
        let writer = try HybridISOWriter(project: project, field: field)

        #expect(writer.plan.discFormat == .dvdr47)
        #expect(writer.plan.psnStart == DVD.firstLayer0PSN)
        #expect(writer.plan.totalClusters <= DVD.clustersPerLayer)

        // Verify ISO-9660 PVD at LBA 16 is intact and hologram cluster 1 is non-zero ECMA-267 scrambled.
        let stream = writer.makeClusterStream()
        let c0 = try #require(try stream.next())
        let pvdOffset = HybridISOLayout.pvdLBA * BD.bytesPerSector
        let pvdMagic = String(decoding: c0.bytes[(pvdOffset + 1)..<(pvdOffset + 6)], as: UTF8.self)
        #expect(pvdMagic == "CD001")

        let c1 = try #require(try stream.next())
        #expect(c1.bytes.count == BD.payloadBytesPerCluster)
        #expect(c1.bytes.contains { $0 != 0 })
    }

    @Test("OpticalBurner probes and burns blank DVD-R Sequential (0x0011) and DVD+R (0x001B)")
    func burnerSupportsDVDRAndDVDPlusR() throws {
        for profile: UInt16 in [0x0011, 0x001B] {
            let transport = VirtualBurnerTransport(
                supportsWrite12Streaming: false,
                simulatedMBs: nil,
                maxWriteSpeedKBs: 11_080,
                profile: profile
            )
            let session = BurnSession(transport: transport, pollInterval: 0.001)
            let probe = try session.probe()
            #expect(probe.isDVDR)
            #expect(probe.isSupportedWritableProfile)
            #expect(probe.detectedDiscFormat == .dvdr47)
            #expect(probe.detectedMediaPreset == .dvdR47)
            #expect(probe.ready)
            #expect(probe.maxWriteSpeedX == 8)

            var project = DiscProject.starter()
            project.mediaPreset = .dvdR47
            project.discSpan = .band
            let field = AnimationComposer.compose(project, options: .init(radialBins: 16, angularBins: 32, rasterSize: 32))
            let writer = try HybridISOWriter(project: project, field: field)
            var stages: [BurnStage] = []
            try session.run(source: .writer(writer), speed: .x4) { p in
                if stages.last != p.stage { stages.append(p.stage) }
            }
            #expect(stages.contains(.writing))
            #expect(stages.last == .completed)
            #expect(transport.finalized)
            #expect(transport.bytesWritten == Int64(writer.plan.totalClusters) * Int64(BD.payloadBytesPerCluster))
        }
    }
}
