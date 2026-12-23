import Foundation
import IOKit

/// Why a drive has no blank disc to offer. The app shows each case in its own way:
/// an empty drive is a normal state, not a problem.
public enum DriveIssue: Equatable, Sendable {
    case empty
    /// macOS has mounted the disc, so the drive can't be asked about it. Only a disc with data mounts.
    case finishedDisc
    /// The drive still reads the disc.
    case starting
    case problem(String)

    public static let finishedDiscText = "Finished disc"
    public static let trayOpenText = "Tray open · insert a blank disc"

    /// The line to show for a failed probe.
    public static func text(for error: Error) -> String {
        if (error as? BurnError)?.isMountedDisc == true { return finishedDiscText }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// `text` is the last line about the drive. Nil when it has not said anything yet.
    public init(_ text: String?) {
        let lower = text?.lowercased() ?? ""
        if text == Self.finishedDiscText { self = .finishedDisc }
        else if lower.isEmpty || text == Self.trayOpenText
            || lower.contains("medium not present") || lower.contains("no medium") { self = .empty }
        else if lower.contains("becoming ready") { self = .starting }
        else { self = .problem(text ?? "") }
    }
}

extension BurnError {
    /// `ObtainExclusiveAccess` answers "busy" only while the disc is mounted (SCSITaskLib.h).
    /// Another app that holds the drive gives `kIOReturnExclusiveAccess`.
    var isMountedDisc: Bool { self == .openFailed(kIOReturnBusy) }
}
