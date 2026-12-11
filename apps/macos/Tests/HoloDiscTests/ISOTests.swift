import CryptoKit
import Foundation
import Testing
@testable import HoloDiscCore

/// Minimal ISO-9660 / Joliet reader over a sector accessor.
struct ISOReader {
    struct Entry: Equatable {
        var extents: [(lba: Int, size: Int)]
        var size: Int { extents.reduce(0) { $0 + $1.size } }
        static func == (a: Entry, b: Entry) -> Bool { a.extents.map(\.lba) == b.extents.map(\.lba) && a.size == b.size }
    }

    let sector: (Int) -> [UInt8]

    static func le32(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
    static func be32(_ b: [UInt8], _ o: Int) -> Int { Int(b[o + 7]) | Int(b[o + 6]) << 8 | Int(b[o + 5]) << 16 | Int(b[o + 4]) << 24 }

    func descriptor(_ lba: Int) -> [UInt8] { sector(lba) }

    /// path → entry for every file under the descriptor's root.
    func files(descriptorLBA: Int, joliet: Bool) -> [String: Entry] {
        let d = descriptor(descriptorLBA)
        let rootLBA = Self.le32(d, 156 + 2)
        let rootSize = Self.le32(d, 156 + 10)
        var out: [String: Entry] = [:]
        walk(lba: rootLBA, size: rootSize, prefix: "", joliet: joliet, out: &out)
        return out
    }

    func name(_ bytes: ArraySlice<UInt8>, joliet: Bool) -> String {
        var s: String
        if joliet {
            let units = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map {
                UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1])
            }
            s = String(decoding: units, as: UTF16.self)
        } else {
            s = String(decoding: bytes, as: UTF8.self)
        }
        if s.hasSuffix(";1") { s.removeLast(2) }
        return s
    }

    func walk(lba: Int, size: Int, prefix: String, joliet: Bool, out: inout [String: Entry]) {
        var pending: (String, [(Int, Int)])?
        for s in 0..<(size / 2048) {
            let sec = sector(lba + s)
            var o = 0
            while o < 2048 && sec[o] > 0 {
                let len = Int(sec[o])
                let nameLen = Int(sec[o + 32])
                let flags = sec[o + 25]
                let extentLBA = Self.le32(sec, o + 2)
                let dataLen = Self.le32(sec, o + 10)
                #expect(Self.be32(sec, o + 2) == extentLBA, "both-endian LBA")
                let raw = sec[(o + 33)..<(o + 33 + nameLen)]
                if !(nameLen == 1 && (raw.first == 0 || raw.first == 1)) {
                    let n = name(raw, joliet: joliet)
                    let path = prefix.isEmpty ? n : prefix + "/" + n
                    if flags & 2 != 0 {
                        walk(lba: extentLBA, size: dataLen, prefix: path, joliet: joliet, out: &out)
                    } else {
                        var extents = pending?.0 == path ? pending!.1 : []
                        extents.append((extentLBA, dataLen))
                        if flags & 0x80 != 0 {
                            pending = (path, extents)
                        } else {
                            out[path] = Entry(extents: extents.map { (lba: $0.0, size: $0.1) })
                            pending = nil
                        }
                    }
                }
                o += len
            }
        }
    }
}

func readISO(_ url: URL) throws -> ISOReader {
    let data = try Data(contentsOf: url)
    let bytes = [UInt8](data)
    return ISOReader { lba in Array(bytes[(lba * 2048)..<((lba + 1) * 2048)]) }
}

