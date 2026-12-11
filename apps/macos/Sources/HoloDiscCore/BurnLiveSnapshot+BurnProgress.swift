import Foundation
@_exported import HoloDiscLiveActivityModel

extension BurnLiveSnapshot {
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
                radiusMm: BD.innerRadiusMm,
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
