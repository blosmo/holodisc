/// What a person can do now in disc setup. The disc in the drive decides, so nobody has to choose a method.
/// The same rules as `setupState` in `desktop/src/lib/discSetup.ts`.
public enum DiscSetupState: Sendable, Hashable, CaseIterable {
    case noDrive, checking, empty, blank, finished, dvd, other, problem

    /// `issue` is what the drive said when it gave no `probe`.
    public init(hasDrive: Bool, isChecking: Bool, probe: DiscProbe?, issue: DriveIssue = .empty) {
        self = if isChecking { .checking }
            else if !hasDrive { .noDrive }
            else if let probe { Self.state(of: probe) }
            else {
                switch issue {
                case .empty: .empty
                case .starting: .checking
                case .finishedDisc: .finished
                case .problem: .problem
                }
            }
    }

    private static func state(of probe: DiscProbe) -> DiscSetupState {
        if probe.profile == 0 { return .empty }
        // A closed disc can answer as CD-ROM (0x08) or DVD-ROM (0x10).
        let isCD = probe.isCD || probe.profile == 0x08
        if !isCD, !probe.isDVDR, probe.profile != 0x10 { return .other }
        if !isCD, !dvdTimingReady { return .dvd }
        if !probe.isBlank { return .finished }
        return probe.ready ? .blank : .problem
    }

    /// True while only a new drive or a new disc can help. Setup then looks again by itself.
    public var waitsForDisc: Bool { self == .noDrive || self == .empty }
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
