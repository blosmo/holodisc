import Foundation

/// One saved record per pack of discs. Port of `src/bd/discProfiles.ts`: the same JSON
/// keys, limits and messages, so a file from another platform means the same disc here.
///
/// A media code names a dye or a stamper family, not a pack. 97:26.66 covers three
/// products whose tracks differ by many turns. A code only suggests a profile.
public struct DiscProfile: Codable, Sendable, Hashable, Identifiable {
    public enum Format: String, Codable, Sendable, Hashable, CaseIterable {
        case cd = "cdr700", dvd = "dvdr", bd = "bdr"

        public init(_ format: DiscFormat) {
            switch format {
            case .cdr700: self = .cd
            case .dvdr47: self = .dvd
            case .bdr25: self = .bd
            }
        }

        public var discFormat: DiscFormat {
            switch self {
            case .cd: .cdr700
            case .dvd: .dvdr47
            case .bd: .bdr25
            }
        }

        public var kinds: [String] {
            switch self {
            case .cd: ["CD-R", "CD-RW"]
            case .dvd: ["DVD-R", "DVD+R", "DVD-RW", "DVD+RW"]
            case .bd: ["BD-R"]
            }
        }

        var sectorLengthMm: Double {
            switch self {
            case .cd: 16
            case .dvd: 38688 * 0.0001333
            case .bd: BD.sectorTrackLengthMm
            }
        }

        fileprivate var sectorRange: ClosedRange<Int> {
            switch self {
            case .cd: 250_000...420_000
            case .dvd: 2_200_000...2_400_000
            case .bd: 12_000_000...12_300_000
            }
        }

        /// The stock a project uses when no pack or product sets one.
        public var blankPreset: BluRayMediaPreset {
            switch self {
            case .cd: .cdR700
            case .dvd: .dvdR47
            case .bd: .standard
            }
        }

        /// Sectors the drive reads as one block of data. `READ_BLOCK` in `discTiming.ts`.
        fileprivate var readBlock: Int {
            switch self {
            case .cd: 1
            case .dvd: 16
            case .bd: BD.sectorsPerCluster
            }
        }

        /// Size of the test disc. It must reach almost to the outer edge: a short one leaves the edge unmeasured.
        var setupClusters: Int {
            switch self {
            case .cd: CD.clustersPerLayer
            case .dvd: 64_512
            case .bd: 370_000
            }
        }

        /// Disc types the app can measure. A type is on after one real disc confirmed its read delay.
        /// The others use the product list. The same switch as `measurementReady` in `discProfiles.ts`.
        public static let measurementReady: Set<Format> = [.cd, .dvd, .bd]
    }

    public enum Source: String, Codable, Sendable, Hashable { case measured, library }

    public private(set) var version = 1
    public var id: String
    /// What the person calls the pack.
    public var name: String
    public var format: Format
    /// CD-R, CD-RW, DVD-R, DVD+R or BD-R.
    public var kind: String
    /// ATIP, DVD or Blu-ray manufacturer code. Empty when the drive reports none.
    public var mediaId: String
    public var source: Source
    public var sectors: Int
    public var innerMm: Double
    public var outerMm: Double
    public var pitch: [Double]
    /// Extra rotation at the outer edge compared with the inner edge.
    public var twistDeg: Double
    /// Data blocks the drive reads past the one it is asked for. Already part of the edges.
    public private(set) var readAhead: Int?
    /// Keeps a thin band of plain data where some CD drives lose their USB connection.
    public var plainRing: Bool
    /// Set only after the person saw the test rings.
    public var ringsSeen: Bool
    public var drive: String?
    public var measuredAt: String?
    public var rmsDeg: Double?

    public init(id: String, name: String, format: Format, kind: String, mediaId: String, source: Source, sectors: Int,
                innerMm: Double, outerMm: Double, pitch: [Double], twistDeg: Double = 0, plainRing: Bool = false,
                ringsSeen: Bool = false, drive: String? = nil, measuredAt: String? = nil, rmsDeg: Double? = nil) {
        self.id = id
        self.name = name
        self.format = format
        self.kind = kind
        self.mediaId = mediaId
        self.source = source
        self.sectors = sectors
        self.innerMm = innerMm
        self.outerMm = outerMm
        self.pitch = pitch
        self.twistDeg = twistDeg
        self.plainRing = plainRing
        self.ringsSeen = ringsSeen
        self.drive = drive
        self.measuredAt = measuredAt
        self.rmsDeg = rmsDeg
    }

