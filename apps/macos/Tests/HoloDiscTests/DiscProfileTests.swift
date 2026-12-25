import CryptoKit
import Foundation
import Testing
@testable import HoloDiscCore

/// `apps/holodisc` here. In the public repository the shared files sit one folder higher.
private let shared: URL = {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<4 { root.deleteLastPathComponent() }
    if !FileManager.default.fileExists(atPath: root.appending(path: "core/schema").path) { root.deleteLastPathComponent() }
    return root
}()
private let goldenURL = shared.appending(path: "core/schema/fixtures/disc-profiles.json")
private let stocksURL: URL = {
    let here = shared.appending(path: "src/bd/stockMeasurements.json")
    return FileManager.default.fileExists(atPath: here.path) ? here
        : shared.appending(path: "core/optical/stockMeasurements.json")
}()

private func product(_ slug: String) throws -> DiscProfile {
    try #require(DiscProfile.library.first { $0.id == "library:\(slug)" })
}

/// Eight wide wedges between 30 and 53 mm, with solid rings outside them. `wedges()` in discProfiles.test.ts.
private func wedges(_ format: DiscProfile.Format) -> HologramField {
    var field = HologramField.blank(radialBins: 330, angularBins: 960)
    field.rMinMm = format == .cd ? 25 : 24
    field.rMaxMm = 58
    for i in 0..<330 {
        let r = field.rMinMm + (Double(i) + 0.5) / 330 * (field.rMaxMm - field.rMinMm)
        for j in 0..<960 where r < 30 || r > 53 || (j / 60) % 2 == 0 {
            field.brightness[i * 960 + j] = 1
            field.layerIndex[i * 960 + j] = 0
        }
    }
    return field
}

@Suite("Disc profiles")
struct DiscProfileTests {
    private struct Golden: Decodable {
        struct Position: Decodable { let sector, radiusMm, thetaRad: Double }
        let profile: DiscProfile
        let clusters: Int
        let positions: [Position]
        let hashes: [String: String]
    }

    /// The numbers come from `withReadAhead` in `discProfiles.ts`.
    @Test(arguments: [("tyg03", 1, 23.9336854567924, 57.98698857075638), ("tyg03", 3, 23.932875642789107, 57.98665346956314),
                      ("bd-r-ritek-10x", 1, 23.988068759949407, 58.02317173698307),
                      ("bd-r-ritek-10x", 3, 23.987764167516975, 58.02304574874769)])
    func aDriveDelayMovesBothEdges(_ slug: String, _ blocks: Int, _ inner: Double, _ outer: Double) throws {
        let pack = try product(slug), moved = try pack.withReadAhead(blocks)
        #expect(abs(moved.innerMm - inner) < 1e-9 && abs(moved.outerMm - outer) < 1e-9)
        #expect(moved.readAhead == blocks)
        #expect(try DiscProfile.importing(moved.exported()) == moved, "the exact edges survive a file")
        let back = try moved.withReadAhead(0)
        #expect(back.readAhead == nil && abs(back.innerMm - pack.innerMm) < 1e-6 && abs(back.outerMm - pack.outerMm) < 1e-6)
        #expect(try moved.withReadAhead(blocks) == moved)
    }

