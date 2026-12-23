import Foundation

/// A drive answers wrongly for a few seconds after a disc goes in. The disc counts as settled
/// when its media node has stayed the same for five seconds. Until then, send no command.
///
/// Only disc setup waits. Another burn or check must not get slower, and it reads the disc again
/// before it writes anything.
struct MediaSettle: Sendable {
    let requiredSeconds: TimeInterval

    private struct Node: Hashable {
        let drive: UInt64
        let bsdName: String?
    }

    private var node: Node?
    private var since: TimeInterval = 0

    init(requiredSeconds: TimeInterval = 5) { self.requiredSeconds = requiredSeconds }

    /// Call with every look at the drive list. `now` is a monotonic time in seconds.
    /// True when the disc in `drive` may be queried. Virtual drives and empty trays never wait.
    mutating func isSettled(_ drive: OpticalDrive, at now: TimeInterval) -> Bool {
        let current = Node(drive: drive.id, bsdName: drive.bsdName)
        if current != node {
            node = current
            since = now
        }
        guard !drive.isVirtual, drive.bsdName != nil else { return true }
        return now - since >= requiredSeconds
    }
}
