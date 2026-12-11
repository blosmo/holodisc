import Foundation
import Testing
@testable import HoloDiscCore

@Suite("Burn Live Activity & Notifications")
struct BurnLiveActivityTests {
    @Test func snapshotComputesElapsedRemainingAndEndDateDuringWrite() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let now = start.addingTimeInterval(600) // 10 min elapsed
        var progress = BurnProgress(
            stage: .writing,
            clustersWritten: 100_000,
            totalClusters: 400_000,
            throughputMBs: 8.9,
            radiusMm: 38.2,
            usedWrite10Fallback: false
        )
        progress.elapsedSeconds = 600
        progress.recentThroughputMBs = 8.95
        progress.estimatedRemainingSeconds = 1800 // 30 min left

        let snap = BurnLiveSnapshot.from(
            progress: progress,
            projectTitle: "ELON_MUSK_3D_V2",
            driveName: "HL-DT-ST BD-RE BP71N",
            isVirtual: false,
            speedLabel: "2×",
            isPreparing: false,
            startedAt: start,
            initialEstimatedSeconds: 2700,
            now: now
        )

        #expect(snap.percent == 25)
        #expect(snap.stageLabel == "Burning")
        #expect(snap.elapsedSeconds == 600)
        #expect(snap.estimatedRemainingSeconds == 1800)
        #expect(snap.estimatedEndDate == now.addingTimeInterval(1800))
        #expect(!snap.isTerminal)
        #expect(BurnLiveActivityFormatter.menuBarLabel(for: snap) == "25% · 30m left")
    }

    @Test func compactRemainingFormatsSecondsMinutesAndHours() {
        #expect(BurnLiveActivityFormatter.compactRemaining(42) == "42s")
        #expect(BurnLiveActivityFormatter.compactRemaining(1140) == "19m")
        #expect(BurnLiveActivityFormatter.compactRemaining(3600) == "1h")
        #expect(BurnLiveActivityFormatter.compactRemaining(4320) == "1h 12m")
    }

    @Test func activityUpdateThrottlesWithinIntervalButPublishesStageChangesImmediately() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let s1 = BurnLiveSnapshot(
            projectTitle: "Test",
            driveName: "Drive",
            isVirtual: false,
            speedLabel: "2×",
            stageLabel: "Burning",
            fraction: 0.20,
            startedAt: t0
        )
        var s2 = s1
        s2.fraction = 0.21

        #expect(!BurnLiveActivityFormatter.shouldPublishActivityUpdate(
            previous: s1, next: s2, lastPublishedAt: t0, now: t0.addingTimeInterval(0.4), minIntervalSeconds: 1.5
        ))
        #expect(BurnLiveActivityFormatter.shouldPublishActivityUpdate(
            previous: s1, next: s2, lastPublishedAt: t0, now: t0.addingTimeInterval(1.6), minIntervalSeconds: 1.5
        ))

        var s3 = s1
        s3.stageLabel = "Finalizing Disc"
        #expect(BurnLiveActivityFormatter.shouldPublishActivityUpdate(
            previous: s1, next: s3, lastPublishedAt: t0, now: t0.addingTimeInterval(0.1), minIntervalSeconds: 1.5
        ))
    }

    @Test func terminalNotificationBuildsInteractiveCompleteAndFailurePayloads() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let done = BurnLiveSnapshot(
            projectTitle: "Michael Jordan Dunk",
            driveName: "HL-DT-ST BD-RE BP71N",
            isVirtual: false,
            speedLabel: "2×",
            stageLabel: "Burn Complete",
            isTerminal: true,
            isCompleted: true,
            fraction: 1.0,
            elapsedSeconds: 2712,
            startedAt: start
        )
        let completeNotif = BurnLiveActivityFormatter.terminalNotification(for: done)
        #expect(completeNotif != nil)
        #expect(completeNotif?.title == "HoloDisc Burn Complete")
        #expect(completeNotif?.subtitle.contains("45:12") == true)
        #expect(completeNotif?.categoryIdentifier == BurnLiveActivityFormatter.burnCompleteCategoryID)
        #expect(completeNotif?.isSuccess == true)

        let failed = BurnLiveSnapshot(
            projectTitle: "Michael Jordan Dunk",
            driveName: "HL-DT-ST BD-RE BP71N",
            isVirtual: false,
            speedLabel: "2×",
            stageLabel: "Burn Failed",
            isTerminal: true,
            isFailed: true,
            fraction: 0.42,
            elapsedSeconds: 1120,
            startedAt: start,
            errorMessage: "Medium write error"
        )
        let failNotif = BurnLiveActivityFormatter.terminalNotification(for: failed)
        #expect(failNotif?.title == "HoloDisc Burn Failed")
        #expect(failNotif?.body == "Medium write error")
        #expect(failNotif?.isSuccess == false)
    }
}
