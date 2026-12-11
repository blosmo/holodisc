import Foundation
#if canImport(ActivityKit) && compiler(>=6.4.2)
import ActivityKit
#endif

// MARK: - Platform-Neutral Burn Live Snapshot

/// Normalized, Sendable snapshot of an active or terminal BD-R burn used by
/// native macOS ActivityKit Live Activities, the Menu Bar live monitor,
/// the Dock tile progress overlay, and native UserNotifications.
public struct BurnLiveSnapshot: Sendable, Equatable, Codable {
    public var projectTitle: String
    public var driveName: String
    public var isVirtual: Bool
    public var speedLabel: String
    public var stageLabel: String
    public var isPreparing: Bool
    public var isTerminal: Bool
    public var isCompleted: Bool
    public var isFailed: Bool
    public var isCancelled: Bool
    public var fraction: Double
    public var clustersWritten: Int
    public var totalClusters: Int
    public var radiusMm: Double
    public var throughputMBs: Double
    public var elapsedSeconds: Double
    public var estimatedRemainingSeconds: Double?
    public var startedAt: Date
    public var estimatedEndDate: Date?
    public var errorMessage: String?

    public init(
        projectTitle: String,
        driveName: String,
        isVirtual: Bool,
        speedLabel: String,
        stageLabel: String,
        isPreparing: Bool = false,
        isTerminal: Bool = false,
        isCompleted: Bool = false,
        isFailed: Bool = false,
        isCancelled: Bool = false,
        fraction: Double = 0,
        clustersWritten: Int = 0,
        totalClusters: Int = 0,
        radiusMm: Double = BD.innerRadiusMm,
        throughputMBs: Double = 0,
        elapsedSeconds: Double = 0,
        estimatedRemainingSeconds: Double? = nil,
        startedAt: Date = Date(),
        estimatedEndDate: Date? = nil,
        errorMessage: String? = nil
    ) {
        self.projectTitle = projectTitle
        self.driveName = driveName
        self.isVirtual = isVirtual
        self.speedLabel = speedLabel
        self.stageLabel = stageLabel
        self.isPreparing = isPreparing
        self.isTerminal = isTerminal
        self.isCompleted = isCompleted
        self.isFailed = isFailed
        self.isCancelled = isCancelled
        self.fraction = min(1, max(0, fraction))
        self.clustersWritten = max(0, clustersWritten)
        self.totalClusters = max(0, totalClusters)
        self.radiusMm = radiusMm
        self.throughputMBs = max(0, throughputMBs)
        self.elapsedSeconds = max(0, elapsedSeconds)
        self.estimatedRemainingSeconds = estimatedRemainingSeconds
        self.startedAt = startedAt
        self.estimatedEndDate = estimatedEndDate
        self.errorMessage = errorMessage
    }

    public var percent: Int {
        Int((min(1, max(0, fraction)) * 100).rounded())
    }

    /// Builds a live snapshot from `BurnProgress` and wall-clock reference `now`.
    public static func from(
        progress: BurnProgress?,
        projectTitle: String,
        driveName: String,
        isVirtual: Bool,
        speedLabel: String,
        isPreparing: Bool,
        startedAt: Date,
        initialEstimatedSeconds: Double?,
        now: Date = Date()
    ) -> BurnLiveSnapshot {
        let title = projectTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled Disc" : projectTitle

        guard let p = progress else {
            let elapsed = max(0, now.timeIntervalSince(startedAt))
            let rem = initialEstimatedSeconds.map { max(1, $0 - elapsed) }
            let end = rem.map { now.addingTimeInterval($0) }
            return BurnLiveSnapshot(
                projectTitle: title,
                driveName: driveName,
                isVirtual: isVirtual,
                speedLabel: speedLabel,
                stageLabel: isPreparing ? "Preparing Disc" : "Starting",
                isPreparing: isPreparing,
                fraction: 0,
                elapsedSeconds: elapsed,
                estimatedRemainingSeconds: rem,
                startedAt: startedAt,
                estimatedEndDate: end
            )
        }

        let stageLabel: String
        var isCompleted = false
        var isFailed = false
        var isCancelled = false
        var errorMessage: String?

        switch p.stage {
        case .probing: stageLabel = "Probing Drive"
        case .settingSpeed: stageLabel = "Setting \(speedLabel)"
        case .calibrating: stageLabel = "Calibrating Laser"
        case .writing: stageLabel = isVirtual ? "Dry-Run Writing" : "Burning"
        case .synchronizing: stageLabel = "Syncing Buffer"
        case .closingTrack: stageLabel = "Closing Track"
        case .finalizing: stageLabel = "Finalizing Disc"
        case .completed:
            stageLabel = isVirtual ? "Dry-Run Complete" : "Burn Complete"
            isCompleted = true
        case .cancelled:
            stageLabel = "Cancelled"
            isCancelled = true
        case .failed(let msg):
            stageLabel = "Burn Failed"
            isFailed = true
            errorMessage = msg
        }

        let liveElapsed = p.elapsedSeconds > 0 ? p.elapsedSeconds : max(0, now.timeIntervalSince(startedAt))
        let remaining: Double?
        if p.stage.isTerminal {
            remaining = isCompleted ? 0 : nil
        } else if let tracked = p.estimatedRemainingSeconds, tracked.isFinite {
            remaining = max(0, tracked)
        } else if let fallback = initialEstimatedSeconds, fallback.isFinite {
            remaining = max(1, fallback - liveElapsed)
        } else {
            remaining = nil
        }
        let endDate = remaining.flatMap { rem -> Date? in
            guard !p.stage.isTerminal, rem > 0 else { return nil }
            return now.addingTimeInterval(rem)
        }

        return BurnLiveSnapshot(
            projectTitle: title,
            driveName: driveName,
            isVirtual: isVirtual,
            speedLabel: speedLabel,
            stageLabel: stageLabel,
            isPreparing: false,
            isTerminal: p.stage.isTerminal,
            isCompleted: isCompleted,
            isFailed: isFailed,
            isCancelled: isCancelled,
            fraction: isCompleted ? 1.0 : p.fraction,
            clustersWritten: p.clustersWritten,
            totalClusters: p.totalClusters,
            radiusMm: p.radiusMm,
            throughputMBs: p.recentThroughputMBs > 0 ? p.recentThroughputMBs : p.throughputMBs,
            elapsedSeconds: liveElapsed,
            estimatedRemainingSeconds: remaining,
            startedAt: startedAt,
            estimatedEndDate: endDate,
            errorMessage: errorMessage
        )
    }
}