    @Test func dropsADriveDelayThatCannotBeRight() throws {
        func read(_ slug: String, _ value: Any) throws -> DiscProfile {
            var object = try #require(JSONSerialization.jsonObject(with: product(slug).exported()) as? [String: Any])
            #expect(object["readAhead"] == nil)
            object["readAhead"] = value
            return try DiscProfile.importing(JSONSerialization.data(withJSONObject: object))
        }
        #expect(try read("tyg03", 2).readAhead == 2)
        for value in [0, 4, -1, 1.5, "1"] as [Any] { #expect(try read("tyg03", value).readAhead == nil, "\(value)") }
        #expect(try read("maxell-cd-r-700", 1).readAhead == nil)
        #expect(try product("maxell-cd-r-700").withReadAhead(1) == product("maxell-cd-r-700"))
    }

    @Test func theProductListFiltersByDiscType() {
        let all = DiscProfile.library(kind: nil, type: nil)
        #expect(all.count == DiscProfile.library.count && Set(all.map(\.format)) == Set(DiscProfile.Format.allCases))
        let parts = DiscProfile.Format.allCases.map { DiscProfile.library(kind: nil, type: $0) }
        for (format, part) in zip(DiscProfile.Format.allCases, parts) { #expect(!part.isEmpty && part.allSatisfy { $0.format == format }) }
        #expect(parts.joined().count == all.count)
        let found = DiscProfile.library(kind: nil, type: .dvd, search: " verbatim ")
        #expect(!found.isEmpty && found.allSatisfy { $0.format == .dvd && $0.name.localizedCaseInsensitiveContains("verbatim") })
        // The disc in the drive decides. A type chosen before cannot empty the list.
        let known = DiscProfile.library(kind: "DVD-R", type: .bd)
        #expect(!known.isEmpty && known.allSatisfy { $0.kind == "DVD-R" })
    }

    @Test func matchesTheFileEveryPlatformIsTestedAgainst() throws {
        let cases = try JSONDecoder().decode([Golden].self, from: Data(contentsOf: goldenURL))
        #expect(cases.map(\.profile.format) == [.cd, .dvd, .bd])
        for golden in cases {
            let profile = try golden.profile.checked()
            let spiral = try FittedSpiral(profile.fit)
            for expected in golden.positions {
                let actual = spiral.locate(sector: expected.sector)
                #expect(abs(actual.radius - expected.radiusMm) < 1e-9, "\(profile.name) radius at \(expected.sector)")
                #expect(abs(actual.theta - expected.thetaRad) < 1e-7, "\(profile.name) angle at \(expected.sector)")
            }

            // A Blu-ray burn has no shared encoder yet, so its case holds the track alone.
            guard profile.format != .bd else {
                #expect(golden.hashes.isEmpty)
                continue
            }
            let field = wedges(profile.format)
            let rows = field.rMinMm...field.rMaxMm
            let cd = CDEtchingPlan(field: field, calibration: profile.format == .cd
                                   ? CD.Calibration(spiral: spiral, plainRing: profile.plainRing) : CD.nominalCalibration,
                                   covered: rows, directPhysical: true, artwork: 0..<golden.clusters)
            let dvd = DVDProfilePlan(field: field, spiral: spiral, rows: rows, artwork: 0..<golden.clusters)
            #expect(golden.hashes.count == 4)
            for (key, expected) in golden.hashes {
                let cluster = try #require(Int(key))
                var bytes = [UInt8](repeating: 0, count: BD.payloadBytesPerCluster)
                bytes.withUnsafeMutableBufferPointer { output in
                    if profile.format == .cd { cd.render(cluster: cluster, mask: .max, into: output.baseAddress!) }
                    else { dvd.render(cluster: cluster, mask: .max, into: output.baseAddress!) }
                }
                let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                #expect(hash == expected, "\(profile.name) cluster \(cluster)")
            }
        }
    }

    @Test(arguments: DiscProfile.Format.allCases)
    func streamAndReferenceEncodeTheSameProfileDisc(_ format: DiscProfile.Format) throws {
        var profile = try product(["cdr700": "maxell-cd-r-700", "dvdr": "tyg03", "bdr": "mkm-bd-r-verbatim-ime"][format.rawValue]!)
        profile.twistDeg = 3
        var project = DiscProject.starter()
        project.mediaPreset = format.blankPreset
        project.discSpan = .lab
        // The profile replaces the project's own trim.
        project.spiralShearTrimDeg = 20
        let writer = try HybridISOWriter(project: project, field: wedges(format),
                                         createdAt: Date(timeIntervalSince1970: 1_796_000_000), discProfile: profile)
        #expect(writer.project.spiralShearTrimDeg == 0)
        let stream = writer.makeClusterStream()
        var index = 0
        while let cluster = try stream.next(), index < 24 {
            let expected = try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: index)
            #expect(Array(cluster.bytes) == expected, "cluster \(index)")
            index += 1
        }
        #expect(index > 2)

        project.mediaPreset = format == .cd ? .dvdR47 : .cdR700
        #expect(throws: HybridISOError.self) {
            _ = try HybridISOWriter(project: project, field: wedges(format), discProfile: profile)
        }
    }

