/// Which drive the app uses while drives come and go.
///
/// Some USB drives drop off the bus for a moment when they go to rest, and come back under a new
/// ID. The app then takes the same drive again, but only when there is no doubt which one it is:
/// one attached drive with that vendor and product, which was not there beside the lost one.
/// It never moves from a dry run that a person chose to a real drive.
public struct DriveSelection: Sendable {
    private struct Lost {
        let drive: OpticalDrive
        let others: Set<UInt64>
    }

    private var lost: Lost?

    public init() {}

    /// A person picked a drive or started a burn, so an earlier drive is not wanted any more.
    public mutating func settle() { lost = nil }

    /// `known` is the drive list from the look before. `dropped` is true when the real drive in use
    /// went away, also when it is back already.
    public mutating func update(_ previous: OpticalDrive?, found: [OpticalDrive], known: [OpticalDrive],
                                format: DiscFormat) -> (drive: OpticalDrive, dropped: Bool) {
        let drive = OpticalDrive.selection(in: found, previous: previous, format: format)
        guard drive.isVirtual else {
            lost = nil
            return (drive, false)
        }
        var dropped = false
        if let previous, !previous.isVirtual {
            lost = Lost(drive: previous, others: Set(known.map(\.id)).union([previous.id]))
            dropped = true
        }
        guard let lost else { return (drive, dropped) }
        let same = found.filter { !$0.isVirtual && $0.vendor == lost.drive.vendor && $0.product == lost.drive.product }
        guard same.count == 1, let back = same.first, !lost.others.contains(back.id) else { return (drive, dropped) }
        self.lost = nil
        return (back, dropped)
    }
}
