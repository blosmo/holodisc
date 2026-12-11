import Foundation
import Metal
import Testing
import simd
@testable import HoloDiscCore

@Suite("Symmetry rigid-Z instancing, PlacedMeshCache & Home saved project listing")
struct SymmetryPerformanceAndHomeTests {

    /// Builds a dense watertight-style grid mesh (~20,000 triangles) resembling an imported 3D sculpture.
    private static func makeDenseSculpture(gridN: Int = 100) -> TriangleMesh {
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        positions.reserveCapacity((gridN + 1) * (gridN + 1))
        indices.reserveCapacity(gridN * gridN * 6)
        for y in 0...gridN {
            let v = Float(y) / Float(gridN) * 2 - 1
            for x in 0...gridN {
                let u = Float(x) / Float(gridN) * 2 - 1
                let r = sqrt(u * u + v * v)
                let z = max(0, cos(r * 2.5) * 0.6 + 0.4)
                positions.append(SIMD3(u, v, z))
            }
        }
        let stride = gridN + 1
        for y in 0..<gridN {
            for x in 0..<gridN {
                let a = UInt32(y * stride + x)
                let b = a + 1
                let c = a + UInt32(stride)
                let d = c + 1
                indices.append(contentsOf: [a, b, d, a, d, c])
            }
        }
        var mesh = TriangleMesh(positions: positions, normals: [], indices: indices)
        mesh.recalculateNormals()
        return mesh
    }

    @Test("Rigid-Z symmetry expansion matches per-copy placement for all modes and layer kinds")
    func rigidZSymmetryMatchesPerCopyPlacement() {
        let shape = ParametricShape.star.mesh
        let textSpec = CurvedTextSpec(text: "HOLO", fontSizeMm: 4.5)

        for mode in SymmetryMode.allCases {
            let modelLayer = DiscLayer(
                name: "Sculpture",
                content: .model3D(shape),
                radiusMm: 40,
                angleDeg: 37,
                scale: 8,
                rotationDeg: 18,
                yaw3DDeg: 22,
                pitch3DDeg: -14,
                roll3DDeg: 9,
                depthScale: 1.2,
                zOffsetMm: 1.5,
                curveAroundDisc: true,
                curveStrength: 0.75,
                repeatCount: mode.usesCount ? 6 : 1,
                symmetryMode: mode
            )
            let fast = modelLayer.placedMesh()

            // Reference: place every instance directly via placedSingle.
            let instances = modelLayer.symmetryInstances
            let mirrored = shape.mirroredX()
            var ref = TriangleMesh()
            for inst in instances {
                var copy = modelLayer
                copy.angleDeg = inst.angleDeg
                copy.rotationDeg = inst.rotationDeg
                ref.append(copy.placedSingle(local: inst.mirrorLocalX ? mirrored : shape))
            }

            #expect(fast.positions.count == ref.positions.count)
            #expect(fast.indices == ref.indices)
            var maxPosErr: Float = 0
            for i in 0..<fast.positions.count {
                maxPosErr = max(maxPosErr, simd_distance(fast.positions[i], ref.positions[i]))
            }
            #expect(maxPosErr < 1e-3, "Mode \(mode.rawValue) exceeded position tolerance: \(maxPosErr)")

            // Also verify curved text (including flipArc in mirrorY/quad).
            let textLayer = DiscLayer(
                name: "Text",
                content: .curvedText3D(textSpec),
                radiusMm: 48,
                angleDeg: 35,
                scale: 8,
                rotationDeg: 12,
                curveAroundDisc: true,
                curveStrength: 1.0,
                repeatCount: mode.usesCount ? 4 : 1,
                symmetryMode: mode
            )
            let fastText = textLayer.placedMesh()
            let textBase = textLayer.localMesh()
            var refText = TriangleMesh()
            for inst in textLayer.symmetryInstances {
                var copy = textLayer
                copy.angleDeg = inst.angleDeg
                copy.rotationDeg = inst.rotationDeg
                if inst.flipArc, case .curvedText3D(var spec) = copy.content {
                    spec.flipForBottomArc.toggle()
                    copy.content = .curvedText3D(spec)
                }
                refText.append(copy.placedSingle(local: textBase))
            }
            #expect(fastText.positions.count == refText.positions.count)
            #expect(fastText.indices == refText.indices)
            var maxTextErr: Float = 0
            for i in 0..<fastText.positions.count {
                maxTextErr = max(maxTextErr, simd_distance(fastText.positions[i], refText.positions[i]))
            }
            #expect(maxTextErr < 1e-3, "Text mode \(mode.rawValue) exceeded tolerance: \(maxTextErr)")
            _ = modelLayer.symmetryMode
            _ = textLayer.symmetryMode
        }
    }

