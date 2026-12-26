import CoreGraphics
import Foundation
import ImageIO
import JavaScriptCore
import Testing
import UniformTypeIdentifiers
@testable import HoloDiscCore

struct PrintCheckTests {
    private let pack = DiscProfile.library.first { $0.kind == "DVD-R" }!

    /// A lopsided design: thin spokes at uneven angles, cut by arcs. The one from `printCheck.test.ts`.
    private static func design(_ mm: Double, _ degrees: Double) -> Bool {
        let a = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return [10.0, 47, 71, 128, 190, 214, 301].enumerated().contains { abs(a - $1) * mm < 60 && mm > 26 + Double($0) * 2 }
            || (abs(mm - 40) < 1 && a > 100 && a < 230) || (abs(mm - 50) < 1 && a < 80)
    }

    private func field(_ from: Double = 24, _ to: Double = 58, rows: Int = 200, columns: Int = 720) -> HologramField {
        var field = HologramField(views: 1, radialBins: rows, angularBins: columns, binsPerView: columns,
                                  rMinMm: from, rMaxMm: to, brightness: [], layerIndex: [], mediaMask: [], cells: [],
                                  mediaDesignBand: nil, darkFieldRatio: 0, meanCoverage: 0, viewSlotDeg: 360)
        field.brightness = (0..<rows * columns).map { i in
            let mm = from + (Double(i / columns) + 0.5) / Double(rows) * (to - from)
            return Self.design(mm, (Double(i % columns) + 0.5) / Double(columns) * 360) ? 1 : 0
        }
        return field
    }