// MARK: - Formatting & Notification Copy

public struct BurnNotificationPayload: Sendable, Equatable {
    public var identifier: String
    public var title: String
    public var subtitle: String
    public var body: String
    public var categoryIdentifier: String
    public var isSuccess: Bool

    public init(
        identifier: String,
        title: String,
        subtitle: String,
        body: String,
        categoryIdentifier: String,
        isSuccess: Bool
    ) {
        self.identifier = identifier
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.categoryIdentifier = categoryIdentifier
        self.isSuccess = isSuccess
    }
}

public enum BurnLiveActivityFormatter {
    public static let burnCompleteCategoryID = "org.holodisc.notification.burnComplete"
    public static let burnAlertCategoryID = "org.holodisc.notification.burnAlert"
    public static let ejectActionID = "org.holodisc.action.ejectDisc"
    public static let openMonitorActionID = "org.holodisc.action.openBurnMonitor"

    /// Compact remaining duration for tight Menu Bar & Dynamic Island trailing slots:
    /// `"<1m"`, `"19m"`, `"1h 12m"`.
    public static func compactRemaining(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "…" }
        if seconds < 60 { return "\(max(1, Int(seconds.rounded())))s" }
        let totalMinutes = Int((seconds / 60).rounded())
        if totalMinutes < 60 { return "\(totalMinutes)m" }
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    /// Concise Menu Bar pill label showing progress and remaining ETA (or elapsed duration).
    public static func menuBarLabel(for snapshot: BurnLiveSnapshot) -> String {
        if snapshot.isCompleted {
            return "Done · \(BurnETATracker.formatElapsed(snapshot.elapsedSeconds))"
        }
        if snapshot.isFailed { return "Burn Failed" }
        if snapshot.isCancelled { return "Cancelled" }
        if snapshot.isPreparing || snapshot.clustersWritten == 0 {
            if let rem = snapshot.estimatedRemainingSeconds, rem > 0 {
                return "\(snapshot.stageLabel) · ~\(compactRemaining(rem))"
            }
            return snapshot.stageLabel
        }
        if let rem = snapshot.estimatedRemainingSeconds, rem > 0 {
            return "\(snapshot.percent)% · \(compactRemaining(rem)) left"
        }
        return "\(snapshot.percent)% · \(BurnETATracker.formatElapsed(snapshot.elapsedSeconds))"
    }

    /// Wall-clock completion estimate string (e.g. `"Finishes ~7:24 PM"`).
    public static func finishClockLabel(for endDate: Date?, locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
        guard let endDate else { return nil }
        let fmt = DateFormatter()
        fmt.locale = locale
        fmt.timeZone = timeZone
        fmt.dateStyle = .none
        fmt.timeStyle = .short
        return "ETA \(fmt.string(from: endDate))"
    }

