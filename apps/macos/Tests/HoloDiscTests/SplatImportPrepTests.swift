import Foundation
import HoloDiscCore
import simd
import Testing

@Suite("PLY Import Prep & Stereo Fill Safeguards")
struct SplatImportPrepTests {

    @Test("GaussianSplatImporter rotates upright and trims floor and surrounding clutter")
    func splatRotateAndCropIsolatesSubject() throws {
        var splats: [GaussianSplatPoint] = []
        // Subject cluster near origin (after 180° roll flip, stays centered)
        for ix in -2...2 {
            for iy in 0...2 {
                splats.append(GaussianSplatPoint(
                    position: SIMD3(Float(ix) * 0.12, Float(iy) * 0.12, 0.0),
                    scale: SIMD3(repeating: 0.04),
                    opacity: 0.9,
                    luminance: 0.85
                ))
            }
        }
        // Unwanted floor slab at y = -0.85 and outer room walls at |x| = 0.95
        for i in -5...5 {
            splats.append(GaussianSplatPoint(
                position: SIMD3(Float(i) * 0.18, -0.85, 0.0),
                scale: SIMD3(repeating: 0.05),
                opacity: 0.9,
                luminance: 0.7
            ))
            splats.append(GaussianSplatPoint(
                position: SIMD3(0.95, Float(i) * 0.15, 0.0),
                scale: SIMD3(repeating: 0.05),
                opacity: 0.9,
                luminance: 0.7
            ))
        }
        // Foggy low-opacity floaters
        for i in 0..<20 {
            splats.append(GaussianSplatPoint(
                position: SIMD3(Float(i) * 0.05 - 0.5, 0.4, 0.2),
                scale: SIMD3(repeating: 0.06),
                opacity: 0.08,
                luminance: 0.5
            ))
        }

        let uncropped = try GaussianSplatImporter.buildHologramMesh(
            from: splats,
            options: GaussianSplatImportOptions(maxSplats: 500, minOpacity: 0.05, outlierTrimFraction: 0)
        )
        let trimmed = try GaussianSplatImporter.buildHologramMesh(
            from: splats,
            options: GaussianSplatImportOptions(
                maxSplats: 500,
                minOpacity: 0.25,
                outlierTrimFraction: 0,
                yawDeg: 15,
                pitchDeg: 0,
                rollDeg: 0,
                crop: SplatCropBox(minX: -0.6, maxX: 0.6, minY: -0.3, maxY: 0.8, minZ: -0.6, maxZ: 0.6, radialRadius: 0.7)
            )
        )

        #expect(trimmed.triangleCount > 0)
        #expect(trimmed.triangleCount < uncropped.triangleCount)
        // Re-normalized trimmed subject spans [-1, 1] cleanly.
        let b = trimmed.bounds
        let span = max(b.max.x - b.min.x, max(b.max.y - b.min.y, b.max.z - b.min.z))
        #expect(abs(span - 2.0) < 0.05)
    }

    @Test("TriangleMesh.cropped discards triangles outside crop box and preserves valid geometry")
    func triangleMeshCroppedRemovesFloor() {
        var mesh = ShapeLibrary.cube().affine(scale: SIMD3(repeating: 0.3), translation: SIMD3(0, 0.45, 0))
        let floor = ShapeLibrary.cube().affine(scale: SIMD3(1.0, 0.08, 1.0), translation: SIMD3(0, -0.8, 0))
        mesh.append(floor)
        let fullCount = mesh.triangleCount

        let cropped = mesh.cropped(
            yawDeg: 90,
            pitchDeg: 0,
            rollDeg: 0,
            crop: SplatCropBox(minY: -0.1, maxY: 1.0)
        )
        #expect(cropped.triangleCount > 0)
        #expect(cropped.triangleCount < fullCount)
    }

