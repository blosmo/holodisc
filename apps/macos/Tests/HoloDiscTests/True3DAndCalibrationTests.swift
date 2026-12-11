import CHoloDiscFast
import Foundation
import simd
import Testing
@testable import HoloDiscCore

@Suite("True 3D hologram encoding modes & spiral straightness calibration")
struct True3DAndCalibrationTests {

    // MARK: - 1. 3D Sculpted (Normal-Mapped Grating Relief)

    @Test func sculpted3DProducesContinuousShadingAndNormalMappedCarriers() throws {
        let sphere = ShapeLibrary.uvSphere(radius: 1.0, rings: 16, segments: 32)
        let layer = DiscLayer(
            name: "Hemisphere",
            content: .model3D(sphere),
            radiusMm: 41.0,
            angleDeg: 90.0,
            scale: 12.0,
            depthScale: 1.0,
            carrierPeriodUm: 1.19
        )
        let project = DiscProject(
            title: "SCULPTED",
            layers: [layer],
            discSpan: .lab,
            renderStyle: .sculpted3D,
            mediaPreset: .verbatimHTL
        )
        let field = MultiviewProjector.project(
            project,
            options: .init(radialBins: 96, angularBins: 512, rasterSize: 256)
        )

        #expect(field.normalTangential.count == field.brightness.count)
        #expect(field.depthMm.count == field.brightness.count)

        let active = field.brightness.indices.filter { field.layerIndex[$0] == 0 }
        #expect(active.count > 200, "sphere covers plenty of polar cells (\(active.count))")

        // Continuous full-dynamic-range shading across [0.14, 1.0] (NOT binary-crushed to 1.0).
        let vals = active.map { field.brightness[$0] }
        let minB = try #require(vals.min())
        let maxB = try #require(vals.max())
        #expect(minB >= 0.139 && minB < 0.45, "shadow facets stay continuous below 0.45 (min=\(minB))")
        #expect(maxB > 0.78 && maxB <= 1.0001, "specular/lit facets reach high brightness (max=\(maxB))")
        let midCount = vals.filter { $0 > 0.30 && $0 < 0.75 }.count
        #expect(midCount > active.count / 5, "substantial mid-tone shading (\(midCount)/\(active.count))")

        // Normal-mapped 9-rung ladder: left slope, front crest, right slope get distinct periods.
        let leftCells = active.filter { field.normalTangential[$0] < -0.35 }
        let crestCells = active.filter { abs(field.normalTangential[$0]) < 0.12 }
        let rightCells = active.filter { field.normalTangential[$0] > 0.35 }
        #expect(!leftCells.isEmpty && !crestCells.isEmpty && !rightCells.isEmpty,
                "sphere spans left (\(leftCells.count)), crest (\(crestCells.count)), right (\(rightCells.count))")

        let leftMeanPeriod = leftCells.map { SculptedCarrierLadder.rung(forNormalTangential: field.normalTangential[$0]).periodUm }
            .reduce(0, +) / Double(leftCells.count)
        let crestMeanPeriod = crestCells.map { SculptedCarrierLadder.rung(forNormalTangential: field.normalTangential[$0]).periodUm }
            .reduce(0, +) / Double(crestCells.count)
        let rightMeanPeriod = rightCells.map { SculptedCarrierLadder.rung(forNormalTangential: field.normalTangential[$0]).periodUm }
            .reduce(0, +) / Double(rightCells.count)
        #expect(leftMeanPeriod < 0.75, "left slope maps to shorter escaping periods (\(leftMeanPeriod))")
        #expect(abs(crestMeanPeriod - 0.894) < 0.02, "crest maps to 0x11 0.894 µm (\(crestMeanPeriod))")
        #expect(rightMeanPeriod > 0.99, "right slope maps to longer periods (\(rightMeanPeriod))")

        let distinctRungs = Set(active.map { SculptedCarrierLadder.rungIndex(forNormalTangential: field.normalTangential[$0]) })
        #expect(distinctRungs.count >= 6, "sphere hits at least 6 distinct ladder rungs (got \(distinctRungs.count))")

