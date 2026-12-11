import Foundation
import Testing
@testable import HoloDiscCore

/// Golden values generated from `apps/holodisc/src/bd/*.ts` (web + CLI engine).
@Suite("BD parity with the TypeScript engine")
struct BDParityTests {
    @Test func constants() {
        #expect(BD.innerRadiusMm == 24.0)
        #expect(BD.outerRadiusMm == 58.0)
        #expect(BD.rimMm == 60.0)
        #expect(BD.trackPitchUm == 0.320)
        #expect(BD.channelBitLengthNm == 74.5)
        #expect(BD.bytesPerSector == 2048)
        #expect(BD.sectorsPerCluster == 32)
        #expect(BD.payloadBytesPerCluster == 65536)
        #expect(BD.sectorsPerLayer == 12_219_392)
        #expect(BD.clustersPerLayer == 381_856)
        #expect(BD.firstLayer0PSN == 0x0010_0000)
        #expect(BD.polycarbonateN == 1.60)
    }

    @Test func trackGeometry() {
        let g = BD.geometry
        #expect(abs(g.clusterLengthMm - 71.679132) < 1e-9)
        #expect(abs(g.radiusAfterClusters(64) - 24.009732928369274) < 1e-9)
        #expect(abs(g.radiusAfterClusters(1024) - 24.15525625336888) < 1e-9)
        #expect(abs(g.radiusAfterClusters(BD.clustersPerLayer) - 57.999982995284924) < 1e-7)
        #expect(g.clustersToRadius(40) == 140_252)
        let loc = g.locatePsn(0x100000 + 5_000_000)
        #expect(loc.clusterIndex == 156_250)
        #expect(abs(loc.radiusMm - 41.43439172272509) < 1e-8)
        #expect(abs(loc.thetaRad - 2.979068740744495) < 1e-4)
        #expect(loc.revolution == 54_482)
        #expect(abs(loc.interTrackSlipNm - 120.59347414970398) < 0.05)
        let (r, iterations) = g.radiusAtArc(12345.678)
        #expect(iterations <= 4)
        #expect(abs(g.arcLengthAtRadius(r) - 12345.678) < 1e-7)
        let near = g.nearestCluster(radiusMm: loc.radiusMm, thetaRad: loc.thetaRad)
        #expect(abs(near.radialErrorUm) < 0.2)
    }

    @Test func spiralGeometryEndpoints() {
        let g = BluRaySpiralGeometry(preset: .verbatimHTL)
        #expect(abs(g.trackPitchUm - 0.32) < 0.01)
        let start = g.point(atChannelBit: 0)
        #expect(abs(start.radiusMm - 23.987042157339335) < 1e-9)
        #expect(start.thetaRad == 0)
        let endBit = Double(BD.clustersPerLayer) * Double(BD.channelBitsPerRUB)
        let end = g.point(atChannelBit: endBit)
        #expect(abs(end.radiusMm - 57.987960341783236) < 1e-6)
        #expect(end.thetaRad < 0)
        let mid = g.point(atChannelBit: endBit / 2)
        #expect(mid.thetaRad < 0 && mid.thetaRad > end.thetaRad, "clockwise: θ decreases along the track")
        #expect(mid.radiusMm > start.radiusMm && mid.radiusMm < end.radiusMm)
        let standard = BluRaySpiralGeometry(preset: .standard)
        #expect(abs(standard.point(atChannelBit: endBit).radiusMm - 58.0) < 1e-6)
    }

