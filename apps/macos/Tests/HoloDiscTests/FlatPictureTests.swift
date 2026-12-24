import Foundation
import simd
import Testing
@testable import HoloDiscCore

@Suite("Flat pictures on a CD")
struct FlatPictureTests {
    /// A picture from a rule for luminance and alpha at (x, y), row 0 at the top.
    private func bitmap(_ width: Int, _ height: Int, _ pixel: (Int, Int) -> (UInt8, UInt8)) -> DesignBitmap {
        var luminance: [UInt8] = [], alpha: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let (l, a) = pixel(x, y)
                luminance.append(l)
                alpha.append(a)
            }
        }
        return DesignBitmap(width: width, height: height, luminance: luminance, alpha: alpha)
    }

    private func project(_ layers: [DiscLayer], _ preset: BluRayMediaPreset = .cdR700) -> DiscProject {
        DiscProject(title: "FLAT", layers: layers, views: 1, discSpan: .full, renderStyle: .crispHologram, mediaPreset: preset)
    }

    private func field(_ project: DiscProject) -> HologramField {
        AnimationComposer.compose(project, options: .init(radialBins: 170, angularBins: 1024, rasterSize: 128))
    }

    private func light(_ field: HologramField, _ x: Double, _ y: Double) -> Float {
        field.sample(radiusMm: hypot(x, y), thetaRad: atan2(y, x)).brightness
    }

    private func profile(_ format: DiscProfile.Format) -> DiscProfile {
        return DiscProfile(id: UUID().uuidString, name: "Pack", format: format, kind: format.kinds[0], mediaId: "",
                           source: .measured, sectors: [.cd: 355_000, .dvd: 2_290_000, .bd: BD.sectorsPerLayer][format]!,
                           innerMm: format == .cd ? 25.0 : 24.0,
                           outerMm: 58.1, pitch: [0, 0, 0], plainRing: false, ringsSeen: true)
    }

    @Test("Only a CD keeps an imported picture flat")
    func importRule() throws {
        #expect(DiscFormat.cdr700.keepsPicturesFlat)
        #expect(!DiscFormat.dvdr47.keepsPicturesFlat)
        #expect(!DiscFormat.bdr25.keepsPicturesFlat)

        let layer = DiscLayer.flatPicture(name: "Photo", bitmap: bitmap(8, 8) { _, _ in (255, 255) })
        #expect(layer.fillMode == .cover)
        #expect(layer.coverZoom == 1)
        #expect(layer.coverOffsetXMm == 0 && layer.coverOffsetYMm == 0)
        guard case .design2D(_, let relief) = layer.content else { Issue.record("not flat"); return }
        #expect(relief == ReliefSettings(threshold: 0.08, invert: true))

        #expect(project([], .cdR700).drawsFlat(layer))
        #expect(!project([], .dvdR47).drawsFlat(layer))
        #expect(!project([], .cmcmagBA5).drawsFlat(layer))
        // On a CD the 3-D preview has no relief either. A DVD keeps it.
        #expect(MultiviewProjector.placedMeshes(project([layer]))[0].isEmpty)
        #expect(!MultiviewProjector.placedMeshes(project([layer], .dvdR47))[0].isEmpty)
    }

    @Test("Black and transparent stay dark, white is bright, grey is in between")
    func brightness() {
        // Quarters: white, black / grey, transparent white.
        let picture = bitmap(200, 200) { x, y in
            y < 100 ? (x < 100 ? (255, 255) : (0, 255)) : (x < 100 ? (128, 255) : (255, 0))
        }
        for options in [MultiviewProjector.Options.interactive, .preview(project([.flatPicture(name: "", bitmap: picture)]))] {
            let field = AnimationComposer.compose(project([.flatPicture(name: "", bitmap: picture)]), options: options)
            #expect(light(field, -30, 30) == 1)
            #expect(light(field, 30, 30) == 0)
            #expect(abs(light(field, -30, -30) - 128 / 255) < 0.001)
            #expect(light(field, 30, -30) == 0)
        }
        // The layer's invert setting swaps black and white. Transparent stays dark.
        var inverted = DiscLayer.flatPicture(name: "", bitmap: picture)
        inverted.content = .design2D(picture, ReliefSettings(threshold: 0.08, invert: false))
        let field = field(project([inverted]))
        #expect(light(field, -30, 30) == 0)
        #expect(light(field, 30, 30) == 1)
        #expect(light(field, 30, -30) == 0)
    }

    @Test("A picture that is not square keeps its shape")
    func shape() {
        // 2:1 with a white square in the middle: 58 mm at zoom 1, so it stays a square.
        let picture = bitmap(800, 400) { x, y in (300..<500).contains(x) && (100..<300).contains(y) ? (255, 255) : (0, 255) }
        var layer = DiscLayer.flatPicture(name: "", bitmap: picture)
        let whole = FlatPicture(layer, layerIndex: 0)!
        #expect(abs(whole.pixelMm - 116.0 / 400) < 1e-12)
        #expect(whole.brightness(at: SIMD2(28.8, 0)) == 1 && whole.brightness(at: SIMD2(0, 28.8)) == 1)
        #expect(whole.brightness(at: SIMD2(29.2, 0)) == 0 && whole.brightness(at: SIMD2(0, 29.2)) == 0)
        // A larger zoom makes a larger picture. An offset moves it.
        layer.coverZoom = 1.5
        layer.coverOffsetXMm = 5
        let large = FlatPicture(layer, layerIndex: 0)!
        #expect(large.brightness(at: SIMD2(48.3, 0)) == 1 && large.brightness(at: SIMD2(48.7, 0)) == 0)
        #expect(large.brightness(at: SIMD2(-38.3, 0)) == 1 && large.brightness(at: SIMD2(-38.7, 0)) == 0)
    }

    @Test("A ring picture lands where its relief would, with rotation, bend and symmetry copies")
    func ringPlacement() {
        // The letter F tells every rotation and mirror apart.
        let picture = bitmap(60, 80) { x, y in
            x < 14 || y < 14 || ((33..<47).contains(y) && x < 45) ? (255, 255) : (0, 0)
        }
        for bend in [0.0, 0.5, 1.0] {
            for symmetry in [SymmetryMode.none, .mirrorX, .radial] {
                var layer = DiscLayer(name: "", content: .design2D(picture, ReliefSettings(threshold: 0.5, invert: true, resolution: 160)),
                                      radiusMm: 41, angleDeg: 60, scale: 14, rotationDeg: 25)
                layer.curveAroundDisc = bend > 0
                layer.curveStrength = bend
                layer.symmetryMode = symmetry
                if symmetry == .radial { layer.repeatCount = 3 }
                let options = MultiviewProjector.Options(radialBins: 170, angularBins: 1024, rasterSize: 768)
                let flat = MultiviewProjector.project(project([layer]), options: options)
                // The same layer as a relief, lit from straight above, on a disc type that has reliefs.
                let relief = MultiviewProjector.project(project([layer], .dvdR47), options: options)
                var same = 0, lit = 0
                for k in flat.brightness.indices where flat.brightness[k] > 0 || relief.layerIndex[k] != 255 {
                    lit += 1
                    if (flat.brightness[k] > 0) == (relief.layerIndex[k] != 255) { same += 1 }
                }
                #expect(lit > 1000)
                // The relief's grid widens every edge a little. A wrong turn or mirror gives less than 0.6.
                #expect(Double(same) / Double(lit) > 0.9, "bend \(bend) \(symmetry): \(same) of \(lit)")
            }
        }
    }

    @Test("Hidden pictures draw nothing and a higher layer covers a lower one")
    func layers() {
        let white = DiscLayer.flatPicture(name: "", bitmap: bitmap(16, 16) { _, _ in (255, 255) })
        let grey = DiscLayer.flatPicture(name: "", bitmap: bitmap(16, 16) { _, _ in (102, 255) })
        #expect(light(field(project([white, grey])), 30, 30) == 0.4)
        #expect(light(field(project([grey, white])), 30, 30) == 1)
        var hidden = grey
        hidden.isVisible = false
        #expect(light(field(project([white, hidden])), 30, 30) == 1)
        #expect(field(project([hidden])).brightness.allSatisfy { $0 == 0 })
    }

    @Test("One tile of a wall shows its own part of the picture")
    func wall() {
        let picture = bitmap(100, 100) { x, _ in (x < 50 ? 255 : 0, 255) }
        var wall = project([.flatPicture(name: "", bitmap: picture)])
        let grid = TileGridConfig(enabled: true, cols: 2, rows: 1, activeCol: 0, registrationMarks: .none)
        wall.tileGrid = grid
        let left = field(wall)
        #expect(light(left, 20, 30) == 1)
        wall.tileGrid?.activeCol = 1
        #expect(field(wall).brightness.allSatisfy { $0 == 0 })
        let tiles = TileWall.analyzeCoverage(placed: [.empty], pictures: FlatPicture.all(in: wall), grid: grid)
        #expect(tiles.map(\.hasContent) == [true, false])
    }

    @Test("The physical radius needs a saved pack and full coverage", arguments: DiscProfile.Format.allCases)
    func trueSize(_ format: DiscProfile.Format) throws {
        let pack = profile(format)
        for span in [DiscSpan.full, .halfDisc, .quickRing] {
            var project = project([.flatPicture(name: "", bitmap: bitmap(8, 8) { _, _ in (255, 255) })], format.blankPreset)
            project.discSpan = span
            let field = AnimationComposer.compose(project, options: .interactive)
            let plain = try HybridISOWriter(project: project, field: field)
            let measured = try HybridISOWriter(project: project, field: field, discProfile: pack)
            #expect(!plain.plan.usesDirectPhysicalRadius)
            #expect(measured.plan.usesDirectPhysicalRadius == (span == .full))
            #expect(!project.radialMap(discProfile: nil).usesDirectPhysicalRadius)
            #expect(project.radialMap(discProfile: pack).usesDirectPhysicalRadius == (span == .full))
        }
    }

    @Test("Only a CD burn gets the finer grid")
    func grid() {
        let cd = MultiviewProjector.Options.burn(.cdr700)
        #expect(cd.radialBins == 680 && cd.angularBins == 4096)
        for format in [DiscFormat.dvdr47, .bdr25] {
            let options = MultiviewProjector.Options.burn(format)
            #expect(options.radialBins == 320 && options.angularBins == 1536 && options.rasterSize == 768)
        }
    }
}
