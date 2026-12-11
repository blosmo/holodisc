import CHoloDiscFast
import Foundation
import Testing
@testable import HoloDiscCore

@Suite("ARM NEON write acceleration, batched SCSI, speed & Smart Outer-Ring Trim")
struct NeonWriteSpeedTests {

    // MARK: - 1. LFSR Keystream Parity

    @Test func fastKeystreamMatchesReferenceBitForBitAcross25PSNs() {
        let psns: [UInt32] = [
            0x0000_0000, 0x0000_001F, 0x0000_0020, 0x0000_0040, 0x0000_FFFF,
            0x0010_0000, 0x0010_0001, 0x0010_001F, 0x0010_0020, 0x0010_003F,
            0x0010_0040, 0x0010_1234, 0x0012_3456, 0x001F_FFE0, 0x0020_0000,
            0x002A_BCDE, 0x0033_3333, 0x0045_6789, 0x0055_5555, 0x007F_FFE0,
            0x0080_0000, 0x00AB_CDEF, 0x00BA_7400, 0x00C8_0000, 0x00FF_FFFF,
            0x0123_4567, 0x7FFF_FFE0,
        ]
        #expect(psns.count >= 25)
        var fast = [UInt8](repeating: 0, count: BD.dataFrameBytes)
        for psn in psns {
            hd_sector_keystream_fast(psn, &fast)
            let ref = sectorKeystream(psn: Int(psn), byteCount: BD.dataFrameBytes)
            #expect(fast == ref, "keystream mismatch at PSN 0x\(String(psn, radix: 16))")
        }
        // Also cross-check against bit-serial reference on 3 distinct PSNs.
        for psn: UInt32 in [0x0010_0000, 0x0012_3456, 0x00BA_73E0] {
            hd_sector_keystream_fast(psn, &fast)
            let bitRef = scramblerKeystreamBitwise(psn: Int(psn), byteCount: BD.dataFrameBytes)
            #expect(fast == bitRef)
        }
    }

    @Test func neonXorAndConstantFillMatchScalarBitForBit() {
        var key = [UInt8](repeating: 0, count: BD.dataFrameBytes)
        hd_sector_keystream_fast(0x0010_4200, &key)

        var plain = [UInt8](repeating: 0, count: BD.payloadBytesPerCluster)
        for i in plain.indices { plain[i] = UInt8(truncatingIfNeeded: i &* 131 &+ 17) }

        let mask: UInt32 = 0xA5A5_5A5A
        var dstNeon = [UInt8](repeating: 0xCC, count: BD.payloadBytesPerCluster)
        hd_xor_cluster_neon(&dstNeon, plain, key, mask)

        var dstScalar = [UInt8](repeating: 0xCC, count: BD.payloadBytesPerCluster)
        for s in 0..<BD.sectorsPerCluster where ((mask >> UInt32(s)) & 1) != 0 {
            let base = s * BD.bytesPerSector
            for o in 0..<BD.bytesPerSector {
                dstScalar[base + o] = plain[base + o] ^ key[o]
            }
        }
        #expect(dstNeon == dstScalar)

        // Constant fill kernel
        let fillByte: UInt8 = 0xAA
        var constNeon = [UInt8](repeating: 0xEE, count: BD.payloadBytesPerCluster)
        hd_fill_constant_cluster_neon(&constNeon, fillByte, key, mask)
        var constScalar = [UInt8](repeating: 0xEE, count: BD.payloadBytesPerCluster)
        for s in 0..<BD.sectorsPerCluster where ((mask >> UInt32(s)) & 1) != 0 {
            let base = s * BD.bytesPerSector
            for o in 0..<BD.bytesPerSector {
                constScalar[base + o] = fillByte ^ key[o]
            }
        }
        #expect(constNeon == constScalar)
    }

    // MARK: - 2. Linearized / Quadratic Per-Cluster Spiral Geometry Accuracy

