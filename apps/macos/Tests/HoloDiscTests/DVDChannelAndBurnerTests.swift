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

    /// The recorder writes clockwise, seen from the shiny side. Turned the other way, text reads backwards.
    @Test(arguments: [0.0, 20.0])
    func plainDVDFollowsTheClockwiseTrack(trimDeg: Double) throws {
        var project = DiscProject.starter()
        project.mediaPreset = .dvdR47
        project.discSpan = .lab
        project.spiralShearTrimDeg = trimDeg
        // Brighter all the way round, so no turn or mirror image gives the same picture.
        var field = HologramField.blank(radialBins: 2, angularBins: 90)
        (field.rMinMm, field.rMaxMm) = (24, 58)
        field.brightness = (0..<180).map { Float($0 % 90) / 90 * ($0 < 90 ? 1 : 0.8) }
        let writer = try HybridISOWriter(project: project, field: field)
        #expect(!writer.plan.usesDirectPhysicalRadius && writer.discProfile == nil)

        let track = DVD.geometry, total = writer.plan.totalClusters
        let end = track.radiusAfterClusters(total), stream = writer.makeClusterStream()
        for cluster in 0..<total {
            let bytes = try #require(try stream.next()).bytes
            guard [2, total / 2, total - 1].contains(cluster) else { continue }
            for s in [0, 13, 31] {
                let lba = cluster * DVD.sectorsPerClusterPair + s, key = dvdSectorKeystream(psn: DVD.firstLayer0PSN + lba)
                let plain = (0..<DVD.bytesPerSector).map { bytes[s * DVD.bytesPerSector + $0] ^ key[$0] }
                let expected = (0..<16).flatMap { chunk -> [UInt8] in
                    let arc = (Double(lba) + (Double(chunk) + 0.5) / 16) * track.clusterPairLengthMm / 32
                    let r = track.arcLengthToRadius(arc), fraction = (r - track.r0) / (end - track.r0)
                    let angle = -(r - track.r0) / track.b - trimDeg * .pi / 180 * fraction
                    let light = Double(field.sample(radiusMm: 24 + 34 * fraction, thetaRad: angle).brightness)
                    let step = light < 0.05 ? 0 : max(1, Int((light * 5).rounded()))
                    return [UInt8](repeating: DVD.carrierLadder[step], count: 128)
                }
                #expect(plain == expected, "sector \(lba)")
            }
        }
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

    /// What a drive answers to MODE SENSE(10) for page 05h: PS set, test write on, everything else FF.
    private func modeSense(page: Int = 0x32) -> [UInt8] {
        var b = [UInt8](repeating: 0xFF, count: 10 + page)
        b.replaceSubrange(0..<8, with: [0, UInt8(8 + page), 0, 0, 0, 0, 0, 0])
        b[8] = 0x85
        b[9] = UInt8(page)
        return b
    }

    @Test func dvdWriteModeIsOneIncrementalSession() throws {
        let page = try #require(MMCCDB.dvdIncrementalParameters(modeSense()))
        #expect(page.count == 60)
        #expect(Array(page[0..<14]) == [0, 0, 0, 0, 0, 0, 0, 0, 0x05, 0x32, 0x60, 0x25, 0x08, 0x10])
        #expect(Array(page[18..<22]) == [0, 0, 0, 16])
        // The drive's own values stay everywhere else.
        #expect((Array(page[14..<18]) + page[22...]).allSatisfy { $0 == 0xFF })

        #expect(MMCCDB.dvdIncrementalParameters(modeSense(page: 11)) == nil)
        #expect(MMCCDB.dvdIncrementalParameters(Array(modeSense().prefix(40))) == nil)
        var other = modeSense()
        other[8] = 0x2A
        #expect(MMCCDB.dvdIncrementalParameters(other) == nil)
    }

    private func isoFile(_ name: String) throws -> (iso: URL, folder: URL) {
        let folder = try scratchDir(name)
        let iso = folder.appendingPathComponent("dvd.iso")
        try Data((0..<(4 * BD.payloadBytesPerCluster)).map { UInt8(truncatingIfNeeded: $0 / 2048 + 1) }).write(to: iso)
        return (iso, folder)
    }

    @Test func onlyDVDMinusGetsAWriteModeBeforeSpeedPowerAndWrite10() throws {
        let (iso, folder) = try isoFile("dvd-mode")
        defer { try? FileManager.default.removeItem(at: folder) }
        for profile: UInt16 in [0x0011, 0x001B, 0x0041] {
            // The drive offers WRITE(12) streaming, as the BP71N does.
            let transport = ScriptedTransport(VirtualBurnerTransport(maxWriteSpeedKBs: 11_080, profile: profile))
            var sent: [UInt8] = []
            transport.intercept = { cdb, buffer in
                if cdb[0] == 0x55, let buffer { sent = Array(buffer) }
                return nil
            }
            let outcome = runBurn(transport, .isoFile(iso), speed: .max)
            #expect(outcome.last?.stage == .completed)
            let ops = transport.log.map { $0[0] }.filter { [0x5A, 0x55, 0xB6, 0x54, 0x2A, 0xAA, 0x35, 0x5B, 0x28].contains($0) }
            var order: [UInt8] = []
            for op in ops where order.last != op { order.append(op) }
            let minus = profile == 0x0011
            #expect(order == (minus ? [0x5A, 0x55] : []) + [0xB6, 0x54, minus ? 0x2A : 0xAA, 0x35, 0x5B]
                + (profile == 0x0041 ? [] : [0x28]), "\(profile)")
            #expect(sent.isEmpty != minus)
            let readbacks = transport.log.filter { $0[0] == 0x28 }.map { MMCCDB.be32($0, 2) }
            #expect(readbacks == (profile == 0x0041 ? [] : [0, 64, 127]))
            #expect(outcome.last?.verifiedSectorCount == readbacks.count)
        }
    }

    @Test func refusedDVDWriteModeStopsBeforeTheDiscChanges() throws {
        let (iso, folder) = try isoFile("dvd-mode-refused")
        defer { try? FileManager.default.removeItem(at: folder) }
        for op: UInt8 in [0x5A, 0x55] {
            let transport = ScriptedTransport(VirtualBurnerTransport(maxWriteSpeedKBs: 11_080, profile: 0x0011))
            transport.intercept = { cdb, _ in cdb[0] == op ? .check(0x5, 0x26, 0) : nil }
            let outcome = runBurn(transport, .isoFile(iso), speed: .max)
            #expect(outcome.isFailure && outcome.last?.clustersWritten == 0)
            #expect(transport.count(0xB6) == 0 && transport.count(0x54) == 0)
            #expect(transport.writes.isEmpty && transport.closes.isEmpty)
        }
    }

    @Test func unreadableOrWrongFirstBlockFailsTheDVDBurn() throws {
        let (iso, folder) = try isoFile("dvd-first-block")
        defer { try? FileManager.default.removeItem(at: folder) }
        for profile: UInt16 in [0x0011, 0x001B] {
            for unreadable in [true, false] {
                let transport = ScriptedTransport(VirtualBurnerTransport(maxWriteSpeedKBs: 11_080, profile: profile))
                transport.rewrite = { cdb, buffer, result in
                    guard cdb[0] == 0x28, MMCCDB.be32(cdb, 2) == 0 else { return result }
                    // The answer of a BP71N for a DVD-R whose first block it could not correct.
                    if unreadable { return .check(0x3, 0x11, 0x05) }
                    buffer?[0] ^= 1
                    return result
                }
                let outcome = runBurn(transport, .isoFile(iso), speed: .max)
                #expect(outcome.isFailure && outcome.last?.verifiedSectorCount == 0)
                #expect(outcome.last?.requiredSectorCount == 3 && outcome.last?.finalDiscStatus == 2)
                #expect(outcome.last?.recordingVerdict == .incomplete)
                #expect(transport.count(0x28) == 1)
            }
        }
    }
}