    /// A pack with the numbers of a preset describes the same track, so it must draw the same disc.
    @Test func aBluRayPackLikeThePresetBurnsTheSameDisc() throws {
        let preset = BluRayMediaPreset.cmcmagBA5
        let pack = DiscProfile(id: "same", name: "Same", format: .bd, kind: "BD-R", mediaId: "", source: .measured,
                               sectors: BD.sectorsPerLayer, innerMm: preset.innerRadiusMm, outerMm: preset.outerRadiusMm, pitch: [0, 0, 0])
        var project = DiscProject.starter()
        project.mediaPreset = preset
        project.discSpan = .halfDisc
        let created = Date(timeIntervalSince1970: 1_796_000_000)
        let plain = try HybridISOWriter(project: project, field: wedges(.bd), createdAt: created)
        let measured = try HybridISOWriter(project: project, field: wedges(.bd), createdAt: created, discProfile: pack)
        #expect(plain.plan.totalClusters == measured.plan.totalClusters)
        var same = 0, all = 0, turned = 0
        let last = plain.plan.totalClusters - 1
        for cluster in [last / 5, last / 3, last / 2, last * 4 / 5, last] {
            let a = try ClusterStream.scalarReferenceCluster(writer: plain, clusterIndex: cluster)
            let b = try ClusterStream.scalarReferenceCluster(writer: measured, clusterIndex: cluster)
            all += a.count
            same += zip(a, b).reduce(0) { $0 + ($1.0 == $1.1 ? 1 : 0) }
            // The test only means something where the picture changes within the cluster.
            if Set(a).count > 1 { turned += 1 }
        }
        #expect(turned == 5 && Double(same) / Double(all) > 0.995, "\(same) of \(all) bytes")
    }

    @Test func libraryNamesEveryProductAndKeepsAnAmbiguousCodeAmbiguous() throws {
        #expect(DiscProfile.library.count == 35)
        for profile in DiscProfile.library { #expect(try profile.checked() == profile) }
        #expect(try product("verbatim-dvd-plus-r-azo-43498").name == "Verbatim DVD+R AZO 43498")
        #expect(try product("ritek-cd-rw-excellent-x").name == "Ritek CD-RW Excellent X")
        #expect(try product("ritek-medical-aqua").hubCode == "RSD80M-00009 80")
        #expect(DiscProfile.library(kind: "CD-R", mediaId: "97:26.66").count == 3)
        #expect(DiscProfile.library(kind: "CD-R", mediaId: "97:99.99").isEmpty)
        #expect(DiscProfile.library(kind: "DVD-R", mediaId: "").isEmpty)
    }

    @Test func libraryHoldsTheSharedMeasurements() throws {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: stocksURL))
        let json = try #require(object as? [[Any]])
        let rows = json.filter { $0[1] as? String != "BD-RE" }
        #expect(rows.count == discLibraryRows.count)
        for (row, own) in zip(rows, discLibraryRows) {
            #expect(row[0] as? String == own.slug)
            #expect(row[1] as? String == own.kind && row[2] as? String == own.mediaId && row[3] as? String == own.hub)
            let numbers = try row[4...].map { try #require($0 as? NSNumber).doubleValue }
            for (a, b) in zip(numbers, [Double(own.sectors), own.inner, own.outer] + own.pitch) {
                #expect(abs(a - b) < 1e-12, "\(own.slug)")
            }
        }
    }