    // MARK: Checks

    public struct Invalid: Error, LocalizedError, Equatable {
        public let reason: String
        public var errorDescription: String? { reason }

        static let notAProfile = Invalid(reason: "This is not a HoloDisc disc pack.")
        static let unsupported = Invalid(reason: "This pack is for an unsupported disc type.")
    }

    /// Rejects anything an encoder could not use. Returns the cleaned record.
    /// A bad optional field is dropped, as `checkProfile` does.
    public func checked() throws -> DiscProfile {
        // JavaScript counts UTF-16 units. Count the same way, or a limit would differ by platform.
        func fits(_ text: String, _ limit: Int) -> Bool { text.utf16.count <= limit }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard version == 1 else { throw Invalid.notAProfile }
        guard !id.isEmpty, fits(id, 100), fits(name, 80), !trimmed.isEmpty else {
            throw Invalid(reason: "Give the pack a name.")
        }
        guard format.kinds.contains(kind), fits(mediaId, 40) else { throw Invalid.unsupported }
        guard (22...27).contains(innerMm) else { throw Invalid(reason: "The inner edge must be between 22 and 27 mm.") }
        guard (55...60).contains(outerMm) else { throw Invalid(reason: "The outer edge must be between 55 and 60 mm.") }
        guard (-45...45).contains(twistDeg) else { throw Invalid(reason: "Twist must be between −45° and 45°.") }
        guard format.sectorRange.contains(sectors) else {
            throw Invalid(reason: "The disc length is out of range.")
        }
        guard pitch.count == 3, pitch.allSatisfy({ (-0.05...0.05).contains($0) }) else {
            throw Invalid(reason: "The track spacing is out of range.")
        }
        var clean = self
        clean.name = trimmed
        if let drive, drive.isEmpty || !fits(drive, 80) { clean.drive = nil }
        if let measuredAt, measuredAt.isEmpty || !fits(measuredAt, 40) { clean.measuredAt = nil }
        if let readAhead, format == .cd || !(1...Self.maxReadAhead).contains(readAhead) { clean.readAhead = nil }
        if let rmsDeg, !(0...10).contains(rmsDeg) { clean.rmsDeg = nil }
        _ = try FittedSpiral(clean.fit, steps: 64)
        return clean
    }

    /// The geometry every encoder reads.
    public var fit: SpiralFit {
        SpiralFit(format: format.discFormat, sectors: sectors, sectorLengthMm: format.sectorLengthMm,
                  inner: innerMm, outer: outerMm, pitch: pitch, correctionDegPerMm: twistDeg / (outerMm - innerMm))
    }

    /// The track of a pack, for a burn report. Its name is the person's own text, so it stays out.
    /// The same line as `packReport` in `desktop/src/lib/burnHistory.ts`.
    var reportLine: String {
        var parts = ["Pack: " + (source == .measured ? "measured" : "from the list"),
                     String(format: "%.4f to %.4f mm", innerMm, outerMm)]
        if twistDeg != 0 { parts.append("Twist \(twistDeg.formatted(.number.precision(.fractionLength(0...6)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))))°") }
        if let readAhead { parts.append("Drive delay \(readAhead)") }
        return parts.joined(separator: " · ")
    }

    public static let maxReadAhead = 3

    /// Corrects a pack from a drive that answers some data blocks late. Timing cannot show this delay.
    /// Moving both edges by the same track length undoes it. The same steps as `withReadAhead` in `discProfiles.ts`.
    public func withReadAhead(_ blocks: Int) throws -> DiscProfile {
        guard format != .cd else { return self }
        let moved = Double((blocks - (readAhead ?? 0)) * format.readBlock)
        let track = try FittedSpiral(fit, steps: 4096), end = Double(sectors), probe = 4096.0
        func perSector(_ a: Double, _ b: Double) -> Double {
            (track.locate(sector: b).radius - track.locate(sector: a).radius) / (b - a)
        }
        var corrected = self
        corrected.innerMm -= moved * perSector(0, probe)
        corrected.outerMm -= moved * perSector(end - probe, end)
        corrected.readAhead = blocks == 0 ? nil : blocks
        return corrected
    }

    // MARK: JSON