    @Test("SplatPrepMaskOp marqueeKeep, marqueeErase, and brushErase filter splats and meshes from orbited camera angles")
    func prepMasksFilterSplatsAndMeshesAtOrbitedAngles() throws {
        // Two separated clusters along X: left subject at x = -0.55, right clutter at x = +0.55
        var splats: [GaussianSplatPoint] = []
        for ix in -1...1 {
            for iy in -1...1 {
                splats.append(GaussianSplatPoint(
                    position: SIMD3(-0.55 + Float(ix) * 0.06, Float(iy) * 0.06, 0.0),
                    scale: SIMD3(repeating: 0.04),
                    opacity: 0.9,
                    luminance: 0.85
                ))
                splats.append(GaussianSplatPoint(
                    position: SIMD3(0.55 + Float(ix) * 0.06, Float(iy) * 0.06, 0.0),
                    scale: SIMD3(repeating: 0.04),
                    opacity: 0.9,
                    luminance: 0.85
                ))
            }
        }

        let camYaw = 35.0
        let camPitch = 18.0
        let baseline = try GaussianSplatImporter.buildHologramMesh(
            from: splats,
            options: GaussianSplatImportOptions(maxSplats: 200, minOpacity: 0.1, outlierTrimFraction: 0)
        )
        // Project the two cluster centers under the orbited camera (remembering buildHologramMesh
        // normalizes the point cloud around the origin and spans [-1, 1]).
        let leftProj = SplatCropBox.projectNormalized(SIMD3(-0.9, 0, 0), camYawDeg: camYaw, camPitchDeg: camPitch).xy
        let rightProj = SplatCropBox.projectNormalized(SIMD3(0.9, 0, 0), camYawDeg: camYaw, camPitchDeg: camPitch).xy

        // 1. Marquee Keep around left cluster discards right cluster
        let keepLeft = SplatPrepMaskOp.marqueeKeep(
            minX: leftProj.x - 0.35, maxX: leftProj.x + 0.35,
            minY: leftProj.y - 0.35, maxY: leftProj.y + 0.35,
            camYawDeg: camYaw, camPitchDeg: camPitch
        )
        let keptMesh = try GaussianSplatImporter.buildHologramMesh(
            from: splats,
            options: GaussianSplatImportOptions(maxSplats: 200, minOpacity: 0.1, outlierTrimFraction: 0, masks: [keepLeft])
        )
        #expect(keptMesh.triangleCount > 0)
        #expect(keptMesh.triangleCount < baseline.triangleCount)

        // 2. Brush Erase over right cluster removes it while keeping left cluster
        let brushRight = SplatPrepMaskOp.brushErase(
            points: [rightProj],
            radius: 0.35,
            camYawDeg: camYaw,
            camPitchDeg: camPitch
        )
        let brushedMesh = try GaussianSplatImporter.buildHologramMesh(
            from: splats,
            options: GaussianSplatImportOptions(maxSplats: 200, minOpacity: 0.1, outlierTrimFraction: 0, masks: [brushRight])
        )
        #expect(brushedMesh.triangleCount > 0)
        #expect(brushedMesh.triangleCount < baseline.triangleCount)

        // 3. TriangleMesh.cropped supports marqueeErase from an orbited angle
        var twoCubes = ShapeLibrary.cube().affine(scale: SIMD3(repeating: 0.2), translation: SIMD3(-0.7, 0, 0))
        twoCubes.append(ShapeLibrary.cube().affine(scale: SIMD3(repeating: 0.2), translation: SIMD3(0.7, 0, 0)))
        let normTwoCubes = twoCubes.normalized()
        let rightCubeProj = SplatCropBox.projectNormalized(SIMD3(0.8, 0, 0), camYawDeg: camYaw, camPitchDeg: camPitch).xy
        let eraseRight = SplatPrepMaskOp.marqueeErase(
            minX: rightCubeProj.x - 0.45, maxX: rightCubeProj.x + 0.45,
            minY: rightCubeProj.y - 0.45, maxY: rightCubeProj.y + 0.45,
            camYawDeg: camYaw, camPitchDeg: camPitch
        )
        let croppedMesh = normTwoCubes.cropped(crop: SplatCropBox(), masks: [eraseRight])
        #expect(croppedMesh.triangleCount > 0)
        #expect(croppedMesh.triangleCount < normTwoCubes.triangleCount)
    }

    @Test("Opacity Cut keeps the shared normalization frame locked and throws cleanly when all splats are filtered out")
    func opacityCutLocksNormalizationFrameAndThrowsWhenEmpty() throws {
        var splats: [GaussianSplatPoint] = []
        // Core subject at x = 0 with high opacity
        for i in 0..<8 {
            splats.append(GaussianSplatPoint(
                position: SIMD3(Float(i) * 0.02, 0.0, 0.0),
                scale: SIMD3(repeating: 0.04),
                opacity: 0.8,
                luminance: 0.9
            ))
        }
        // Low-opacity floaters spread wide on the right
        for i in 0..<4 {
            splats.append(GaussianSplatPoint(
                position: SIMD3(1.5 + Float(i) * 0.1, 0.5, 0.0),
                scale: SIMD3(repeating: 0.04),
                opacity: 0.10,
                luminance: 0.4
            ))
        }

        let frame = try #require(GaussianSplatImporter.normalizationFrame(for: splats, outlierTrimFraction: 0))
        // Subject normalized X stays strictly negative because floaters extend to +1.8
        let subjectNormX = (0.0 - frame.center.x) * frame.invHalf
        #expect(subjectNormX < -0.5)

        // With minOpacity: 0.50, crop matching the preview frame's negative-X box must still keep the subject.
        let kept = try GaussianSplatImporter.buildHologramMesh(
            from: splats,
            options: GaussianSplatImportOptions(
                maxSplats: 100,
                minOpacity: 0.50,
                outlierTrimFraction: 0,
                crop: SplatCropBox(minX: -1.0, maxX: 0.0)
            )
        )
        #expect(kept.triangleCount > 0)

        // When minOpacity rejects every splat, buildHologramMesh throws instead of silently falling back.
        #expect(throws: Error.self) {
            _ = try GaussianSplatImporter.buildHologramMesh(
                from: splats,
                options: GaussianSplatImportOptions(maxSplats: 100, minOpacity: 0.95, outlierTrimFraction: 0)
            )
        }
    }

    @Test("Opposing studio fill prevents extreme side-lighting from collapsing opposite stereo views")
    func sideLightPreservesOppositeStereoViews() {
        var project = DiscProject(title: "SideLitSphere")
        project.renderStyle = .stereoParallax3D
        project.stereoViewPreset = .continuousFullBand8
        project.lightAzimuthDeg = 0.0
        project.lightElevationDeg = 28.0
        project.layers = [
            DiscLayer(
                name: "Sphere",
                content: .model3D(ShapeLibrary.icosahedron()),
                radiusMm: 41,
                angleDeg: 90,
                scale: 15,
                depthScale: 0.9
            )
        ]

        let field = MultiviewProjector.project(project, options: .init())
        guard let anim = field.animation else {
            Issue.record("Expected stereo animation field")
            return
        }
        var viewSums = [Double](repeating: 0, count: 8)
        for pid in anim.patternIndex where pid != 0 {
            let w = anim.patternWeights[Int(pid)]
            for v in 0..<min(8, w.count) {
                viewSums[v] += Double(w[v])
            }
        }
        let maxView = viewSums.max() ?? 0
        let minView = viewSums.min() ?? 0
        #expect(maxView > 0)
        // With opposing soft fill, even an extreme 0° / 28° side light keeps the dimmest view >= 55% of peak.
        #expect(minView / maxView >= 0.55)
    }
}