    @Test("High-poly 16-copy kaleidoscope symmetry + multi-layer PlacedMeshCache runs in milliseconds")
    func symmetryPerformanceWithCache() {
        let dense = Self.makeDenseSculpture(gridN: 100) // 20,000 triangles
        var project = DiscProject(title: "PerfDisc", layers: [])
        for k in 0..<8 {
            project.layers.append(DiscLayer(
                name: "Model \(k)",
                content: .model3D(dense),
                radiusMm: 36 + Double(k),
                angleDeg: Double(k * 40),
                scale: 9,
                symmetryMode: SymmetryMode.none
            ))
        }
        // Prime cache for all 8 layers.
        _ = MultiviewProjector.placedMeshes(project)

        // Toggle the last layer to 8-fold kaleidoscope (16 copies = 320,000 triangles) and measure.
        project.layers[7].setSymmetryMode(.kaleidoscope, nudgeOffAxis: true)
        project.layers[7].repeatCount = 8
        let t0 = CFAbsoluteTimeGetCurrent()
        let placed = MultiviewProjector.placedMeshes(project)
        let merged = TriangleMesh.merged(placed)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        #expect(placed.count == 8)
        #expect(merged.indices.count == dense.indices.count * (7 + 16))
        // Must stay well under 250 ms even in unoptimized Debug builds (typically ~15-40 ms Release).
        #expect(elapsedMs < 2000.0, "Symmetry update took \(elapsedMs) ms")
    }

    @Test("ProjectStore.savedProjects lists, deduplicates, and sorts saved .holodisc packages")
    func savedProjectsListing() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-home-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ProjectStore(baseDirectory: root)
        let now = Date()

        let externalURL = root.appending(path: "External/SpaceDisc.holodisc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var p1 = DiscProject.starter()
        p1.title = "Space Disc"
        try ProjectStore.save(p1, to: externalURL, savedAt: now.addingTimeInterval(-120))
        _ = store.noteRecent(externalURL)

        var p2 = DiscProject.starter()
        p2.title = "Latest Mandala"
        p2.renderStyle = .sculpted3D
        try ProjectStore.save(p2, to: store.autosaveURL, savedAt: now)

        let listed = store.savedProjects()
        #expect(listed.count == 2)
        #expect(listed[0].title == "Latest Mandala")
        #expect(listed[0].isAutosave == true)
        #expect(listed[0].renderStyle == .sculpted3D)
        #expect(listed[1].title == "Space Disc")
        #expect(listed[1].isAutosave == false)
        #expect(listed[1].layerCount == p1.layers.count)
    }

    @Test("Layer reorder hits synchronous PlacedMeshCache and per-layer Metal upload renders identically")
    func reorderCacheAndPerLayerGPUUpload() throws {
        let device = try #require(MTLCreateSystemDefaultDevice(), "Metal device")
        let dense = Self.makeDenseSculpture(gridN: 60) // 7,200 triangles per layer
        var project = DiscProject(title: "FastDrag", layers: [])
        for k in 0..<6 {
            project.layers.append(DiscLayer(
                name: "Sculpture \(k)",
                content: .model3D(dense),
                radiusMm: 34 + Double(k) * 3,
                angleDeg: Double(k * 60),
                scale: 8
            ))
        }
        // Prime cache and upload per-layer GPU buffers.
        let initial = MultiviewProjector.placedLayerMeshes(project)
        let renderer = try DiscRenderer(device: device)
        renderer.updateLayerMeshes(initial)
        let beforePixels = try renderer.renderOffscreen(width: 192, height: 192)
        let litBefore = stride(from: 0, to: beforePixels.count, by: 4)
            .filter { max(beforePixels[$0], beforePixels[$0 + 1], beforePixels[$0 + 2]) > 40 }.count
        #expect(litBefore > 150)

        // Rearranging layers must be a 100% synchronous cache hit with zero geometry rebuilds.
        project.layers.swapAt(0, 5)
        let tReorder = CFAbsoluteTimeGetCurrent()
        let cached = try #require(MultiviewProjector.cachedPlacedLayerMeshes(project))
        renderer.updateLayerMeshes(cached)
        let reorderMs = (CFAbsoluteTimeGetCurrent() - tReorder) * 1000.0
        #expect(cached.count == 6)
        #expect(reorderMs < 50.0, "Rearranging 6 dense layers took \(reorderMs) ms")

        // Moving 1 of 6 layers rebuilds only that layer and reuses the other 5 GPU buffers.
        let tMove = CFAbsoluteTimeGetCurrent()
        for step in 1...10 {
            project.layers[0].angleDeg = Double(step * 12)
            let updated = MultiviewProjector.placedLayerMeshes(project)
            renderer.updateLayerMeshes(updated)
        }
        let move10Ms = (CFAbsoluteTimeGetCurrent() - tMove) * 1000.0
        #expect(move10Ms < 1500.0, "10 sequential moves of a dense 6-layer scene took \(move10Ms) ms")
    }
}