    private enum CodingKeys: String, CodingKey {
        case version, id, name, format, kind, mediaId, source, sectors, innerMm, outerMm, pitch, twistDeg, readAhead
        case plainRing, ringsSeen, drive, measuredAt, rmsDeg
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        format = try c.decode(Format.self, forKey: .format)
        kind = try c.decode(String.self, forKey: .kind)
        mediaId = try c.decode(String.self, forKey: .mediaId)
        source = try c.decode(Source.self, forKey: .source)
        sectors = try c.decode(Int.self, forKey: .sectors)
        innerMm = try c.decode(Double.self, forKey: .innerMm)
        outerMm = try c.decode(Double.self, forKey: .outerMm)
        pitch = try c.decode([Double].self, forKey: .pitch)
        twistDeg = try c.decode(Double.self, forKey: .twistDeg)
        plainRing = try c.decode(Bool.self, forKey: .plainRing)
        ringsSeen = try c.decode(Bool.self, forKey: .ringsSeen)
        // The shared check drops a damaged optional field instead of refusing the file.
        readAhead = (try? c.decodeIfPresent(Int.self, forKey: .readAhead)) ?? nil
        drive = (try? c.decodeIfPresent(String.self, forKey: .drive)) ?? nil
        measuredAt = (try? c.decodeIfPresent(String.self, forKey: .measuredAt)) ?? nil
        rmsDeg = (try? c.decodeIfPresent(Double.self, forKey: .rmsDeg)) ?? nil
    }

    public static func importing(_ data: Data) throws -> DiscProfile {
        guard data.count <= 65_536, let profile = try? JSONDecoder().decode(DiscProfile.self, from: data) else {
            // Say what is wrong when the file is a profile for another kind of disc.
            if data.count <= 65_536,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["version"] as? Int == 1, let format = object["format"] as? String,
               Format(rawValue: format) == nil {
                throw Invalid.unsupported
            }
            throw Invalid.notAProfile
        }
        return try profile.checked()
    }