    @Test func offersOnlyProfilesThatCanFitTheInsertedDisc() throws {
        var a = try product("maxell-cd-r-700"), other = try product("verbatim-azo-43438"), dvd = try product("tyg03")
        a.id = "a"; a.measuredAt = "2026-12-01"
        other.id = "c"; dvd.id = "d"
        var b = a
        b.id = "b"; b.measuredAt = "2026-12-20"
        let all = [a, other, b, dvd]
        #expect(DiscProfile.matching(all, format: .cd, kind: "CD-R", mediaId: "97:26:66").map(\.id) == ["b", "a"])
        #expect(DiscProfile.matching(all, format: .cd).count == 3)
        #expect(DiscProfile.matching([a, b], format: .dvd, kind: "DVD-R", mediaId: "TYG03").isEmpty)
    }

    @Test func refusesValuesThatNoDiscCouldHave() throws {
        let good = try product("tyg03")
        let changes: [(inout DiscProfile) -> Void] = [
            { $0.name = " " }, { $0.name = String(repeating: "a", count: 81) }, { $0.id = "" }, { $0.innerMm = 30 },
            { $0.outerMm = .nan }, { $0.twistDeg = 46 }, { $0.sectors = 1000 }, { $0.pitch = [0, 0] },
            { $0.pitch = [0.06, 0, 0] }, { $0.kind = "CD-R" }, { $0.format = .cd },
        ]
        for (index, change) in changes.enumerated() {
            var bad = good
            change(&bad)
            #expect(throws: DiscProfile.Invalid.self, "change \(index)") { _ = try bad.checked() }
        }
        for text in ["", "{}", "null", "[1]", #"{"version":2}"#] {
            #expect(throws: DiscProfile.Invalid.self) { _ = try DiscProfile.importing(Data(text.utf8)) }
        }
        #expect(throws: DiscProfile.Invalid(reason: "This pack is for an unsupported disc type.")) {
            _ = try DiscProfile.importing(Data(#"{"version":1,"format":"hddvd"}"#.utf8))
        }
    }

    @Test func exportsTheKeysOtherPlatformsReadAndImportsThemAgain() throws {
        var profile = try product("maxell-cd-r-700")
        profile.measuredAt = "2026-12-22T10:00:00Z"
        profile.drive = "HL-DT-ST BD-RE BP71N"
        profile.rmsDeg = 0.3
        let data = try profile.exported()
        let object = try JSONSerialization.jsonObject(with: data)
        let keys = try #require(object as? [String: Any]).keys
        #expect(Set(keys) == ["version", "id", "name", "format", "kind", "mediaId", "source", "sectors", "innerMm",
                              "outerMm", "pitch", "twistDeg", "plainRing", "ringsSeen", "drive", "measuredAt", "rmsDeg"])
        #expect(try DiscProfile.importing(data) == profile)
    }

    @Test func aMeasurementStaysUnconfirmedAndGetsThePlainRingOnTheBP71N() throws {
        let maxell = try product("maxell-cd-r-700")
        let result = DiscTimingResult(
            fit: .init(sectors: maxell.sectors, sectorLengthMm: 16, inner: maxell.innerMm, outer: maxell.outerMm,
                       pitch: maxell.pitch), rmsDeg: 0.3, positions: 30, kBps: 2822)
        func measured(_ drive: String) throws -> DiscProfile {
            try .measured(name: " Shelf pack ", format: .cd, kind: "CD-R", mediaId: "97:26.66", drive: drive, result: result)
        }
        let saved = try measured("HL-DT-ST BD-RE BP71N")
        #expect(saved.name == "Shelf pack" && saved.source == .measured && saved.plainRing)
        #expect(!saved.ringsSeen && saved.twistDeg == 0)
        #expect(try !measured("Other drive").plainRing)
        #expect(!DiscProfile.needsPlainRing(.dvd, drive: "BP71N"))
    }

    /// The numbers of the first real test DVD. It said TYG03 after the burn and CMC MAG. AM3 after a reload.
    private func realDVD(kind: String = "DVD-R", says code: String?, outer: Double = 57.98717025929404)
        -> OpticalBurner.DiscMeasurement {
        .init(disc: FinishedDisc(format: .dvd, kind: kind, mediaId: code, drive: "HL-DT-ST BD-RE BP71N",
                                 readable: 2_064_384, capacity: 2_297_888),
              result: .init(fit: .init(sectors: 2_297_888, sectorLengthMm: 5.1571104, inner: 23.93409048899608, outer: outer,
                                       pitch: [2.2699828717757318e-05, -7.35921208263786e-05, 6.263468392509005e-05]),
                            rmsDeg: 0.27, positions: 33, kBps: 5540))
    }

    @Test func aFinishedDVDGivesItsPackNoCodeAndItsTrackGivesTheName() throws {
        for kind in ["DVD-R", "DVD-RW"] {
            for code in ["TYG03", "CMC MAG. AM3", nil] {
                let pack = try DiscProfile.pack(for: realDVD(kind: kind, says: code), blankCode: nil, again: nil)
                #expect(pack.mediaId == "" && pack.kind == kind)
                #expect(pack.name == (kind == "DVD-R" ? "Maxell DVD-R 16× (TYG03)" : "DVD-RW pack"))
                // It fits every blank of its type, and no other type.
                for blank in ["TYG03", "CMC MAG. AM3", nil] {
                    #expect(pack.fits(format: .dvd, kind: kind, mediaId: blank))
                }
                #expect(!pack.fits(format: .dvd, kind: "DVD+R", mediaId: nil))
            }
        }
        // An unknown track gets the plain name, whatever the code says.
        #expect(try DiscProfile.pack(for: realDVD(says: "TYG03", outer: 57.9), blankCode: nil, again: nil).name == "DVD-R pack")
    }

    /// hp DVDRAM GT50N, Verbatim DVD-R (MCC 03RG20), 2026-12-24. The same numbers as in `discTiming.test.ts`.
    @Test func correctsThePackARealLateDriveMeasured() throws {
        let result = DiscTimingResult(
            fit: .init(sectors: 2_297_888, sectorLengthMm: 5.1571104, inner: 23.99176231991555, outer: 57.9649516567917,
                       pitch: [-0.0003491557901822655, 0.0007856357416431459, -0.0005362009222763715]),
            rmsDeg: 1.41, positions: 28, kBps: 5540)
        let pack = try DiscProfile.measured(name: "a", format: .dvd, kind: "DVD-R", mediaId: nil,
                                            drive: "hp DVDRAM GT50N", result: result)
        #expect(pack.readAhead == 1)
        #expect(try pack.productWithSameTrack(within: 5)?.mediaId == "MCC 03RG20")
        #expect(try pack.withReadAhead(0).productWithSameTrack() == nil)
        // A drive that answers in time keeps its edges.
        #expect(try DiscProfile.pack(for: realDVD(says: nil), blankCode: nil, again: nil).readAhead == nil)
    }

    @Test func aPickedPackRemembersItsProduct() throws {
        for stock in DiscProfile.library {
            var pack = try stock.withReadAhead(1)
            pack.id = "mine"
            pack.name = "Shelf"
            pack.twistDeg = 3
            #expect(pack.pickedProduct?.name == stock.name)
            pack.source = .measured
            #expect(pack.pickedProduct == nil)
        }
    }

    @Test func aDVDPackKeepsTheCodeOfItsBlank() throws {
        let finished = realDVD(says: "CMC MAG. AM3")
        #expect(try DiscProfile.pack(for: finished, blankCode: "TYG03", again: nil).mediaId == "TYG03")
        var old = try product("tyg03")
        old.mediaId = "OLD"
        #expect(try DiscProfile.pack(for: finished, blankCode: "TYG03", again: old).mediaId == "OLD")
        old.mediaId = ""
        #expect(try DiscProfile.pack(for: finished, blankCode: "TYG03", again: old).mediaId == "")
        old.kind = "DVD+R"
        #expect(try DiscProfile.pack(for: finished, blankCode: "TYG03", again: old).mediaId == "TYG03")
    }

    /// The first real Blu-ray setup disc. Only `bd-r-verbatim-64099` has its code, and that track is 47° away.
    @Test func aBluRayIsNamedAfterItsTrackAndKeepsItsCode() throws {
        let pack = try DiscProfile.pack(for: .init(
            disc: FinishedDisc(format: .bd, kind: "BD-R", mediaId: "CMCMAG BA5", drive: "HL-DT-ST BD-RE BP71N",
                               readable: 11_840_000, capacity: 12_219_392),
            result: .init(fit: .init(sectors: 12_219_392, sectorLengthMm: 2.239972875, inner: 23.986974835592743,
                                     outer: 57.98794213110373,
                                     pitch: [2.3121119480785933e-05, -7.218475050315593e-05, 5.886821325993993e-05]),
                          rmsDeg: 0.361, positions: 37, kBps: 17_984)), blankCode: nil, again: nil)
        #expect(DiscProfile.library(kind: "BD-R", mediaId: "CMCMAG BA5").map(\.id) == ["library:bd-r-verbatim-64099"])
        #expect(pack.name == "BD-R pack" && pack.mediaId == "CMCMAG BA5")
    }

    /// The track gives the name for every disc type, also when the code belongs to no or several products.
    @Test func otherDiscsKeepTheirCodeAndTakeTheNameOfTheirTrack() throws {
        for slug in ["maxell-cd-r-700", "arita-dvd-plus-r-f16", "bd-r-verbatim-64099"] {
            let stock = try product(slug)
            for code in [stock.mediaId, "UNKNOWN"] {
                let pack = try DiscProfile.pack(for: .init(
                    disc: FinishedDisc(format: stock.format, kind: stock.kind, mediaId: code, drive: "Drive",
                                       readable: 300_000, capacity: stock.sectors),
                    result: .init(fit: .init(sectors: stock.sectors, sectorLengthMm: stock.fit.sectorLengthMm,
                                             inner: stock.innerMm, outer: stock.outerMm, pitch: stock.pitch),
                                  rmsDeg: 0.3, positions: 30, kBps: 2822)), blankCode: "OTHER", again: nil)
                #expect(pack.mediaId == code && pack.name == stock.name)
            }
        }
    }

    @Test func everyDVDProductHasATrackOfItsOwn() throws {
        for stock in DiscProfile.library where stock.kind == "DVD-R" {
            #expect(try stock.productWithSameTrack()?.id == stock.id, "\(stock.name)")
        }
    }

    @Test func aFinishedDVDNeverSuggestsProductsByCode() throws {
        var probe = try BurnSession(transport: VirtualBurnerTransport(mediaID: "97:26.66", profile: MMCCDB.cdRProfile),
                                    isCancelled: { false }).probe()
        #expect(DiscProfile.library(sharingCodeOf: nil).isEmpty)
        for (profile, code, blank, found) in [(0x0011, "TYG03", true, true), (0x0011, "TYG03", false, false),
                                              (0x0014, "TYG03", false, false), (0x0009, "97:26.66", false, true),
                                              (0x001B, "RITEK-F16-01", false, true)] as [(UInt16, String, Bool, Bool)] {
            (probe.profile, probe.mediaID, probe.isBlank) = (profile, code, blank)
            #expect(DiscProfile.library(sharingCodeOf: probe).isEmpty != found, "\(code) \(blank)")
        }
    }

    @Test func setupDiscIsFourPlainRingsOverTheWholeDisc() throws {
        for format in DiscProfile.Format.allCases {
            let field = DiscProfile.setupRingField(format)
            #expect(field.angularBins == 1)
            #expect(field.brightness[Int((29 - field.rMinMm) * 10)] == 1)
            #expect(field.brightness[Int((33 - field.rMinMm) * 10)] == 0)
            let writer = try HybridISOWriter.setupDisc(format, plainRing: false)
            #expect(writer.plan.totalClusters == [.cd: CD.clustersPerLayer, .dvd: 64_512, .bd: 370_000][format])
            #expect(writer.plan.usesDirectPhysicalRadius)
        }
    }

    @Test func blurayTestDiscHasBrightRingsOnDark() throws {
        let writer = try HybridISOWriter.setupDisc(.bd, plainRing: false)
        let track = BluRaySpiralGeometry(preset: writer.project.mediaPreset, shearTrimDeg: 0)
        for (radius, byte) in [(29.5, UInt8(0x44)), (33.5, 0xAA), (37.5, 0x44), (42, 0xAA),
                               (45.5, 0x44), (49.5, 0xAA), (53.5, 0x44)] {
            var low = 0, high = writer.plan.totalClusters
            while low < high {
                let middle = (low + high) / 2
                let bit = Double(middle) * Double(BD.channelBitsPerRUB)
                if track.point(atChannelBit: bit).radiusMm < radius { low = middle + 1 } else { high = middle }
            }
            #expect(low < writer.plan.totalClusters)
            let bytes = try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: low)
            let key = sectorKeystream(psn: BD.firstLayer0PSN + low * BD.sectorsPerCluster, byteCount: BD.bytesPerSector)
            #expect(zip(bytes, key).allSatisfy { $0 ^ $1 == byte }, "radius \(radius)")
        }
    }

    // MARK: Store

    @Test func storeKeepsProfilesAndTheOneInUse() throws {
        var store = DiscProfileStore()
        var a = try product("maxell-cd-r-700"), b = a, dvd = try product("tyg03")
        a.id = "a"; b.id = "b"; dvd.id = "d"
        try store.save(a)
        try store.save(b)
        try store.save(dvd)
        #expect(store.chosen(for: .cd)?.id == "b" && store.chosen(for: .dvd)?.id == "d")
        store.choose("a", for: .cd)
        store.choose("a", for: .dvd)
        #expect(store.chosen(for: .cd)?.id == "a" && store.chosen(for: .dvd)?.id == "d")

        a.twistDeg = 4
        try store.update(a)
        #expect(store.profiles.count == 3 && store.active(for: .cd, probe: nil)?.twistDeg == 4)
        #expect(DiscProfileStore(data: store.data) == store)

        a.innerMm = 5
        #expect(throws: DiscProfile.Invalid.self) { try store.update(a) }
        #expect(store.chosen(for: .cd)?.innerMm != 5)

        store.choose(nil, for: .cd)
        #expect(store.active(for: .cd, probe: nil) == nil)
        store.choose("a", for: .cd)
        store.delete("a")
        #expect(store.chosen(for: .cd) == nil && store.profiles.map(\.id) == ["b", "d"])
    }

    @Test func storeSurvivesDamagedData() throws {
        var good = try product("maxell-cd-r-700")
        good.id = "good"
        let record = String(decoding: try good.exported(), as: UTF8.self)
        let text = #"{"profiles":[{"id":"bad"},7,"# + record + #"],"chosen":{"cdr700":"good","dvdr":null}}"#
        let store = DiscProfileStore(data: Data(text.utf8))
        #expect(store.profiles.map(\.id) == ["good"] && store.chosen(for: .cd)?.id == "good")
        for broken in ["", "7", "{}", "nonsense"] { #expect(DiscProfileStore(data: Data(broken.utf8)).profiles.isEmpty) }
        let wrongChoice = #"{"profiles":["# + record + #"],"chosen":{"dvdr":"good","cdr700":"gone"}}"#
        let other = DiscProfileStore(data: Data(wrongChoice.utf8))
        #expect(other.profiles.count == 1 && other.chosen(for: .cd) == nil && other.chosen(for: .dvd) == nil)
    }

    @Test func aDiscWithAnotherCodeNeverUsesTheLastProfile() throws {
        var store = DiscProfileStore()
        try store.save(product("maxell-cd-r-700"))
        func probe(_ code: String?) throws -> DiscProbe {
            try BurnSession(transport: VirtualBurnerTransport(mediaID: code, profile: MMCCDB.cdRProfile),
                            pollInterval: 0).probe()
        }
        let (same, unknown, other) = (try probe("97:26.66"), try probe(nil), try probe("97:34.23"))
        #expect(store.active(for: .cd, probe: same) != nil)
        #expect(store.active(for: .cd, probe: unknown) != nil)
        #expect(store.active(for: .cd, probe: other) == nil)
        #expect(store.chosen(for: .cd) != nil)
    }

    /// The numbers a drive reports, and the type each one means. Same table as `discKind` on the desktop.
    private static let kinds: [(UInt16, String)] = [
        (0x09, "CD-R"), (0x0A, "CD-RW"), (0x11, "DVD-R"), (0x13, "DVD-RW"), (0x14, "DVD-RW"), (0x1A, "DVD+RW"), (0x1B, "DVD+R"),
        (0x41, "BD-R"), (0x42, "BD-R"),
    ]

    @Test func aProfileFitsOnlyItsOwnTypeOfDisc() throws {
        for number in UInt16.min...0x00FF {
            #expect(MMCCDB.recordableKind(number) == Self.kinds.first { $0.0 == number }?.1, "profile \(number)")
        }
        // The drive reports no code here, which is normal for a DVD. The type alone must decide.
        var probe = try BurnSession(transport: VirtualBurnerTransport(profile: 0x1B), pollInterval: 0).probe()
        #expect(probe.mediaID == nil)
        for own in Set(Self.kinds.map(\.1)) {
            var profile = try #require(DiscProfile.library.first { $0.kind == own })
            profile.id = own
            var store = DiscProfileStore()
            try store.save(profile)
            for (number, inserted) in Self.kinds {
                probe.profile = number
                let offered = store.matching(profile.format, probe: probe)
                #expect(offered.isEmpty == (inserted != own), "\(own) profile, \(inserted) disc")
                #expect((store.active(for: profile.format, probe: probe) != nil) == (inserted == own))
            }
            #expect(store.active(for: profile.format, probe: nil) == profile, "no disc yet")
        }
    }

    @Test func aQueuedDesignKeepsItsProfileAndWaitsForTheRightDisc() throws {
        let drive = OpticalDrive(id: 42, vendor: "Drive", product: "Writer", revision: "1", bsdName: nil,
                                 interconnect: "USB", kind: .cd, isVirtual: false)
        var probe = try BurnSession(transport: VirtualBurnerTransport(mediaID: "97:26.66", profile: MMCCDB.cdRProfile),
                                    pollInterval: 0).probe()
        probe.vendor = drive.vendor; probe.product = drive.product; probe.revision = drive.revision
        var project = DiscProject.starter()
        project.mediaPreset = .cdR700
        let maxell = try product("maxell-cd-r-700")
        let item = try PrintQueueItem(project: project, document: 1, drive: drive, speed: .max, eject: false,
                                      calibrationData: nil, discProfile: maxell)
        #expect(item.discProfile == maxell && item.accepts(probe))
        probe.mediaID = "97:34.23"
        #expect(!item.accepts(probe))
        let wrong = try PrintQueueItem(project: project, document: 1, drive: drive, speed: .max, eject: false,
                                       calibrationData: nil, discProfile: product("tyg03"))
        #expect(wrong.discProfile == nil)
    }
}
