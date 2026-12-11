import Foundation
import Metal
import Testing
@testable import HoloDiscCore

@Suite("Metal optical bench")
struct MetalPipelineTests {
    @Test func shaderCompilesAndRendersDiffraction() throws {
        let device = try #require(MTLCreateSystemDefaultDevice(), "Metal device")
        // Compile the exact runtime source with zero errors.
        let library = try device.makeLibrary(source: DiscMetalShaderSource.source, options: nil)
        for name in [DiscMetalShaderSource.discVertex, DiscMetalShaderSource.discFragment,
                     DiscMetalShaderSource.meshVertex, DiscMetalShaderSource.meshFragment] {
            #expect(library.makeFunction(name: name) != nil, "function \(name)")
        }
        let renderer = try DiscRenderer(device: device)
        let project = DiscProject.starter()
        let field = MultiviewProjector.project(project, options: .init(radialBins: 64, angularBins: 512, rasterSize: 256))
        renderer.updateField(field)
        renderer.updateMesh(MultiviewProjector.previewGeometry(project))
        let w = 320, h = 240
        var colorful = 0, lit = 0, maxChannel = 0
        // Sweep the disc under the lamp: the glint wedge must light up somewhere.
        for spin in stride(from: 0.0, to: 360.0, by: 45.0) {
            renderer.settings.spinDeg = spin
            renderer.settings.showOverlay = spin == 0
            let pixels = try renderer.renderOffscreen(width: w, height: h)
            #expect(pixels.count == w * h * 4)
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let b = Int(pixels[i]), g = Int(pixels[i + 1]), r = Int(pixels[i + 2])
                let mx = max(r, g, b), mn = min(r, g, b)
                maxChannel = max(maxChannel, mx)
                if mx > 40 { lit += 1 }
                if mx > 60 && mx - mn > 40 { colorful += 1 }
            }
        }
        #expect(lit > 500, "non-black output (\(lit) lit pixels)")
        #expect(colorful > 50, "spectral diffraction colour (\(colorful) saturated pixels)")
        #expect(maxChannel > 120)
    }

    @Test func staticAndTiltedAnimationShaderEvaluation() throws {
        let device = try #require(MTLCreateSystemDefaultDevice(), "Metal device")
        let renderer = try DiscRenderer(device: device)
        var project = StarterTemplate.animatedTiltEmblem.project(title: "TILT")
        project.animation.illuminant = .narrowband532
        let field = AnimationComposer.compose(project, options: .init(radialBins: 48, angularBins: 256, rasterSize: 160))
        #expect(field.animation != nil)
        renderer.updateMesh(MultiviewProjector.previewGeometry(project))
        let w = 256, h = 192
        func render(tilt: Double, overlay: Bool) throws -> [UInt8] {
            renderer.updateField(field.evaluated(atTiltDeg: tilt))
            renderer.settings.tiltDeg = tilt
            renderer.settings.showOverlay = overlay
            renderer.settings.cameraPitchDeg = 70
            return try renderer.renderOffscreen(width: w, height: h)
        }
        func litPixels(_ p: [UInt8]) -> Int {
            stride(from: 0, to: p.count, by: 4).filter { max(p[$0], p[$0 + 1], p[$0 + 2]) > 40 }.count
        }
        let flat = try render(tilt: 0, overlay: true)
        let left = try render(tilt: -20, overlay: false)
        let right = try render(tilt: 20, overlay: false)
        #expect(flat.count == w * h * 4 && left.count == flat.count)
        #expect(litPixels(flat) > 200, "static disc renders")
        let changed = stride(from: 0, to: left.count, by: 4).filter { i in
            (0..<3).contains { abs(Int(left[i + $0]) - Int(right[i + $0])) > 12 }
        }.count
        #expect(changed > 500, "tilting re-evaluates the solved codebook response (\(changed) px changed)")
        // Picking stays consistent with the tilted disc the shader draws.
        var settings = renderer.settings
        settings.tiltDeg = 20
        let v = try #require(settings.viewPoint(disc: SIMD2(0, -40), aspect: Float(w) / Float(h)))
        let back = try #require(settings.discPoint(view: v, aspect: Float(w) / Float(h)))
        #expect(abs(back.y + 40) < 0.05)
    }

    @Test func burnedGratingStaysFaintlyVisibleOutsideDiffractionSweetSpot() throws {
        let device = try #require(MTLCreateSystemDefaultDevice(), "Metal device")
        let renderer = try DiscRenderer(device: device)
        let project = DiscProject.starter()
        let field = MultiviewProjector.project(project, options: .init(radialBins: 64, angularBins: 512, rasterSize: 256))

        // Top-down camera + near-overhead lamp puts the whole disc outside the narrow rainbow glint.
        renderer.settings.showOverlay = false
        renderer.settings.cameraPitchDeg = 88
        renderer.settings.lightElevationDeg = 86
        renderer.settings.cameraDistanceMm = 175

        renderer.updateField(.blank())
        let blankPixels = try renderer.renderOffscreen(width: 240, height: 240)

        renderer.updateField(field)
        let etchedPixels = try renderer.renderOffscreen(width: 240, height: 240)

        var lifted = 0
        for i in stride(from: 0, to: blankPixels.count, by: 4) {
            let db = Int(etchedPixels[i]) - Int(blankPixels[i])
            let dg = Int(etchedPixels[i + 1]) - Int(blankPixels[i + 1])
            let dr = Int(etchedPixels[i + 2]) - Int(blankPixels[i + 2])
            if max(dr, max(dg, db)) >= 12 { lifted += 1 }
        }
        #expect(lifted > 400, "etched grating remains faintly legible even outside the rainbow sweet spot (\(lifted) px lifted)")
    }

    @Test func recessedNegativeZOffsetMeshStaysVisibleAboveDiscPlane() throws {
        let device = try #require(MTLCreateSystemDefaultDevice(), "Metal device")
        let renderer = try DiscRenderer(device: device)
        let recessedProject = DiscProject(title: "RECESSED", layers: [
            DiscLayer(
                name: "Recessed Crescents",
                content: .model3D(ParametricShape.crescent.mesh),
                radiusMm: 40.5,
                angleDeg: 90,
                scale: 6.0,
                depthScale: 0.7,
                zOffsetMm: -8.0,
                repeatCount: 6
            )
        ])
        renderer.updateField(.blank())
        renderer.updateMesh(MultiviewProjector.previewGeometry(recessedProject))
        renderer.settings.cameraPitchDeg = 60
        renderer.settings.lightElevationDeg = 45

        renderer.settings.showOverlay = false
        let withoutMesh = try renderer.renderOffscreen(width: 240, height: 240)

        renderer.settings.showOverlay = true
        let withMesh = try renderer.renderOffscreen(width: 240, height: 240)

        var visibleMeshPixels = 0
        for i in stride(from: 0, to: withoutMesh.count, by: 4) {
            let diff = max(
                abs(Int(withMesh[i]) - Int(withoutMesh[i])),
                max(abs(Int(withMesh[i + 1]) - Int(withoutMesh[i + 1])),
                    abs(Int(withMesh[i + 2]) - Int(withoutMesh[i + 2])))
            )
            if diff > 25 { visibleMeshPixels += 1 }
        }
        #expect(visibleMeshPixels > 300, "recessed zOffsetMm=-8 3D mesh must not be occluded by disc plane (\(visibleMeshPixels) px)")
    }
}
