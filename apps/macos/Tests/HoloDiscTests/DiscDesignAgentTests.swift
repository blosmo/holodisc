import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HoloDiscCore

@Suite("AI Disc Designer agent, SVG reliefs, and mocked backends")
struct DiscDesignAgentTests {
    // MARK: - Helpers

    private actor StubChatGPTAuth: ChatGPTAccessTokenProviding {
        let token: String
        init(token: String = "stub-access-token") { self.token = token }
        func accessToken(replacing rejected: String?) async throws -> String { token }
        func invalidate(accessToken: String) async throws {}
    }

    private final class TextAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [String] = []
        func append(_ chunk: String) { lock.withLock { chunks.append(chunk) } }
        var joined: String { lock.withLock { chunks.joined() } }
        var count: Int { lock.withLock { chunks.count } }
    }

    private final class ProgressRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int] = []
        func record(_ value: Int) { lock.withLock { values.append(value) } }
        var all: [Int] { lock.withLock { values } }
    }

    /// Creates a real in-memory PNG of a centred circle (bright on black, or dark on white) for Depth3D tests.
    private static func syntheticCirclePNG(size: Int = 96, brightSubjectOnBlack: Bool) throws -> Data {
        var rgba = [UInt8](repeating: 0, count: size * size * 4)
        let center = Double(size) * 0.5
        let radius = Double(size) * 0.32
        for y in 0..<size {
            for x in 0..<size {
                let dx = Double(x) - center
                let dy = Double(y) - center
                let dist = (dx * dx + dy * dy).squareRoot()
                let t = max(0.0, min(1.0, 1.0 - dist / radius))
                let shade: UInt8
                if brightSubjectOnBlack {
                    shade = UInt8((t * 255.0).rounded())
                } else {
                    shade = UInt8(((1.0 - t) * 255.0).rounded())
                }
                let idx = (y * size + x) * 4
                rgba[idx] = shade
                rgba[idx + 1] = shade
                rgba[idx + 2] = shade
                rgba[idx + 3] = 255
            }
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let cgImage: CGImage = rgba.withUnsafeMutableBytes { buf in
            let ctx = CGContext(
                data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            return ctx.makeImage()!
        }
        let output = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return output as Data
    }

    // MARK: - Snapshot & prompts

    @Test func snapshotEncodesProjectAndPromptIncludesCapabilities() throws {
        var project = DiscProject.starter()
        project.title = "TEST_DISC"
        let staticSnap = DiscProjectSnapshot(project)
        #expect(staticSnap.title == "TEST_DISC")
        #expect(staticSnap.animationMode == DiscAnimationMode.static3D.rawValue)
        #expect(staticSnap.animationPreset == nil)
        #expect(staticSnap.animationFrames == nil)
        #expect(staticSnap.layers.count == 2)
        let textSummary = try #require(staticSnap.layers.first { $0.kind == LayerKind.curvedText3D.rawValue })
        #expect(textSummary.text == "HOLODISC · 2026")
        #expect(textSummary.arc == TextArcPlacement.top.rawValue)
        #expect(textSummary.fontSizeMm == 5.6)

        project.animation.mode = .tiltFlipbook
        project.animation.preset = .pulse
        project.animation.frameCount = 6
        let animSnap = DiscProjectSnapshot(project)
        #expect(animSnap.animationMode == "tiltFlipbook")
        #expect(animSnap.animationPreset == "pulse")
        #expect(animSnap.animationFrames == 6)

        let msg = DiscDesignAgentPrompt.userMessage(
            prompt: "Add stars", snapshot: animSnap,
            capabilities: DiscDesignCapabilities(depth3D: true, meshy3D: false))
        #expect(msg.contains("TEST_DISC"))
        #expect(msg.contains("depth3D=true, meshy3D=false"))
        #expect(msg.contains("Add stars"))
        #expect(DiscDesignAgentPrompt.starterActions.count >= 5)
        #expect(DiscDesignAgentPrompt.followUpActions.count >= 3)
        #expect(Set(DiscDesignAgentPrompt.starterActions.map(\.id)).count == DiscDesignAgentPrompt.starterActions.count)
    }

    // MARK: - Lenient plan parsing & JSON repair

    @Test func planDecodingHandlesFencesRepairAliasesAndWrappedOps() throws {
        let messyReply = """
        Here is your design plan:
        ```json
        {
          // trailing commas, comments, Python bools and mixed spellings
          "message": "Built a vinyl emblem.",
          "actions": [
            {
              "type": "set_disc",
              "params": {
                "volume_name": "NEON_VINYL",
                "style": "parallax",
                "clear_existing": True,
                "light_elevation": "42°",
              }
            },
            {
              "op": "add_curved_text",
              "content": "MIDNIGHT RUN",
              "arc_placement": "top",
              "font_size": "6 mm",
              "radius_mm": "51 mm",
              "carrier": "1.02µm",
            },
            {
              "addShape": {
                "shape_name": "moon",
                "radius": 38,
                "angle": "120°",
                "symmetry": "radial",
                "copies": 6,
              }
            },
            {
              "op": "futureMagicTool",
              "value": None,
            },
          ],
        }
        ```
        Enjoy!
        """

        let plan = try DiscDesignPlan.decode(from: messyReply)
        #expect(plan.summary == "Built a vinyl emblem.")
        #expect(plan.operations.count == 4)

        guard case .setProject(let setProj) = plan.operations[0] else {
            Issue.record("Expected setProject"); return
        }
        #expect(setProj.title == "NEON_VINYL")
        #expect(setProj.renderStyle == "parallax")
        #expect(setProj.clearExisting == true)
        #expect(setProj.lightElevationDeg == 42)

        guard case .addCurvedText(let addText) = plan.operations[1] else {
            Issue.record("Expected addCurvedText"); return
        }
        #expect(addText.text == "MIDNIGHT RUN")
        #expect(addText.arc == "top")
        #expect(addText.fontSizeMm == 6)
        #expect(addText.placement.radiusMm == 51)
        #expect(addText.placement.carrierPeriodUm == 1.02)

        guard case .addShape(let addShape) = plan.operations[2] else {
            Issue.record("Expected addShape"); return
        }
        #expect(addShape.shape == "moon")
        #expect(addShape.placement.symmetryMode == "radial")
        #expect(addShape.placement.repeatCount == 6)

        guard case .unsupported(let name) = plan.operations[3] else {
            Issue.record("Expected unsupported op"); return
        }
        #expect(name == "futureMagicTool")

        // Conversational summary-only reply is valid and makes no edits.
        let chatOnly = try DiscDesignPlan.decode(from: #"{"summary":"Your current layout already looks balanced."}"#)
        #expect(chatOnly.operations.isEmpty)
        #expect(chatOnly.summary.contains("balanced"))

        // Unreadable prose throws unreadablePlan.
        #expect(throws: DiscDesignAgentError.self) {
            _ = try DiscDesignPlan.decode(from: "Sorry, I cannot output JSON right now.")
        }
    }

    @Test func historyJSONOmitsSVGMarkupAndKeepsEngineNotes() throws {
        let svg = ##"<svg viewBox="0 0 256 256"><circle cx="128" cy="128" r="80" fill="#000"/></svg>"##
        let plan = DiscDesignPlan(summary: "Added crest", operations: [
            .addCustomSVG(.init(name: "Crest", svgMarkup: svg)),
        ])
        let history = plan.historyJSON(engineNotes: ["Clamped radius"])
        #expect(!history.contains("<circle"))
        #expect(history.contains("omitted from history"))
        #expect(history.contains("Clamped radius"))
    }

    // MARK: - Shapes, curved text, symmetry, ring layout

    @Test func engineAddsAllEightParametricShapesWithClampedPlacement() {
        var project = DiscProject(layers: [])
        let ops = ParametricShape.allCases.map { shape in
            DiscDesignOperation.addShape(.init(
                name: shape.label,
                shape: shape.rawValue,
                placement: .init(radiusMm: 99, angleDeg: -30, scale: 99, depthScale: 9, carrierPeriodUm: 5)
            ))
        }
        let report = DiscDesignEngine.apply(DiscDesignPlan(summary: "All shapes", operations: ops), to: &project)
        #expect(report.didChange)
        #expect(project.layers.count == ParametricShape.allCases.count)
        #expect(report.addedLayerIDs.count == ParametricShape.allCases.count)
        #expect(report.badges.contains("+\(ParametricShape.allCases.count) shapes"))
        for layer in project.layers {
            #expect(layer.kind == .model3D)
            #expect(layer.radiusMm == DiscDesignBounds.radiusMm.upperBound)
            #expect(layer.angleDeg == 330)
            #expect(layer.scale == DiscDesignBounds.scale.upperBound)
            #expect(layer.depthScale == DiscDesignBounds.depthScale.upperBound)
            #expect(layer.carrierPeriodUm == DiscDesignBounds.carrierPeriodUm.upperBound)
            #expect(!layer.localMesh().isEmpty)
        }
    }

    @Test func engineAddsCurvedTopBottomTextAndAutoFitsLongText() throws {
        var project = DiscProject(layers: [])
        let plan = DiscDesignPlan(operations: [
            .addCurvedText(.init(text: "TOP TITLE", arc: "top", fontSizeMm: 6.0)),
            .addCurvedText(.init(text: "SIDE B · 2026", placement: .init(angleDeg: 270))),
            .addCurvedText(.init(
                name: "Long Rim",
                text: "THIS IS AN EXTRAORDINARILY LONG RIM CAPTION DESIGNED TO OVERFLOW A SMALL INNER RING",
                arc: "top",
                fontSizeMm: 10.0,
                placement: .init(radiusMm: 26)
            )),
        ])
        let report = DiscDesignEngine.apply(plan, to: &project)
        #expect(report.didChange)
        #expect(project.layers.count == 3)
        #expect(report.badges.contains("+3 text"))

        let top = try #require(project.layers[0].textSpec)
        #expect(!top.flipForBottomArc)
        #expect(project.layers[0].angleDeg == 90)
        #expect(project.layers[0].curveAroundDisc)

        // Bottom arc inferred automatically from angleDeg == 270.
        let bottom = try #require(project.layers[1].textSpec)
        #expect(bottom.flipForBottomArc)
        #expect(project.layers[1].angleDeg == 270)

        // Long text shrunk to fit its inner ring and logged a warning.
        let longSpec = try #require(project.layers[2].textSpec)
        #expect(longSpec.fontSizeMm < 10.0)
        #expect(project.layers[2].radiusMm >= DiscDesignBounds.radiusMm.lowerBound)
        #expect(report.warnings.contains { $0.contains("Long Rim") })
    }

    @Test func engineSymmetryResolutionAndMirrorAxisNudging() {
        // Explicit "off" must resolve to SymmetryMode.none, not nil.
        #expect(DiscDesignEngine.symmetryMode(named: "off") == SymmetryMode.none)
        #expect(DiscDesignEngine.symmetryMode(named: "no") == SymmetryMode.none)
        #expect(DiscDesignEngine.symmetryMode(named: "kaleidoscope") == .kaleidoscope)
        #expect(DiscDesignEngine.symmetryMode(named: "mandala") == .kaleidoscope)
        #expect(DiscDesignEngine.symmetryMode(named: "4-way") == .quad)
        #expect(DiscDesignEngine.symmetryMode(named: "radial") == .radial)
        #expect(DiscDesignEngine.symmetryMode(named: "horizontal") == .mirrorX)
        #expect(DiscDesignEngine.symmetryMode(named: "vertical") == .mirrorY)

        var project = DiscProject(layers: [])
        let plan = DiscDesignPlan(operations: [
            .addShape(.init(name: "Mirrored Star", shape: "star",
                            placement: .init(radiusMm: 40, angleDeg: 90, symmetryMode: "mirrorX"))),
            .addShape(.init(name: "Mandala Crescent", shape: "crescent",
                            placement: .init(radiusMm: 45, angleDeg: 90, symmetryMode: "kaleidoscope", repeatCount: 6))),
            .addShape(.init(name: "Spokes", shape: "crystal",
                            placement: .init(radiusMm: 52, angleDeg: 0, symmetryMode: "radial", repeatCount: 20))),
        ])
        let report = DiscDesignEngine.apply(plan, to: &project)
        #expect(project.layers.count == 3)

        // MirrorX at 90° nudged off axis so both reflections appear.
        #expect(project.layers[0].angleDeg != 90)
        #expect(project.layers[0].symmetryInstances.count == 2)

        // Kaleidoscope 6-fold at 90° nudged off axis so all 12 copies appear.
        #expect(project.layers[1].symmetryMode == .kaleidoscope)
        #expect(project.layers[1].repeatCount == 6)
        #expect(project.layers[1].symmetryInstances.count == 12)

        // Radial count clamped to 12.
        #expect(project.layers[2].symmetryMode == .radial)
        #expect(project.layers[2].repeatCount == 12)
        #expect(report.warnings.count >= 2)
    }

    @Test func engineArrangeRingDistributesEvenlyAndPreventsOverlap() {
        var project = DiscProject(layers: [
            DiscLayer(name: "Star", content: .model3D(ParametricShape.star.mesh), radiusMm: 30, angleDeg: 10, scale: 20),
            DiscLayer(name: "Heart", content: .model3D(ParametricShape.heart.mesh), radiusMm: 40, angleDeg: 20, scale: 20),
            DiscLayer(name: "Crystal", content: .model3D(ParametricShape.crystal.mesh), radiusMm: 50, angleDeg: 30, scale: 20),
            DiscLayer(name: "Saturn", content: .model3D(ParametricShape.saturn.mesh), radiusMm: 35, angleDeg: 40, scale: 20),
            DiscLayer(name: "Title", content: .curvedText3D(CurvedTextSpec(text: "TITLE")), radiusMm: 52, angleDeg: 90, scale: 1),
        ])
        let plan = DiscDesignPlan(operations: [
            .arrangeRing(.init(layerNames: nil, radiusMm: 28, startAngleDeg: 0)),
        ])
        let report = DiscDesignEngine.apply(plan, to: &project)
        #expect(report.didChange)
        #expect(report.badges.contains("arranged 4"))

        // Only the 4 non-text layers were arranged at 0°, 90°, 180°, 270°.
        let arranged = Array(project.layers.prefix(4))
        for (i, layer) in arranged.enumerated() {
            #expect(abs(layer.radiusMm - 28) < 1e-6)
            #expect(abs(layer.angleDeg - Double(i * 90)) < 1e-6)
            // Huge scale=20 exceeds ring chord fit (~18.2 mm at r=28) and is auto-shrunk.
            #expect(layer.scale < 20)
        }
        // Curved text stayed untouched.
        #expect(project.layers[4].radiusMm == 52)
        #expect(report.warnings.contains { $0.contains("Shrunk") })
    }

    // MARK: - Inline SVG sanitization & rasterization

    @Test func svgSanitizerNormalizesAndRejectsUnsafeMarkup() throws {
        let minimal = #"<?xml version="1.0"?><svg><circle cx="128" cy="128" r="80" fill="black"/></svg>"#
        let clean = try DiscAgentSVG.sanitized(minimal)
        #expect(clean.hasPrefix("<svg"))
        #expect(clean.contains(#"xmlns="http://www.w3.org/2000/svg""#))
        #expect(clean.contains(#"viewBox="0 0 256 256""#))

        // Internal fragment references (#id) are permitted.
        let withDefs = ##"<svg viewBox="0 0 100 100"><defs><circle id="c" cx="50" cy="50" r="30"/></defs><use href="#c" fill="black"/></svg>"##
        #expect((try? DiscAgentSVG.sanitized(withDefs)) != nil)

        // Unsafe / invalid payloads must be rejected.
        let unsafePayloads = [
            "",
            "<div>not svg</div>",
            "<svg><circle cx='10' cy='10' r='5'/>",
            "<svg><script>alert(1)</script></svg>",
            "<svg onload='alert(1)'><rect width='10' height='10'/></svg>",
            "<svg><a href='https://evil.example/x'><rect width='10' height='10'/></a></svg>",
            "<svg><rect style='fill:url(https://evil.example/a)' width='10' height='10'/></svg>",
            "<svg><foreignObject><div>hi</div></foreignObject></svg>",
            "<!DOCTYPE svg><svg><rect width='10' height='10'/></svg>",
            "<svg><image href='#x' width='10' height='10'/></svg>",
            "<svg><filter id='f'/></svg>",
            "<svg>" + String(repeating: "<use href='#a'/>", count: DiscDesignBounds.maxSVGUseElements + 1) + "</svg>",
            "<svg>" + String(repeating: " ", count: DiscDesignBounds.maxSVGBytes) + "</svg>",
        ]
        for payload in unsafePayloads {
            #expect(throws: DiscAgentSVG.Rejection.self) {
                _ = try DiscAgentSVG.sanitized(payload)
            }
        }
    }

    @Test func engineRasterizesBlackAndWhiteInlineSVGsToReliefMeshes() throws {
        let blackBadgeSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">
          <circle cx="128" cy="128" r="96" fill="none" stroke="#000000" stroke-width="18"/>
          <polygon points="128,44 152,106 218,106 164,146 184,210 128,170 72,210 92,146 38,106 104,106" fill="#000000"/>
        </svg>
        """
        let whiteRingSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">
          <circle cx="128" cy="128" r="84" fill="#FFFFFF"/>
        </svg>
        """
        let emptySVG = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"></svg>"#

        var project = DiscProject(layers: [])
        let plan = DiscDesignPlan(summary: "Custom SVG emblems", operations: [
            .addCustomSVG(.init(name: "Star Emblem", svgMarkup: blackBadgeSVG, reliefHeight: 0.3, resolution: 64,
                                placement: .init(radiusMm: 41, angleDeg: 270, scale: 12))),
            .addCustomSVG(.init(name: "White Disc", svgMarkup: whiteRingSVG, resolution: 64,
                                placement: .init(radiusMm: 41, angleDeg: 90, scale: 8))),
            .addCustomSVG(.init(name: "Invisible", svgMarkup: emptySVG)),
        ])
        let report = DiscDesignEngine.apply(plan, to: &project)
        #expect(report.didChange)
        #expect(project.layers.count == 2)
        #expect(report.badges.contains("+2 SVG"))

        // Black emblem embosses without invert.
        guard case .design2D(let bm1, let s1) = project.layers[0].content else {
            Issue.record("Expected design2D layer for black SVG"); return
        }
        #expect(!s1.invert)
        #expect(bm1.width > 0 && bm1.height > 0)
        let mesh1 = try DesignReliefImporter.reliefMesh(bm1, settings: s1)
        #expect(mesh1.triangleCount > 20)
        #expect(mesh1.isWatertight)

        // White-on-transparent automatically inverted and produced geometry.
        guard case .design2D(let bm2, let s2) = project.layers[1].content else {
            Issue.record("Expected design2D layer for white SVG"); return
        }
        #expect(s2.invert)
        let mesh2 = try DesignReliefImporter.reliefMesh(bm2, settings: s2)
        #expect(mesh2.triangleCount > 20)

        // Empty SVG skipped with warning.
        #expect(report.warnings.contains { $0.contains("Invisible") && $0.contains("nothing visible") })
    }

    // MARK: - Updates, removals, caps & atomic undoable batch edits

    @Test func engineMultiStepBatchEditIsSingleUndoStepAndTargetsLayersAccurately() throws {
        var history = StudioHistory<DiscProject>()
        var project = DiscProject.starter()
        let original = project
        let starID = project.layers[0].id
        let prefixID = String(starID.uuidString.prefix(8))

        // Turn 1: update existing by UUID prefix + add curved bottom text + add shape + set project settings.
        let batchPlan = DiscDesignPlan(summary: "Upgraded disc to animated edition", operations: [
            .setProject(.init(title: "AURORA_26", renderStyle: "deepParallax", lightElevationDeg: 40,
                              animationPreset: "wave", animationFrames: 6)),
            .updateLayer(.init(layerId: prefixID, name: "Center Star",
                               placement: .init(radiusMm: 36, symmetryMode: "radial", repeatCount: 6))),
            .addCurvedText(.init(text: "LIMITED EDITION", arc: "bottom", fontSizeMm: 4.5)),
            .addShape(.init(name: "Outer Gem", shape: "crystal", placement: .init(radiusMm: 52, angleDeg: 0, scale: 5))),
        ])

        history.record(project)
        let report = DiscDesignEngine.apply(batchPlan, to: &project)
        #expect(report.didChange)
        #expect(project.title == "AURORA_26")
        #expect(project.renderStyle == .deepParallax)
        #expect(project.animation.mode == .tiltFlipbook) // auto-switched from static3D because wave preset was requested
        #expect(project.animation.preset == .wave)
        #expect(project.animation.frameCount == 6)
        #expect(project.layers.count == 4)
        #expect(project.layers[0].name == "Center Star")
        #expect(project.layers[0].symmetryMode == .radial && project.layers[0].repeatCount == 6)
        #expect(report.updatedLayerIDs == [starID])
        #expect(report.addedLayerIDs.count == 2)

        let afterBatch = project

        // Single undo reverts ALL mutations of the batch turn at once.
        let undone = history.undo(current: project)
        project = try #require(undone)
        #expect(project == original)

        // Single redo restores ALL mutations of the batch turn at once.
        let redone = history.redo(current: project)
        project = try #require(redone)
        #expect(project == afterBatch)

        // Remove by case-insensitive name & verify no-op reports didChange == false.
        let removeReport = DiscDesignEngine.apply(
            DiscDesignPlan(operations: [.removeLayer(.init(layerName: "outer gem"))]), to: &project)
        #expect(removeReport.didChange && removeReport.removedCount == 1 && project.layers.count == 3)

        let noopReport = DiscDesignEngine.apply(DiscDesignPlan(summary: "Looks great"), to: &project)
        #expect(!noopReport.didChange)
        #expect(noopReport.badges.isEmpty)
    }

    @Test func engineDeferredAssetsAndSafetyCaps() {
        var project = DiscProject(layers: [])
        let ops: [DiscDesignOperation] = [
            .generateDepth3D(.init(name: "Koi Relief", prompt: "sculpted koi fish", reliefDepth: 0.6, backgroundCutoff: 0.2)),
            .generateMeshy3D(.init(name: "Dragon", prompt: "coiled chrome dragon")),
            .generateDepth3D(.init(name: "Mask", prompt: "noh mask")),
            .generateMeshy3D(.init(name: "Skull", prompt: "crystal skull")),
            // 5th deferred asset must be skipped by maxDeferredAssets (4).
            .generateMeshy3D(.init(name: "Extra", prompt: "extra sculpture")),
        ]
        let report = DiscDesignEngine.apply(DiscDesignPlan(operations: ops), to: &project)
        #expect(report.deferredAssets.count == DiscDesignBounds.maxDeferredAssets)
        #expect(project.layers.count == DiscDesignBounds.maxDeferredAssets) // placeholders inserted
        #expect(report.badges.contains("+2 Meshy 3D"))
        #expect(report.badges.contains("+2 depth 3D"))
        #expect(report.warnings.contains { $0.contains("Extra") })
        for request in report.deferredAssets {
            let pid = request.placeholderLayerID
            #expect(pid != nil)
            #expect(project.layers.contains { $0.id == pid })
        }

        // Without placeholders, deferred assets are still returned without adding stand-in layers.
        var noStandInProject = DiscProject(layers: [])
        let noStandIn = DiscDesignEngine.apply(
            DiscDesignPlan(operations: [.generateDepth3D(.init(name: "Relic", prompt: "ancient compass"))]),
            to: &noStandInProject,
            options: .init(insertPlaceholders: false)
        )
        #expect(noStandIn.deferredAssets.count == 1)
        #expect(noStandIn.deferredAssets[0].placeholderLayerID == nil)
        #expect(noStandInProject.layers.isEmpty)
    }

    // MARK: - Credentials & backend routing

    @Test func geminiCredentialResolutionAndBackendSelection() async throws {
        let primary = GeminiCredentialStore(
            environment: ["GEMINI_API_KEY": "  gem-primary  ", "GOOGLE_API_KEY": "gem-fallback"],
            useLocalStore: false)
        let resolved = try primary.resolve()
        #expect(resolved.key == "gem-primary" && resolved.source == .environment)
        #expect(primary.cachedSource == .environment)

        let fallback = GeminiCredentialStore(
            environment: ["GOOGLE_API_KEY": "gem-google"], useLocalStore: false)
        #expect(try fallback.key() == "gem-google")

        let emptyStore = GeminiCredentialStore(environment: [:], useLocalStore: false)
        #expect(throws: DiscDesignAgentError.geminiKeyMissing) { _ = try emptyStore.resolve() }

        // Both Gemini credential stores share the same storage key and accept GOOGLE_API_KEY.
        #expect(ImageGenCredentialStore.storageKey == GeminiCredentialStore.storageKey)
        let imageGenGoogle = ImageGenCredentialStore(
            environment: ["GOOGLE_API_KEY": "gem-shared"], useLocalStore: false)
        #expect(try imageGenGoogle.resolve().key == "gem-shared")

        // Unified renderStyle resolution supports True 3D Sculpted, 3D Parallax, 2D Crisp, and legacy deepParallax.
        #expect(DiscDesignEngine.renderStyle(named: "sculpted3D") == .sculpted3D)
        #expect(DiscDesignEngine.renderStyle(named: "stereoParallax3D") == .stereoParallax3D)
        #expect(DiscDesignEngine.renderStyle(named: "crispHologram") == .crispHologram)
        #expect(DiscDesignEngine.renderStyle(named: "deepParallax") == .sculpted3D)
        #expect(DiscDesignEngine.renderStyle(named: "parallax") == .stereoParallax3D)
        #expect(DiscDesignEngine.renderStyle(named: "3D Sculpted") == .sculpted3D)
        #expect(DiscDesignEngine.renderStyle(named: "3D Parallax") == .stereoParallax3D)

        let (session, _) = MockURLProtocol.session { _ in (500, Data(), [:]) }
        let chatClient = ChatGPTPlanClient(connection: StubChatGPTAuth(), session: session)

        // Auto prefers ChatGPT when connected.
        let both = DiscDesignAgentClient(
            chatGPT: chatClient, isChatGPTConnected: { true }, geminiAPIKey: { "g-key" }, session: session)
        #expect(try await both.resolveBackend(preferred: .auto) == .chatGPT)
        #expect(try await both.resolveBackend(preferred: .gemini) == .gemini)

        // Auto falls back to Gemini when ChatGPT is disconnected.
        let geminiOnly = DiscDesignAgentClient(
            chatGPT: chatClient, isChatGPTConnected: { false }, geminiAPIKey: { "g-key" }, session: session)
        #expect(try await geminiOnly.resolveBackend(preferred: .auto) == .gemini)
        await #expect(throws: DiscDesignAgentError.chatGPTNotConnected) {
            _ = try await geminiOnly.resolveBackend(preferred: .chatGPT)
        }

        // Neither configured throws .notConfigured.
        let none = DiscDesignAgentClient(
            chatGPT: nil, isChatGPTConnected: { false },
            geminiAPIKey: { throw DiscDesignAgentError.geminiKeyMissing }, session: session)
        await #expect(throws: DiscDesignAgentError.notConfigured) {
            _ = try await none.resolveBackend(preferred: .auto)
        }
        await #expect(throws: DiscDesignAgentError.geminiKeyMissing) {
            _ = try await none.resolveBackend(preferred: .gemini)
        }
    }

    // MARK: - Mocked ChatGPT Plan backend

    @Test func clientPlansViaMockedChatGPTStreaming() async throws {
        let planPayload = #"{"summary":"Added star halo","operations":[{"op":"addShape","shape":"star","radiusMm":44,"symmetryMode":"radial","repeatCount":8}]}"#
        let escaped = planPayload.replacingOccurrences(of: "\"", with: "\\\"")
        let sse = [
            "event: response.output_text.delta",
            ##"data: {"type":"response.output_text.delta","delta":"\##(escaped)"}"##,
            "",
            #"data: {"type":"response.completed"}"#,
            "",
        ].joined(separator: "\n")

        let (session, mockID) = MockURLProtocol.session { request in
            switch request.url?.path ?? "" {
            case "/v1/models":
                return (200, Data(#"{"models":[{"slug":"gpt-5-design","visibility":"list"}]}"#.utf8), [:])
            case "/v1/responses":
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer stub-access-token")
                return (200, Data(sse.utf8), ["Content-Type": "text/event-stream"])
            default:
                return (404, Data(), [:])
            }
        }

        let chatClient = ChatGPTPlanClient(connection: StubChatGPTAuth(), session: session)
        let client = DiscDesignAgentClient(chatGPT: chatClient, isChatGPTConnected: { true }, session: session)
        let deltas = TextAccumulator()
        let turn = try await client.plan(
            prompt: "Add an 8-star halo",
            snapshot: DiscProjectSnapshot(DiscProject.starter()),
            history: [DiscDesignMessage(role: .user, content: "Earlier turn")],
            backend: .chatGPT,
            onDelta: { deltas.append($0) }
        )

        #expect(turn.backend == .chatGPT)
        #expect(turn.model == "gpt-5-design")
        #expect(turn.plan.summary == "Added star halo")
        #expect(turn.plan.operations.count == 1)
        #expect(deltas.joined.contains("Added star halo"))

        let requests = MockURLProtocol.requests(mockID)
        let responseReq = try #require(requests.first { $0.url?.path == "/v1/responses" })
        let body = try JSONSerialization.jsonObject(with: try #require(responseReq.httpBody)) as? [String: Any]
        let input = body?["input"] as? [[String: Any]]
        #expect(input?.count == 2) // 1 history message + 1 current user turn
        #expect(input?.first?["content"] as? String == "Earlier turn")
    }

    // MARK: - Mocked Gemini text planning & error handling

    @Test func clientPlansViaMockedGeminiAndHandlesErrors() async throws {
        let planText = #"{"summary":"Framed title","operations":[{"op":"addCurvedText","text":"SOLARIS","arc":"top"}]}"#
        let geminiEnvelope = try JSONSerialization.data(withJSONObject: [
            "candidates": [[
                "content": ["parts": [["text": planText]]],
                "finishReason": "STOP",
            ]],
        ])

        let (session, mockID) = MockURLProtocol.session { request in
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "test-gemini-key")
            #expect(request.url?.query == nil) // API key never leaks into URL query
            return (200, geminiEnvelope, ["Content-Type": "application/json"])
        }

        let client = DiscDesignAgentClient(
            geminiAPIKey: { "test-gemini-key" }, session: session)
        let turn = try await client.plan(
            prompt: "Add SOLARIS title",
            snapshot: DiscProjectSnapshot(DiscProject()),
            history: [
                DiscDesignMessage(role: .user, content: "Start"),
                DiscDesignMessage(role: .assistant, content: #"{"summary":"Started","operations":[]}"#),
            ],
            backend: .gemini
        )

        #expect(turn.backend == .gemini)
        #expect(turn.model == DiscDesignAgentClient.defaultGeminiModel)
        #expect(turn.model == "gemini-3.5-flash-lite")
        #expect(turn.plan.summary == "Framed title")
        #expect(turn.plan.operations.count == 1)

        let sent = try #require(MockURLProtocol.requests(mockID).first)
        let body = try JSONSerialization.jsonObject(with: try #require(sent.httpBody)) as? [String: Any]
        let contents = try #require(body?["contents"] as? [[String: Any]])
        #expect(contents.count == 3)
        #expect(contents[0]["role"] as? String == "user")
        #expect(contents[1]["role"] as? String == "model")
        #expect(contents[2]["role"] as? String == "user")
        let genConfig = body?["generationConfig"] as? [String: Any]
        #expect(genConfig?["responseMimeType"] as? String == "application/json")

        // Gemini HTTP error surfaces status + message.
        let (errSession, _) = MockURLProtocol.session { _ in
            (429, Data(#"{"error":{"message":"Quota exceeded"}}"#.utf8), [:])
        }
        let errClient = DiscDesignAgentClient(geminiAPIKey: { "k" }, session: errSession)
        await #expect(throws: DiscDesignAgentError.geminiHTTP(429, "Quota exceeded")) {
            _ = try await errClient.plan(prompt: "hi", snapshot: DiscProjectSnapshot(DiscProject()), backend: .gemini)
        }

        // Blocked / empty response decoders.
        #expect(throws: DiscDesignAgentError.geminiBlocked("SAFETY")) {
            _ = try DiscDesignAgentClient.decodeGeminiText(from: Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8))
        }
        #expect(throws: DiscDesignAgentError.geminiBlocked("SAFETY")) {
            _ = try DiscDesignAgentClient.decodeGeminiText(from: Data(#"{"candidates":[{"finishReason":"SAFETY"}]}"#.utf8))
        }
        #expect(throws: DiscDesignAgentError.emptyReply) {
            _ = try DiscDesignAgentClient.decodeGeminiText(from: Data(#"{"candidates":[]}"#.utf8))
        }
    }

    // MARK: - Mocked Depth3D & Meshy 3D deferred asset generation

    @Test func clientGeneratesDepth3DReliefFromMockedGeminiImage() async throws {
        let darkBGImage = try Self.syntheticCirclePNG(brightSubjectOnBlack: true)
        let lightBGImage = try Self.syntheticCirclePNG(brightSubjectOnBlack: false)

        let depthReq = DeferredAssetRequest.Depth3D(
            id: UUID(), name: "Solar Medallion", prompt: "carved sun medallion",
            studioHologramFraming: true, reliefDepth: 0.5, backgroundCutoff: 0.2,
            placement: .init(radiusMm: 41, angleDeg: 270, scale: 13), placeholderLayerID: nil
        )
        #expect(DiscDesignDepthRelief.framedPrompt(for: depthReq).contains("pitch-black"))

        let geminiImagePayload = try JSONSerialization.data(withJSONObject: [
            "candidates": [[
                "content": ["parts": [[
                    "inlineData": [
                        "mimeType": "image/png",
                        "data": darkBGImage.base64EncodedString(),
                    ],
                ]]],
            ]],
        ])
        let (session, _) = MockURLProtocol.session { request in
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "img-key")
            return (200, geminiImagePayload, ["Content-Type": "application/json"])
        }

        let client = DiscDesignAgentClient(geminiAPIKey: { "img-key" }, session: session)
        let content = try await client.generateDepth3D(depthReq, resolution: 48)
        guard case .design2D(let bitmap, let settings) = content else {
            Issue.record("Expected design2D depth relief"); return
        }
        #expect(settings.invert) // bright subject on black background
        let mesh = try DesignReliefImporter.reliefMesh(bitmap, settings: settings)
        #expect(mesh.triangleCount > 40)
        #expect(mesh.isWatertight)

        // Light background auto-flips invert to false so dark subject is embossed.
        let (lightBitmap, lightSettings) = try DiscDesignDepthRelief.buildRelief(
            imageData: lightBGImage, request: depthReq, resolution: 48)
        #expect(!lightSettings.invert)
        let lightMesh = try DesignReliefImporter.reliefMesh(lightBitmap, settings: lightSettings)
        #expect(lightMesh.triangleCount > 40)

        // Missing image inlineData throws .noImage.
        #expect(throws: DiscDesignAgentError.noImage) {
            _ = try DiscDesignAgentClient.decodeGeminiImage(
                from: Data(#"{"candidates":[{"content":{"parts":[{"text":"no image"}]}}]}"#.utf8))
        }
    }

    @Test func clientGeneratesMeshy3DFromMockedAPI() async throws {
        let tetraOBJ = "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\nf 1 2 3\nf 1 2 4\nf 1 3 4\nf 2 3 4\n"
        let (session, _) = MockURLProtocol.session { request in
            switch (request.httpMethod ?? "GET", request.url?.host ?? "", request.url?.path ?? "") {
            case ("POST", "api.meshy.ai", "/openapi/v2/text-to-3d"):
                return (202, Data(#"{"result":"agent-meshy-1"}"#.utf8), [:])
            case ("GET", "api.meshy.ai", "/openapi/v2/text-to-3d/agent-meshy-1"):
                let done = #"{"id":"agent-meshy-1","status":"SUCCEEDED","progress":100,"model_urls":{"obj":"https://assets.meshy.ai/agent-meshy-1.obj"}}"#
                return (200, Data(done.utf8), [:])
            case ("GET", "assets.meshy.ai", "/agent-meshy-1.obj"):
                return (200, Data(tetraOBJ.utf8), [:])
            default:
                return (404, Data(), [:])
            }
        }

        let meshyClient = MeshyClient(session: session, pollInterval: .milliseconds(1)) { "meshy-test-key" }
        let client = DiscDesignAgentClient(meshy: meshyClient, session: session)
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "holodisc-agent-meshy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let request = DeferredAssetRequest.Meshy3D(
            id: UUID(), name: "Sculpture", prompt: "chrome pyramid",
            placement: .init(radiusMm: 41, angleDeg: 270, scale: 12), placeholderLayerID: nil
        )
        let progress = ProgressRecorder()
        let (content, fileURL) = try await client.generateMeshy3D(
            request, cacheDirectory: tempDir, onProgress: { progress.record($0) })

        #expect(fileURL.pathExtension == "obj")
        #expect(progress.all == [100])
        guard case .model3D(let mesh) = content else {
            Issue.record("Expected model3D content"); return
        }
        #expect(mesh.triangleCount == 4)
    }
}