func scratchDir(_ tag: String) throws -> URL {
    let dir = URL(fileURLWithPath: "/tmp/holodisc-mac-\(tag)-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func makeMedia(in dir: URL) throws -> (folder: URL, files: [String: Data]) {
    let root = dir.appendingPathComponent("Media")
    let nested = root.appendingPathComponent("Clips/Deep Folder")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    var rng = SystemRandomNumberGenerator()
    let blobs: [(String, Int)] = [
        ("Ünïcødé Ætherium ✨ 日本語.bin", 70_001),
        ("Clips/intro clip.mov", 131_072),
        ("Clips/Deep Folder/payload.dat", 5_000),
        ("readme.txt", 17),
    ]
    var files: [String: Data] = [:]
    for (path, size) in blobs {
        let data = Data((0..<size).map { _ in UInt8.random(in: 0...255, using: &rng) })
        try data.write(to: root.appendingPathComponent(path))
        files["Media/" + path] = data
    }
    return (root, files)
}

@Suite("Hybrid ISO-9660 + Joliet writer", .serialized)
struct HybridISOTests {
    static let fixedDate = Date(timeIntervalSince1970: 1_796_000_000)

    func field(_ project: DiscProject) -> HologramField {
        MultiviewProjector.project(project, options: .init(radialBins: 48, angularBins: 256, rasterSize: 160))
    }

    @Test func hologramOnlyImageHasHoloFiles() throws {
        var project = DiscProject.starter()
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: field(project), createdAt: Self.fixedDate)
        #expect(writer.plan.totalClusters == 64)
        #expect(writer.plan.files.map(\.discPath) == ["HOLO0000.BIN"])
        var image = [UInt8]()
        let stream = writer.makeClusterStream()
        while let c = try stream.next() { image += c.bytes }
        #expect(image.count == 64 * 65536)
        #expect(Array(image[(16 * 2048 + 1)..<(16 * 2048 + 6)]) == Array("CD001".utf8))
        #expect(image[17 * 2048] == 2 && image[17 * 2048 + 88] == 0x25 && image[17 * 2048 + 90] == 0x45)
        #expect(image[18 * 2048] == 255)
        let reader = ISOReader { lba in Array(image[(lba * 2048)..<((lba + 1) * 2048)]) }
        let primary = reader.files(descriptorLBA: 16, joliet: false)
        let joliet = reader.files(descriptorLBA: 17, joliet: true)
        #expect(primary["HOLO0000.BIN"]?.size == (64 * 32 - writer.plan.dataStartLBA) * 2048)
        #expect(joliet["HOLO0000.BIN"] == primary["HOLO0000.BIN"])
        // Pattern sectors descramble to the designed carriers.
        let lba = writer.plan.dataStartLBA + 40
        let payload = Array(image[(lba * 2048)..<((lba + 1) * 2048)])
        let frame = buildDataFrame(payload)
        let onDisc = applyScrambler(frame, psn: BD.firstLayer0PSN + lba)
        let carriers = Set(CarrierLibrary.presets.flatMap(\.bytes) + SculptedCarrierLadder.rungs.flatMap(\.bytes) + [0x11])
        #expect(onDisc[0..<2048].allSatisfy { carriers.contains($0) })
    }

    @Test(arguments: [MediaPosition.inner, .outer])
    func mediaBandPlacementAndJoliet(position: MediaPosition) throws {
        let dir = try scratchDir("band")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (folder, files) = try makeMedia(in: dir)
        var project = DiscProject.starter()
        project.mediaFiles = try MediaFile.collect(folder)
        project.mediaPosition = position
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: field(project), createdAt: Self.fixedDate)
        let plan = writer.plan
        #expect(!plan.files.contains { $0.isSyntheticHologram }, "no HOLO0000.BIN next to real media")
        let mediaStart = try #require(plan.mediaStartLBA)
        if position == .inner {
            #expect(mediaStart == plan.dataStartLBA)
            #expect(plan.radialMap.mediaRange.lowerBound == plan.radialMap.metadataClusters)
        } else {
            #expect(plan.radialMap.mediaRange.upperBound == plan.totalClusters)
            #expect(mediaStart > plan.dataStartLBA)
        }
        #expect(plan.radialMap.hologramClusters > 0)
        let url = dir.appendingPathComponent("disc.iso")
        try writer.write(to: url)
        let reader = try readISO(url)
        let joliet = reader.files(descriptorLBA: 17, joliet: true)
        let primary = reader.files(descriptorLBA: 16, joliet: false)
        #expect(joliet.count == files.count && primary.count == files.count)
        #expect(!joliet.keys.contains { $0.hasPrefix("HOLO") })
        let image = try Data(contentsOf: url)
        for (path, data) in files {
            let entry = try #require(joliet[path], "Joliet has \(path)")
            #expect(entry.size == data.count)
            let lba = entry.extents[0].lba
            #expect(image.subdata(in: (lba * 2048)..<(lba * 2048 + data.count)) == data)
        }
        #expect(primary.keys.contains("MEDIA/CLIPS/DEEP_FOLDER/PAYLOAD.DAT"))
    }

    @Test func asyncStreamParity() async throws {
        let dir = try scratchDir("async")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (folder, _) = try makeMedia(in: dir)
        var project = DiscProject.starter()
        project.mediaFiles = try MediaFile.collect(folder)
        project.mediaPosition = .outer
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: field(project), createdAt: Self.fixedDate)
        var sync = SHA256()
        let stream = writer.makeClusterStream()
        var syncCount = 0
        while let c = try stream.next() {
            sync.update(data: c.bytes)
            syncCount += 1
        }
        var async = SHA256()
        var asyncCount = 0
        for try await c in writer.clusters() {
            #expect(c.index == asyncCount)
            async.update(data: c.bytes)
            asyncCount += 1
        }
        #expect(syncCount == 64 && asyncCount == 64)
        #expect(sync.finalize() == async.finalize())
    }

    @Test func multiExtentOver4GiB() throws {
        let big: Int64 = 4 * 1024 * 1024 * 1024 + 123_456_789
        var project = DiscProject.starter()
        project.mediaFiles = [
            MediaFile(url: URL(fileURLWithPath: "/nonexistent/huge.mkv"), discPath: "Movies/Ultra HD 🎬 Master.mkv", sizeBytes: big),
            MediaFile(url: URL(fileURLWithPath: "/nonexistent/small.txt"), discPath: "small.txt", sizeBytes: 10),
        ]
        project.discSpan = .full
        let writer = try HybridISOWriter(project: project, field: .blank(), createdAt: Self.fixedDate)
        let reader = ISOReader { lba in writer.metadataSector(lba) ?? [UInt8](repeating: 0, count: 2048) }
        for (lba, joliet) in [(16, false), (17, true)] {
            let files = reader.files(descriptorLBA: lba, joliet: joliet)
            let entry = try #require(files.first { $0.key.hasPrefix(joliet ? "Movies/Ultra HD" : "MOVIES/") }?.value)
            #expect(entry.extents.count == 2)
            #expect(entry.extents[0].size == 0xFFFF_F800)
            #expect(entry.size == Int(big))
            #expect(entry.extents[1].lba == entry.extents[0].lba + 0xFFFF_F800 / 2048)
        }
        let file = try #require(writer.plan.files.first { $0.discPath.hasPrefix("Movies") })
        #expect(file.lba == writer.plan.dataStartLBA)
        let joliet = reader.files(descriptorLBA: 17, joliet: true)
        // Astral emoji is kept intact as a surrogate pair in UCS-2BE.
        #expect(joliet.keys.contains("Movies/Ultra HD 🎬 Master.mkv"))
    }

    @Test func rejectsMediaLargerThanSpan() {
        var project = DiscProject.starter()
        project.mediaFiles = [MediaFile(url: URL(fileURLWithPath: "/x"), discPath: "x.bin", sizeBytes: 10 << 20)]
        project.discSpan = .lab
        #expect(project.discClusters > 64, "fixed span grows to the minimum that fits")
        project.discSpan = .autoFit
        #expect(project.discClusters >= project.minimumClusters)
    }

    /// Real macOS mount: hdiutil attach, SHA-256 every file, no stray HOLO0000.BIN.
    @Test func hdiutilMountVerifiesBitForBit() throws {
        let dir = try scratchDir("mount")
        let mountPoint = URL(fileURLWithPath: "/tmp/holodisc-mac-mnt-\(UUID().uuidString.prefix(6))")
        defer {
            _ = try? run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"])
            try? FileManager.default.removeItem(at: mountPoint)
            try? FileManager.default.removeItem(at: dir)
        }
        let (folder, files) = try makeMedia(in: dir)
        var project = DiscProject.starter()
        project.title = "HoloDisc Mount"
        project.mediaFiles = try MediaFile.collect(folder)
        project.mediaPosition = .inner
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: field(project), createdAt: Self.fixedDate)
        let iso = dir.appendingPathComponent("mount-test.iso")
        try writer.write(to: iso)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let attach = try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-mountpoint", mountPoint.path, iso.path])
        #expect(attach.status == 0, "hdiutil attach: \(attach.output)")
        guard attach.status == 0 else { return }
        let enumerator = FileManager.default.enumerator(at: mountPoint, includingPropertiesForKeys: [.isRegularFileKey])!
        var mounted: [String: Data] = [:]
        for case let url as URL in enumerator where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            let base = mountPoint.resolvingSymlinksInPath().path
            let rel = String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
            mounted[rel.precomposedStringWithCanonicalMapping] = try Data(contentsOf: url)
        }
        #expect(!mounted.keys.contains { $0.uppercased().contains("HOLO0000") })
        #expect(Set(mounted.keys) == Set(files.keys.map { $0.precomposedStringWithCanonicalMapping }))
        for (path, data) in files {
            let got = try #require(mounted[path.precomposedStringWithCanonicalMapping], "mounted \(path)")
            #expect(SHA256.hash(data: got) == SHA256.hash(data: data), "SHA-256 \(path)")
        }
    }
}

