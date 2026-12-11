import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HoloDiscCore

@Suite("Tilt-angle animation studio")
struct TiltAnimationTests {
    @Test func codebookCoversFourToSixteenT() {
        let book = GratingCodebook.bdr
        #expect(book.entries.map(\.periodT) == Array(4...16))
        #expect(abs(book.periodRangeUm.lowerBound - 0.298) < 1e-3)
        #expect(abs(book.periodRangeUm.upperBound - 1.192) < 1e-3)
        for entry in book.entries {
            #expect(!entry.carrier.bytes.isEmpty)
            #expect(entry.carrier.purity > 0.5)
        }
        let model = TiltResponseModel(illuminant: .whiteFlashlight)
        #expect(model.rows == 40 && model.columns == 13)
        #expect(model.posesDeg.first == -25 && model.posesDeg.last == 25)
        #expect(model.matrix.flatMap { $0 }.max()! <= 1.0000001)
        #expect(model.matrix.flatMap { $0 }.min()! >= 0)
    }

    @Test func cappedSimplexProjection() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let v = (0..<13).map { _ in Double.random(in: -1...2, using: &rng) }
            let w = FISTASimplexSolver.projectCappedSimplex(v)
            #expect(w.allSatisfy { $0 >= 0 })
            #expect(w.reduce(0, +) <= 1 + 1e-9)
        }
        let inside = [0.1, 0.2, 0.0]
        #expect(FISTASimplexSolver.projectCappedSimplex(inside) == inside)
        let p = FISTASimplexSolver.projectCappedSimplex([2, 0, 0])
        #expect(abs(p[0] - 1) < 1e-12 && p[1] == 0)
    }

    @Test(arguments: Illuminant.allCases)
    func fistaRespectsConstraintsAndFits(_ illuminant: Illuminant) {
        let solver = TiltAnimationSolver(illuminant: illuminant)
        for pattern: UInt32 in [0b0001, 0b0110, 0b1111, 0b1010] {
            let w = solver.solve(pattern: pattern, frames: 4)
            #expect(w.count == 13)
            #expect(w.allSatisfy { $0 >= -1e-12 }, "w ≥ 0")
            #expect(w.reduce(0, +) <= 1 + 1e-9, "Σw ≤ 1")
            let y = solver.target(pattern: pattern, frames: 4)
            let fit = FISTASimplexSolver.objective(solver.model.matrix, w, y)
            let zero = FISTASimplexSolver.objective(solver.model.matrix, [Double](repeating: 0, count: 13), y)
            // Narrowband peaks are ~1 pose wide, so long windows can only be partly lit (Σw ≤ 1).
            #expect(fit < zero * (illuminant == .narrowband532 ? 0.97 : 0.8), "\(illuminant) pattern \(pattern): \(fit) vs \(zero)")
        }
    }

    @Test func zwickerBandLimitingSmoothsTargets() {
        let solver = TiltAnimationSolver(illuminant: .whiteFlashlight)
        #expect(solver.sigma >= 0.5)
        let raw = (0..<40).map { $0 / 10 % 2 == 0 ? 1.0 : 0.0 }
        let filtered = ZwickerFilter.apply(raw, sigma: solver.sigma)
        #expect(ZwickerFilter.totalVariation(filtered) <= ZwickerFilter.totalVariation(raw))
        #expect(filtered.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(abs(filtered.reduce(0, +) - raw.reduce(0, +)) < 2)
        let k = ZwickerFilter.kernel(sigma: 2)
        #expect(abs(k.reduce(0, +) - 1) < 1e-12)
        #expect(k[k.count / 2] == k.max())
    }

    @Test func narrowbandSeparatesMoreFramesThanWhite() {
        let white = TiltAnimationSolver(illuminant: .whiteFlashlight)
        let narrow = TiltAnimationSolver(illuminant: .narrowband532)
        let white12 = white.separation(frames: 12), narrow12 = narrow.separation(frames: 12)
        let white3 = white.separation(frames: 3)
        #expect(narrow12.separation > white12.separation + 0.1,
                "narrowband \(narrow12.percent)% vs white \(white12.percent)% at 12 frames")
        #expect(white3.separation > white12.separation, "white is cleaner with few frames")
        #expect(narrow.maxCleanFrames() >= 12, "narrowband separates 12–16 frames")
        let table = (2...16).map { "\($0):\(white.separation(frames: $0).percent)" }.joined(separator: " ")
        #expect((2...6).contains(white.maxCleanFrames()), "white flashlight stays clean at 2–6 frames — \(table)")
        #expect(white.separation(frames: 4).isClean && !white12.isClean)
        #expect(narrow12.isClean && ["Crisp", "Clean"].contains(narrow12.badge))
        #expect(white12.badge == "Soft" || white12.badge == "Ghosting")
    }

    @Test func tiltFieldEncodesSolvedWeightsAndScrubs() throws {
        var project = StarterTemplate.animatedTiltEmblem.project(title: "TILT")
        project.animation.illuminant = .narrowband532
        let field = AnimationComposer.compose(project, options: .init(radialBins: 48, angularBins: 192, rasterSize: 160))
        let anim = try #require(field.animation)
        #expect(anim.frameCount == 4)
        #expect(anim.patternIndex.count == field.brightness.count)
        #expect(anim.patternWeights.count > 1)
        for w in anim.patternWeights {
            #expect(w.allSatisfy { $0 >= 0 } && w.reduce(0, +) <= 1.0001)
        }
        let left = field.evaluated(atTiltDeg: -20), right = field.evaluated(atTiltDeg: 20)
        let differing = zip(left.brightness, right.brightness).filter { abs($0 - $1) > 0.1 }.count
        #expect(differing > 20, "frames differ across the tilt range (\(differing) cells)")
        // Dominant carriers drive the preview texture's period channel.
        #expect(field.textureRGBA().count == field.brightness.count * 4)
        // The ISO stream encodes the solved per-cell weights.
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: field)
        let stream = writer.makeClusterStream()
        var clusters = 0
        while let cluster = try stream.next() {
            #expect(cluster.bytes.count == BD.payloadBytesPerCluster)
            clusters += 1
        }
        #expect(clusters == writer.plan.totalClusters)
    }

    /// Crisp Art snaps static layers to three single-byte carriers; a tilt
    /// animation must keep its whole solved codebook on disc instead.
    @Test(arguments: HologramRenderStyle.allCases)
    func animationStreamKeepsItsCodebookCarriers(style: HologramRenderStyle) throws {
        var project = StarterTemplate.animatedTiltEmblem.project(title: "TILT")
        project.renderStyle = style
        project.discSpan = .lab
        let field = AnimationComposer.compose(project, options: .init(radialBins: 48, angularBins: 192, rasterSize: 160))
        let anim = try #require(field.animation)
        #expect(anim.carriers.count == 13 && anim.carriers.allSatisfy { !$0.bytes.isEmpty })
        // Codebook entries the solver actually leans on.
        var weight = [Double](repeating: 0, count: anim.carriers.count)
        for p in anim.patternIndex where p != 0 {
            for (j, w) in anim.patternWeights[Int(p)].enumerated() { weight[j] += Double(w) }
        }
        let used = weight.indices.filter { weight[$0] > 0 }
        #expect(used.count >= 2, "the emblem needs more than one grating")

        let writer = try HybridISOWriter(project: project, field: field)
        let stream = writer.makeClusterStream()
        var counts = [Int](repeating: 0, count: 256)
        while let cluster = try stream.next() {
            for s in 0..<BD.sectorsPerCluster {
                let lba = cluster.index * BD.sectorsPerCluster + s
                guard lba >= writer.plan.dataStartLBA else { continue }
                let payload = [UInt8](cluster.bytes[(s * 2048)..<((s + 1) * 2048)])
                for byte in applyScrambler(payload, psn: BD.firstLayer0PSN + lba) { counts[Int(byte)] += 1 }
            }
        }
        let onDisc = Set(counts.indices.filter { counts[$0] > 0 }.map { UInt8($0) })
        let filler = RealDiscCarriers.darkBytes[0]
        let codebook = Set(anim.carriers.flatMap(\.bytes))
        #expect(onDisc.isSubset(of: codebook.union([filler])), "only codebook carriers and dark filler are recorded")
        #expect(onDisc.contains(filler))
        // Every entry carrying weight reaches the disc with its own bytes.
        for j in used where weight[j] >= 1 {
            #expect(anim.carriers[j].bytes.allSatisfy(onDisc.contains), "codebook entry \(j) (\(anim.carriers[j].label)) is missing")
        }
        // More gratings than Crisp Art's three single-byte carriers can express.
        let crispOnly = Set(RealDiscCarriers.bright6T + RealDiscCarriers.pure6T + RealDiscCarriers.lowDensity + [filler])
        let distinct = Set(used.filter { weight[$0] >= 1 }.map { anim.carriers[$0].bytes })
        if distinct.contains(where: { !Set($0).isSubset(of: crispOnly) }) {
            #expect(!onDisc.isSubset(of: crispOnly), "codebook carriers were collapsed to the Crisp Art set")
        }
    }

    @Test func turntableAssignsFramesToClockSectors() {
        var project = DiscProject.starter()
        project.animation.mode = .turntable
        project.animation.preset = .orbit
        project.animation.frameCount = 4
        let field = AnimationComposer.compose(project, options: .init(radialBins: 32, angularBins: 256, rasterSize: 128))
        #expect(field.animation == nil)
        #expect(field.views == project.views)
        #expect(AnimationComposer.frameProjects(project).count == 4)
    }

    @Test func flipbookImporterDecodesMultiFrameGIF() throws {
        let frames = 5
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil))
        for f in 0..<frames {
            let ctx = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: f * 6, y: 8, width: 6, height: 16))
            let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), props)
        }
        #expect(CGImageDestinationFinalize(dest))
        #expect(FlipbookImporter.frameCount(data: data as Data) == frames)
        let bitmaps = try FlipbookImporter.frames(data: data as Data, name: "test.gif")
        #expect(bitmaps.count == frames)
        #expect(bitmaps.allSatisfy { $0.width == 32 && $0.height == 32 })
        #expect(bitmaps[0].luminance != bitmaps[4].luminance, "frames carry distinct art")

        // Bind to a layer and compose a tilt animation from the frames.
        let layer = DiscLayer(name: "Flip", content: .design2D(bitmaps[0], ReliefSettings()), radiusMm: 41, angleDeg: 270,
                              scale: 12)
        var project = DiscProject(layers: [layer])
        project.animation.mode = .tiltFlipbook
        project.animation.flipbook = Flipbook(name: "test", frames: bitmaps, layerID: layer.id)
        #expect(project.animation.resolvedFrameCount == 5)
        let variants = AnimationComposer.frameProjects(project)
        #expect(variants.count == 5)
        if case .design2D(let b, _) = variants[3].layers[0].content { #expect(b == bitmaps[3]) } else { Issue.record("design") }

        #expect(throws: FlipbookImportError.self) { try FlipbookImporter.frames(sequence: [URL(fileURLWithPath: "/x.png")]) }
    }

    @Test func naturalFilenameOrdering() {
        let urls = ["frame10.png", "frame2.png", "frame1.png", "Frame3.png"].map { URL(fileURLWithPath: "/tmp/\($0)") }
        #expect(FlipbookImporter.naturalSort(urls).map(\.lastPathComponent) == ["frame1.png", "frame2.png", "Frame3.png", "frame10.png"])
        #expect(FlipbookImporter.sampleIndices(count: 40, limit: 16).count == 16)
        #expect(FlipbookImporter.sampleIndices(count: 5, limit: 16) == [0, 1, 2, 3, 4])
    }
}
