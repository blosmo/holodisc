import Foundation
import os

/// The person's saved packs, and the one they used last for each disc type. The JSON has the
/// same shape as `ProfileStore` in the desktop app. The app decides where to keep `data`.
public struct DiscProfileStore: Sendable, Equatable {
    public static let limit = 200
    public private(set) var profiles: [DiscProfile] = []
    private var chosen: [String: String] = [:]

    public init(data: Data? = nil) {
        guard let data, let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        var ids: Set<String> = []
        // One damaged record must not hide the others.
        profiles = Array(stored.profiles.compactMap(\.value).filter { ids.insert($0.id).inserted }.prefix(Self.limit))
        for (format, id) in stored.chosen?.values ?? [:]
        where profiles.contains(where: { $0.id == id && $0.format.rawValue == format }) {
            chosen[format] = id
        }
    }

    public var data: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(Record(profiles: profiles, chosen: chosen))) ?? Data()
    }

    // MARK: Changes

    /// Add or replace a profile and use it for the next burn of its type.
    @discardableResult
    public mutating func save(_ profile: DiscProfile) throws -> DiscProfile {
        let checked = try update(profile)
        chosen[checked.format.rawValue] = checked.id
        return checked
    }

    /// Add or replace a profile. The one in use stays the same.
    @discardableResult
    public mutating func update(_ profile: DiscProfile) throws -> DiscProfile {
        let checked = try profile.checked()
        if let index = profiles.firstIndex(where: { $0.id == checked.id }) {
            profiles[index] = checked
            // A pack measured again can turn out to be another type of disc.
            chosen = chosen.filter { $0.value != checked.id || $0.key == checked.format.rawValue }
        } else {
            guard profiles.count < Self.limit else {
                throw DiscProfile.Invalid(reason: "Delete a pack first. HoloDisc keeps up to \(Self.limit).")
            }
            profiles.append(checked)
        }
        return checked
    }

    public mutating func delete(_ id: String) {
        profiles.removeAll { $0.id == id }
        chosen = chosen.filter { $0.value != id }
    }

    /// Nil means "None": the old geometry and symbols.
    public mutating func choose(_ id: String?, for format: DiscProfile.Format) {
        guard let id else { chosen[format.rawValue] = nil; return }
        guard profiles.contains(where: { $0.id == id && $0.format == format }) else { return }
        chosen[format.rawValue] = id
    }

    // MARK: Reading

    /// The profile used last for this type, whatever disc is in the drive.
    public func chosen(for format: DiscProfile.Format) -> DiscProfile? {
        chosen[format.rawValue].flatMap { id in profiles.first { $0.id == id } }
    }

    /// The person's profiles for the inserted disc, most recent first.
    public func matching(_ format: DiscProfile.Format, probe: DiscProbe?) -> [DiscProfile] {
        DiscProfile.matching(profiles, format: format, kind: probe?.recordableKind, mediaId: probe?.mediaID)
    }

    /// The profile for the next burn. A disc with a different code never uses the last one.
    public func active(for format: DiscProfile.Format, probe: DiscProbe?) -> DiscProfile? {
        guard let profile = chosen(for: format), profile.fits(probe) else { return nil }
        return profile
    }

    // MARK: Storage

    private struct Record: Encodable {
        let profiles: [DiscProfile]
        let chosen: [String: String]
    }

    private struct Stored: Decodable {
        let profiles: [Lossy]
        let chosen: Chosen?
    }

    private struct Lossy: Decodable {
        let value: DiscProfile?
        init(from decoder: Decoder) throws { value = try? DiscProfile(from: decoder).checked() }
    }

    /// A damaged choice must not hide the profiles.
    private struct Chosen: Decodable {
        let values: [String: String]
        init(from decoder: Decoder) throws {
            values = ((try? [String: String?](from: decoder)) ?? [:]).compactMapValues { $0 }
        }
    }
}

extension DiscProfile {
    /// False when the drive says the disc is another type or has another code.
    public func fits(_ probe: DiscProbe?) -> Bool {
        fits(format: format, kind: probe?.recordableKind, mediaId: probe?.mediaID)
    }
}

extension FittedSpiral {
    private static let recent = OSAllocatedUnfairLock(initialState: [SpiralFit: FittedSpiral]())

    /// Building a spiral takes a moment, and the burn sheet asks for the same one many times.
    static func cached(_ fit: SpiralFit) throws -> FittedSpiral {
        if let known = recent.withLock({ $0[fit] }) { return known }
        let spiral = try FittedSpiral(fit)
        recent.withLock {
            if $0.count >= 4 { $0.removeAll() }
            $0[fit] = spiral
        }
        return spiral
    }
}

extension DiscProject {
    private func geometry(_ profile: DiscProfile?) -> (cd: CD.Calibration, track: FittedSpiral?) {
        guard let profile, profile.format.discFormat == discFormat, let spiral = try? FittedSpiral.cached(profile.fit) else {
            return (CD.nominalCalibration, nil)
        }
        return profile.format == .cd
            ? (CD.Calibration(spiral: spiral, plainRing: profile.plainRing), nil)
            : (CD.nominalCalibration, spiral)
    }

    /// A measured disc with full coverage: every part of the design lands on its own physical radius.
    func drawsTrueSize(_ profile: DiscProfile?) -> Bool {
        discSpan == .full && profile?.format.discFormat == discFormat
    }

    /// The size a burn has on the person's own disc.
    public func discClusters(activeOuterRadiusMm: Double? = nil, discProfile: DiscProfile?) -> Int {
        let geometry = geometry(discProfile)
        return discClusters(activeOuterRadiusMm: activeOuterRadiusMm, cdCalibration: geometry.cd, trackSpiral: geometry.track)
    }

    public func radialMap(activeOuterRadiusMm: Double? = nil, discProfile: DiscProfile?) -> DiscRadialMap {
        let geometry = geometry(discProfile)
        return radialMap(activeOuterRadiusMm: activeOuterRadiusMm, cdCalibration: geometry.cd, trackSpiral: geometry.track,
                         exactRadii: drawsTrueSize(discProfile))
    }
}