@discardableResult
func run(_ tool: String, _ args: [String]) throws -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

// MARK: - Directory packing and path tables

/// One directory extent as written: how full each sector is and what it lists.
struct DirectoryLayout {
    var lba: Int
    var sectors: Int
    var usedPerSector: [Int] = []
    /// Identifiers after "." and "..", in written order (one per file, even
    /// when it has several extent records).
    var names: [[UInt8]] = []
    var subdirectories: [(name: [UInt8], lba: Int, size: Int)] = []
}

struct PathTableRecord: Equatable {
    var name: [UInt8]
    var lba: Int
    var parent: Int
}

extension ISOReader {
    /// Parse one directory extent, checking the on-disc invariants: records
    /// are contiguous from the start of each sector, never cross a sector
    /// boundary, sit in ascending identifier order, the tail of every sector
    /// is zero, no sector is empty, and no sector was opened early.
    func layout(lba: Int, size: Int, _ label: String) -> DirectoryLayout {
        #expect(size > 0 && size % 2048 == 0, "\(label): extent size \(size)")
        var out = DirectoryLayout(lba: lba, sectors: size / 2048)
        var firstLength: [Int] = []
        for s in 0..<(size / 2048) {
            let sec = sector(lba + s)
            var o = 0
            var first = 0
            while o < 2048, sec[o] > 0 {
                let len = Int(sec[o])
                guard o + 33 <= 2048, o + len <= 2048 else {
                    Issue.record("\(label): record at \(o) (\(len) bytes) crosses the sector boundary")
                    break
                }
                let nameLen = Int(sec[o + 32])
                #expect(len == 33 + nameLen + (nameLen % 2 == 0 ? 1 : 0), "\(label): record length")
                if o == 0 { first = len }
                let name = Array(sec[(o + 33)..<(o + 33 + nameLen)])
                if !(nameLen == 1 && name[0] <= 1) {
                    if out.names.last != name { out.names.append(name) }
                    if sec[o + 25] & 2 != 0 {
                        out.subdirectories.append((name, Self.le32(sec, o + 2), Self.le32(sec, o + 10)))
                    }
                }
                o += len
            }
            #expect(o > 0, "\(label): sector \(s) holds no record")
            #expect(sec[o...].allSatisfy { $0 == 0 }, "\(label): sector \(s) tail is zero padding")
            out.usedPerSector.append(o)
            firstLength.append(first)
        }
        for s in 0..<max(0, out.sectors - 1) {
            #expect(out.usedPerSector[s] + firstLength[s + 1] > 2048, "\(label): sector \(s + 1) was opened early")
        }
        #expect(zip(out.names, out.names.dropFirst()).allSatisfy { $0.lexicographicallyPrecedes($1) },
                "\(label): records ascend by identifier")
        // "." names this extent.
        let root = sector(lba)
        #expect(Self.le32(root, 2) == lba && Self.le32(root, 10) == size, "\(label): self record")
        return out
    }

    /// Every directory under the descriptor's root, keyed by path ("" = root).
    func layouts(descriptorLBA: Int, joliet: Bool) -> [String: DirectoryLayout] {
        let d = descriptor(descriptorLBA)
        var out: [String: DirectoryLayout] = [:]
        func visit(_ path: String, lba: Int, size: Int) {
            let layout = layout(lba: lba, size: size, "\(joliet ? "joliet" : "primary") /\(path)")
            out[path] = layout
            for child in layout.subdirectories {
                let n = name(child.name[...], joliet: joliet)
                visit(path.isEmpty ? n : path + "/" + n, lba: child.lba, size: child.size)
            }
        }
        visit("", lba: Self.le32(d, 156 + 2), size: Self.le32(d, 156 + 10))
        return out
    }

    /// Type L (little-endian) or type M (big-endian) path table.
    func pathTable(descriptorLBA: Int, bigEndian: Bool) -> [PathTableRecord] {
        let d = descriptor(descriptorLBA)
        let size = Self.le32(d, 132)
        #expect(Self.be32(d, 132) == size, "both-endian path table size")
        func be(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
        let start = bigEndian ? be(d, 148) : Self.le32(d, 140)
        var bytes: [UInt8] = []
        for s in 0..<((size + 2047) / 2048) { bytes += sector(start + s) }
        var out: [PathTableRecord] = []
        var o = 0
        while o < size {
            let n = Int(bytes[o])
            let lba = bigEndian ? be(bytes, o + 2) : Self.le32(bytes, o + 2)
            let parent = bigEndian ? Int(bytes[o + 6]) << 8 | Int(bytes[o + 7]) : Int(bytes[o + 6]) | Int(bytes[o + 7]) << 8
            out.append(PathTableRecord(name: Array(bytes[(o + 8)..<(o + 8 + n)]), lba: lba, parent: parent))
            o += 8 + n + n % 2
        }
        #expect(o == size, "path table records fill the declared size")
        #expect(bytes[size...].allSatisfy { $0 == 0 })
        return out
    }

    /// Check ECMA-119 §6.9.1 order (level, parent number, identifier) and
    /// return each record's full path in table order.
    func checkedPaths(_ table: [PathTableRecord], joliet: Bool, _ label: String) -> [String] {
        guard let root = table.first else {
            Issue.record("\(label): empty path table")
            return []
        }
        #expect(root.parent == 1 && root.name == [0], "\(label): root record")
        var level = [0, 1]                     // 1-based directory numbers
        var paths = ["", ""]
        for (i, r) in table.enumerated().dropFirst() {
            let number = i + 1
            guard r.parent >= 1, r.parent < number else {
                Issue.record("\(label): record \(number) names parent \(r.parent), which does not precede it")
                return []
            }
            level.append(level[r.parent] + 1)
            let n = name(r.name[...], joliet: joliet)
            paths.append(paths[r.parent].isEmpty ? n : paths[r.parent] + "/" + n)
            if i >= 2 {
                let p = table[i - 1]
                let ordered = level[number - 1] != level[number] ? level[number - 1] < level[number]
                    : p.parent != r.parent ? p.parent < r.parent : p.name.lexicographicallyPrecedes(r.name)
                #expect(ordered, "\(label): record \(number) (\(paths[number])) is out of order")
            }
        }
        return Array(paths.dropFirst())
    }
}