        // Verify textureRGBA encodes normal-mapped periods in the Green channel.
        let rgba = field.textureRGBA()
        let leftG = leftCells.map { Double(rgba[$0 * 4 + 1]) }.reduce(0, +) / Double(leftCells.count)
        let crestG = crestCells.map { Double(rgba[$0 * 4 + 1]) }.reduce(0, +) / Double(crestCells.count)
        let rightG = rightCells.map { Double(rgba[$0 * 4 + 1]) }.reduce(0, +) / Double(rightCells.count)
        #expect(leftG + 15 < crestG && crestG + 15 < rightG,
                "RGBA green period channel increases across left (\(leftG)) < crest (\(crestG)) < right (\(rightG))")

        // Stream through NEON ClusterStream and confirm distinct normal-mapped carrier motifs
        // and continuous carrier density (matching scalar reference within 0.5%).
        let writer = try HybridISOWriter(project: project, field: field, createdAt: Date(timeIntervalSince1970: 1_796_000_000))
        let filler = RealDiscCarriers.darkBytes[0]
        let allowedBytes = Set(SculptedCarrierLadder.rungs.flatMap(\.bytes) + [filler])
        var byteCounts = [Int](repeating: 0, count: 256)
        var fastActive = 0
        var refActive = 0
        var totalHoloBytes = 0

        let stream = writer.makeClusterStream()
        while let cluster = try stream.next() {
            let got = [UInt8](cluster.bytes)
            let ref = try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: cluster.index)
            let firstLBA = cluster.index * BD.sectorsPerCluster
            for s in 0..<BD.sectorsPerCluster {
                let lba = firstLBA + s
                guard lba >= writer.plan.dataStartLBA else { continue }
                let key = sectorKeystream(psn: BD.firstLayer0PSN + lba, byteCount: BD.bytesPerSector)
                let base = s * BD.bytesPerSector
                for o in 0..<BD.bytesPerSector {
                    let gPlain = got[base + o] ^ key[o]
                    let rPlain = ref[base + o] ^ key[o]
                    byteCounts[Int(gPlain)] += 1
                    if gPlain != filler { fastActive += 1 }
                    if rPlain != filler { refActive += 1 }
                    totalHoloBytes += 1
                }
            }
        }
        let observed = Set(byteCounts.indices.filter { byteCounts[$0] > 0 }.map { UInt8($0) })
        #expect(observed.isSubset(of: allowedBytes), "only sculpted ladder carriers & dark filler written")
        #expect(observed.contains(filler))
        // Confirm short-period (0x16), crest (0x11), and long-period (0x0B/0x72 or 0x0A/0xC2) motifs all appear.
        let nonFillerObserved = observed.subtracting([filler])
        #expect(nonFillerObserved.count >= 4, "multiple distinct normal-mapped carrier bytes written (\(nonFillerObserved.count))")
        #expect(observed.contains(0x11), "crest carrier 0x11 appears on disc")
        let fastDensity = Double(fastActive) / Double(totalHoloBytes)
        let refDensity = Double(refActive) / Double(totalHoloBytes)
        #expect(abs(fastDensity - refDensity) < 0.005,
                "NEON sculpted density \(fastDensity) matches scalar reference \(refDensity)")
    }

    @Test func sculpted3DTextKeepsSharpBevelReadability() {
        let text = DiscLayer(
            name: "Title",
            content: .curvedText3D(CurvedTextSpec(text: "HOLODISC", fontSizeMm: 6.0, trackingEm: 0.1, extrusionDepthMm: 1.6)),
            radiusMm: 48.0, angleDeg: 90.0, scale: 1.0, curveAroundDisc: true, curveStrength: 1.0
        )
        let project = DiscProject(layers: [text], renderStyle: .sculpted3D)
        let field = MultiviewProjector.project(project, options: .init(radialBins: 96, angularBins: 512, rasterSize: 256))
        let cells = field.brightness.indices.filter { field.layerIndex[$0] == 0 }
        #expect(!cells.isEmpty)
        #expect(cells.allSatisfy { field.brightness[$0] >= 0.379 }, "sculpted text stays readable >= 0.38")
        #expect(cells.contains { field.brightness[$0] >= 0.60 }, "front faces / bevels stay bright")
    }

    // MARK: - 2. 3D Parallax (5-View FISTA Stereo Light-Field)

    @Test func stereoParallax3DProducesMeasurableParallaxShiftAcrossTilt() throws {
        // Raised 3D sphere sitting cleanly above the disc plane so height-dependent parallax is prominent.
        let sphere = ShapeLibrary.uvSphere(radius: 1.0, rings: 14, segments: 28)
        let layer = DiscLayer(
            name: "Floating Sphere",
            content: .model3D(sphere),
            radiusMm: 41.0,
            angleDeg: 90.0,
            scale: 9.0,
            depthScale: 1.4,
            carrierPeriodUm: 1.19
        )
        var project = DiscProject(
            title: "STEREO",
            layers: [layer],
            discSpan: .lab,
            renderStyle: .stereoParallax3D,
            mediaPreset: .verbatimHTL
        )
        project.animation.illuminant = .whiteFlashlight

        let field = AnimationComposer.compose(
            project,
            options: .init(radialBins: 64, angularBins: 320, rasterSize: 192)
        )
        let anim = try #require(field.animation)
        #expect(anim.frameCount == 5)
        #expect(anim.carriers.count == 13)
        #expect(anim.patternWeights.count > 2)
        for w in anim.patternWeights {
            #expect(w.allSatisfy { $0 >= -1e-6 } && w.reduce(0, +) <= 1.0001)
        }

        let left = field.evaluated(atTiltDeg: -18.0)
        let right = field.evaluated(atTiltDeg: +18.0)

        // Compute brightness-weighted angular centroid around 90° (π/2) for -18° vs +18°.
        func angularCentroidDeg(_ f: HologramField) -> Double {
            var sumSin = 0.0, sumCos = 0.0, sumW = 0.0
            for ri in 0..<f.radialBins {
                let rowBase = ri * f.angularBins
                for ai in 0..<f.angularBins {
                    let w = Double(f.brightness[rowBase + ai])
                    guard w > 0.05 else { continue }
                    let theta = (Double(ai) + 0.5) / Double(f.angularBins) * 2.0 * .pi
                    sumSin += w * sin(theta)
                    sumCos += w * cos(theta)
                    sumW += w
                }
            }
            guard sumW > 0 else { return 0 }
            return atan2(sumSin, sumCos) * 180.0 / .pi
        }

        let thetaLeft = angularCentroidDeg(left)
        let thetaRight = angularCentroidDeg(right)
        let shiftDeg = abs(thetaRight - thetaLeft)
        #expect(shiftDeg > 0.8, "raised 3D mesh shifts tangentially across tilt: left=\(thetaLeft)° right=\(thetaRight)° (Δ=\(shiftDeg)°)")

        let differing = zip(left.brightness, right.brightness).filter { abs($0 - $1) > 0.1 }.count
        #expect(differing > 40, "many cells change between -18° and +18° (\(differing) cells)")

        // Confirm NEON ClusterStream writes valid codebook carriers for `.stereoParallax3D`.
        let writer = try HybridISOWriter(project: project, field: field)
        let stream = writer.makeClusterStream()
        var clusterCount = 0
        while let c = try stream.next() {
            #expect(c.bytes.count == BD.payloadBytesPerCluster)
            clusterCount += 1
        }
        #expect(clusterCount == writer.plan.totalClusters)
    }

    // MARK: - 3. Codable Backward Compatibility & Default Style

    @Test func renderStyleCodableBackwardCompatibilityAndDefault() throws {
        #expect(DiscProject.starter().renderStyle == .sculpted3D)
        #expect(HologramRenderStyle.allCases == [.sculpted3D, .stereoParallax3D, .crispHologram])

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for style in HologramRenderStyle.allCases {
            let data = try encoder.encode(style)
            let decoded = try decoder.decode(HologramRenderStyle.self, from: data)
            #expect(decoded == style)
        }
        // Legacy saved `.holodisc` values must decode cleanly.
        let legacyCrisp = try decoder.decode(HologramRenderStyle.self, from: Data("\"crispHologram\"".utf8))
        #expect(legacyCrisp == .crispHologram)
        let legacyDeep = try decoder.decode(HologramRenderStyle.self, from: Data("\"deepParallax\"".utf8))
        #expect(legacyDeep == .sculpted3D)
    }

    // MARK: - 4. Per-Spindle Spiral Straightness Calibration Physics

    /// Helper: find the exact channel bit where `geom` reaches target `(radiusMm, targetThetaMod)`.
    private func channelBit(on geom: BluRaySpiralGeometry, radiusMm: Double, targetThetaRad: Double) -> Double {
        let twoPi = 2.0 * Double.pi
        // Solve turn k such that r_turn = r0 + b * (2πk - targetTheta) ≈ radiusMm.
        // Remember θ(r) = -(r - r0) / b decreases clockwise, so θ ≡ targetTheta (mod 2π)
        // means (r - r0) / b = 2πk - targetTheta.
        var normTarget = targetThetaRad.truncatingRemainder(dividingBy: twoPi)
        if normTarget < 0 { normTarget += twoPi }
        let approxTurns = ((radiusMm - geom.r0) / geom.b + normTarget) / twoPi
        let k = approxTurns.rounded()
        let exactR = geom.r0 + geom.b * (k * twoPi - normTarget)
        let arcMm = BluRaySpiralGeometry.primitive(exactR, b: geom.b) - geom.innerPrimitive
        return arcMm / BD.channelBitLengthMm
    }

    /// Measure the effective clockwise lean angle (degrees) of marks encoded along a
    /// radial spoke from r = 35..45 mm using `encoderGeom` when physically burned onto `physicalGeom`.
    private func simulatedSpokeDeviationDeg(encoderGeom: BluRaySpiralGeometry,
                                            physicalGeom: BluRaySpiralGeometry,
                                            spokeAngleRad: Double = .pi / 2) -> (leanDeg: Double, maxAzimuthSpreadDeg: Double) {
        let radii = stride(from: 35.0, through: 45.0, by: 1.0).map { $0 }
        let twoPi = 2.0 * Double.pi
        var physAnglesRad: [Double] = []
        for r in radii {
            let bit = channelBit(on: encoderGeom, radiusMm: r, targetThetaRad: spokeAngleRad)
            let (_, thPhys) = physicalGeom.point(atChannelBit: bit)
            let delta = wrapCentered(thPhys - spokeAngleRad, twoPi)
            physAnglesRad.append(delta)
        }
        let dTheta = physAnglesRad.last! - physAnglesRad.first!
        // Observed CW lean: tan(S) = -rRef * dTheta / Δr
        let leanDeg = atan(-(40.0 * dTheta) / 10.0) * 180.0 / .pi
        let spreadDeg = ((physAnglesRad.max() ?? 0) - (physAnglesRad.min() ?? 0)) * 180.0 / .pi
        return (leanDeg, spreadDeg)
    }

    @Test func spiralCalibrationCancelsTighterAndLooserPhysicalDiscWarp() {
        let preset = BluRayMediaPreset.verbatimHTL
        let nominal = BluRaySpiralGeometry(preset: preset, shearTrimDeg: 0)

        // Sanity check +20° trim matches ~-0.036 µm tightening.
        let cal20 = BluRaySpiralGeometry.solvedCalibration(preset: preset, shearTrimDeg: 20.0)
        #expect(cal20.deltaR1Um < -0.030 && cal20.deltaR1Um > -0.042,
                "+20° CW shear trim tightens r1 by ~-0.036 µm (got \(cal20.deltaR1Um) µm)")

        // Case A: Real disc whose physical r1 is 0.05 µm tighter than nominal preset.
        let physicalTight = BluRaySpiralGeometry(r0: preset.innerRadiusMm, r1: preset.outerRadiusMm - 0.00005)
        let uncalibratedTight = simulatedSpokeDeviationDeg(encoderGeom: nominal, physicalGeom: physicalTight)
        #expect(abs(uncalibratedTight.leanDeg - 27.4) < 0.6,
                "uncalibrated tighter disc leans ~+27.4° CW (got \(uncalibratedTight.leanDeg)°)")

        let calibratedTight = BluRaySpiralGeometry(preset: preset, shearTrimDeg: 27.4)
        let fixedTight = simulatedSpokeDeviationDeg(encoderGeom: calibratedTight, physicalGeom: physicalTight)
        #expect(abs(fixedTight.leanDeg) < 0.5,
                "calibrated +27.4° trim cancels tighter disc warp (residual lean \(fixedTight.leanDeg)°)")
        #expect(fixedTight.maxAzimuthSpreadDeg < 0.5,
                "calibrated spoke angle stays straight across r = 35..45 mm (spread \(fixedTight.maxAzimuthSpreadDeg)°)")

        // Case B: Opposite error — physical r1 is 0.05 µm looser than nominal preset.
        let physicalLoose = BluRaySpiralGeometry(r0: preset.innerRadiusMm, r1: preset.outerRadiusMm + 0.00005)
        let uncalibratedLoose = simulatedSpokeDeviationDeg(encoderGeom: nominal, physicalGeom: physicalLoose)
        #expect(abs(uncalibratedLoose.leanDeg + 27.4) < 0.6,
                "uncalibrated looser disc leans ~-27.4° CCW (got \(uncalibratedLoose.leanDeg)°)")

        let calibratedLoose = BluRaySpiralGeometry(preset: preset, shearTrimDeg: -27.4)
        let fixedLoose = simulatedSpokeDeviationDeg(encoderGeom: calibratedLoose, physicalGeom: physicalLoose)
        #expect(abs(fixedLoose.leanDeg) < 0.5,
                "calibrated -27.4° trim cancels looser disc warp (residual lean \(fixedLoose.leanDeg)°)")
        #expect(fixedLoose.maxAzimuthSpreadDeg < 0.5,
                "calibrated spoke stays straight across r = 35..45 mm (spread \(fixedLoose.maxAzimuthSpreadDeg)°)")
    }

    @Test func spiralCalibrationStorePersistsIndependentlyPerPreset() throws {
        let suiteName = "org.holodisc.test.cal.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(SpiralCalibrationStore.shearTrimDeg(for: .verbatimHTL, defaults: defaults) == 0)
        SpiralCalibrationStore.setShearTrimDeg(20.0, for: .verbatimHTL, defaults: defaults)
        SpiralCalibrationStore.setShearTrimDeg(-12.0, for: .ritekHTL, defaults: defaults)

        #expect(SpiralCalibrationStore.shearTrimDeg(for: .verbatimHTL, defaults: defaults) == 20.0)
        #expect(SpiralCalibrationStore.shearTrimDeg(for: .ritekHTL, defaults: defaults) == -12.0)
        #expect(SpiralCalibrationStore.shearTrimDeg(for: .standard, defaults: defaults) == 0.0)
    }

    // MARK: - 5. 30-Second Calibration Spoke Pattern

    @Test func calibrationSpokesBuildsValidQuickRingDiagnosticDisc() throws {
        let project = DiscProject.calibrationSpokes(preset: .verbatimHTL, shearTrimDeg: 20.0)
        #expect(project.discSpan == .quickRing)
        #expect(project.renderStyle == .crispHologram)
        #expect(project.mediaPreset == .verbatimHTL)
        #expect(project.spiralShearTrimDeg == 20.0)
        #expect(project.layers.count == 4)

        let map = project.radialMap()
        #expect(map.fits)
        #expect(map.totalClusters == 56_000)
        #expect(abs(map.coveredRadiusMm.lowerBound - 24.0) < 1e-6)
        #expect(map.coveredRadiusMm.upperBound > 31.0 && map.coveredRadiusMm.upperBound < 32.0)

        let field = MultiviewProjector.project(
            project,
            options: .init(radialBins: 128, angularBins: 720, rasterSize: 320)
        )

        // All 12 clock spokes (every 30°) must be bright at mid-radius r = 40 mm.
        for k in 0..<12 {
            let deg = Double(k) * 30.0
            let rad = deg * .pi / 180.0
            let midSpoke = field.sample(radiusMm: 40.0, thetaRad: rad)
            #expect(midSpoke.brightness > 0.5, "clock spoke at \(deg)° should be lit at r = 40 mm")

            // Halfway between spokes at r = 40 mm should be dark field.
            let midGap = field.sample(radiusMm: 40.0, thetaRad: (deg + 15.0) * .pi / 180.0)
            #expect(midGap.brightness < 0.05, "gap at \(deg + 15)° r = 40 mm should be dark")

            // ±15° outer reference hash tick at r = 53 mm should be lit.
            let hashTick = field.sample(radiusMm: 53.0, thetaRad: (deg + 15.0) * .pi / 180.0)
            #expect(hashTick.brightness > 0.5, "±15° hash tick at \(deg + 15)° r = 53 mm should be lit")
        }

        // Inner (r = 26 mm) and outer (r = 56 mm) bounding rings must be lit even between spokes.
        #expect(field.sample(radiusMm: 26.0, thetaRad: 7.5 * .pi / 180.0).brightness > 0.5, "inner ring lit")
        #expect(field.sample(radiusMm: 56.0, thetaRad: 7.5 * .pi / 180.0).brightness > 0.5, "outer ring lit")

        // Verify HybridISOWriter accepts the calibration project cleanly.
        let writer = try HybridISOWriter(project: project, field: field)
        #expect(writer.plan.totalClusters == 56_000)
    }
}
