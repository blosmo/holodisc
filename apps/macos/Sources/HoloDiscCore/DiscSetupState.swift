/// What a person can do now in disc setup. The disc in the drive decides, so nobody has to choose a method.
/// The same rules as `setupState` in `desktop/src/lib/discSetup.ts`.
public enum DiscSetupState: Sendable, Hashable, CaseIterable {
    case noDrive, checking, empty, blank, finished, list, other, problem

    /// `issue` is what the drive said when it gave no `probe`. `ready` lists the disc types to measure.
    public init(hasDrive: Bool, isChecking: Bool, probe: DiscProbe?, issue: DriveIssue = .empty,
                ready: Set<DiscProfile.Format> = DiscProfile.Format.measurementReady) {
        self = if isChecking { .checking }
            else if !hasDrive { .noDrive }
            else if let probe { Self.state(of: probe, ready: ready) }
            else {
                switch issue {
                case .empty: .empty
                case .starting: .checking
                case .finishedDisc: .finished
                case .problem: .problem
                }
            }
    }

    private static func state(of probe: DiscProbe, ready: Set<DiscProfile.Format>) -> DiscSetupState {
        if probe.profile == 0 { return .empty }
        guard let format = DiscProfile.Format(setup: probe) else { return .other }
        if !ready.contains(format) { return .list }
        if !probe.isBlank { return .finished }
        return probe.ready ? .blank : .problem
    }

    /// True while only a new drive or a new disc can help. Setup then looks again by itself.
    public var waitsForDisc: Bool { self == .noDrive || self == .empty }
}

extension DiscProfile.Format {
    /// The disc type setup works with. A closed disc can answer as CD-ROM (0x08), DVD-ROM (0x10) or BD-ROM (0x40).
    public init?(setup probe: DiscProbe) {
        switch probe.profile {
        case 0x08: self = .cd
        case 0x10: self = .dvd
        case 0x40...0x42: self = .bd
        default:
            // A rewritable Blu-ray uses another recording layer, so no pack can describe it.
            if probe.isCD { self = .cd } else if probe.isDVDR { self = .dvd } else { return nil }
        }
    }
}

extension DiscProfile {
    /// The pack's name, with a number when the person already has one like it.
    public static func packName(_ base: String, taken: [String]) -> String {
        let used = Set(taken.map { $0.lowercased() })
        var name = base
        var number = 2
        while used.contains(name.lowercased()) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }
}
