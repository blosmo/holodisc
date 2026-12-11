import Foundation
import simd
import Testing
@testable import HoloDiscCore

@Suite("True 3D rotating parallax holograms: coherent bursts, 3D Euler, shaded FISTA & HOLODISC_3D_DEPTH_V1")
struct Rotating3DParallaxTests {

    // MARK: - Fix 1: Coherent Grating Burst Dithering in HD_CELL_ANIM

    @Test func animCellEmitsCoherentMultiByteCarrierBurstsNotSingleByteAlternation() throws {
        var project = DiscProject.rotating3DShowcase(preset: .cmcmagBA5, shearTrimDeg: -3.0)
        project.discSpan = .lab
        let field = AnimationComposer.compose(
            project,
            options: .init(radialBins: 64, angularBins: 256, rasterSize: 192)
        )
        let anim = try #require(field.animation)
        let writer = try HybridISOWriter(project: project, field: field, createdAt: Date(timeIntervalSince1970: 1_796_000_000))
        let filler = RealDiscCarriers.darkBytes[0]

        // Identify all multi-byte codebook motifs (e.g. 7T 7-byte, 9T 3-byte, 10T/13T/14T/15T 5-byte, 11T 4-byte, 16T 2-byte).
        let multiByteMotifs: [[UInt8]] = anim.carriers.map(\.bytes).filter { $0.count > 1 }
        #expect(!multiByteMotifs.isEmpty)

        var longestMultiByteRun = 0
        var multiByteRunsAtLeast16 = 0
        var longestSingleByteCarrierRun = 0
        var singleByteRunsAtLeast16 = 0
        var totalActiveBytes = 0

        let stream = writer.makeClusterStream()
        while let cluster = try stream.next() {
            let bytes = [UInt8](cluster.bytes)
            let firstLBA = cluster.index * BD.sectorsPerCluster
            var isHolo = [Bool](repeating: true, count: BD.sectorsPerCluster)
            var plain = [UInt8](repeating: filler, count: BD.payloadBytesPerCluster)
            for s in 0..<BD.sectorsPerCluster {
                let lba = firstLBA + s
                if lba < writer.plan.dataStartLBA {
                    isHolo[s] = false
                    continue
                }
                let key = sectorKeystream(psn: BD.firstLayer0PSN + lba, byteCount: BD.bytesPerSector)
                let base = s * BD.bytesPerSector
                for o in 0..<BD.bytesPerSector {
                    plain[base + o] = bytes[base + o] ^ key[o]
                }
            }

            // Walk physical recording-frame track order and measure coherent carrier burst lengths.
            for frame in 0..<BluRayPayloadLayout.recordingFrames {
                let entries = BluRayPayloadLayout.framePayloads[frame]
                var track: [UInt8] = []
                track.reserveCapacity(entries.count)
                for e in entries {
                    let idx = e.payloadIndex
                    if isHolo[idx >> 11] {
                        let b = plain[idx]
                        track.append(b)
                        if b != filler { totalActiveBytes += 1 }
                    }
                }
                guard track.count >= 16 else { continue }

                // Check single-byte non-filler carrier runs (e.g., 0x11, 0x16).
                var i = 0
                while i < track.count {
                    let b = track[i]
                    if b == filler { i += 1; continue }
                    var j = i + 1
                    while j < track.count && track[j] == b { j += 1 }
                    let run = j - i
                    if run > longestSingleByteCarrierRun { longestSingleByteCarrierRun = run }
                    if run >= 16 { singleByteRunsAtLeast16 += 1 }
                    i = j
                }

                // Check multi-byte 1-7PP periodic motif runs along the physical track.
                for pat in multiByteMotifs {
                    let plen = pat.count
                    var pos = 0
                    while pos + plen <= track.count {
                        // Find starting phase if track[pos] matches any byte of pat.
                        var matchedPhase = -1
                        for ph in 0..<plen where track[pos] == pat[ph] {
                            // Verify at least one full period matches to avoid false positives.
                            var ok = true
                            for o in 0..<plen where track[pos + o] != pat[(ph + o) % plen] {
                                ok = false
                                break
                            }
                            if ok { matchedPhase = ph; break }
                        }
                        if matchedPhase >= 0 {
                            var run = plen
                            while pos + run < track.count && track[pos + run] == pat[(matchedPhase + run) % plen] {
                                run += 1
                            }
                            if run > longestMultiByteRun { longestMultiByteRun = run }
                            if run >= 16 { multiByteRunsAtLeast16 += 1 }
                            pos += run
                        } else {
                            pos += 1
                        }
                    }
                }
            }
        }

        #expect(totalActiveBytes > 50_000, "animated field writes substantial active carrier bytes (\(totalActiveBytes))")
        #expect(longestMultiByteRun >= 24,
                "multi-byte 1-7PP carriers must appear in coherent >= 24-byte grating bursts (max observed: \(longestMultiByteRun))")
        #expect(multiByteRunsAtLeast16 > 100,
                "expected hundreds of coherent >= 16-byte multi-byte bursts (got \(multiByteRunsAtLeast16))")
        #expect(longestSingleByteCarrierRun >= 24 || singleByteRunsAtLeast16 > 0,
                "single-byte carriers also emit coherent bursts (longest=\(longestSingleByteCarrierRun), count>=16=\(singleByteRunsAtLeast16))")
    }

    // MARK: - Fix 2: 3D Euler Orientation, MotionPreset.turn3D, Calibrated Band & 4-Level Shaded FISTA

    @Test func turn3DPresetCodableAndDiscLayerEulerRotationTransformVerticesAndNormals() throws {
        // Codable + named lookup for MotionPreset.turn3D
        let encoded = try JSONEncoder().encode(MotionPreset.turn3D)
        #expect(String(decoding: encoded, as: UTF8.self) == #""turn3D""#)
        #expect(try JSONDecoder().decode(MotionPreset.self, from: encoded) == .turn3D)
        #expect(MotionPreset.turn3D.label == "3D Turn")
        #expect(MotionPreset.turn3D.symbol == "rotate.3d")
        #expect(MotionPreset.named("turn3D") == .turn3D)
        #expect(MotionPreset.named("3D Turn") == .turn3D)

        // 3D yaw+pitch rotation genuinely transforms vertices and normals in 3D space.
        let mesh = ShapeLibrary.hologramCubeAndCrystal()
        let baseLayer = DiscLayer(name: "Base", content: .model3D(mesh), radiusMm: 41, angleDeg: 90, scale: 9.5,
                                  yaw3DDeg: 0, pitch3DDeg: 0, roll3DDeg: 0, depthScale: 1.6)
        let turnedLayer = DiscLayer(name: "Turned", content: .model3D(mesh), radiusMm: 41, angleDeg: 90, scale: 9.5,
                                    yaw3DDeg: 35, pitch3DDeg: 22, roll3DDeg: 10, depthScale: 1.6)

        let m0 = baseLayer.placedMesh()
        let m1 = turnedLayer.placedMesh()
        #expect(m0.positions.count == m1.positions.count)
        #expect(m1.hasValidIndices && m1.isWatertight)

        // Vertex positions and normals must change materially under 3D Euler rotation.
        let maxPosDelta = zip(m0.positions, m1.positions).map { simd_distance($0, $1) }.max() ?? 0
        let maxNormDelta = zip(m0.normals, m1.normals).map { simd_distance($0, $1) }.max() ?? 0
        #expect(maxPosDelta > 5.0, "3D yaw+pitch shifts vertices in 3D space (max delta \(maxPosDelta) mm)")
        #expect(maxNormDelta > 0.4, "3D yaw+pitch updates vertex normals (max delta \(maxNormDelta))")

        // AnimationComposer.frameProjects(.turn3D) sweeps yaw3DDeg linearly from -36° to +36° while preserving depthScale.
        let animProject = DiscProject(
            title: "TURN3D",
            layers: [turnedLayer],
            animation: DiscAnimation(mode: .tiltFlipbook, preset: .turn3D, frameCount: 4, illuminant: .phoneLED)
        )
        let frames = AnimationComposer.frameProjects(animProject)
        #expect(frames.count == 4)
        let yaws = frames.map { $0.layers[0].yaw3DDeg }
        #expect(abs(yaws[0] - (35.0 - 36.0)) < 1e-9)
        #expect(abs(yaws[1] - (35.0 - 12.0)) < 1e-9)
        #expect(abs(yaws[2] - (35.0 + 12.0)) < 1e-9)
        #expect(abs(yaws[3] - (35.0 + 36.0)) < 1e-9)
        #expect(frames.allSatisfy { abs($0.layers[0].depthScale - 1.6) < 1e-9 }, "depthScale preserved across turn3D frames")

        // Backward-compatible ProjectStore decoding when yaw3DDeg/pitch3DDeg/roll3DDeg are absent from legacy JSON.
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-euler-compat-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let pkgURL = scratch.appending(path: "euler.holodisc")
        try ProjectStore.save(animProject, to: pkgURL)
        let loaded = try ProjectStore.load(from: pkgURL).project
        #expect(loaded.layers[0].yaw3DDeg == 35)
        #expect(loaded.layers[0].pitch3DDeg == 22)
        #expect(loaded.layers[0].roll3DDeg == 10)

        // Strip Euler keys to simulate a legacy project.json.
        let jsonURL = pkgURL.appending(path: "project.json")
        var jsonObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any])
        var layersArr = try #require(jsonObj["layers"] as? [[String: Any]])
        layersArr[0].removeValue(forKey: "yaw3DDeg")
        layersArr[0].removeValue(forKey: "pitch3DDeg")
        layersArr[0].removeValue(forKey: "roll3DDeg")
        jsonObj["layers"] = layersArr
        try JSONSerialization.data(withJSONObject: jsonObj, options: [.prettyPrinted]).write(to: jsonURL)

        let legacyLoaded = try ProjectStore.load(from: pkgURL).project
        #expect(legacyLoaded.layers[0].yaw3DDeg == 0)
        #expect(legacyLoaded.layers[0].pitch3DDeg == 0)
        #expect(legacyLoaded.layers[0].roll3DDeg == 0)
    }

    @Test(arguments: [Illuminant.whiteFlashlight, Illuminant.phoneLED])
    func calibratedTiltBandHitsActiveCarriersWithStrongLuminanceAndSeparation(_ illuminant: Illuminant) {
        let solver = TiltAnimationSolver(illuminant: illuminant)
        // TiltResponseModel range stays -25...25 for the UI scrubber.
        #expect(TiltResponseModel.tiltRangeDeg == -25.0...25.0)
        // Active band stays strictly within the high-contrast escaping 7T..16T band (no > +10° dead space).
        #expect(solver.activeTiltRangeDeg.lowerBound >= -23.0 && solver.activeTiltRangeDeg.upperBound <= 10.0)

        let centers = solver.windowCentersDeg(frames: 4)
        #expect(centers.count == 4)
        for i in 0..<3 { #expect(centers[i] < centers[i + 1], "window centers strictly increasing") }

        let report = solver.separation(frames: 4)
        #expect(report.isClean && report.separation >= 0.80,
                "\(illuminant) K=4 separation \(report.percent)% should be >= 80%")
        #expect(report.brightness >= 0.45,
                "\(illuminant) K=4 mean in-window brightness \(report.brightness) should be >= 0.45")

        // Every single one of the 4 frames must use a real escaping 7T..16T carrier (periodT >= 7, NEVER 6T/0xAA!)
        // and achieve strong peak luminance (>= 0.65) and strictly increasing peak tilt angles.
        var peakAngles: [Double] = []
        for f in 0..<4 {
            let w = solver.solve(pattern: 1 << UInt32(f), frames: 4)
            let domIdx = w.indices.max(by: { w[$0] < w[$1] }) ?? 0
            let periodT = solver.codebook.entries[domIdx].periodT
            #expect(periodT >= 7 && periodT <= 16,
                    "\(illuminant) frame \(f) picked \(periodT)T; expected escaping 7T..16T carrier")
            let r = solver.reconstruct(w)
            let peakVal = r.max() ?? 0
            let peakIdx = r.indices.max(by: { r[$0] < r[$1] }) ?? 0
            #expect(peakVal >= 0.65, "\(illuminant) frame \(f) peak luminance \(peakVal) must be >= 0.65")
            peakAngles.append(solver.model.posesDeg[peakIdx])
        }
        for i in 0..<3 {
            #expect(peakAngles[i] < peakAngles[i + 1],
                    "\(illuminant) peak tilt angles must increase monotonically: \(peakAngles)")
        }

        // Multi-frame overlapping pattern [1, 0, 0, 1] must stay balanced across frame 0 (-21°)
        // and frame 3 (+5°) rather than starving the narrower long-period 16T carrier.
        let bothEnds = solver.solve(intensities: [1.0, 0.0, 0.0, 1.0])
        let rNeg21 = zip(solver.model.row(atTiltDeg: -21.0), bothEnds).reduce(0.0) { $0 + $1.0 * $1.1 }
        let rPos5 = zip(solver.model.row(atTiltDeg: 5.0), bothEnds).reduce(0.0) { $0 + $1.0 * $1.1 }
        #expect(rNeg21 >= 0.30 && rPos5 >= 0.30,
                "\(illuminant) [1,0,0,1] must light both -21° (\(rNeg21)) and +5° (\(rPos5)) cleanly")
        #expect(abs(rNeg21 - rPos5) < 0.15,
                "\(illuminant) [1,0,0,1] must stay balanced between -21° (\(rNeg21)) and +5° (\(rPos5))")
    }

    @Test func composeTiltPreservesFourLevelShadedReliefAndTrue3DRotation() throws {
        let cube = ShapeLibrary.hologramCubeAndCrystal()
        let layer = DiscLayer(name: "Cube", content: .model3D(cube), radiusMm: 41, angleDeg: 90, scale: 9.5,
                              yaw3DDeg: 30, pitch3DDeg: 22, depthScale: 1.6)
        let project = DiscProject(
            title: "SHADED_3D",
            layers: [layer],
            views: 1,
            lightElevationDeg: 40,
            lightAzimuthDeg: 225,
            discSpan: .lab,
            animation: DiscAnimation(mode: .tiltFlipbook, preset: .turn3D, frameCount: 4, illuminant: .phoneLED),
            renderStyle: .sculpted3D
        )

        let field = AnimationComposer.compose(project, options: .init(radialBins: 64, angularBins: 256, rasterSize: 192))
        let anim = try #require(field.animation)
        // With 4-level shading across 4 frames, a shaded 3D cube must produce far more than binary 15 patterns.
        #expect(anim.patternWeights.count > 25,
                "4-level shaded FISTA should produce rich shaded patterns (got \(anim.patternWeights.count - 1))")

        // Evaluate across the 4 calibrated tilt poses (-21°, -14°, -6°, +5°).
        let poses = [-21.0, -14.0, -6.0, 5.0]
        let evaluated = poses.map { field.evaluated(atTiltDeg: $0) }

        for (idx, ef) in evaluated.enumerated() {
            let active = ef.brightness.filter { $0 > 0.08 }
            #expect(active.count > 80, "pose \(poses[idx])° must have rich active 3D silhouette (\(active.count) cells)")
            let maxB = active.max() ?? 0
            #expect(maxB > 0.45, "pose \(poses[idx])° peak brightness \(maxB) must be strong")
            // Check shaded tone range (mid/shadow + bright, NOT flat binary).
            let midTone = active.filter { $0 > 0.15 && $0 < maxB * 0.72 }.count
            #expect(midTone > active.count / 10,
                    "pose \(poses[idx])° preserves shaded mid/shadow relief (\(midTone)/\(active.count) cells)")
        }

        // Consecutive poses must differ meaningfully as the 3D cube yaws 24° per step.
        for i in 0..<3 {
            let diff = zip(evaluated[i].brightness, evaluated[i + 1].brightness).filter { abs($0 - $1) > 0.12 }.count
            #expect(diff > 60, "poses \(poses[i])° -> \(poses[i + 1])° must show clear 3D rotation (\(diff) cells changed)")
        }
    }

    // MARK: - Fix 3: ShapeLibrary.hologramCubeAndCrystal & HOLODISC_3D_DEPTH_V1

    @Test func hologramCubeAndCrystalIsWatertightWithTrue3DDepthAndInnerCore() {
        let mesh = ShapeLibrary.hologramCubeAndCrystal()
        #expect(!mesh.isEmpty)
        #expect(mesh.triangleCount == 160) // 12 struts × 12 tris + 16-facet crystal core
        #expect(mesh.hasValidIndices)
        #expect(mesh.isWatertight, "cube-crystal mesh must be a closed watertight manifold")
        #expect(mesh.normals.count == mesh.positions.count)
        #expect(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })

        let (lo, hi) = mesh.bounds
        let span = hi - lo
        // Full 1:1:1 3D span in [-1, 1]^3.
        #expect(abs(span.x - 2.0) < 1e-4 && abs(span.y - 2.0) < 1e-4 && abs(span.z - 2.0) < 1e-4,
                "cube-crystal spans full 3D unit cube: \(lo) ... \(hi)")

        // Confirm interior floating crystal vertices exist inside the cube's hollow window (|x|,|y|,|z| < 0.65).
        let coreVerts = mesh.positions.filter { max(abs($0.x), max(abs($0.y), abs($0.z))) < 0.65 }
        #expect(coreVerts.count == 10, "expected 10 floating crystal core vertices inside cube (got \(coreVerts.count))")

        // Positive non-degenerate surface area.
        var area: Float = 0
        var t = 0
        while t + 2 < mesh.indices.count {
            let a = mesh.positions[Int(mesh.indices[t])]
            let b = mesh.positions[Int(mesh.indices[t + 1])]
            let c = mesh.positions[Int(mesh.indices[t + 2])]
            area += simd_length(simd_cross(b - a, c - a)) * 0.5
            t += 3
        }
        #expect(area > 5.0, "substantial non-degenerate 3D surface area (\(area))")
    }

    @Test func rotating3DShowcaseProjectsAndStreamsISOClustersCleanly() throws {
        let project = DiscProject.rotating3DShowcase(preset: .cmcmagBA5, shearTrimDeg: -3.0)
        #expect(project.title == "HOLODISC_3D_DEPTH_V1")
        #expect(project.mediaPreset == .cmcmagBA5)
        #expect(project.spiralShearTrimDeg == -3.0)
        #expect(project.discSpan == .full)
        #expect(project.renderStyle == .sculpted3D)
        #expect(project.animation.mode == .tiltFlipbook)
        #expect(project.animation.preset == .turn3D)
        #expect(project.animation.frameCount == 4)
        #expect(project.animation.illuminant == .phoneLED)

        // 2 framing hairlines + 6 3D cube-crystal sectors around 0°..300°.
        let cubeLayers = project.layers.filter { $0.name.contains("3D Cube Crystal") }
        #expect(cubeLayers.count == 6)
        #expect(cubeLayers.map(\.angleDeg) == [0, 60, 120, 180, 240, 300])
        #expect(cubeLayers.map(\.yaw3DDeg) == [0, 60, 120, 180, 240, 300])
        #expect(cubeLayers.allSatisfy { $0.pitch3DDeg == 22.0 && $0.depthScale == 1.6 && $0.radiusMm == 41.0 })

        // Every placed layer mesh fits cleanly inside the writable BD-R annulus (24..58 mm).
        for layer in cubeLayers {
            let placed = layer.placedMesh()
            #expect(placed.isWatertight && placed.hasValidIndices)
            let radii = placed.positions.map { hypot(Double($0.x), Double($0.y)) }
            let rMin = try #require(radii.min())
            let rMax = try #require(radii.max())
            #expect(rMin > 25.5 && rMax < 56.5,
                    "\(layer.name) radial bounds \(rMin)...\(rMax) mm must stay cleanly inside 25.5..56.5 mm hairlines")
        }

        // Compose full tilt field and verify every one of the 6 sectors is lit & distinct.
        let field = AnimationComposer.compose(project, options: .init(radialBins: 96, angularBins: 384, rasterSize: 256))
        let anim = try #require(field.animation)
        #expect(anim.frameCount == 4)
        #expect(anim.separation.isClean)
        #expect(field.darkFieldRatio > 0.35 && field.darkFieldRatio < 0.92)

        for k in 0..<6 {
            let centerRad = Double(k) * 60.0 * .pi / 180.0
            var sectorLit = 0
            for dr in stride(from: -10.0, through: 10.0, by: 2.0) {
                for dth in stride(from: -12.0, through: 12.0, by: 3.0) {
                    let s = field.sample(radiusMm: 41.0 + dr, thetaRad: centerRad + dth * .pi / 180.0)
                    if s.brightness > 0.05 { sectorLit += 1 }
                }
            }
            #expect(sectorLit > 15, "sector \(k) (\(k * 60)°) must have strong active hologram cells (\(sectorLit))")
        }

        // Verify ISO writer & NEON ClusterStream produce valid clusters cleanly.
        let writer = try HybridISOWriter(project: project, field: field)
        #expect(writer.plan.volumeId == "HOLODISC_3D_DEPTH_V1")
        #expect(writer.plan.totalClusters == BD.clustersPerLayer)
        let stream = writer.makeClusterStream()
        let batch = try #require(try stream.nextBatch(maxClusters: 4))
        #expect(batch.clusterCount == 4 && batch.byteCount == 4 * BD.payloadBytesPerCluster)

        // Verify StarterTemplate.rotating3DDepth and package round-trip.
        let templateProj = StarterTemplate.rotating3DDepth.project(title: "HOLODISC")
        #expect(templateProj.title == "HOLODISC_3D_DEPTH_V1")
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-3d-pkg-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let pkgURL = scratch.appending(path: "HOLODISC_3D_DEPTH_V1.holodisc")
        let saved = try DiscProject.createRotating3DShowcasePackage(at: pkgURL)
        let loaded = try ProjectStore.load(from: pkgURL).project
        #expect(loaded == saved)
    }
}