    public func exported() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(checked())
    }

    // MARK: Measuring

    /// Burns on this drive lost the USB link near LBA 117888 while the pattern was written.
    public static func needsPlainRing(_ format: Format, drive: String?) -> Bool {
        format == .cd && (drive ?? "").range(of: "BP71N", options: .caseInsensitive) != nil
    }

    public static func measured(id: String = UUID().uuidString, name: String, format: Format, kind: String,
                                mediaId: String?, drive: String?, measuredAt: Date = Date(),
                                result: DiscTimingResult) throws -> DiscProfile {
        try DiscProfile(
            id: id, name: name, format: format, kind: kind, mediaId: mediaId ?? "", source: .measured,
            sectors: result.fit.sectors, innerMm: result.fit.inner, outerMm: result.fit.outer, pitch: result.fit.pitch,
            plainRing: needsPlainRing(format, drive: drive), drive: drive,
            measuredAt: measuredAt.formatted(.iso8601), rmsDeg: result.rmsDeg).checked().matchReadAhead()
    }

    /// One finished DVD-R reported TYG03 right after its burn and CMC MAG. AM3 after a reload.
    /// For these discs only the code of a blank counts. See `docs/STOCK_CALIBRATION.md`.
    static func codeNeedsBlank(_ kind: String) -> Bool { kind == "DVD-R" || kind == "DVD-RW" }

    /// The pack for a disc that was just measured. `blankCode` is the code from before this run's own
    /// burn, nil for a disc that was burned earlier. `again` is the pack that is measured again.
    /// The desktop app follows the same rule.
    public static func pack(for measurement: OpticalBurner.DiscMeasurement, blankCode: String?,
                            again: DiscProfile?) throws -> DiscProfile {
        let disc = measurement.disc
        var pack = try measured(name: "\(disc.kind) pack", format: disc.format, kind: disc.kind, mediaId: disc.mediaId,
                                drive: disc.drive, result: measurement.result)
        if codeNeedsBlank(disc.kind) {
            // Without a code the disc type decides, so the pack still fits its own blanks.
            pack.mediaId = again?.kind == disc.kind ? again?.mediaId ?? "" : blankCode ?? ""
        }
        // A code only suggests a product. A real CMCMAG BA5 disc is 47° from the one row with that code.
        if let product = try pack.productWithSameTrack() { pack.name = product.name }
        return pack
    }

    /// The only library product of this type whose track turns like this one. Other DVD-R products
    /// are more than 1,800° apart, and two discs of one product less than 1°.
    func productWithSameTrack(within degrees: Double = 30) throws -> DiscProfile? {
        let close = try Self.library.filter { try $0.kind == kind && trackGap(to: $0) <= degrees }
        return close.count == 1 ? close[0] : nil
    }

    /// Degrees that this track turns away from another. A constant turn between the two does not count.
    private func trackGap(to other: DiscProfile) throws -> Double {
        let own = try FittedSpiral.cached(fit), track = try FittedSpiral.cached(other.fit)
        let end = 0.93 * Double(min(sectors, other.sectors))
        let turns = (0...40).map { i in
            let sector = end * Double(i) / 40
            return (own.locate(sector: sector).theta - track.locate(sector: sector).theta) * 180 / .pi
        }
        return turns.max()! - turns.min()!
    }

    /// Finds a late drive without asking: a known product fits closely, but only after whole blocks are
    /// removed. Different products lie hundreds of degrees apart. The same steps as `matchReadAhead` in `discProfiles.ts`.
    func matchReadAhead() throws -> DiscProfile {
        guard format != .cd else { return self }
        let products = Self.library.filter { $0.kind == kind }
        func fits(_ pack: DiscProfile, within degrees: Double) throws -> Bool {
            try products.contains { try pack.trackGap(to: $0) <= degrees }
        }
        if try fits(self, within: 30) { return self }
        for blocks in 1...Self.maxReadAhead {
            let moved = try withReadAhead(blocks)
            if try fits(moved, within: 10) { return moved }
        }
        return self
    }

    /// The library product a picked pack came from, whatever its name, twist or drive delay is now.
    public var pickedProduct: DiscProfile? {
        guard source != .measured, var plain = try? withReadAhead(0) else { return nil }
        plain.twistDeg = 0
        return Self.library.first { product in
            product.kind == kind && product.sectors == sectors && ((try? plain.trackGap(to: product)) ?? .infinity) < 1
        }
    }

    // MARK: Library

    /// Published and measured products a person can pick instead of burning a test disc.
    public static let library: [DiscProfile] = discLibraryRows.map(\.profile).sorted {
        $0.name.compare($1.name, options: .caseInsensitive) == .orderedAscending
    }

    private static let hubCodes = Dictionary(uniqueKeysWithValues: discLibraryRows.map { ("library:\($0.slug)", $0.hub) })

    /// The code printed near the centre hole of a library product.
    public var hubCode: String? { Self.hubCodes[id].flatMap { $0.isEmpty ? nil : $0 } }

    /// Library products that share the inserted disc's code. More than one is normal.
    public static func library(kind: String, mediaId: String) -> [DiscProfile] {
        let code = lookupCode(mediaId, kind: kind)
        guard !code.isEmpty else { return [] }
        return library.filter { $0.kind == kind && lookupCode($0.mediaId, kind: kind) == code }
    }

    /// The products to choose from. A disc of a known kind leaves nothing for the type filter to do.
    public static func library(kind: String?, type: Format?, search: String = "") -> [DiscProfile] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return library.filter { product in
            guard kind.map({ $0 == product.kind }) ?? type.map({ $0 == product.format }) ?? true else { return false }
            guard !query.isEmpty else { return true }
            return [product.name, product.kind, product.mediaId, product.hubCode ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    /// Library products with the code of the disc in the drive. A finished DVD-R has no code to trust.
    public static func library(sharingCodeOf probe: DiscProbe?) -> [DiscProfile] {
        guard let probe, let kind = probe.recordableKind, let code = probe.mediaID,
              probe.isBlank || !codeNeedsBlank(kind) else { return [] }
        return library(kind: kind, mediaId: code)
    }

    /// `normalize` in `src/bd/mediaStock.ts`.
    private static func lookupCode(_ raw: String, kind: String) -> String {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if kind.hasPrefix("CD") {
            guard id.range(of: "^97[M:.][0-9]{2}[S:.][0-9]{2}F?$", options: .regularExpression) != nil else { return "" }
            return id.filter { ("0"..."9").contains($0) }
        }
        // An explicit nonzero revision stays significant.
        return id.replacingOccurrences(of: "[- /_]000?$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[- ./_]", with: "", options: .regularExpression)
    }

    /// A copy of a library product the person can rename and adjust.
    public func adopted(drive: String?, measuredAt: Date = Date()) -> DiscProfile {
        var copy = self
        copy.id = UUID().uuidString
        copy.plainRing = Self.needsPlainRing(format, drive: drive)
        copy.drive = drive
        // The date orders profiles, so the pack picked last comes first.
        copy.measuredAt = measuredAt.formatted(.iso8601)
        return copy
    }

    /// The person's own profiles for the inserted disc, most recent first. A different code is never offered.
    public static func matching(_ profiles: [DiscProfile], format: Format, kind: String? = nil,
                                mediaId: String? = nil) -> [DiscProfile] {
        profiles.filter { $0.fits(format: format, kind: kind, mediaId: mediaId) }
            .enumerated()
            .sorted { a, b in
                let (x, y) = (a.element.measuredAt ?? "", b.element.measuredAt ?? "")
                return x == y ? a.offset < b.offset : x > y
            }
            .map(\.element)
    }

    /// The drive always knows the type, so another type never fits. The code can be missing.
    func fits(format: Format, kind: String?, mediaId code: String?) -> Bool {
        guard self.format == format, kind == nil || kind == self.kind else { return false }
        guard let code, !code.isEmpty, !mediaId.isEmpty else { return true }
        func plain(_ text: String) -> String {
            String(text.uppercased().unicodeScalars.filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) })
        }
        return plain(mediaId) == plain(code)
    }

    // MARK: Setup rings

    /// Rings alone look the same with any track geometry, so they test contrast only.
    public static let setupRings: [ClosedRange<Double>] = [28...31, 36...39, 44...47, 52...55]

    /// The test image: four plain rings from the inner to the outer edge.
    public static func setupRingField(_ format: Format) -> HologramField {
        let rMin = format == .cd ? CD.innerRadiusMm : BD.innerRadiusMm, rMax = 58.0
        let bins = Int(((rMax - rMin) * 10).rounded())
        var field = HologramField.blank(radialBins: bins, angularBins: 1)
        field.rMinMm = rMin
        field.rMaxMm = rMax
        // Layer 0. Without it the Blu-ray writer draws every ring dark.
        field.cells = [solveGratingCell(targetPeriodUm: 1.19, brilliance: 1)]
        for i in 0..<bins {
            let r = rMin + (Double(i) + 0.5) / 10
            if setupRings.contains(where: { r >= $0.lowerBound && r < $0.upperBound }) {
                field.brightness[i] = 1
                field.layerIndex[i] = 0
            }
        }
        return field
    }
}

