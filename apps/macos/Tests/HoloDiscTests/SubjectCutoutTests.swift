import AppKit
import Foundation
import Testing
@testable import HoloDiscCore

/// Mirrors `desktop/src/lib/backgroundCutout.test.ts`.
@Suite("Cutting a picture out of its backdrop")
struct SubjectCutoutTests {
    private typealias Colour = (Double, Double, Double)
    private static let size = 256
    private let black: Colour = (0, 0, 0), white: Colour = (255, 255, 255)

    /// A picture from a rule for the colour at (x, y): 0, 0 in the middle, y up.
    private func draw(_ paint: (Double, Double) -> Colour) -> [UInt8] {
        let size = Self.size
        var rgba: [UInt8] = []
        rgba.reserveCapacity(size * size * 4)
        for row in 0..<size {
            for column in 0..<size {
                let c = paint(Double(column - size / 2) + 0.5, Double(size / 2 - row) - 0.5)
                rgba += [UInt8(min(255, max(0, c.0))), UInt8(min(255, max(0, c.1))), UInt8(min(255, max(0, c.2))), 255]
            }
        }
        return rgba
    }

    private func cut(_ rgba: [UInt8], on bg: Colour) -> SubjectCutoutResult {
        SubjectCutoutEngine.cutSolidBackdrop(rgba, w: Self.size, h: Self.size, bg: (Int(bg.0), Int(bg.1), Int(bg.2)))
    }

    private func alpha(_ cut: SubjectCutoutResult, _ x: Int, _ y: Int) -> UInt8 {
        cut.rgba[((cut.height / 2 - y) * cut.width + cut.width / 2 + x) * 4 + 3]
    }

    /// A disc label: a closed outer ring, and a bar at the top right only.
    private var label: [UInt8] {
        draw { x, y in
            let r = hypot(x, y)
            return (r > 112 && r < 120) || (x > 20 && x < 70 && y > 60 && y < 80) ? white : black
        }
    }

    @Test("A closed outer ring does not fill the picture inside it")
    func closedRing() {
        let cut = cut(label, on: black)
        #expect(cut.recommendedMode == .extrude3D)
        #expect(alpha(cut, 116, 0) == 255)
        #expect(alpha(cut, 45, 70) == 255)
        #expect(alpha(cut, -45, 70) == 0)
    }

    @Test("The middle of a letter O stays open in a dark logo on white")
    func letterO() {
        let cut = cut(draw { x, y in
            let r = hypot(x / 1.4, y)
            return r > 40 && r < 70 ? black : white
        }, on: white)
        #expect(alpha(cut, 0, 0) == 0)
        #expect(alpha(cut, 0, 55) == 255)
    }

    @Test("A tiny spot in the backdrop colour is noise, not a gap")
    func noise() {
        let cut = cut(draw { x, y in max(abs(x), abs(y)) < 60 && !(abs(x) < 1 && abs(y) < 1) ? white : black }, on: black)
        #expect(alpha(cut, 0, 0) == 255)
    }

    @Test("A photo keeps an area that matches its backdrop")
    func photo() {
        let cut = cut(draw { x, y in
            let r = hypot(x, y)
            if r > 100 || r < 30 { return white }
            return (110 + x, 110 + y, 60 + 40 * sin(x / 9) + 40 * cos(y / 7))
        }, on: white)
        #expect(cut.recommendedMode == .photoDepth)
        #expect(alpha(cut, 0, 0) == 255)
    }

    @Test("A disc label lies flat over the whole disc, other graphics keep their pose")
    func pose() {
        let disc = SubjectCutoutEngine.ExtrudePlacement(isDiscArtwork: true, resolution: 320, alphaThreshold: 0.5, coverZoom: 1, yaw3DDeg: 0, pitch3DDeg: 0)
        let logo = SubjectCutoutEngine.ExtrudePlacement(isDiscArtwork: false, resolution: 128, alphaThreshold: 0.35, coverZoom: 0.72, yaw3DDeg: -18, pitch3DDeg: 12)
        let label = cut(label, on: black)
        #expect(SubjectCutoutEngine.isDiscArtwork(label))
        #expect(SubjectCutoutEngine.placement(for: label) == disc)
        let badge = cut(draw { x, y in hypot(x, y) < 110 ? white : black }, on: black)
        let frame = cut(draw { x, y in max(abs(x), abs(y)) < 100 && max(abs(x), abs(y)) > 90 ? white : black }, on: black)
        for cutout in [badge, frame] { #expect(SubjectCutoutEngine.placement(for: cutout) == logo) }
        // The rule reads alpha only, so a picture with its own transparency gets the same answer.
        var transparent = label
        transparent.backend = .nativeAlpha
        #expect(SubjectCutoutEngine.placement(for: transparent) == disc)
    }

    @Test("An SVG with a solid backdrop is cut out, a transparent one keeps its own alpha")
    func svg() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cutout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ring = "<circle cx='128' cy='128' r='110' fill='none' stroke='white' stroke-width='10'/>"
        for (name, backdrop) in [("solid", "<rect width='256' height='256' fill='black'/>"), ("clear", "")] {
            let url = folder.appendingPathComponent("\(name).svg")
            try "<svg xmlns='http://www.w3.org/2000/svg' width='256' height='256'>\(backdrop)\(ring)</svg>"
                .write(to: url, atomically: true, encoding: .utf8)
            let cut = try SubjectCutoutEngine.cutOut(url: url, maxDimension: 256)
            #expect(cut.backend == (backdrop.isEmpty ? .nativeAlpha : .solidBackdrop))
            #expect(cut.recommendedMode == .extrude3D)
            #expect(alpha(cut, 0, 0) == 0)
            #expect(SubjectCutoutEngine.isDiscArtwork(cut))
        }
    }

