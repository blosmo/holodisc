import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HoloDiscCore

@Suite("HoloDisc Printable Spinning-Disc Zoetrope Decal Studio")
struct ZoetropeDecalTests {

    // MARK: - 1. Exact Disc Geometry & Stock Bounds

    @Test func verbatimWidePrintableDefaultAndStockBounds() {
        let config = ZoetropeDecalConfig()
        #expect(config.stock == .verbatimWidePrintable)
        #expect(config.spinDirection == .clockwise)
        #expect(config.stock.outerDiscDiameterMm == 120.0)
        #expect(config.stock.spindleHoleDiameterMm == 15.0)
        #expect(config.stock.printableInnerDiameterMm == 22.0)
        #expect(config.stock.printableOuterDiameterMm == 118.0)
        #expect(config.stock.printableInnerRadiusMm == 11.0)
        #expect(config.stock.printableOuterRadiusMm == 59.0)

        #expect(ZoetropeDiscStock.standardPrintable.printableInnerDiameterMm == 40.0)
        #expect(ZoetropeDiscStock.standardPrintable.printableOuterDiameterMm == 118.0)

        let sticker = ZoetropeDiscStock.fullFaceSticker
        #expect(sticker.printableInnerDiameterMm == 15.0)
        #expect(sticker.printableOuterDiameterMm == 118.0)
        #expect(sticker.inkInnerDiameterMm(includeBleed: false) == 15.0)
        #expect(sticker.inkOuterDiameterMm(includeBleed: false) == 118.0)
        #expect(sticker.inkInnerDiameterMm(includeBleed: true) == 14.0)
        #expect(sticker.inkOuterDiameterMm(includeBleed: true) == 119.0)

        // Custom clamping within [15, 119], including out-of-range, inverted, and tiny spans.
        let extreme = ZoetropeDiscStock.custom(innerDiameterMm: 2.0, outerDiameterMm: 150.0)
        #expect(extreme.printableInnerDiameterMm == 15.0)
        #expect(extreme.printableOuterDiameterMm == 119.0)

        let inverted = ZoetropeDiscStock.custom(innerDiameterMm: 95.0, outerDiameterMm: 30.0)
        #expect(inverted.printableInnerDiameterMm == 30.0)
        #expect(inverted.printableOuterDiameterMm == 95.0)

        let collapsed = ZoetropeDiscStock.custom(innerDiameterMm: 118.5, outerDiameterMm: 119.0)
        #expect(collapsed.printableInnerDiameterMm >= 15.0)
        #expect(collapsed.printableOuterDiameterMm <= 119.0)
        #expect(collapsed.printableOuterDiameterMm - collapsed.printableInnerDiameterMm >= 4.0)
    }

    @Test func trackBandsStayInsidePrintableAnnulusWithoutOverlap() throws {
        for stock in [
            ZoetropeDiscStock.verbatimWidePrintable,
            .standardPrintable,
            .fullFaceSticker,
            .custom(innerDiameterMm: 60.0, outerDiameterMm: 116.0),
        ] {
            let bands = ZoetropeTrackBands.compute(
                stock: stock,
                includeOuterStrobeRim: true,
                includeMiddleRing: true,
                includeHubBadge: true
            )
            #expect(bands.outerTrackMm.lowerBound >= stock.printableInnerRadiusMm)
            #expect(bands.outerTrackMm.upperBound <= stock.printableOuterRadiusMm)
            #expect(bands.outerTrackMm.upperBound > bands.outerTrackMm.lowerBound)

            if let strobe = bands.strobeRimMm {
                #expect(strobe.lowerBound >= bands.outerTrackMm.upperBound)
                #expect(strobe.upperBound <= stock.printableOuterRadiusMm)
            }
            if let mid = bands.middleTrackMm {
                #expect(mid.lowerBound >= stock.printableInnerRadiusMm)
                #expect(mid.upperBound <= bands.outerTrackMm.lowerBound)
                if let hub = bands.hubBadgeMm {
                    #expect(hub.lowerBound >= stock.printableInnerRadiusMm)
                    #expect(hub.upperBound <= mid.lowerBound)
                }
            }
        }
    }

    // MARK: - 2. Spinning-Disc Strobe Timing, RPM/FPS Sync & Shutter Math