@Suite("ISO directory packing and path tables")
struct ISODirectoryPackingTests {
    static let fixedDate = Date(timeIntervalSince1970: 1_796_000_000)

    // NFC names whose UCS-2 order differs from their ISO-9660 d-character order.
    static let emile = "\u{C9}mile", angstrom = "\u{E5}ngstr\u{F6}m", omega = "\u{3A9}mega"

    /// 61 UTF-16 units; with ";1" a 126-byte Joliet identifier → 160-byte record.
    static func longName(_ i: Int) -> String { String(format: "long-%02d-", i) + String(repeating: "x", count: 49) + ".bin" }
    /// 2 units; with ";1" an 8-byte Joliet identifier → 42-byte record.
    static func shortName(_ i: Int) -> String { String(format: "%02d", i) }

    /// The packing stress directory, in the insertion order that hid the bug:
    /// 1 short, 24 long, 3 short. Laid out in that order the Joliet records
    /// fill two sectors (2030 + 2046 bytes); in the identifier order they are
    /// written in (4 short, then 24 long) they need three (1996 + 1920 + 160).
    static var packNames: [String] {
        [shortName(0)] + (0..<24).map(longName) + (1..<4).map(shortName)
    }

    static func discPaths(packPrefix: String) -> [String] {
        packNames.map { packPrefix + $0 } + ["alpha/beta/b.bin", "Zebra/\(angstrom)/a.bin", "Zebra/\(omega)/o.bin"]
    }