    /// The layer that an import makes, before its depth is set.
    private func imported(_ cut: SubjectCutoutResult) throws -> (DiscLayer, isDiscArtwork: Bool) {
        let place = SubjectCutoutEngine.placement(for: cut)
        let mesh = try SubjectCutoutEngine.extrudeSilhouetteMesh(cut, thickness: 0.3, bevel: 0, resolution: place.resolution,
                                                                 alphaThreshold: place.alphaThreshold)
        var layer = DiscLayer(name: "Picture", content: .model3D(mesh), radiusMm: 41, angleDeg: 90, scale: 14,
                              yaw3DDeg: place.yaw3DDeg, pitch3DDeg: place.pitch3DDeg)
        layer.fillMode = .cover
        layer.coverZoom = place.coverZoom
        return (layer, place.isDiscArtwork)
    }

    @Test("Disc artwork has its face in the disc plane on DVD and Blu-ray, and a logo keeps its own depth rule")
    func depth() throws {
        var project = DiscProject(title: "DEPTH", views: 8, discSpan: .full, renderStyle: .stereoParallax3D, mediaPreset: .verbatimHTL)
        project.stereoViewPreset = .continuousFullBand8

        let (label, isLabel) = try imported(cut(label, on: black))
        let flat = project.fittingImport(label, isDiscArtwork: isLabel)
        #expect(isLabel)
        #expect(flat.depthScale == 1)
        let face = flat.placedMesh().bounds
        #expect(abs(face.max.z) < 0.0001)
        #expect(face.max.z - face.min.z < 4)

        // A square has no open space, so it is a logo.
        let (logo, isLogoLabel) = try imported(cut(draw { x, y in max(abs(x), abs(y)) < 60 ? white : black }, on: black))
        let fitted = project.fittingImport(logo, isDiscArtwork: isLogoLabel)
        #expect(!isLogoLabel)
        #expect(fitted == project.fittingParallax(logo))
        #expect(fitted.depthScale != 1)
        let bounds = fitted.placedMesh().bounds
        #expect(abs(bounds.max.z - bounds.min.z - 10) < 0.01)

        // The label is the same on a DVD and in any stereo setting. A DVD keeps a logo as it is.
        for preset in [BluRayMediaPreset.verbatimHTL, .dvdR47] {
            project.mediaPreset = preset
            for view in [StereoViewPreset.continuousFullBand8, .ultraBrightPair, nil] {
                for style in HologramRenderStyle.allCases {
                    project.stereoViewPreset = view
                    project.renderStyle = style
                    #expect(project.fittingImport(label, isDiscArtwork: true) == flat)
                }
            }
        }
        #expect(project.fittingImport(logo, isDiscArtwork: false) == logo)
    }

    @Test("A disc label stays readable and upright in the DVD and Blu-ray image", arguments: [BluRayMediaPreset.dvdR47, .verbatimHTL])
    func masterField(_ preset: BluRayMediaPreset) throws {
        let (layer, _) = try imported(cut(label, on: black))
        let project = DiscProject(title: "LABEL", layers: [layer], views: 1, discSpan: .full, renderStyle: .crispHologram, mediaPreset: preset)
        let field = AnimationComposer.compose(project, options: .burn(project.discFormat))
        func at(_ x: Double, _ y: Double) -> Float {
            let mm = 58.0 / 120
            return field.sample(radiusMm: hypot(x, y) * mm, thetaRad: atan2(y, x)).brightness
        }
        #expect(at(45, 70) > 0.4)
        #expect(at(-45, 70) == 0)
        #expect(at(45, -70) == 0)
        #expect(at(116, 0) > 0.3)
        #expect(at(95, 0) == 0)
    }
}