    @Test func ldcPayloadLayoutIsBijective() {
        #expect(BluRayPayloadLayout.framePayloads.count == 432)
        // 416 frames carry 152 user bytes; the 16 frames holding the 128 EDC bytes carry 144.
        let counts = BluRayPayloadLayout.framePayloads.map(\.count)
        #expect(counts.filter { $0 == 152 }.count == 416)
        #expect(counts.filter { $0 == 144 }.count == 16)
        #expect(counts.reduce(0, +) == BD.payloadBytesPerCluster)
        #expect(BluRayPayloadLayout.physicalOrder.count == BD.payloadBytesPerCluster)
        #expect(Set(BluRayPayloadLayout.physicalOrder).count == BD.payloadBytesPerCluster)
        var seen = Set<Int>()
        for s in 0..<BD.sectorsPerCluster {
            for b in 0..<BD.dataFrameBytes {
                let p = BluRayPayloadLayout.ldcPosition(sector: s, byte: b)
                #expect((0..<432).contains(p.frame) && (0..<152).contains(p.ldcCol))
                seen.insert(p.frame * 152 + p.ldcCol)
            }
        }
        #expect(seen.count == 432 * 152, "user + EDC bytes fill every LDC cell exactly once")
        let offsets = BluRayPayloadLayout.channelBitOffsets
        #expect(offsets.allSatisfy { $0 > 2760 && $0 < Double(BD.channelBitsPerRUB) })
        #expect(zip(BluRayPayloadLayout.physicalOrder, BluRayPayloadLayout.physicalOrder.dropFirst())
            .allSatisfy { offsets[$0] < offsets[$1] })
    }

    /// Runs the burner's forward ISO/IEC 30190 pipeline (EDC → §13.4 scramble
    /// → LDC interleave into 432 recording frames) on a writer cluster and
    /// checks every recorded byte lands as the designed carrier at its
    /// clockwise (r, θ).
    @Test func forwardHardwareLdcEdcScramblerRoundTrip() throws {
        var star = DiscLayer(name: "Star", content: .model3D(StarterModel.star.mesh), radiusMm: 41, angleDeg: 90,
                             scale: 16, carrierPeriodUm: 1.19)
        star.depthScale = 0.6
        let project = DiscProject(layers: [star], discSpan: .band, renderStyle: .crispHologram)
        let field = MultiviewProjector.project(project, options: .init(radialBins: 96, angularBins: 512, rasterSize: 256))
        let writer = try HybridISOWriter(project: project, field: field)
        let clusterIndex = 500
        let stream = writer.makeClusterStream()
        var cluster: ISOCluster?
        for _ in 0...clusterIndex { cluster = try stream.next() }
        let user = [UInt8](try #require(cluster).bytes)
        #expect(user.count == BD.payloadBytesPerCluster)

        // Forward hardware pipeline.
        var frames = [[UInt8]](repeating: [UInt8](repeating: 0, count: 152), count: 432)
        for s in 0..<BD.sectorsPerCluster {
            let psn = BD.firstLayer0PSN + clusterIndex * BD.sectorsPerCluster + s
            let sectorBytes = Array(user[(s * 2048)..<((s + 1) * 2048)])
            let edc = computeBluRayEdc(sectorBytes)
            let dataFrame = sectorBytes + edc
            let key = sectorKeystream(psn: psn)
            let scrambled = zip(dataFrame, key).map { $0 ^ $1 }
            // The drive's own EDC survives descrambling and validates.
            let descrambled = zip(scrambled, key).map { $0 ^ $1 }
            #expect(computeBluRayEdc(descrambled[0..<2048]) == Array(descrambled[2048...]))
            for b in 0..<BD.dataFrameBytes {
                let p = BluRayPayloadLayout.ldcPosition(sector: s, byte: b)
                frames[p.frame][p.ldcCol] = scrambled[b]
            }
        }

        // Expected carrier per recorded byte from its own (r, θ).
        let spiral = BluRaySpiralGeometry(preset: project.mediaPreset)
        let endBit = Double(writer.plan.totalClusters) * Double(BD.channelBitsPerRUB)
        let covered = spiral.r0...spiral.point(atChannelBit: endBit).radiusMm
        let clusterBit = Double(clusterIndex) * Double(BD.channelBitsPerRUB)
        var brightTotal = 0, brightOK = 0, brightUpper = 0, darkTotal = 0, darkOK = 0
        for i in 0..<BD.payloadBytesPerCluster {
            let pos = BluRayPayloadLayout.ldcFrameAndCol[i]
            let onDisc = frames[pos.frame][pos.ldcCol]
            let (r, theta) = spiral.point(atChannelBit: clusterBit + BluRayPayloadLayout.channelBitOffsets[i])
            let design = min(field.rMaxMm - 1e-9, DiscProject.designRadius(physical: r, covered: covered))
            let sample = field.sample(radiusMm: design, thetaRad: theta)
            if sample.brightness >= 0.45 && sample.layer == 0 {
                brightTotal += 1
                if onDisc == RealDiscCarriers.bright6T[0] { brightOK += 1 }
                if sin(theta) > 0 { brightUpper += 1 }
            } else if sample.brightness < 0.08 {
                darkTotal += 1
                if onDisc == RealDiscCarriers.darkBytes[0] { darkOK += 1 }
            }
        }
        #expect(brightTotal > 1000, "cluster 500 crosses the star")
        #expect(darkTotal > 1000, "cluster 500 crosses the dark field")
        #expect(Double(brightOK) >= 0.995 * Double(brightTotal), "bright bytes record 0x44: \(brightOK)/\(brightTotal)")
        #expect(Double(darkOK) >= 0.995 * Double(darkTotal), "dark bytes record 0xAA: \(darkOK)/\(darkTotal)")
        #expect(brightUpper == brightTotal, "a 90° layer lands at y > 0 on the clockwise data side")
    }

    @Test func edc() {
        let sector = (0..<2048).map { UInt8(($0 * 7 + 3) & 255) }
        #expect(computeBluRayEdc(sector) == [0xB0, 0xDE, 0x18, 0xE5])
        #expect(computeBluRayEdc([UInt8](repeating: 0, count: 2048)) == [0, 0, 0, 0])
        let bitwise = computeBluRayEdcBitwise(sector)
        #expect(bitwise == 0xB0DE_18E5)
    }

    @Test func scramblerKeystreams() {
        func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
        #expect(hex(scramblerKeystream(psn: 0x100000, byteCount: 16)) == "00888d0d2da45e2cdefc51f9e3fa92f4")
        // §13.4: every data frame of a cluster restarts the register at byte 0.
        #expect(scramblerKeystream(psn: 0x100007, byteCount: 16) == scramblerKeystream(psn: 0x100000, byteCount: 16))
        #expect(scramblerKeystream(psn: 0x100020, byteCount: 16) != scramblerKeystream(psn: 0x100000, byteCount: 16))
        #expect(scramblerKeystream(psn: 0x100013, byteCount: 64) == scramblerKeystreamBitwise(psn: 0x100013, byteCount: 64))
        #expect(sectorKeystream(psn: 0x100013) == scramblerKeystreamBitwise(psn: 0x100000, byteCount: BD.dataFrameBytes))
        let cluster = clusterKeystream(psn: 0x100040)
        let sector = sectorKeystream(psn: 0x100040)
        for s in 0..<BD.sectorsPerCluster {
            #expect(Array(cluster[(s * BD.dataFrameBytes)..<((s + 1) * BD.dataFrameBytes)]) == sector)
        }
        var cache = ClusterKeyCache()
        #expect(cache.key(for: 0x10005F) == sector)
        #expect(scramblerSeed(psn: 0x123456) == UInt16(0x8000 | ((0x123456 >> 5) & 0x7FFF)))
    }

    @Test func scramblerInversionRoundTrip() throws {
        let target = repeatBytes([0x0B, 0x72], count: 2048)
        for psn in [0x100000, 0x100011, 0x2ABCDE] {
            let payload = try invertSectorScrambler(target, psn: psn)
            let check = verifyInvertedSector(payload: payload, target: target, psn: psn)
            #expect(check.ok)
            #expect(check.edc == computeBluRayEdc(payload))
        }
        #expect(throws: ScramblerError.self) { try invertSectorScrambler([1, 2, 3], psn: 0x100000) }
    }

    @Test(arguments: [
        ("0xAA", 3, 0.333333, 0, "01010101010101010101010101010101010101010101010101010100"),
        ("0x44", 6, 0.178233, 0, "00000000000000000000000000010000000000000000000000000000"),
        ("0x11", 6, 0.177445, 0, "10000000000000000000000000001100000000000000000000000000"),
        ("0x09", 4, 0.172713, 0, "00101000101010001010100010101000100010101000101010001011"),
        ("0x9E", 2, 0.404311, 0, "00110110100101101001011010010011011010010110100101101000"),
        ("0x0B 0x72", 2, 0.284963, 4, "01100000111000010100000011101110000101000000111000010100"),
        ("77 9D E7 79 DE", 2, 0.404837, 0, "01010101010101010101010101010101010101010101010101010100"),
    ])
    func presetPatternAnalysis(label: String, dominant: Int, density: Double, rmtr: Int, dc: String) throws {
        let pattern = try #require(presetBytePatterns.first { $0.label == label })
        let a = analyzeBytePattern(pattern.bytes)
        #expect(a.waveform.dominantRun == dominant)
        #expect(abs(a.waveform.transitionDensity - density) < 5e-7)
        #expect(a.waveform.channelBits.count == 3804)
        #expect(a.rmtrSubstitutions == rmtr)
        #expect(a.waveform.rllOk)
        #expect(a.dcBits.map(String.init).joined() == dc)
        #expect(checkRll17(a.waveform.channelBits).ok)
    }

    @Test func modulatorGolden() {
        let bits = modulate17PP(bytesToBits([0xAA, 0x44, 0x0B, 0x72]))
        #expect(bits.map(String.init).joined() == "001001001001010000100010100000001000010101010000")
    }

    @Test func modulatorRoundTrip() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<40 {
            let n = 2 * Int.random(in: 8...200, using: &rng)
            let data = (0..<n).map { _ in UInt8.random(in: 0...1, using: &rng) }
            let channel = modulate17PP(data)
            #expect(channel.count == n * 3 / 2)
            #expect(checkRll17(channel).ok)
            // The final word may be a termination code, so (like the TS suite) compare all but 8 bits.
            #expect(demodulate17PP(channel, dataLength: n - 8) == Array(data.prefix(n - 8)))
        }
        #expect(modulate17PP(bytesToBits([0x80]).prefix(4).map { $0 }).map(String.init).joined() == "001010")
    }

    @Test func cieAndSpectralLines() {
        let c = cie1931(550)
        #expect(abs(c.x - 0.4341095544026694) < 1e-12)
        #expect(abs(c.y - 0.9944640423503152) < 1e-12)
        #expect(abs(c.z - 0.008827151705795048) < 1e-12)
        #expect(wavelengthToHex(450) == "#5600FF")
        #expect(wavelengthToHex(550) == "#00FF00")
        #expect(wavelengthToHex(650) == "#FF0000")
    }

    @Test func orderClassificationAndBudgets() {
        #expect(classifyOrder(0.5, 0.2) == .escaping)
        #expect(classifyOrder(1.2, 0) == .tirWaveguide)
        #expect(classifyOrder(1.7, 0) == .evanescent)
        let cmp = compareBdVsDvdTir()
        #expect(abs(cmp.bd.escapingFraction - 0.11930679930078038) < 1e-12)
        #expect(abs(cmp.bd.tirFraction - 0.29918033150080353) < 1e-12)
        #expect(abs(cmp.dvd.escapingFraction - 0.6302800076343281) < 1e-12)
        #expect(cmp.dvd.firstEscapeIncidenceDeg == 0)
        #expect(cmp.bd.firstEscapeIncidenceDeg == 16)
        #expect(cmp.glareRatio > 5)
    }

    @Test func spectrumOf8TCarrier() throws {
        let a = analyzeBytePattern([0x0B, 0x72])
        let s = spectrumToCieXyzSrgb(transitionsToUm(a.waveform.transitions),
                                     totalLenUm: Double(a.waveform.channelBits.count) * BD.channelBitLengthNm / 1000)
        #expect(s.hex == "#FB4AFF")
        #expect(s.peakWavelengthNm == 650)
        #expect(abs(s.escapingFraction - 0.5426212944569463) < 1e-9)
        #expect(abs(s.tirFraction - 0.26790127479968373) < 1e-9)
    }

    @Test func gratingSolver() {
        #expect(CarrierLibrary.darkField.label == "77 9D E7 79 DE")
        let periods = CarrierLibrary.presets.map { String(format: "%.4f", $0.periodUm) }
        #expect(periods == ["0.4470", "0.8926", "0.8940", "0.8945", "0.3575", "0.5112", "0.3193"])
        let cell = solveGratingCell(targetPeriodUm: 1.19, brilliance: 1)
        #expect(cell.carrier.label == "0x11")
        #expect(cell.filler.label == "77 9D E7 79 DE")
        #expect(solveGratingCell(targetPeriodUm: 1, brilliance: 0).duty == 0)
        let lobes = lobeGeometry(lightElevationDeg: 35, periodUm: cell.carrier.periodUm)
        #expect(lobes.plusOneDeg != nil)
    }

    /// Both orders come from one incident ray: u_d = u_i ± λ/Λ.
    @Test func lobeGeometryHoldsTheIncidentRayFixed() throws {
        let deg = 180 / Double.pi
        let q = 0.55 / 0.894                                   // λ/Λ at 550 nm on the 0.894 µm carrier
        // Normal incidence: the twins are mirror images, 2·asin(λ/Λ) apart.
        let normal = lobeGeometry(lightElevationDeg: 90, periodUm: 0.894)
        let plus = try #require(normal.plusOneDeg), minus = try #require(normal.minusOneDeg)
        let normalTwin = try #require(normal.twinSeparationDeg)
        #expect(abs(plus - asin(q) * deg) < 1e-9 && abs(minus - plus) < 1e-9)
        #expect(abs(plus - 37.97) < 0.01)
        #expect(abs(normalTwin - 2 * plus) < 1e-9)
        #expect(normal.plusOneClass == .escaping && normal.minusOneClass == .escaping)

        // Steep light (80°): +1 crosses the normal, −1 stays on the lamp's side.
        let ui = -cos(80 / deg)
        let steep = lobeGeometry(lightElevationDeg: 80, periodUm: 0.894)
        let steepPlus = try #require(steep.plusOneDeg), steepMinus = try #require(steep.minusOneDeg)
        let steepTwin = try #require(steep.twinSeparationDeg)
        #expect(abs(steepPlus - asin(ui + q) * deg) < 1e-9)
        #expect(abs(steepMinus - asin(q - ui) * deg) < 1e-9)
        #expect(abs(steepPlus - 26.2) < 0.05 && abs(steepMinus - 52.08) < 0.05)
        #expect(abs(steepTwin - (asin(ui + q) + asin(q - ui)) * deg) < 1e-9)
        #expect(abs(steepTwin - 78.29) < 0.05)

        // Raking light (35°): −1 is pushed past the critical angle and trapped.
        let raking = lobeGeometry(lightElevationDeg: 35, periodUm: 0.894)
        let rakingPlus = try #require(raking.plusOneDeg)
        #expect(abs(rakingPlus - asin(cos(35 / deg) - q) * deg) < 1e-9)
        #expect(abs(rakingPlus - 11.77) < 0.01)
        #expect(raking.plusOneClass == .escaping && raking.minusOneClass == .tirWaveguide)
        #expect(raking.minusOneDeg == nil && raking.twinSeparationDeg == nil)
        #expect(raking.plusOneDispersionDeg > 5, "400–700 nm fans out across the +1 lobe")
    }
}