    /// Decides whether an ActivityKit push/update should fire now (always on stage/terminal transitions,
    /// otherwise throttled to `minIntervalSeconds` so `chronod` isn't flooded).
    public static func shouldPublishActivityUpdate(
        previous: BurnLiveSnapshot?,
        next: BurnLiveSnapshot,
        lastPublishedAt: Date?,
        now: Date = Date(),
        minIntervalSeconds: TimeInterval = 1.5
    ) -> Bool {
        guard let previous, let lastPublishedAt else { return true }
        if previous.stageLabel != next.stageLabel || previous.isTerminal != next.isTerminal {
            return true
        }
        if next.isTerminal { return true }
        return now.timeIntervalSince(lastPublishedAt) >= minIntervalSeconds
    }

    /// Builds the native macOS notification payload for a terminal burn state.
    public static func terminalNotification(for snapshot: BurnLiveSnapshot) -> BurnNotificationPayload? {
        guard snapshot.isTerminal else { return nil }
        let elapsed = BurnETATracker.formatElapsed(snapshot.elapsedSeconds)
        if snapshot.isCompleted {
            let title = snapshot.isVirtual ? "Virtual Dry-Run Complete" : "HoloDisc Burn Complete"
            let subtitle = "\(snapshot.projectTitle) · \(elapsed)"
            let body = snapshot.isVirtual
                ? "Simulated \(snapshot.speedLabel) burn finished in \(elapsed)."
                : "Finished \(snapshot.speedLabel) BD-R burn on \(snapshot.driveName) in \(elapsed). Ready to view under a single-LED point light."
            return BurnNotificationPayload(
                identifier: "holodisc-burn-complete-\(Int(snapshot.startedAt.timeIntervalSince1970))",
                title: title,
                subtitle: subtitle,
                body: body,
                categoryIdentifier: snapshot.isVirtual ? burnAlertCategoryID : burnCompleteCategoryID,
                isSuccess: true
            )
        }
        if snapshot.isFailed {
            let detail = snapshot.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "The drive reported an error."
            return BurnNotificationPayload(
                identifier: "holodisc-burn-failed-\(Int(snapshot.startedAt.timeIntervalSince1970))",
                title: "HoloDisc Burn Failed",
                subtitle: "\(snapshot.projectTitle) · \(snapshot.percent)% (\(elapsed))",
                body: detail,
                categoryIdentifier: burnAlertCategoryID,
                isSuccess: false
            )
        }
        if snapshot.isCancelled {
            return BurnNotificationPayload(
                identifier: "holodisc-burn-cancelled-\(Int(snapshot.startedAt.timeIntervalSince1970))",
                title: "HoloDisc Burn Cancelled",
                subtitle: "\(snapshot.projectTitle) · \(elapsed)",
                body: "Stopped at \(snapshot.percent)% (r = \(String(format: "%.1f", snapshot.radiusMm)) mm).",
                categoryIdentifier: burnAlertCategoryID,
                isSuccess: false
            )
        }
        return nil
    }
}

// MARK: - Native macOS 27.3+ ActivityKit Attributes

#if canImport(ActivityKit) && compiler(>=6.4.2)
@available(macOS 27.3, iOS 16.1, *)
public struct BurnActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var stageLabel: String
        public var isTerminal: Bool
        public var isCompleted: Bool
        public var isFailed: Bool
        public var fraction: Double
        public var clustersWritten: Int
        public var totalClusters: Int
        public var radiusMm: Double
        public var throughputMBs: Double
        public var elapsedSeconds: Double
        public var estimatedRemainingSeconds: Double?
        public var estimatedEndDate: Date?
        public var errorMessage: String?

        public init(from snapshot: BurnLiveSnapshot) {
            self.stageLabel = snapshot.stageLabel
            self.isTerminal = snapshot.isTerminal
            self.isCompleted = snapshot.isCompleted
            self.isFailed = snapshot.isFailed
            self.fraction = snapshot.fraction
            self.clustersWritten = snapshot.clustersWritten
            self.totalClusters = snapshot.totalClusters
            self.radiusMm = snapshot.radiusMm
            self.throughputMBs = snapshot.throughputMBs
            self.elapsedSeconds = snapshot.elapsedSeconds
            self.estimatedRemainingSeconds = snapshot.estimatedRemainingSeconds
            self.estimatedEndDate = snapshot.estimatedEndDate
            self.errorMessage = snapshot.errorMessage
        }

        public var percent: Int {
            Int((min(1, max(0, fraction)) * 100).rounded())
        }
    }

    public var projectTitle: String
    public var driveName: String
    public var isVirtual: Bool
    public var speedLabel: String
    public var startedAt: Date

    public init(from snapshot: BurnLiveSnapshot) {
        self.projectTitle = snapshot.projectTitle
        self.driveName = snapshot.driveName
        self.isVirtual = snapshot.isVirtual
        self.speedLabel = snapshot.speedLabel
        self.startedAt = snapshot.startedAt
    }
}
#endif