    private func saved(_ pack: DiscProfile? = nil, id: UUID = UUID(), clockwise: Bool? = true) throws -> BurnedPrint {
        let picture = BurnedPrint.picture(field(), on: 24...58, printed: 24...58)
        var json: [String: Any] = [
            "id": id.uuidString, "pack": try JSONSerialization.jsonObject(with: JSONEncoder().encode(pack ?? self.pack)),
            "picture": picture.base64EncodedString(),
        ]
        json["clockwise"] = clockwise
        return try JSONDecoder().decode(BurnedPrint.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func aDVDCopyFromBefore235IsTurnedAroundOnce() throws {
        let new = [UInt8](try saved().picture), old = try saved(clockwise: nil)
        let row = { (ring: Int) in Array(new[ring * 360..<(ring + 1) * 360]) }
        #expect([UInt8](old.picture) == (0..<100).flatMap { row($0).reversed() } && [UInt8](old.picture) != new)
        #expect(try JSONDecoder().decode(BurnedPrint.self, from: JSONEncoder().encode(old)) == old)
        let cd = DiscProfile.library.first { $0.kind == "CD-R" }!
        #expect([UInt8](try saved(cd, clockwise: nil).picture) == new)
    }

    // MARK: The kept copy

    @Test func theCopyIsTheSameAsOnTheDesktop() throws {
        let field = field(25, 57, rows: 173, columns: 641)
        let js = try #require(JSContext())
        js.evaluateScript(try String(contentsOf: Self.script, encoding: .utf8))
        let other = try #require(js.objectForKeyedSubscript("HoloDiscPrint").invokeMethod("reference", withArguments: [
            field.brightness.map(Double.init), field.radialBins, field.angularBins, field.rMinMm, field.rMaxMm,
        ])?.toArray() as? [NSNumber])
        let mine = BurnedPrint.picture(field, on: field.rMinMm...field.rMaxMm, printed: 24...58)
        #expect(mine.count == 36_000 && other.count == mine.count)
        #expect(zip(mine, other).allSatisfy { abs(Int($0) - $1.intValue) <= 1 })
        #expect(mine.contains { $0 > 200 })
    }

    @Test func aShortBurnKeepsThePictureWhereItWasPrinted() {
        let whole = BurnedPrint.picture(field(), on: 24...58, printed: 24...58)
        let short = BurnedPrint.picture(field(), on: 24...41, printed: 26...41)
        let ring = { (data: Data, mm: Double) in
            let row = Int((mm - 24) / 34 * 100)
            return data[row * 360..<(row + 1) * 360].map(Int.init)
        }
        #expect(ring(short, 25).allSatisfy { $0 == 0 } && ring(short, 45).allSatisfy { $0 == 0 })
        // Half as wide, so the spokes at 40 mm come from 56 mm of the design.
        let error = zip(ring(short, 40), ring(whole, 56)).map { abs($0 - $1) }.reduce(0, +)
        #expect(error < 360 * 12)
        #expect(ring(short, 40).contains { $0 > 100 })
    }

    @Test func damagedFieldsGiveNoCopy() {
        var broken = field()
        broken.brightness = [.nan, 1]
        #expect(BurnedPrint.picture(broken, on: 24...58, printed: 24...58).allSatisfy { $0 == 0 })
        broken.brightness = Array(repeating: .nan, count: broken.radialBins * broken.angularBins)
        #expect(BurnedPrint.picture(broken, on: 24...58, printed: 24...58).allSatisfy { $0 == 0 })
    }

    @Test func onlyABurnWithAPackKeepsItsPicture() throws {
        var project = DiscProject.starter()
        project.mediaPreset = .dvdR47
        let field = MultiviewProjector.project(project, options: .init(radialBins: 32, angularBins: 128, rasterSize: 128))
        #expect(BurnedPrint(id: UUID(), writer: try HybridISOWriter(project: project, field: field)) == nil)
        let id = UUID()
        let print = try #require(BurnedPrint(id: id, writer: try HybridISOWriter(project: project, field: field, discProfile: pack)))
        #expect(print.id == id && print.pack == pack && print.isValid)
    }

    @Test func tenCopiesStayAndLeaveWithTheHistory() throws {
        var kept = BurnedPrints()
        #expect(kept.data == nil)
        let ids = (0..<12).map { _ in UUID() }
        for id in ids { kept.keep(try saved(id: id)) }
        #expect(kept.prints.map(\.id) == ids.suffix(10).reversed())
        kept.keep(try saved(id: ids[5]))
        #expect(kept.prints.count == 10 && kept.prints.first?.id == ids[5])
        #expect(BurnedPrints(data: kept.data).prints == kept.prints)
        #expect(try #require(kept.data).count < 700_000)
        #expect(kept[ids[0]] == nil && kept[nil] == nil && kept[ids[11]] != nil)
        kept.forget(except: [ids[11]])
        #expect(kept.prints.map(\.id) == [ids[11]])
        kept.forget(except: [UUID]())
        #expect(kept.data == nil)
    }

    @Test func aDamagedCopyDoesNotHideTheOthers() throws {
        let good = try saved()
        var list = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode([good])) as? [Any])
        var short = try #require(list[0] as? [String: Any])
        short["picture"] = Data([1, 2, 3]).base64EncodedString()
        list = [["id": 4], short, "text"] + list
        #expect(BurnedPrints(data: try JSONSerialization.data(withJSONObject: list)).prints == [good])
        #expect(BurnedPrints(data: Data("{".utf8)).prints.isEmpty)
    }

    // MARK: The fix

    private func check(_ finding: [String: Any], _ profile: DiscProfile) throws -> PrintCheck {
        let picture = Data(count: 4 * PrintCheck.size * PrintCheck.size).base64EncodedString()
        return try PrintCheck(json: JSONSerialization.data(withJSONObject: [
            "cause": ["finding": finding, "profile": JSONSerialization.jsonObject(with: JSONEncoder().encode(profile))],
            "before": picture, "after": picture, "design": picture,
        ]))
    }

    @Test func aFixReplacesOnlyAnUnchangedPack() throws {
        let print = try saved(), late = try pack.withReadAhead(1)
        let check = try check(["kind": "delay", "readAhead": 1], late)
        let same = try #require(try check.fix(for: print, stored: pack))
        #expect(!same.isNew && same.pack.id == pack.id && same.pack.readAhead == 1 && same.pack.name == pack.name)

        var renamed = pack
        renamed.name = "My discs"
        let kept = try #require(try check.fix(for: print, stored: renamed))
        #expect(!kept.isNew && kept.pack.name == "My discs")

        var turned = renamed
        turned.twistDeg += 5
        for (stored, name) in [(turned, "My discs (fixed)"), (nil, "\(pack.name.prefix(72)) (fixed)")] as [(DiscProfile?, String)] {
            let new = try #require(try check.fix(for: print, stored: stored))
            #expect(new.isNew && new.pack.id != pack.id && new.pack.name == name && new.pack.hasSameTrack(as: late))
        }
        var long = turned
        long.name = String(repeating: "x", count: 80)
        #expect(try #require(try check.fix(for: print, stored: long)).pack.name.count <= 80)
    }

    @Test func aRightPackAndAnUnclearPhotoOfferNoFix() throws {
        let print = try saved()
        let straight = try check(["kind": "straight"], pack).fix(for: print, stored: pack)
        #expect(straight == nil)
        let unsure = try PrintCheck(json: Data(#"{"cause":null}"#.utf8))
        #expect(unsure.cause == nil)
        let none = try unsure.fix(for: print, stored: pack)
        #expect(none == nil)
        #expect(throws: PrintCheckError.stopped) { try PrintCheck(json: Data("[]".utf8)) }
        #expect(throws: PrintCheckError.stopped) { try check(["kind": "burn"], pack) }
        #expect(throws: PrintCheckError.stopped) { try check(["kind": "delay"], pack) }
    }

    // MARK: The agent

    @Test func onlyAPositionAndAKnownWordGetThrough() throws {
        let read = { try PrintCheckAgent.read($0, width: 800, height: 600) }
        #expect(try read("Sure:\n```json\n{\"seen\":\"picture\",\"x\":400,\"y\":300.5,\"radius\":280}\n```")
            == .init(outline: DiscOutline(x: 400, y: 300.5, radius: 280), advice: nil))
        for bad in [#""x":-1,"y":300,"radius":280"#, #""x":400,"y":601,"radius":280"#, #""x":400,"y":300,"radius":20"#,
                    #""x":400,"y":300,"radius":9000"#, #""x":"400","y":300,"radius":280"#, #""x":true,"y":300,"radius":280"#,
                    #""x":null,"y":300,"radius":280"#, #""y":300,"radius":280"#] {
            #expect(try read("{\"seen\":\"picture\",\(bad)}").outline == nil, "\(bad)")
        }
        for seen in ["rings", "blank", "unclear", "not-disc"] {
            #expect(try read("{\"seen\":\"\(seen)\",\"x\":0,\"y\":0,\"radius\":0}").advice != nil)
        }
        for bad in ["", "no", "}{", "[1]", #"{"seen":"burn it","x":400,"y":300,"radius":280}"#, #"{"x":400,"y":300,"radius":280}"#] {
            #expect(throws: PrintCheckError.badAnswer) { try read(bad) }
        }
    }

    // MARK: The photo

    /// A tilted, unevenly lit photo of the design on a disc whose track differs by `turn` degrees per ring.
    static func photo(turn: [Double], side: Int = 760) throws -> CGImage {
        let k = Double(side) / 760
        var gray = [UInt8](repeating: 0, count: side * side)
        for y in 0..<side { for x in 0..<side {
            var X = (Double(x) / k - 386) / 6, Y = (Double(y) / k - 372) / 6
            let d = 1 / (1 - 0.0005 * X)
            X *= d * 0.98
            Y *= d * 1.02
            let mm = (X * X + Y * Y).squareRoot(), a = atan2(Y, X), ring = Int(((mm - 24) / 34 * 100).rounded(.down))
            var v = 90 + 40 * cos(2 * a) + Double((x * 7919 + y * 104_729) % 17)
            if (0..<100).contains(ring), design(mm, -a * 180 / .pi + 33 + turn[ring]) { v += 50 * cos(a - 1) }
            gray[y * side + x] = UInt8(max(0, min(255, v)))
        } }
        let provider = try #require(CGDataProvider(data: Data(gray) as CFData))
        return try #require(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil,
                                    shouldInterpolate: true, intent: .defaultIntent))
    }

    private static func file(_ image: CGImage, _ properties: [CFString: Any] = [:], type: UTType = .png) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "print-check-\(UUID().uuidString)")
        let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(out))
        return url
    }

    private static var script: URL {
        URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/HoloDiscCore/Resources/PrintCheck.js").standardized
    }

    @Test func aPhonePhotoIsTurnedUprightAndSentWithoutItsPlace() throws {
        let context = try #require(CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 800)) // The left half. Upright it is the top half.
        let url = try Self.file(try #require(context.makeImage()), [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ], type: .jpeg)
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = try DiscPhoto(url)
        #expect(photo.width == 800 && photo.height == 1200)
        let pixels = try photo.pixels(), red = { (x: Int, y: Int) in pixels[4 * (y * 800 + x)] }
        #expect(pixels.count == 4 * 800 * 1200 && red(400, 100) > 200 && red(400, 1100) < 50)

        let small = try photo.smallPNG(), source = try #require(CGImageSourceCreateWithData(small.png as CFData, nil))
        #expect(small.width == 533 && small.height == 800)
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect(small.png.range(of: Data("GPS".utf8)) == nil)
    }

    @Test func aSmallOrBrokenPhotoSaysWhatToDo() throws {
        let small = try Self.file(Self.photo(turn: Array(repeating: 0, count: 100), side: 300))
        let text = FileManager.default.temporaryDirectory.appending(path: "print-check-\(UUID().uuidString)")
        try Data("no photo".utf8).write(to: text)
        defer { [small, text].forEach { try? FileManager.default.removeItem(at: $0) } }
        #expect(throws: PrintCheckError.tooSmall) { try DiscPhoto(small) }
        #expect(throws: PrintCheckError.unreadable) { try DiscPhoto(text) }
    }

    // MARK: The whole check, in WebKit

    /// How far each ring moves when the drive answers `blocks` late and the pack does not know.
    private func turn(_ blocks: Int) throws -> [Double] {
        let burned = try FittedSpiral.cached(pack.fit), real = try FittedSpiral.cached(pack.withReadAhead(blocks).fit)
        var turn = [Double]()
        for ring in 0..<100 {
            let mm = 24 + (Double(ring) + 0.5) * 0.34
            var low = 0.0, high = Double(pack.sectors)
            for _ in 0..<50 {
                let middle = (low + high) / 2
                if real.locate(sector: middle).radius < mm { low = middle } else { high = middle }
            }
            turn.append((burned.locate(sector: low).theta - real.locate(sector: low).theta) * 180 / .pi)
        }
        return turn
    }

    @Test(.timeLimit(.minutes(2))) func aLateDriveIsFoundInASimulatedPhoto() async throws {
        let url = try Self.file(Self.photo(turn: turn(1), side: 1400))
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = try DiscPhoto(url), print = try saved(), clock = ContinuousClock(), start = clock.now
        let check = try await PrintCheck.run(photo, outline: DiscOutline(x: 700, y: 700, radius: 674), print: print)
        Swift.print("Print check in WebKit: \(clock.now - start)")
        let cause = try #require(check.cause)
        #expect(cause.finding == .delay(1) && cause.after != nil)
        let fix = try #require(try check.fix(for: print, stored: pack))
        let late = try pack.withReadAhead(1)
        #expect(!fix.isNew && fix.pack.hasSameTrack(as: late))
    }

    @Test(.timeLimit(.minutes(1))) func stoppingEndsTheCheckAtOnce() async throws {
        let url = try Self.file(Self.photo(turn: Array(repeating: 0, count: 100), side: 1400))
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = try DiscPhoto(url), print = try saved()
        let job = Task { try await PrintCheck.run(photo, outline: photo.firstOutline, print: print) }
        try await Task.sleep(for: .milliseconds(1200))
        let clock = ContinuousClock(), start = clock.now
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(clock.now - start < .seconds(1))
    }
}