    @Test func timingFormulasAndAllPresetSyncRatios() {
        #expect(abs(ZoetropeTiming.rotationsPerSecond(rpm: 300.0) - 5.0) < 1e-12)
        #expect(abs(ZoetropeTiming.syncStrobeHz(rpm: 300.0, frameCount: 12) - 60.0) < 1e-12)
        #expect(abs(ZoetropeTiming.syncStrobeHz(rpm: 150.0, frameCount: 12) - 30.0) < 1e-12)

        // Exact integer ratios across curated presets.
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 100, targetFPS: 30) == 18)
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 120, targetFPS: 30) == 15)
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 150, targetFPS: 30) == 12)
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 200, targetFPS: 60) == 18)
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 300, targetFPS: 60) == 12)
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 450, targetFPS: 60) == 8)
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 600, targetFPS: 120) == 12)
        // Turntable sub-harmonic & exact ratios clamped safely in 4...48.
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 33.33, targetFPS: 30) == 27)
        #expect(ZoetropeTiming.recommendedFrameCount(rpm: 45, targetFPS: 30) == 40)
        #expect(ZoetropeTiming.frameCountRange.contains(ZoetropeTiming.recommendedFrameCount(rpm: 10, targetFPS: 240)))
        #expect(ZoetropeTiming.frameCountRange.contains(ZoetropeTiming.recommendedFrameCount(rpm: 1200, targetFPS: 24)))

        // Exact RPM inverse and sub-harmonics.
        #expect(abs(ZoetropeTiming.recommendedRPM(frameCount: 12, targetFPS: 60) - 300.0) < 1e-9)
        #expect(abs(ZoetropeTiming.recommendedRPM(frameCount: 18, targetFPS: 30) - 100.0) < 1e-9)
        #expect(abs(ZoetropeTiming.recommendedRPM(frameCount: 12, targetFPS: 60, harmonicDivisor: 2) - 150.0) < 1e-9)

        // Angular drift: 0.0° when locked, exact degrees when unlocked or drifting (N ± 1).
        #expect(ZoetropeTiming.angularDriftDegPerStep(rpm: 300.0, frameCount: 12, fps: 60.0) == 0.0)
        #expect(ZoetropeTiming.angularDriftDegPerStep(rpm: 150.0, frameCount: 12, fps: 30.0) == 0.0)
        #expect(abs(ZoetropeTiming.angularDriftDegPerStep(rpm: 155.0, frameCount: 12, fps: 30.0) - 1.0) < 1e-9)
        #expect(abs(ZoetropeTiming.angularDriftDegPerStep(rpm: 145.0, frameCount: 12, fps: 30.0) - (-1.0)) < 1e-9)

        // Phenakistoscope N + 1 vs N - 1 precession direction.
        let driftPlus = ZoetropeTiming.angularDriftDegPerStep(rpm: 100.0, frameCount: 19, fps: 30.0)
        let driftMinus = ZoetropeTiming.angularDriftDegPerStep(rpm: 100.0, frameCount: 17, fps: 30.0)
        #expect(driftPlus > 1.0 && driftPlus < 1.1)
        #expect(driftMinus < -1.1 && driftMinus > -1.2)

        // Max exposure = 1 / (8 * syncStrobeHz) & standard camera shutter labels.
        let exp60 = ZoetropeTiming.recommendedMaxExposureSeconds(rpm: 300, frameCount: 12)
        #expect(abs(exp60 - (1.0 / 480.0)) < 1e-12)
        #expect(ZoetropeTiming.formattedShutterSpeed(rpm: 300, frameCount: 12) == "1/500 s")
        #expect(ZoetropeTiming.formattedShutterSpeed(rpm: 600, frameCount: 12) == "1/1000 s")
        #expect(ZoetropeTiming.formattedShutterSpeed(rpm: 600, frameCount: 24) == "1/2000 s")
        #expect(ZoetropeTiming.formattedShutterSpeed(rpm: 600, frameCount: 48) == "1/4000 s")

        // Rim tangential speed at Verbatim outer printable radius (59 mm) at 300 RPM (5 rps).
        let rimSpeed = ZoetropeTiming.rimTangentialSpeedMetersPerSecond(rpm: 300.0, outerRadiusMm: 59.0)
        #expect(abs(rimSpeed - (2.0 * .pi * 0.059 * 5.0)) < 1e-9)
    }

    @Test func configSyncHelpersAndValidationWarnings() {
        var config = ZoetropeDecalConfig()
        config.rpm = 200
        config.targetFPS = 60
        config.frameCount = 12
        #expect(!config.isHarmonicallyLocked)
        #expect(ZoetropeValidation.warnings(for: config).contains { $0.id == "drift" })

        config.syncFramesToRPM()
        #expect(config.frameCount == 18)
        #expect(config.isHarmonicallyLocked)
        #expect(!ZoetropeValidation.warnings(for: config).contains { $0.id == "drift" })

        config.frameCount = 12
        config.syncRPMToFrames()
        #expect(abs(config.rpm - 300.0) < 1e-9)
        #expect(config.isHarmonicallyLocked)

        config.sourceKind = .importedSequence
        #expect(ZoetropeValidation.warnings(for: config, importedFrameCount: 0).contains { $0.id == "missing-import" })
        #expect(!ZoetropeValidation.warnings(for: config, importedFrameCount: 8).contains { $0.id == "missing-import" })
    }

    // MARK: - 3. CW vs CCW Frame Angular Ordering Invariant (Math + Rendered Pixels)

    @Test func frameAngularOrderingInvariantForCWAndCCWSpin() {
        let n = 12
        let rpm = 300.0
        let strobeHz = ZoetropeTiming.syncStrobeHz(rpm: rpm, frameCount: n)

        // Direct formula check: CW spin places sequential frames CCW (-k * 2π/N);
        // CCW spin places sequential frames CW (+k * 2π/N).
        for k in 0..<n {
            let expectedStep = Double(k) * 2.0 * .pi / Double(n)
            let cwAngle = ZoetropeTiming.frameAngleRadians(index: k, frameCount: n, spinDirection: .clockwise)
            let ccwAngle = ZoetropeTiming.frameAngleRadians(index: k, frameCount: n, spinDirection: .counterClockwise)
            #expect(abs(cwAngle - (k == 0 ? 0.0 : -expectedStep)) < 1e-12)
            #expect(abs(ccwAngle - expectedStep) < 1e-12)
        }

        // Physical playback check: at strobe step k (t = k / strobeHz), frame k arrives dead-center
        // at 12 o'clock (world bearing == 0.0) for BOTH clockwise and counter-clockwise spin!
        for direction in ZoetropeSpinDirection.allCases {
            for step in 0..<(n * 2) {
                let t = Double(step) / strobeHz
                let expectedFrame = step % n
                let bearing = ZoetropeTiming.frameWorldBearingRadians(
                    index: expectedFrame,
                    frameCount: n,
                    spinDirection: direction,
                    atTime: t,
                    rpm: rpm
                )
                #expect(abs(bearing) < 1e-12, "\(direction) step \(step): frame \(expectedFrame) bearing=\(bearing)")
                let gateFrame = ZoetropeTiming.activeFrameIndexAtViewingGate(
                    atTime: t,
                    rpm: rpm,
                    frameCount: n,
                    spinDirection: direction
                )
                #expect(gateFrame == expectedFrame, "\(direction) step \(step) gate=\(gateFrame) expected=\(expectedFrame)")
            }
        }
    }

    @Test func renderedPixelsConfirmCWPlacesSequentialFramesCCWAndCCWPlacesCW() throws {
        // 4 distinct solid-color frames:
        // Frame 0 = Red, Frame 1 = Green, Frame 2 = Blue, Frame 3 = Yellow.
        let colors: [(CGFloat, CGFloat, CGFloat)] = [
            (1, 0, 0), // 0: Red
            (0, 1, 0), // 1: Green
            (0, 0, 1), // 2: Blue
            (1, 1, 0), // 3: Yellow
        ]
        let imported = try colors.enumerated().map { idx, rgb in
            ZoetropeImportedFrame(name: "f\(idx)", image: try makeSolidCGImage(width: 64, height: 64, r: rgb.0, g: rgb.1, b: rgb.2))
        }

        var config = ZoetropeDecalConfig()
        config.sourceKind = .importedSequence
        config.frameCount = 4
        config.includeOuterStrobeRim = false
        config.includeMiddleRing = false
        config.includeHubBadge = false

        let size = 400
        let rMidMm = (config.trackBands.outerTrackMm.lowerBound + config.trackBands.outerTrackMm.upperBound) * 0.5
        let offsetPx = Int((rMidMm / ZoetropeUnits.discOuterDiameterMm * Double(size)).rounded())
        let c = size / 2

        // Clockwise spin: 12h (top, y = c - offset) = Red (0), 9h (left, x = c - offset) = Green (1),
        // 6h (bottom, y = c + offset) = Blue (2), 3h (right, x = c + offset) = Yellow (3).
        config.spinDirection = .clockwise
        let cwImg = try #require(ZoetropeDecalRenderer.renderPreviewImage(sizePx: size, config: config, importedFrames: imported))
        let cwTop = try sampleRGBA(cwImg, x: c, y: c - offsetPx)
        let cwLeft = try sampleRGBA(cwImg, x: c - offsetPx, y: c)
        let cwBottom = try sampleRGBA(cwImg, x: c, y: c + offsetPx)
        let cwRight = try sampleRGBA(cwImg, x: c + offsetPx, y: c)

        #expect(cwTop.r > 200 && cwTop.g < 40 && cwTop.b < 40, "CW 12h must be Frame 0 (Red), got \(cwTop)")
        #expect(cwLeft.g > 200 && cwLeft.r < 40 && cwLeft.b < 40, "CW 9h (CCW from 12h) must be Frame 1 (Green), got \(cwLeft)")
        #expect(cwBottom.b > 200 && cwBottom.r < 40 && cwBottom.g < 40, "CW 6h must be Frame 2 (Blue), got \(cwBottom)")
        #expect(cwRight.r > 200 && cwRight.g > 200 && cwRight.b < 40, "CW 3h must be Frame 3 (Yellow), got \(cwRight)")

        // Counter-clockwise spin: 12h = Red (0), 3h (right, CW from 12h) = Green (1),
        // 6h = Blue (2), 9h (left) = Yellow (3).
        config.spinDirection = .counterClockwise
        let ccwImg = try #require(ZoetropeDecalRenderer.renderPreviewImage(sizePx: size, config: config, importedFrames: imported))
        let ccwTop = try sampleRGBA(ccwImg, x: c, y: c - offsetPx)
        let ccwRight = try sampleRGBA(ccwImg, x: c + offsetPx, y: c)
        let ccwBottom = try sampleRGBA(ccwImg, x: c, y: c + offsetPx)
        let ccwLeft = try sampleRGBA(ccwImg, x: c - offsetPx, y: c)

        #expect(ccwTop.r > 200 && ccwTop.g < 40 && ccwTop.b < 40, "CCW 12h must be Frame 0 (Red), got \(ccwTop)")
        #expect(ccwRight.g > 200 && ccwRight.r < 40 && ccwRight.b < 40, "CCW 3h (CW from 12h) must be Frame 1 (Green), got \(ccwRight)")
        #expect(ccwBottom.b > 200 && ccwBottom.r < 40 && ccwBottom.g < 40, "CCW 6h must be Frame 2 (Blue), got \(ccwBottom)")
        #expect(ccwLeft.r > 200 && ccwLeft.g > 200 && ccwLeft.b < 40, "CCW 9h must be Frame 3 (Yellow), got \(ccwLeft)")
    }

    // MARK: - 4. True 1:1 PDF Page Bounds, 2-Up Geometry & 50 mm Calibration Ruler

    @Test func pdfExportProducesExact1to1PageBoundsAndRulerMath() throws {
        let expectedRulerPt = 50.0 * 72.0 / 25.4
        let expectedDiscRadiusPt = 60.0 * 72.0 / 25.4
        let expectedVerbatimOutPt = 59.0 * 72.0 / 25.4
        let expectedVerbatimInPt = 11.0 * 72.0 / 25.4

        for paper in ZoetropePaperSize.allCases {
            for sheetLayout in ZoetropeSheetLayout.allCases {
                var config = ZoetropeDecalConfig()
                config.paperSize = paper
                config.sheetLayout = sheetLayout
                config.includeCutGuides = true
                config.includeCalibrationRuler = true
                config.includeTechnicalCaption = true

                let geom = ZoetropePrintSheetLayout.compute(for: config)
                #expect(geom.discCentersPoints.count == sheetLayout.discCount)
                #expect(abs(Double(geom.rulerRectPoints.width) - expectedRulerPt) < 1e-6)
                #expect(abs(Double(geom.discOuterRadiusPoints) - expectedDiscRadiusPt) < 1e-6)
                #expect(abs(Double(geom.printableOuterRadiusPoints) - expectedVerbatimOutPt) < 1e-6)
                #expect(abs(Double(geom.printableInnerRadiusPoints) - expectedVerbatimInPt) < 1e-6)

                // Every disc fits cleanly inside the sheet bounds with zero overlap in 2-up mode.
                for center in geom.discCentersPoints {
                    #expect(center.x - geom.discOuterRadiusPoints > 20.0)
                    #expect(center.x + geom.discOuterRadiusPoints < geom.pageRectPoints.width - 20.0)
                    #expect(center.y - geom.discOuterRadiusPoints > geom.rulerRectPoints.maxY)
                    #expect(center.y + geom.discOuterRadiusPoints < geom.pageRectPoints.height - 10.0)
                }
                if sheetLayout == .twoUp {
                    let dy = abs(geom.discCentersPoints[0].y - geom.discCentersPoints[1].y)
                    #expect(dy > geom.discOuterRadiusPoints * 2.0 + 10.0, "2-up discs stay separated by >= 4 mm")
                }

                let pdfData = try ZoetropeDecalRenderer.renderPDFData(config: config)
                #expect(pdfData.count > 2000)

                let provider = try #require(CGDataProvider(data: pdfData as CFData))
                let doc = try #require(CGPDFDocument(provider))
                #expect(doc.numberOfPages == 1)
                let page = try #require(doc.page(at: 1))
                let box = page.getBoxRect(.mediaBox)
                switch paper {
                case .usLetter:
                    #expect(abs(box.width - 612.0) < 0.01)
                    #expect(abs(box.height - 792.0) < 0.01)
                case .a4:
                    #expect(abs(box.width - 595.28) < 0.02)
                    #expect(abs(box.height - 841.89) < 0.02)
                }
            }
        }
    }

    // MARK: - 5. 600 DPI Direct-to-Disc 2835×2835 PNG Output

    @Test func directDiscPNGHasExact2835Dimensions600DPIAndTransparentMask() throws {
        #expect(ZoetropeUnits.directDiscPixelSize == 2835)

        let config = ZoetropeDecalConfig() // Default Verbatim 22–118 mm
        let pngData = try ZoetropeDecalRenderer.renderDirectDiscPNGData(config: config)
        #expect(pngData.count > 10_000)

        let source = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let dpiW = try #require(props[kCGImagePropertyDPIWidth] as? Double)
        let dpiH = try #require(props[kCGImagePropertyDPIHeight] as? Double)
        #expect(abs(dpiW - 600.0) < 1.0, "PNG DPI width should be 600, got \(dpiW)")
        #expect(abs(dpiH - 600.0) < 1.0, "PNG DPI height should be 600, got \(dpiH)")

        let img = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(img.width == 2835)
        #expect(img.height == 2835)

        // Verify transparent outside 118 mm and transparent inside 22 mm inner hub, opaque inside annulus.
        let centerPx = try sampleRGBA(img, x: 1417, y: 1417)
        let innerHubPx = try sampleRGBA(img, x: 1417 + 200, y: 1417) // ~8.5 mm < 11.0 mm
        let cornerPx = try sampleRGBA(img, x: 8, y: 8)
        let annulusPx = try sampleRGBA(img, x: 1417 + 900, y: 1417) // ~38 mm inside 11..59 mm

        #expect(centerPx.a == 0, "spindle center must be transparent")
        #expect(innerHubPx.a == 0, "unprintable inner hub (< 11 mm) must be transparent on Verbatim 22–118 mm")
        #expect(cornerPx.a == 0, "outside disc must be transparent")
        #expect(annulusPx.a == 255, "printable annulus must be opaque")
    }

    // MARK: - 6. Full-Color GIF & Still Sequence Importer + Resampling

    @Test func sequenceImporterDecodesFullColorGIFAndNaturalOrderSequence() throws {
        // Synthesize a 6-frame full-color animated GIF in memory.
        let frameRGB: [(CGFloat, CGFloat, CGFloat)] = [
            (0.95, 0.10, 0.10),
            (0.10, 0.90, 0.15),
            (0.12, 0.25, 0.96),
            (0.96, 0.85, 0.10),
            (0.90, 0.15, 0.85),
            (0.10, 0.88, 0.92),
        ]
        let gifData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(gifData, UTType.gif.identifier as CFString, frameRGB.count, nil))
        for rgb in frameRGB {
            let frame = try makeSolidCGImage(width: 24, height: 24, r: rgb.0, g: rgb.1, b: rgb.2)
            let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.08]] as CFDictionary
            CGImageDestinationAddImage(dest, frame, props)
        }
        #expect(CGImageDestinationFinalize(dest))

        let decoded = try ZoetropeSequenceImporter.loadFrames(fromData: gifData as Data, name: "rainbow.gif")
        #expect(decoded.count == 6)

        // Confirm full RGB color fidelity (frame 0 red, frame 1 green, frame 2 blue).
        let p0 = try sampleRGBA(decoded[0].image, x: 12, y: 12)
        let p1 = try sampleRGBA(decoded[1].image, x: 12, y: 12)
        let p2 = try sampleRGBA(decoded[2].image, x: 12, y: 12)
        #expect(p0.r > 200 && p0.g < 60 && p0.b < 60)
        #expect(p1.g > 200 && p1.r < 60 && p1.b < 60)
        #expect(p2.b > 200 && p2.r < 60 && p2.g < 90)

        // Resampling: exact, downsample, and upsample.
        #expect(ZoetropeSequenceImporter.sampleIndices(sourceCount: 6, targetCount: 6) == [0, 1, 2, 3, 4, 5])
        #expect(ZoetropeSequenceImporter.sampleIndices(sourceCount: 24, targetCount: 12) == [0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22])
        #expect(ZoetropeSequenceImporter.sampleIndices(sourceCount: 6, targetCount: 12) == [0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5])
        #expect(ZoetropeSequenceImporter.sampleFrames(decoded, targetCount: 12).count == 12)

        // Natural-sorted multi-file PNG sequence test in a temporary directory.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("zoetrope-seq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileSpecs: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("frame10.png", 0.0, 0.0, 1.0),
            ("frame2.png", 0.0, 1.0, 0.0),
            ("frame1.png", 1.0, 0.0, 0.0),
        ]
        var urls: [URL] = []
        for (name, r, g, b) in fileSpecs {
            let url = tmpDir.appendingPathComponent(name)
            let img = try makeSolidCGImage(width: 16, height: 16, r: r, g: g, b: b)
            let pngDest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(pngDest, img, nil)
            #expect(CGImageDestinationFinalize(pngDest))
            urls.append(url)
        }

        let seq = try ZoetropeSequenceImporter.loadSequence(from: urls)
        #expect(seq.map(\.name) == ["frame1.png", "frame2.png", "frame10.png"])
        let s0 = try sampleRGBA(seq[0].image, x: 8, y: 8)
        let s1 = try sampleRGBA(seq[1].image, x: 8, y: 8)
        let s2 = try sampleRGBA(seq[2].image, x: 8, y: 8)
        #expect(s0.r > 200 && s1.g > 200 && s2.b > 200)
    }

    // MARK: - 7. All Built-In Presets, Palettes & Active Project Renderers

    @Test func allBuiltInPresetsAndPalettesRenderCleanArtwork() throws {
        for preset in ZoetropeArtPreset.allCases {
            var config = ZoetropeDecalConfig()
            config.sourceKind = .preset
            config.artPreset = preset
            config.frameCount = 12
            if preset == .sculpted3DSpin {
                config.sculptedShape = .saturn
            }
            let img = try #require(ZoetropeDecalRenderer.renderPreviewImage(sizePx: 320, config: config))
            #expect(img.width == 320 && img.height == 320)
            #expect(try pixelVarianceInAnnulus(img) > 15.0, "Preset \(preset.label) must render distinct visible artwork")
        }

        for palette in ZoetropePrintPalette.allCases {
            var config = ZoetropeDecalConfig()
            config.palette = palette
            config.artPreset = .sacredMandala
            let img = try #require(ZoetropeDecalRenderer.renderPreviewImage(sizePx: 256, config: config))
            #expect(try pixelVarianceInAnnulus(img) > 10.0, "Palette \(palette.label) must produce contrast")

            if palette == .inkSaverMinimal {
                // Verify predominantly bright/white background for inkjet ink saving.
                let meanLum = try meanLuminanceInAnnulus(img)
                #expect(meanLum > 165.0, "Ink-saver minimal should keep a bright paper ground (meanLum=\(meanLum))")
            }
        }
    }

    @Test func activeDiscProjectRenders3DFlipbookAndEmptyFallbackCleanly() throws {
        var config = ZoetropeDecalConfig()
        config.sourceKind = .activeProject
        config.frameCount = 10

        // 1. Starter project (3D Star + curved text).
        let starterImg = try #require(ZoetropeDecalRenderer.renderPreviewImage(
            sizePx: 320,
            config: config,
            project: DiscProject.starter()
        ))
        #expect(try pixelVarianceInAnnulus(starterImg) > 15.0)

        // 2. Flipbook project.
        let bmpA = DesignBitmap(width: 16, height: 16, luminance: [UInt8](repeating: 10, count: 256), alpha: [UInt8](repeating: 255, count: 256))
        let bmpB = DesignBitmap(width: 16, height: 16, luminance: [UInt8](repeating: 230, count: 256), alpha: [UInt8](repeating: 255, count: 256))
        let flipLayer = DiscLayer(name: "Flip", content: .design2D(bmpA, ReliefSettings()))
        var flipProject = DiscProject(title: "FLIPTEST", layers: [flipLayer])
        flipProject.animation.mode = .tiltFlipbook
        flipProject.animation.flipbook = Flipbook(name: "test", frames: [bmpA, bmpB], layerID: flipLayer.id)

        let flipImg = try #require(ZoetropeDecalRenderer.renderPreviewImage(
            sizePx: 320,
            config: config,
            project: flipProject
        ))
        #expect(try pixelVarianceInAnnulus(flipImg) > 10.0)

        // 3. Empty project gracefully falls back to emblem rendering.
        let emptyImg = try #require(ZoetropeDecalRenderer.renderPreviewImage(
            sizePx: 320,
            config: config,
            project: DiscProject(title: "SOLO", layers: [])
        ))
        #expect(try pixelVarianceInAnnulus(emptyImg) > 8.0)
    }

    // MARK: - Helpers

    private func makeSolidCGImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> CGImage {
        let cs = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(colorSpace: cs, components: [r, g, b, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(ctx.makeImage())
    }

    private func decodeRGBA(_ image: CGImage) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let cs = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        bytes.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(
                data: buf.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        return (w, h, bytes)
    }

    private func sampleRGBA(_ image: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let (w, h, bytes) = try decodeRGBA(image)
        let cx = min(w - 1, max(0, x))
        let cy = min(h - 1, max(0, y))
        let offset = (cy * w + cx) * 4
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
    }

    private func pixelVarianceInAnnulus(_ image: CGImage) throws -> Double {
        let (w, h, bytes) = try decodeRGBA(image)
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let rMin = Double(w) * 0.22, rMax = Double(w) * 0.46
        var lums: [Double] = []
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                let r = hypot(Double(x) - cx, Double(y) - cy)
                guard r >= rMin && r <= rMax else { continue }
                let idx = (y * w + x) * 4
                guard bytes[idx + 3] > 200 else { continue }
                let lum = 0.2126 * Double(bytes[idx]) + 0.7152 * Double(bytes[idx + 1]) + 0.0722 * Double(bytes[idx + 2])
                lums.append(lum)
            }
        }
        guard !lums.isEmpty else { return 0 }
        let mean = lums.reduce(0, +) / Double(lums.count)
        let variance = lums.reduce(0) { $0 + pow($1 - mean, 2) } / Double(lums.count)
        return sqrt(variance)
    }

    private func meanLuminanceInAnnulus(_ image: CGImage) throws -> Double {
        let (w, h, bytes) = try decodeRGBA(image)
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let rMin = Double(w) * 0.22, rMax = Double(w) * 0.46
        var sum = 0.0, count = 0
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                let r = hypot(Double(x) - cx, Double(y) - cy)
                guard r >= rMin && r <= rMax else { continue }
                let idx = (y * w + x) * 4
                guard bytes[idx + 3] > 200 else { continue }
                sum += 0.2126 * Double(bytes[idx]) + 0.7152 * Double(bytes[idx + 1]) + 0.0722 * Double(bytes[idx + 2])
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }
}
