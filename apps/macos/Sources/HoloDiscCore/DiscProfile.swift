import Foundation

/// One saved record per pack of discs. Port of `src/bd/discProfiles.ts`: the same JSON
/// keys, limits and messages, so a file from another platform means the same disc here.
///
/// A media code names a dye or a stamper family, not a pack. 97:26.66 covers three
/// products whose tracks differ by many turns. A code only suggests a profile.
public struct DiscProfile: Codable, Sendable, Hashable, Identifiable {
    public enum Format: String, Codable, Sendable, Hashable, CaseIterable {
        case cd = "cdr700", dvd = "dvdr"

        public init?(_ format: DiscFormat) {
            switch format {
            case .cdr700: self = .cd
            case .dvdr47: self = .dvd
            case .bdr25: return nil
            }
        }

        public var discFormat: DiscFormat { self == .cd ? .cdr700 : .dvdr47 }
        public var kinds: [String] { self == .cd ? ["CD-R", "CD-RW"] : ["DVD-R", "DVD+R", "DVD-RW", "DVD+RW"] }
        var sectorLengthMm: Double { self == .cd ? 16 : 38688 * 0.0001333 }
    }

    public enum Source: String, Codable, Sendable, Hashable { case measured, library }

    public private(set) var version = 1
    public var id: String
    /// What the person calls the pack.
    public var name: String
    public var format: Format
    /// CD-R, CD-RW, DVD-R or DVD+R.
    public var kind: String
    /// ATIP or DVD manufacturer code. Empty when the drive reports none.
    public var mediaId: String
    public var source: Source
    public var sectors: Int
    public var innerMm: Double
    public var outerMm: Double
    public var pitch: [Double]
    /// Extra rotation at the outer edge compared with the inner edge.
    public var twistDeg: Double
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
        guard (format == .cd ? 250_000...420_000 : 2_200_000...2_400_000).contains(sectors) else {
            throw Invalid(reason: "The disc length is out of range.")
        }
        guard pitch.count == 3, pitch.allSatisfy({ (-0.05...0.05).contains($0) }) else {
            throw Invalid(reason: "The track spacing is out of range.")
        }
        var clean = self
        clean.name = trimmed
        if let drive, drive.isEmpty || !fits(drive, 80) { clean.drive = nil }
        if let measuredAt, measuredAt.isEmpty || !fits(measuredAt, 40) { clean.measuredAt = nil }
        if let rmsDeg, !(0...10).contains(rmsDeg) { clean.rmsDeg = nil }
        _ = try FittedSpiral(clean.fit, steps: 64)
        return clean
    }

    /// The geometry every encoder reads.
    public var fit: SpiralFit {
        SpiralFit(format: format.discFormat, sectors: sectors, sectorLengthMm: format.sectorLengthMm,
                  inner: innerMm, outer: outerMm, pitch: pitch, correctionDegPerMm: twistDeg / (outerMm - innerMm))
    }

    // MARK: JSON

    private enum CodingKeys: String, CodingKey {
        case version, id, name, format, kind, mediaId, source, sectors, innerMm, outerMm, pitch, twistDeg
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
            measuredAt: measuredAt.formatted(.iso8601), rmsDeg: result.rmsDeg).checked()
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
        let rMin = format == .cd ? CD.innerRadiusMm : DVD.innerRadiusMm, rMax = 58.0
        let bins = Int(((rMax - rMin) * 10).rounded())
        var field = HologramField.blank(radialBins: bins, angularBins: 1)
        field.rMinMm = rMin
        field.rMaxMm = rMax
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

    var profile: DiscProfile {
        DiscProfile(id: "library:\(slug)", name: name, format: kind.hasPrefix("CD") ? .cd : .dvd, kind: kind,
                    mediaId: mediaId, source: .library, sectors: sectors, innerMm: inner, outerMm: outer, pitch: pitch)
    }

    private static let names = [
        "maxell-cd-r-700": "Maxell CD-R 700 MB", "tyg03": "Maxell DVD-R 16× (TYG03)",
        "cmc1579": "CMC CD-R (CWLHT-1579)", "cmc1744": "CMC CD-R (CWLHT-1744)",
    ]
    private static let words = [
        "cd": "CD", "dvd": "DVD", "rw": "RW", "r": "R", "azo": "AZO", "hp": "HP", "mrd": "MRD", "vpl": "VPL",
        "mcc": "MCC", "cmcmag": "CMC MAG",
    ]

    var name: String {
        if let name = Self.names[slug] { return name }
        let words = slug.split(separator: "-").map { part -> String in
            Self.words[String(part)] ?? part.prefix(1).uppercased() + String(part.dropFirst())
        }
        return words.joined(separator: " ")
            .replacingOccurrences(of: "\\b(CD|DVD) Plus (RW|R)\\b", with: "$1+$2", options: .regularExpression)
            .replacingOccurrences(of: "\\b(CD|DVD) (RW|R)\\b", with: "$1-$2", options: .regularExpression)
    }
}
