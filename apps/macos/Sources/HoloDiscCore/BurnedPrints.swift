import Foundation

/// What a print check needs from a finished burn: a small copy of the picture and the pack it was
/// made for. Both stay on this Mac, and burn reports leave them out. The same data as `Print` in
/// `desktop/src/lib/printCheck.ts`.
public struct BurnedPrint: Codable, Sendable, Equatable, Identifiable {
    /// Rings from the hub out, and steps around the disc.
    public static let rings = 100, steps = 360
    static let innerMm = 24.0, outerMm = 58.0

    /// The burn in the history.
    public let id: UUID
    public let pack: DiscProfile
    /// One byte per cell.
    public let picture: Data
    /// Missing on copies from before 2.3.5, when DVDs printed mirrored.
    private let clockwise: Bool?

    /// Nil when there is nothing to compare: no pack, or an empty picture.
    public init?(id: UUID, writer: HybridISOWriter) {
        guard let pack = writer.discProfile, pack.format.discFormat == writer.project.discFormat else { return nil }
        self.init(id: id, pack: pack, field: writer.field, map: writer.plan.radialMap)
    }

    init?(id: UUID, pack: DiscProfile, field: HologramField, map: DiscRadialMap) {
        let picture = Self.picture(field, on: map.previewFieldRadii(field), printed: map.hologramRadiusMm)
        guard picture.contains(where: { $0 > 12 }) else { return nil }
        self.id = id
        self.pack = pack
        self.picture = picture
        clockwise = true
    }

    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        id = try saved.decode(UUID.self, forKey: .id)
        pack = try saved.decode(DiscProfile.self, forKey: .pack)
        let kept = [UInt8](try saved.decode(Data.self, forKey: .picture))
        let mirrored = try pack.format == .dvd && saved.decodeIfPresent(Bool.self, forKey: .clockwise) != true
        picture = !mirrored ? Data(kept) : Data(stride(from: 0, to: kept.count, by: Self.steps).flatMap {
            kept[$0..<min($0 + Self.steps, kept.count)].reversed()
        })
        clockwise = true
    }

    /// The same averages as `printReference` in `printCheck.ts`. A short burn squeezes the design
    /// into its band, so `radii` says where the first and last row of the field land on the disc.
    static func picture(_ field: HologramField, on radii: ClosedRange<Double>, printed: ClosedRange<Double>) -> Data {
        let per = 4, span = radii.upperBound - radii.lowerBound
        var sums = [Float](repeating: 0, count: rings * steps)
        guard span > 0, field.radialBins > 0, field.angularBins > 0,
              field.brightness.count >= field.radialBins * field.angularBins else { return Data(count: sums.count) }
        let columns = (0..<steps * per).map { Int((Double($0) + 0.5) / Double(steps * per) * Double(field.angularBins)) }
        for r in 0..<rings * per {
            let mm = innerMm + (Double(r) + 0.5) / Double(rings * per) * (outerMm - innerMm)
            let row = Int(((mm - radii.lowerBound) / span * Double(field.radialBins)).rounded(.down))
            guard printed.contains(mm), (0..<field.radialBins).contains(row) else { continue }
            for t in 0..<steps * per {
                let value = field.brightness[row * field.angularBins + columns[t]]
                if value.isFinite { sums[r / per * steps + t / per] += value }
            }
        }
        return Data(sums.map { UInt8((255 * max(0, min(1, $0 / Float(per * per)))).rounded()) })
    }

    var isValid: Bool { picture.count == Self.rings * Self.steps && (try? pack.checked()) != nil }
}

/// The last burns that can be checked, newest first. About 48 kB each.
public struct BurnedPrints: Sendable {
    public static let limit = 10
    public private(set) var prints: [BurnedPrint] = []

    public init(data: Data? = nil) {
        guard let data, let saved = try? JSONDecoder().decode([Lossy].self, from: data) else { return }
        prints = Array(saved.compactMap(\.value).filter(\.isValid).prefix(Self.limit))
    }

    /// Nil when nothing is kept, so that the stored copy goes away too.
    public var data: Data? { prints.isEmpty ? nil : try? JSONEncoder().encode(prints) }

    public subscript(id: UUID?) -> BurnedPrint? { prints.first { $0.id == id } }

    public mutating func keep(_ print: BurnedPrint) {
        prints = Array(([print] + prints.filter { $0.id != print.id }).prefix(Self.limit))
    }

    /// Drops the copies of burns that left the history.
    public mutating func forget(except kept: some Sequence<UUID>) {
        let kept = Set(kept)
        prints.removeAll { !kept.contains($0.id) }
    }

    /// One damaged record must not hide the others.
    private struct Lossy: Decodable {
        let value: BurnedPrint?
        init(from decoder: Decoder) throws { value = try? BurnedPrint(from: decoder) }
    }
}