    @Test func perClusterSpiralMathMatchesExactGeometryAcrossDisc() {
        for preset in BluRayMediaPreset.allCases {
            let spiral = BluRaySpiralGeometry(preset: preset)
            let totalClusters = preset.isDVD ? DVD.clustersPerLayer : BD.clustersPerLayer
            let bitsPerCluster = Double(preset.isDVD ? DVD.channelBitsPerClusterPair : BD.channelBitsPerRUB)
            let testClusters = [
                0, 1, 64, 1024,
                totalClusters / 6,
                totalClusters / 2,
                (totalClusters * 3) / 4,
                totalClusters - 2,
                totalClusters - 1,
            ]
            var maxRadialErrMm = 0.0
            var maxAngularErrRad = 0.0
            for c in testClusters {
                let clusterBit = Double(c) * bitsPerCluster
                let (r0c, th0c) = spiral.point(atChannelBit: clusterBit)
                for f in stride(from: 0, to: BluRayPayloadLayout.recordingFrames, by: 9) {
                    let frameBit = BluRayPayloadLayout.frameBaseChannelBits[f]
                    let (rRef, thRef) = spiral.point(atChannelBit: clusterBit + frameBit)
                    var rFast = 0.0
                    var thFast = 0.0
                    hd_spiral_eval_offset(r0c, th0c, spiral.r0, spiral.r1, spiral.b,
                                          frameBit * spiral.channelBitLengthMm, &rFast, &thFast)
                    maxRadialErrMm = max(maxRadialErrMm, abs(rFast - rRef))
                    maxAngularErrRad = max(maxAngularErrRad, abs(thFast - thRef))
                }
            }
            #expect(maxRadialErrMm < 1e-6, "\(preset): max radial error \(maxRadialErrMm) mm")
            #expect(maxAngularErrRad < 1e-6, "\(preset): max angular error \(maxAngularErrRad) rad")
        }
    }

    // MARK: - 3. NEON Cluster Generation Parity (Crisp Art, Soft Depth / 3D Parallax, Tilt Animation)