struct DiscLibraryRow: Sendable {
    let slug, kind, mediaId, hub: String
    let sectors: Int
    let inner, outer: Double
    let pitch: [Double]

    init(_ slug: String, _ kind: String, _ mediaId: String, _ hub: String, _ sectors: Int,
         _ inner: Double, _ outer: Double, _ pitch: [Double]) {
        self.slug = slug
        self.kind = kind
        self.mediaId = mediaId
        self.hub = hub
        self.sectors = sectors
        self.inner = inner
        self.outer = outer
        self.pitch = pitch
    }

    private var format: DiscProfile.Format { kind.hasPrefix("CD") ? .cd : kind.hasPrefix("DVD") ? .dvd : .bd }

    var profile: DiscProfile {
        DiscProfile(id: "library:\(slug)", name: name, format: format, kind: kind,
                    mediaId: mediaId, source: .library, sectors: sectors, innerMm: inner, outerMm: outer, pitch: pitch)
    }

    private static let names = [
        "maxell-cd-r-700": "Maxell CD-R 700 MB", "tyg03": "Maxell DVD-R 16× (TYG03)",
        "cmc1579": "CMC CD-R (CWLHT-1579)", "cmc1744": "CMC CD-R (CWLHT-1744)",
        "ime-bx6a031": "Verbatim BD-R (MK-BX6A031)",
    ]
    private static let words = [
        "cd": "CD", "dvd": "DVD", "bd": "BD", "mkm": "MKM", "ime": "IMe", "br3": "BR3", "rw": "RW", "r": "R", "azo": "AZO", "hp": "HP", "mrd": "MRD", "vpl": "VPL",
        "mcc": "MCC", "cmcmag": "CMC MAG",
    ]

    var name: String {
        if let name = Self.names[slug] { return name }
        let words = slug.split(separator: "-").map { part -> String in
            Self.words[String(part)] ?? part.prefix(1).uppercased() + String(part.dropFirst())
        }
        return words.joined(separator: " ")
            .replacingOccurrences(of: "\\b(CD|DVD) Plus (RW|R)\\b", with: "$1+$2", options: .regularExpression)
            .replacingOccurrences(of: "\\b(CD|DVD|BD) (RW|R)\\b", with: "$1-$2", options: .regularExpression)
    }
}