    static func payload(_ index: Int) -> Data {
        Data((0..<(1 + index * 157 % 5000)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ index &* 7) })
    }

    @Test func recordLengthsOfTheStressNames() {
        var used = Set<[UInt8]>()
        let long = DirectoryTree.uniqueJoliet(Self.longName(7), suffix: ";1", used: &used)
        let short = DirectoryTree.uniqueJoliet(Self.shortName(2), suffix: ";1", used: &used)
        #expect(Self.longName(7).utf16.count == 61 && long.count == 126)
        #expect(DirectoryTree.recordLength(nameLength: long.count) == 160)
        #expect(DirectoryTree.recordLength(nameLength: short.count) == 42)
        // Insertion order fits two sectors; written (sorted) order needs three.
        let insertion = [34, 34, 42] + [Int](repeating: 160, count: 24) + [42, 42, 42]
        let written = [34, 34, 42, 42, 42, 42] + [Int](repeating: 160, count: 24)
        #expect(DirectoryTree.pack(insertion).sectors == 2)
        #expect(DirectoryTree.pack(written).sectors == 3)
        #expect(DirectoryTree.pack(written).offsets.last == 2 * 2048)
        #expect(DirectoryTree.pack([34, 34]).sectors == 1 && DirectoryTree.pack([]).sectors == 1)
    }

    @Test func sizingAndSerialisationShareOneOrder() {
        let tree = DirectoryTree(media: Self.discPaths(packPrefix: "\(Self.emile)/Pack/").map { ($0, 10) }, holoFiles: 0)
        let pack = tree.bfs.first { $0.name == "Pack" }!
        #expect(pack.jolietSectors == 3 && pack.isoSectors == 1)
        for joliet in [false, true] {
            for d in tree.bfs {
                let entries = tree.orderedEntries(for: d, joliet: joliet)
                #expect(zip(entries, entries.dropFirst()).allSatisfy { $0.key.lexicographicallyPrecedes($1.key) })
                #expect(entries.count == d.dirs.count + d.files.count)
                let lengths = tree.recordLengths(d, joliet: joliet)
                #expect(lengths == [34, 34] + entries.flatMap { [Int](repeating: $0.recordLength, count: $0.recordCount) })
                #expect(DirectoryTree.pack(lengths).sectors == (joliet ? d.jolietSectors : d.isoSectors))
            }
        }
        // Each namespace numbers its directories in its own order.
        #expect(tree.bfs.map(\.isoName) == ["", "ALPHA", "ZEBRA", "_MILE", "BETA", "_MEGA", "_NGSTR_M", "PACK"])
        #expect(tree.bfs.map(\.isoNumber) == Array(1...8))
        #expect(tree.jolietBFS.map(\.name) == ["", "Zebra", "alpha", Self.emile, Self.angstrom, Self.omega, "beta", "Pack"])
        #expect(tree.jolietBFS.map(\.jolietNumber) == Array(1...8))
        #expect(Set(tree.jolietBFS.map(ObjectIdentifier.init)) == Set(tree.bfs.map(ObjectIdentifier.init)))
    }

    /// Two names that collide after clipping are renamed with a `~n` tag; a
    /// very long "extension" must not push the renamed entry past 64 units
    /// (its directory record would no longer fit one length byte).
    @Test func jolietCollisionRenameStaysInsideTheNameLimit() {
        let ext = String(repeating: "x", count: 200)
        for suffix in [";1", ""] {
            var used = Set<[UInt8]>()
            let names = (1...3).map { DirectoryTree.uniqueJoliet("a.\(ext)\($0)", suffix: suffix, used: &used) }
            #expect(Set(names).count == 3)
            #expect(names.allSatisfy { $0.count <= 128 }, "at most 64 UCS-2 units including the version")
            #expect(names.allSatisfy { DirectoryTree.recordLength(nameLength: $0.count) <= 255 })
        }
        // An astral character at the cut is dropped whole, never split.
        var used = Set<[UInt8]>()
        let astral = String(repeating: "a", count: 61) + "😀" + ".txt"
        _ = DirectoryTree.uniqueJoliet(astral, suffix: ";1", used: &used)
        let renamed = DirectoryTree.uniqueJoliet(astral, suffix: ";1", used: &used)
        let units = stride(from: 0, to: renamed.count, by: 2).map { UInt16(renamed[$0]) << 8 | UInt16(renamed[$0 + 1]) }
        #expect(units.count <= 64 && String(decoding: units, as: UTF16.self).unicodeScalars.allSatisfy { $0 != "\u{FFFD}" })
    }

    /// The exact directory-packing stress case from the burn/ISO audit: 24
    /// long Joliet names (160-byte records) + 4 short ones (42-byte records)
    /// under non-ASCII nested directories whose UCS-2 order differs from
    /// their ISO-9660 order. Sizing the extent in insertion order and writing
    /// it in sorted order used to write past the allocated sectors.
    @Test func longAndShortJolietNamesPackExactly() throws {
        let dir = try scratchDir("pack")
        defer { try? FileManager.default.removeItem(at: dir) }
        let packPath = "\(Self.emile)/Pack"
        let paths = Self.discPaths(packPrefix: packPath + "/")
        var expected: [String: Data] = [:]
        var media: [MediaFile] = []
        for (i, path) in paths.enumerated() {
            let data = Self.payload(i)
            let url = dir.appendingPathComponent(String(format: "f%03d.bin", i))
            try data.write(to: url)
            expected[path] = data
            media.append(MediaFile(url: url, discPath: path, sizeBytes: Int64(data.count)))
        }
        var project = DiscProject.starter()
        project.mediaFiles = media
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: .blank(), createdAt: Self.fixedDate)
        let url = dir.appendingPathComponent("pack.iso")
        try writer.write(to: url)
        let image = try Data(contentsOf: url)
        #expect(image.count == writer.plan.totalClusters * BD.payloadBytesPerCluster)
        let reader = try readISO(url)

        // Full file recovery through both namespaces.
        let joliet = reader.files(descriptorLBA: 17, joliet: true)
        let primary = reader.files(descriptorLBA: 16, joliet: false)
        #expect(Set(joliet.keys) == Set(expected.keys))
        #expect(primary.count == expected.count)
        for (path, data) in expected {
            let entry = try #require(joliet[path], "Joliet lists \(path)")
            #expect(entry.extents.count == 1 && entry.size == data.count)
            let lba = entry.extents[0].lba
            #expect(image.subdata(in: (lba * 2048)..<(lba * 2048 + data.count)) == data, "\(path) reads back")
        }
        #expect(Set(primary.values.map { $0.extents[0].lba }) == Set(joliet.values.map { $0.extents[0].lba }))
        #expect(primary.keys.contains("_MILE/PACK/LONG_07_XXXXXXXXXXXXXXXX.BIN"))

        // Exact sector boundaries in every directory of both namespaces.
        let jolietDirs = reader.layouts(descriptorLBA: 17, joliet: true)
        let primaryDirs = reader.layouts(descriptorLBA: 16, joliet: false)
        #expect(Set(jolietDirs.keys) == ["", "Zebra", "alpha", Self.emile, "Zebra/\(Self.angstrom)", "Zebra/\(Self.omega)",
                                         "alpha/beta", packPath])
        #expect(Set(primaryDirs.keys) == ["", "ALPHA", "ZEBRA", "_MILE", "ALPHA/BETA", "ZEBRA/_MEGA", "ZEBRA/_NGSTR_M",
                                          "_MILE/PACK"])
        let pack = try #require(jolietDirs[packPath])
        #expect(pack.sectors == 3)
        #expect(pack.usedPerSector == [34 + 34 + 4 * 42 + 11 * 160, 12 * 160, 160])
        #expect(pack.usedPerSector == [1996, 1920, 160])
        let written = pack.names.map { reader.name($0[...], joliet: true) }
        #expect(written == (0..<4).map(Self.shortName) + (0..<24).map(Self.longName))
        #expect(primaryDirs["_MILE/PACK"]?.sectors == 1)
        #expect(primaryDirs["_MILE/PACK"]?.usedPerSector == [34 + 34 + 4 * 38 + 24 * 64])
        // The two root listings disagree on order, as their encodings demand.
        #expect(jolietDirs[""]?.names.map { reader.name($0[...], joliet: true) } == ["Zebra", "alpha", Self.emile])
        #expect(primaryDirs[""]?.names.map { reader.name($0[...], joliet: false) } == ["ALPHA", "ZEBRA", "_MILE"])
        // Directory extents do not overlap each other or the path tables.
        var claimed = Set<Int>()
        for layout in Array(jolietDirs.values) + Array(primaryDirs.values) {
            for s in 0..<layout.sectors { #expect(claimed.insert(layout.lba + s).inserted, "sector \(layout.lba + s) reused") }
        }
        #expect(claimed.count == 8 + 7 + 3 && claimed.max()! < writer.plan.metadataEndLBA)

        // Path tables: UCS-2 order with Joliet's own numbering.
        for (descriptor, isJoliet, dirs, names, parents) in [
            (17, true, jolietDirs, ["Zebra", "alpha", Self.emile, Self.angstrom, Self.omega, "beta", "Pack"], [1, 1, 1, 2, 2, 3, 4]),
            (16, false, primaryDirs, ["ALPHA", "ZEBRA", "_MILE", "BETA", "_MEGA", "_NGSTR_M", "PACK"], [1, 1, 1, 2, 3, 3, 4]),
        ] {
            let label = isJoliet ? "joliet" : "primary"
            let l = reader.pathTable(descriptorLBA: descriptor, bigEndian: false)
            let m = reader.pathTable(descriptorLBA: descriptor, bigEndian: true)
            #expect(l == m, "\(label): type L and type M tables agree")
            #expect(l.count == 8)
            #expect(l.dropFirst().map { reader.name($0.name[...], joliet: isJoliet) } == names)
            #expect(l.dropFirst().map(\.parent) == parents)
            let paths = reader.checkedPaths(l, joliet: isJoliet, label)
            #expect(Set(paths) == Set(dirs.keys))
            // Every record points at the extent its directory record names.
            for (path, record) in zip(paths, l) { #expect(dirs[path]?.lba == record.lba, "\(label) \(path)") }
        }
    }

    /// The same 28 files sharing their directory with the non-ASCII
    /// subdirectories: mixed directory and file records in one extent.
    @Test func mixedDirectoriesAndFilesPackExactly() throws {
        let paths = Self.packNames.map { "Mix/" + $0 }
            + ["Mix/alpha/a.bin", "Mix/Zebra/z.bin", "Mix/\(Self.emile)/e.bin", "Mix/\(Self.omega)/\(Self.angstrom)/deep.bin"]
        var project = DiscProject.starter()
        project.mediaFiles = paths.enumerated().map {
            MediaFile(url: URL(fileURLWithPath: "/nonexistent/\($0.offset)"), discPath: $0.element, sizeBytes: Int64(1 + $0.offset))
        }
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: .blank(), createdAt: Self.fixedDate)
        let reader = ISOReader { lba in writer.metadataSector(lba) ?? [UInt8](repeating: 0, count: 2048) }
        let jolietDirs = reader.layouts(descriptorLBA: 17, joliet: true)
        let primaryDirs = reader.layouts(descriptorLBA: 16, joliet: false)
        #expect(jolietDirs.count == 7 && primaryDirs.count == 7)
        let mix = try #require(jolietDirs["Mix"])
        // 68 + 4 short + Zebra + alpha + 10 long | 12 long | 2 long + Émile + Ωmega.
        #expect(mix.usedPerSector == [68 + 4 * 42 + 2 * 44 + 10 * 160, 12 * 160, 2 * 160 + 2 * 44])
        #expect(mix.names.count == 32 && mix.subdirectories.count == 4)
        #expect(reader.files(descriptorLBA: 17, joliet: true).count == paths.count)
        #expect(reader.files(descriptorLBA: 16, joliet: false).count == paths.count)
        for (descriptor, isJoliet, dirs) in [(17, true, jolietDirs), (16, false, primaryDirs)] {
            let table = reader.pathTable(descriptorLBA: descriptor, bigEndian: false)
            #expect(table == reader.pathTable(descriptorLBA: descriptor, bigEndian: true))
            let paths = reader.checkedPaths(table, joliet: isJoliet, isJoliet ? "joliet" : "primary")
            #expect(Set(paths) == Set(dirs.keys))
            for (path, record) in zip(paths, table) { #expect(dirs[path]?.lba == record.lba) }
        }
        let jolietTable = reader.pathTable(descriptorLBA: 17, bigEndian: false)
        #expect(jolietTable.dropFirst().map { reader.name($0.name[...], joliet: true) }
            == ["Mix", "Zebra", "alpha", Self.emile, Self.omega, Self.angstrom])
        #expect(jolietTable.dropFirst().map(\.parent) == [1, 2, 2, 2, 2, 6])
        let primaryTable = reader.pathTable(descriptorLBA: 16, bigEndian: false)
        #expect(primaryTable.dropFirst().map { reader.name($0.name[...], joliet: false) }
            == ["MIX", "ALPHA", "ZEBRA", "_MEGA", "_MILE", "_NGSTR_M"])
        #expect(primaryTable.dropFirst().map(\.parent) == [1, 2, 2, 2, 2, 5])
    }

    /// Path-table parent numbers for A, B and A/C: root, root, root, A.
    @Test func pathTableParentNumbers() throws {
        var project = DiscProject.starter()
        project.mediaFiles = ["A/a.bin", "B/b.bin", "A/C/c.bin"].enumerated().map {
            MediaFile(url: URL(fileURLWithPath: "/nonexistent/\($0.offset)"), discPath: $0.element, sizeBytes: 10)
        }
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: .blank(), createdAt: Self.fixedDate)
        let reader = ISOReader { lba in writer.metadataSector(lba) ?? [UInt8](repeating: 0, count: 2048) }
        for (descriptor, joliet) in [(16, false), (17, true)] {
            for bigEndian in [false, true] {
                let table = reader.pathTable(descriptorLBA: descriptor, bigEndian: bigEndian)
                #expect(table.map(\.parent) == [1, 1, 1, 2])
                #expect(reader.checkedPaths(table, joliet: joliet, "table") == ["", "A", "B", "A/C"])
            }
        }
    }
}