    @Test func crispArtMatchesReferenceBitForBitWithMetadataAndMedia() throws {
        let dir = try scratchDir("neon-crisp")
        defer { try? FileManager.default.removeItem(at: dir) }
        let mediaURL = dir.appendingPathComponent("clip.bin")
        let mediaPayload = Data((0..<70_000).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 5) })
        try mediaPayload.write(to: mediaURL)

        var project = DiscProject.starter()
        project.discSpan = .lab
        project.renderStyle = .crispHologram
        project.mediaPosition = .inner
        project.mediaFiles = [MediaFile(url: mediaURL, discPath: "Media/clip.bin", sizeBytes: Int64(mediaPayload.count))]
        let field = MultiviewProjector.project(project, options: .init(radialBins: 64, angularBins: 256, rasterSize: 160))
        let writer = try HybridISOWriter(project: project, field: field, createdAt: Date(timeIntervalSince1970: 1_796_000_000))

        let stream = writer.makeClusterStream()
        var checked = 0
        while let fastCluster = try stream.next() {
            let ref = try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: fastCluster.index)
            let got = [UInt8](fastCluster.bytes)
            #expect(got == ref, "Crisp Art cluster \(fastCluster.index) must match scalar reference bit-for-bit")
            checked += 1
        }
        #expect(checked == writer.plan.totalClusters)
    }

    @Test func sculpted3DPreservesPerBinMeanBrightnessWithinHalfPercent() throws {
        var project = DiscProject.starter()
        project.discSpan = .lab
        project.renderStyle = .sculpted3D
        let field = MultiviewProjector.project(project, options: .init(radialBins: 64, angularBins: 256, rasterSize: 160))
        let writer = try HybridISOWriter(project: project, field: field, createdAt: Date(timeIntervalSince1970: 1_796_000_000))

        let filler = RealDiscCarriers.darkBytes[0]
        let stream = writer.makeClusterStream()
        var fastCarrier = [Int](repeating: 0, count: 64)
        var refCarrier = [Int](repeating: 0, count: 64)
        var binTotals = [Int](repeating: 0, count: 64)

        while let cluster = try stream.next() {
            let c = cluster.index
            let got = [UInt8](cluster.bytes)
            let ref = try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: c)
            let firstLBA = c * BD.sectorsPerCluster
            for s in 0..<BD.sectorsPerCluster {
                let lba = firstLBA + s
                guard lba >= writer.plan.dataStartLBA else {
                    // Metadata sectors must remain bit-for-bit identical.
                    if writer.metadataSector(lba) != nil {
                        let lo = s * BD.bytesPerSector
                        #expect(Array(got[lo..<(lo + BD.bytesPerSector)]) == Array(ref[lo..<(lo + BD.bytesPerSector)]))
                    }
                    continue
                }
                let psn = BD.firstLayer0PSN + lba
                let key = sectorKeystream(psn: psn, byteCount: BD.bytesPerSector)
                let base = s * BD.bytesPerSector
                let bucket = c % 64
                for o in 0..<BD.bytesPerSector {
                    let gPlain = got[base + o] ^ key[o]
                    let rPlain = ref[base + o] ^ key[o]
                    if gPlain != filler { fastCarrier[bucket] += 1 }
                    if rPlain != filler { refCarrier[bucket] += 1 }
                    binTotals[bucket] += 1
                }
            }
        }

        for b in 0..<64 where binTotals[b] > 0 {
            let fMean = Double(fastCarrier[b]) / Double(binTotals[b])
            let rMean = Double(refCarrier[b]) / Double(binTotals[b])
            #expect(abs(fMean - rMean) < 0.005, "bin \(b): fast \(fMean) vs ref \(rMean)")
        }
    }

    @Test func tiltAnimationMatchesReferenceCarrierDensityWithinHalfPercent() throws {
        var project = StarterTemplate.animatedTiltEmblem.project(title: "TILT")
        project.discSpan = .lab
        let field = AnimationComposer.compose(project, options: .init(radialBins: 48, angularBins: 192, rasterSize: 160))
        let writer = try HybridISOWriter(project: project, field: field, createdAt: Date(timeIntervalSince1970: 1_796_000_000))

        let filler = RealDiscCarriers.darkBytes[0]
        let stream = writer.makeClusterStream()
        var fastActive = 0
        var refActive = 0
        var totalBytes = 0

        while let cluster = try stream.next() {
            let c = cluster.index
            let got = [UInt8](cluster.bytes)
            let ref = try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: c)
            let firstLBA = c * BD.sectorsPerCluster
            for s in 0..<BD.sectorsPerCluster {
                let lba = firstLBA + s
                guard lba >= writer.plan.dataStartLBA else { continue }
                let key = sectorKeystream(psn: BD.firstLayer0PSN + lba, byteCount: BD.bytesPerSector)
                let base = s * BD.bytesPerSector
                for o in 0..<BD.bytesPerSector {
                    if (got[base + o] ^ key[o]) != filler { fastActive += 1 }
                    if (ref[base + o] ^ key[o]) != filler { refActive += 1 }
                    totalBytes += 1
                }
            }
        }
        #expect(totalBytes > 0)
        let fRatio = Double(fastActive) / Double(totalBytes)
        let rRatio = Double(refActive) / Double(totalBytes)
        #expect(abs(fRatio - rRatio) < 0.005, "tilt animation ratio fast=\(fRatio) vs ref=\(rRatio)")
    }

    // MARK: - 4. Smart Outer-Ring Trim (Exact 1:1 Physical Coordinates)

    @Test func smartOuterRingTrimSavesOverHalfAndPreservesExact1to1Radius() throws {
        // Centered small artwork ending around r = 40 mm.
        let innerLayer = DiscLayer(
            name: "Inner Star",
            content: .model3D(StarterModel.star.mesh),
            radiusMm: 33.0,
            angleDeg: 90,
            scale: 6.5,
            depthScale: 0.5,
            carrierPeriodUm: 1.19
        )
        var project = DiscProject(
            layers: [innerLayer],
            discSpan: .full,
            renderStyle: .crispHologram,
            mediaPreset: .standard,
            trimUnusedOuterMargin: true
        )
        let field = MultiviewProjector.project(project, options: .init(radialBins: 160, angularBins: 512, rasterSize: 320))
        let activeOuter = try #require(field.activeOuterRadiusMm())
        #expect(activeOuter > 38.0 && activeOuter <= 42.0, "expected active outer ~40 mm, got \(activeOuter)")
        #expect(abs(project.trimmedOuterRadiusMm(field: field) - activeOuter) < 1e-9)

        let writer = try HybridISOWriter(project: project, field: field)
        #expect(writer.plan.usesDirectPhysicalRadius == true)
        #expect(writer.plan.radialMap.isTrimmed1to1 == true)
        #expect(writer.plan.totalClusters < BD.clustersPerLayer / 2,
                "trimmed \(writer.plan.totalClusters) should be < 50% of \(BD.clustersPerLayer)")

        // Verify exact 1:1 physical coordinates (rDesign == rPhys, NO stretching!):
        // Sweep 3 consecutive clusters around r = 33.0 mm (~372° of azimuth) so we
        // cross both the bright star (at 90°) and dark field on the trimmed disc.
        let baseCluster = BD.geometry.clustersToRadius(33.0)
        #expect(baseCluster + 2 < writer.plan.totalClusters)
        let spiral = BluRaySpiralGeometry(preset: project.mediaPreset)
        let endBit = Double(writer.plan.totalClusters) * Double(BD.channelBitsPerRUB)
        let covered = spiral.r0...max(spiral.r0 + 1e-9, spiral.point(atChannelBit: endBit).radiusMm)
        let lut = PreparedFieldLUT(writer: writer, spiral: spiral, covered: covered, directPhysical: true)
        var cPlan = lut.cPlan
        var scratch = [UInt8](repeating: 0, count: BD.payloadBytesPerCluster)
        var fastBytes = [UInt8](repeating: 0, count: BD.payloadBytesPerCluster)
        var key = [UInt8](repeating: 0, count: BD.dataFrameBytes)
        var onDisc = [UInt8](repeating: 0, count: BD.payloadBytesPerCluster)

        var brightAt1to1 = 0
        var brightMatched = 0
        var darkAt1to1 = 0
        var darkMatched = 0
        for offset in 0..<3 {
            let targetCluster = baseCluster + offset
            let refBytes = try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: targetCluster)
            let clusterBit = Double(targetCluster) * Double(BD.channelBitsPerRUB)
            let (r0c, th0c) = spiral.point(atChannelBit: clusterBit)
            let psn = UInt32(BD.firstLayer0PSN + targetCluster * BD.sectorsPerCluster)
            hd_design_and_scramble_cluster_neon(
                &cPlan, UInt32(targetCluster), psn, r0c, th0c, 0xFFFF_FFFF, &scratch, &fastBytes
            )
            #expect(fastBytes == refBytes)

            hd_sector_keystream_fast(psn, &key)
            for s in 0..<BD.sectorsPerCluster {
                let base = s * BD.bytesPerSector
                for o in 0..<BD.bytesPerSector { onDisc[base + o] = fastBytes[base + o] ^ key[o] }
            }
            for i in stride(from: 0, to: BD.payloadBytesPerCluster, by: 4) {
                let (rPhys, theta) = spiral.point(atChannelBit: clusterBit + BluRayPayloadLayout.channelBitOffsets[i])
                let s1to1 = field.sample(radiusMm: rPhys, thetaRad: theta)
                if s1to1.brightness >= 0.45 {
                    brightAt1to1 += 1
                    if onDisc[i] == RealDiscCarriers.bright6T[0] { brightMatched += 1 }
                } else if s1to1.brightness < 0.08 {
                    darkAt1to1 += 1
                    if onDisc[i] == RealDiscCarriers.darkBytes[0] { darkMatched += 1 }
                }
            }
        }
        #expect(brightAt1to1 > 500, "r=33 mm revolution must intersect the star at 1:1")
        #expect(darkAt1to1 > 500, "r=33 mm revolution must intersect dark field at 1:1")
        #expect(Double(brightMatched) >= 0.99 * Double(brightAt1to1), "1:1 physical bright marks match \(brightMatched)/\(brightAt1to1)")
        #expect(Double(darkMatched) >= 0.99 * Double(darkAt1to1), "1:1 physical dark marks match \(darkMatched)/\(darkAt1to1)")

        // Edge-to-edge artwork reaching r = 58 mm must NOT clip.
        let rimLayer = DiscLayer(
            name: "Outer Rim",
            content: .model3D(StarterModel.star.mesh),
            radiusMm: 53.0,
            angleDeg: 90,
            scale: 5.5,
            depthScale: 0.5,
            carrierPeriodUm: 1.19
        )
        project.layers = [rimLayer]
        let rimField = MultiviewProjector.project(project, options: .init(radialBins: 160, angularBins: 512, rasterSize: 320))
        let rimOuter = try #require(rimField.activeOuterRadiusMm())
        #expect(rimOuter >= 57.9, "edge-to-edge artwork reaches outer rim (\(rimOuter))")
        let rimWriter = try HybridISOWriter(project: project, field: rimField)
        #expect(rimWriter.plan.totalClusters == BD.clustersPerLayer, "edge-to-edge artwork must not clip")

        // Blank field returns nil activeOuterRadiusMm and keeps full outer radius safely.
        #expect(HologramField.blank().activeOuterRadiusMm() == nil)
        #expect(project.trimmedOuterRadiusMm(field: .blank()) == BD.outerRadiusMm)
    }

    // MARK: - 5. Batched SCSI Writes & Auto-Downgrade at LBA 0

    @Test func virtualTransportHandles4ClusterBatchedWrite12AndWrite10() {
        for streaming in [true, false] {
            let transport = VirtualBurnerTransport(supportsWrite12Streaming: streaming)
            var buf = [UInt8](repeating: 0x44, count: 4 * BD.payloadBytesPerCluster)
            let cdb = streaming
                ? MMCCDB.write12(lba: 0, blocks: 128)
                : MMCCDB.write10(lba: 0, blocks: 128)
            let r = buf.withUnsafeMutableBytes { raw in
                transport.execute(cdb, direction: .write, buffer: raw, timeoutMs: 5000)
            }
            #expect(r.ok)
            #expect(r.transferred == UInt64(4 * BD.payloadBytesPerCluster))
            #expect(transport.nextWritable == 128)
            #expect(transport.bytesWritten == Int64(4 * BD.payloadBytesPerCluster))
        }
    }

    @Test(arguments: [true, false])
    func multiClusterRejectionAtLBAZeroCleanlyDowngradesToSingleCluster(streaming: Bool) throws {
        // Mock bridge that rejects any WRITE > 32 sectors with ILLEGAL REQUEST (5/24/00)
        // without touching the disc (NWA stays 0).
        let transport = ScriptedTransport(VirtualBurnerTransport(supportsWrite12Streaming: streaming))
        transport.intercept = { cdb, _ in
            if cdb[0] == 0xAA, MMCCDB.be32(cdb, 6) > 32 { return .check(0x5, 0x24, 0x00) }
            if cdb[0] == 0x2A, MMCCDB.be16(cdb, 7) > 32 { return .check(0x5, 0x24, 0x00) }
            return nil
        }
        let outcome = runBurn(transport, .writer(try labWriter()), speed: .x6)
        #expect(outcome.error == nil && outcome.last?.stage == .completed)
        #expect(outcome.last?.clustersWritten == 64 && outcome.last?.totalClusters == 64)
        #expect(transport.inner.bytesWritten == Int64(64 * BD.payloadBytesPerCluster))
        #expect(transport.inner.finalized)
        let writeOp: UInt8 = streaming ? 0xAA : 0x2A
        // 1 rejected 128-sector write at LBA 0 + 64 successful 32-sector writes = 65 total!
        #expect(transport.count(writeOp) == 65)
        let singleWrites = transport.writes.dropFirst()
        #expect(singleWrites.allSatisfy { cdb in
            let blocks = cdb[0] == 0xAA ? MMCCDB.be32(cdb, 6) : UInt32(MMCCDB.be16(cdb, 7))
            return blocks == 32
        })
    }

    @Test func multiClusterShortTransferAtLBAZeroWithUntouchedDiscDowngrades() throws {
        // Bridge reports short transfer (0 bytes) at LBA 0 for >32 sectors while NWA remains 0.
        let transport = ScriptedTransport()
        transport.intercept = { cdb, _ in
            if cdb[0] == 0xAA, MMCCDB.be32(cdb, 6) > 32 {
                return SCSIResult(ioReturn: 0, status: 0, sense: nil, transferred: 0)
            }
            return nil
        }
        let outcome = runBurn(transport, .writer(try labWriter()))
        #expect(outcome.error == nil && outcome.last?.stage == .completed)
        #expect(transport.inner.bytesWritten == Int64(64 * BD.payloadBytesPerCluster))
        #expect(transport.count(0xAA) == 65)
    }

    // MARK: - 6. GET PERFORMANCE (0xAC Type 0x03) & Expanded BurnSpeed

    @Test func getPerformanceWriteSpeedsCDBAndParser() throws {
        let cdb = MMCCDB.getPerformanceWriteSpeeds(maxDescriptors: 16)
        #expect(cdb == [0xAC, 0x00, 0, 0, 0, 0, 0, 0, 0x00, 0x10, 0x03, 0x00])

        // Build synthetic 2-descriptor reply: 8× (35,960 kB/s) and 4× (17,980 kB/s).
        var resp = [UInt8](repeating: 0, count: 8 + 32)
        MMCCDB.put32(&resp, 0, 4 + 32)
        // Descriptor 0: 8×
        resp[8] = 0x08 // WRC = 1
        MMCCDB.put32(&resp, 12, UInt32(BD.sectorsPerLayer - 1))
        MMCCDB.put32(&resp, 16, 35_960)
        MMCCDB.put32(&resp, 20, 35_960)
        // Descriptor 1: 4×
        MMCCDB.put32(&resp, 28, UInt32(BD.sectorsPerLayer - 1))
        MMCCDB.put32(&resp, 32, 17_980)
        MMCCDB.put32(&resp, 36, 17_980)

        let descriptors = MMCCDB.parseWriteSpeedDescriptors(resp)
        #expect(descriptors.count == 2)
        #expect(descriptors[0].writeSpeedKBs == 35_960 && descriptors[0].rotationControl == 1)
        #expect(descriptors[1].writeSpeedKBs == 17_980)
        #expect(MMCCDB.maxWriteSpeedKBs(resp) == 35_960)
        #expect(MMCCDB.parseWriteSpeedDescriptors([0, 0, 0, 4, 0, 0, 0, 0]).isEmpty)
        #expect(MMCCDB.maxWriteSpeedKBs([]) == nil)

        // BurnSpeed values & probe resolution
        #expect(BurnSpeed.x2.kilobytesPerSecond == 8_990 && BurnSpeed.x2.label == "2×")
        #expect(BurnSpeed.x4.kilobytesPerSecond == 17_980 && BurnSpeed.x4.label == "4×")
        #expect(BurnSpeed.x6.kilobytesPerSecond == 26_970 && BurnSpeed.x6.label == "6×")
        #expect(BurnSpeed.max.kilobytesPerSecond == 53_940 && BurnSpeed.max.label == "Max")

        // VirtualBurnerTransport reports configurable max speed (e.g. 8× = 35,960 kB/s)
        let drive8x = VirtualBurnerTransport(maxWriteSpeedKBs: 35_960)
        let probe8x = try BurnSession(transport: drive8x).probe()
        #expect(probe8x.maxWriteSpeedKBs == 35_960 && probe8x.maxWriteSpeedX == 8)
        #expect(BurnSpeed.max.resolvedKilobytesPerSecond(probe: probe8x) == 35_960)

        // Unsupported GET PERFORMANCE skips gracefully and `.max` falls back to 12× (53,940 kB/s)
        let driveNoPerf = VirtualBurnerTransport(maxWriteSpeedKBs: nil)
        let probeNoPerf = try BurnSession(transport: driveNoPerf).probe()
        #expect(probeNoPerf.ready && probeNoPerf.maxWriteSpeedKBs == nil && probeNoPerf.maxWriteSpeedX == nil)
        #expect(BurnSpeed.max.resolvedKilobytesPerSecond(probe: probeNoPerf) == 53_940)

        // Verify SET STREAMING uses probed max speed with Exact = 0
        let scripted = ScriptedTransport(VirtualBurnerTransport(maxWriteSpeedKBs: 35_960))
        var setStreamingParam: [UInt8]?
        scripted.rewrite = { cdb, buffer, r in
            if cdb[0] == 0xB6, let buffer { setStreamingParam = Array(buffer) }
            return r
        }
        let outcome = runBurn(scripted, .writer(try labWriter()), speed: .max)
        #expect(outcome.error == nil && outcome.last?.stage == .completed)
        let param = try #require(setStreamingParam)
        #expect(param[0] == 0x00, "Exact = 0 so drive picks its safe top speed")
        #expect(MMCCDB.be32(param, 20) == 35_960, "SET STREAMING writeKBs matches probed 8× max speed")
    }
}
