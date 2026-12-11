import Foundation
import Testing
@testable import HoloDiscCore

@Suite("Burn ETA")
struct BurnETATests {
    /// Feed `tracker` a constant `rate` (clusters/s) from `time` for `seconds`, every `step` seconds.
    /// Returns the last estimate; `time` and `written` are advanced.
    @discardableResult
    private func run(_ tracker: inout BurnETATracker, time: inout Double, written: inout Double, rate: Double,
                     seconds: Double, total: Int, step: Double = 0.08)
        -> (elapsedSeconds: Double, recentThroughputMBs: Double, estimatedRemainingSeconds: Double?) {
        var last = tracker.update(at: time, clustersWritten: Int(written), totalClusters: total)
        let steps = Int((seconds / step).rounded())
        for _ in 0..<steps {
            time += step
            written += rate * step
            last = tracker.update(at: time, clustersWritten: Int(written.rounded()), totalClusters: total)
        }
        return last
    }

    @Test func warmUpWithholdsTheEstimate() {
        // Plenty of clusters, but not enough time.
        var early = BurnETATracker(startTime: 100)
        #expect(early.update(at: 100.4, clustersWritten: 60, totalClusters: 1000).estimatedRemainingSeconds == nil)
        #expect(early.update(at: 101.4, clustersWritten: 200, totalClusters: 1000).estimatedRemainingSeconds == nil)
        // Enough time, but too few clusters.
        var slow = BurnETATracker(startTime: 100)
        #expect(slow.update(at: 101, clustersWritten: 3, totalClusters: 1000).estimatedRemainingSeconds == nil)
        #expect(slow.update(at: 102, clustersWritten: 7, totalClusters: 1000).estimatedRemainingSeconds == nil)
        // Both thresholds met (exactly): the estimate appears.
        var ready = BurnETATracker(startTime: 100)
        _ = ready.update(at: 100.75, clustersWritten: 4, totalClusters: 1000)
        let first = ready.update(at: 101.5, clustersWritten: 8, totalClusters: 1000)
        #expect(first.elapsedSeconds == 1.5)
        // 8 clusters in 1.5 s → 992 left at 5.33 clusters/s.
        #expect(first.estimatedRemainingSeconds != nil)
        #expect(abs((first.estimatedRemainingSeconds ?? 0) - 992 / (8 / 1.5)) < 0.5)
        // Before the very first cluster nothing is promised and nothing is NaN.
        var idle = BurnETATracker(startTime: 100)
        let nothing = idle.update(at: 100, clustersWritten: 0, totalClusters: 1000)
        #expect(nothing.estimatedRemainingSeconds == nil && nothing.elapsedSeconds == 0 && nothing.recentThroughputMBs == 0)
    }

    @Test func steadyProgressIsAccurate() {
        // 50 clusters/s in 80 ms steps (4 whole clusters per step), like the burn loop's emit cadence.
        var tracker = BurnETATracker(startTime: 1000)
        var (time, written) = (1000.0, 0.0)
        let total = 10_000
        var checked = 0
        for _ in 0..<250 {
            time += 0.08
            written += 4
            let live = tracker.update(at: time, clustersWritten: Int(written), totalClusters: total)
            #expect(abs(live.elapsedSeconds - (time - 1000)) < 1e-9)
            guard live.elapsedSeconds >= BurnETATracker.warmUpSeconds else {
                #expect(live.estimatedRemainingSeconds == nil)
                continue
            }
            let truth = (Double(total) - written) / 50
            #expect(abs((live.estimatedRemainingSeconds ?? -1) - truth) < 0.01, "at \(live.elapsedSeconds) s")
            #expect(abs(live.recentThroughputMBs - 50 * 65536 / 1_000_000) < 1e-6)
            checked += 1
        }
        #expect(checked > 200)
        // The estimate counts down in real time.
        let before = tracker.update(at: time, clustersWritten: Int(written), totalClusters: total)
        time += 5
        written += 250
        let after = tracker.update(at: time, clustersWritten: Int(written), totalClusters: total)
        #expect(abs(((before.estimatedRemainingSeconds ?? 0) - (after.estimatedRemainingSeconds ?? 0)) - 5) < 0.01)
    }

    @Test func estimateAdaptsWhenTheRateChanges() {
        for (from, to) in [(100.0, 25.0), (25.0, 100.0)] {
            var tracker = BurnETATracker(startTime: 0)
            var (time, written) = (0.0, 0.0)
            let total = 50_000
            let settled = run(&tracker, time: &time, written: &written, rate: from, seconds: 10, total: total)
            #expect(abs((settled.estimatedRemainingSeconds ?? 0) - (Double(total) - written) / from) < 1)

            // Two seconds into the new rate the estimate has left the old answer and is moving
            // toward the new one, without overshooting it.
            let moving = run(&tracker, time: &time, written: &written, rate: to, seconds: 2, total: total)
            let (old, new) = ((Double(total) - written) / from, (Double(total) - written) / to)
            let eta = moving.estimatedRemainingSeconds ?? -1
            #expect(eta > min(old, new) && eta < max(old, new), "\(from)→\(to): \(eta) not between \(old) and \(new)")
            #expect(abs(eta - old) > 0.02 * old, "\(from)→\(to): still at the old estimate")

            // A full window plus the smoothing tail later it has converged on the new rate.
            let converged = run(&tracker, time: &time, written: &written, rate: to, seconds: 13, total: total)
            let truth = (Double(total) - written) / to
            #expect(abs((converged.estimatedRemainingSeconds ?? -1) - truth) < 0.04 * truth,
                    "\(from)→\(to): \(String(describing: converged.estimatedRemainingSeconds)) vs \(truth)")
            #expect(abs(converged.recentThroughputMBs - to * 65536 / 1_000_000) < 0.04 * to * 65536 / 1_000_000)
        }
    }

    @Test func bufferBurstDoesNotBiasInitialEstimate() {
        for burstClusters in [64.0, 96.0] {
            let total = 373_000
            let steady = 137.0
            var tracker = BurnETATracker(startTime: 0)
            var t = 0.0
            var written = 0.0
            var firstETA: Double?
            var firstTruth = 0.0
            while t < 3.0 {
                t += 0.08
                written += steady * 0.08 + (t < 0.2 ? burstClusters / 2 : 0)
                let live = tracker.update(at: t, clustersWritten: Int(written), totalClusters: total)
                if let eta = live.estimatedRemainingSeconds, firstETA == nil {
                    firstETA = eta
                    firstTruth = (Double(total) - written) / steady
                }
            }
            let eta = firstETA ?? -1
            #expect(firstETA != nil, "estimate should appear after warm-up")
            #expect(abs(eta - firstTruth) < 0.10 * firstTruth,
                    "burst \(burstClusters): first ETA \(eta) vs truth \(firstTruth)")
        }
    }

    @Test func smoothingAbsorbsSingleUpdateSpike() {
        var tracker = BurnETATracker(startTime: 0)
        var (time, written) = (0.0, 0)
        var live = tracker.update(at: 0, clustersWritten: 0, totalClusters: 100_000)
        for _ in 0..<125 {
            time += 0.08
            written += 4
            live = tracker.update(at: time, clustersWritten: written, totalClusters: 100_000)
        }
        let steady = live.recentThroughputMBs
        time += 0.08
        written += 204
        let spiked = tracker.update(at: time, clustersWritten: written, totalClusters: 100_000)
        #expect(abs(steady - 50 * 65536 / 1_000_000) < 1e-6)
        // Without EWMA smoothing, a 200-cluster burst jumps the 6 s window rate by +67%.
        #expect(spiked.recentThroughputMBs < steady * 1.10)
        #expect(spiked.recentThroughputMBs > steady)
    }

    @Test func backwardsCountResetsAnchorAndWithholdsUntilRewarmed() {
        var tracker = BurnETATracker(startTime: 0)
        var (time, written) = (0.0, 0)
        for _ in 0..<125 {
            time += 0.08
            written += 4
            _ = tracker.update(at: time, clustersWritten: written, totalClusters: 100_000)
        }
        time += 0.08
        written = 100
        let dropped = tracker.update(at: time, clustersWritten: written, totalClusters: 100_000)
        #expect(dropped.estimatedRemainingSeconds == nil && dropped.recentThroughputMBs == 0)
        var live = dropped
        for _ in 0..<25 {
            time += 0.08
            written += 4
            live = tracker.update(at: time, clustersWritten: written, totalClusters: 100_000)
        }
        let truth = Double(100_000 - written) / 50
        #expect(abs((live.estimatedRemainingSeconds ?? -1) - truth) < 0.02 * truth)
    }

    @Test func infiniteRemainingTimeIsWithheld() {
        var tracker = BurnETATracker(startTime: 0)
        _ = tracker.update(at: 1.5, clustersWritten: 10, totalClusters: 1000)
        let extreme = tracker.update(at: .greatestFiniteMagnitude, clustersWritten: 11, totalClusters: Int.max)
        #expect(extreme.estimatedRemainingSeconds == nil || extreme.estimatedRemainingSeconds!.isFinite)
    }

    @Test func completionReportsZero() {
        var tracker = BurnETATracker(startTime: 10)
        var (time, written) = (10.0, 0.0)
        run(&tracker, time: &time, written: &written, rate: 40, seconds: 4, total: 200)
        let nearlyDone = tracker.update(at: time, clustersWritten: 199, totalClusters: 200)
        #expect((nearlyDone.estimatedRemainingSeconds ?? 0) > 0)
        #expect(tracker.update(at: time + 0.02, clustersWritten: 200, totalClusters: 200).estimatedRemainingSeconds == 0)
        #expect(tracker.update(at: time + 0.04, clustersWritten: 260, totalClusters: 200).estimatedRemainingSeconds == 0)
        // Done is done, even inside the warm-up window.
        var instant = BurnETATracker(startTime: 0)
        #expect(instant.update(at: 0.001, clustersWritten: 64, totalClusters: 64).estimatedRemainingSeconds == 0)
        var empty = BurnETATracker(startTime: 0)
        #expect(empty.update(at: 0, clustersWritten: 0, totalClusters: 0).estimatedRemainingSeconds == 0)
    }

    @Test func stallsAndBadInputGiveNoEstimateInsteadOfNonsense() {
        var tracker = BurnETATracker(startTime: 0)
        var (time, written) = (0.0, 0.0)
        let total = 10_000
        let moving = run(&tracker, time: &time, written: &written, rate: 60, seconds: 5, total: total)
        #expect(moving.estimatedRemainingSeconds != nil)
        // The source stalls: the estimate only grows, then is withdrawn once a whole window saw nothing.
        var previous = moving.estimatedRemainingSeconds ?? 0
        for _ in 0..<50 {
            time += 0.1
            let live = tracker.update(at: time, clustersWritten: Int(written), totalClusters: total)
            if let eta = live.estimatedRemainingSeconds {
                #expect(eta >= previous - 1e-6 && eta.isFinite)
                previous = eta
            }
        }
        time += 1.5
        let stalled = tracker.update(at: time, clustersWritten: Int(written), totalClusters: total)
        #expect(stalled.estimatedRemainingSeconds == nil && stalled.recentThroughputMBs == 0)
        // It recovers when clusters flow again.
        let resumed = run(&tracker, time: &time, written: &written, rate: 60, seconds: 12, total: total)
        let truth = (Double(total) - written) / 60
        #expect(abs((resumed.estimatedRemainingSeconds ?? -1) - truth) < 0.05 * truth)

        // Repeated timestamps, a clock or counter running backwards and negative counts never trap,
        // and never produce a non-finite or negative figure.
        var odd = BurnETATracker(startTime: 50)
        let inputs: [(Double, Int)] = [(50, 0), (50, 5), (52, 40), (52, 40), (51, 45), (53, 10), (54, -3), (49, 80),
                                       (60, 90), (60.0001, 91), (.greatestFiniteMagnitude, 92)]
        for (now, count) in inputs {
            let live = odd.update(at: now, clustersWritten: count, totalClusters: 1000)
            #expect(live.elapsedSeconds >= 0 && live.recentThroughputMBs.isFinite && live.recentThroughputMBs >= 0)
            if let eta = live.estimatedRemainingSeconds { #expect(eta.isFinite && eta >= 0) }
        }
    }

    @Test func bufferBurstAtStartDoesNotSkewFirstEstimate() throws {
        // Drive buffer fills at 600 clusters/s for the first 0.2 s, then real 2× writing runs at 137 clusters/s.
        var tracker = BurnETATracker(startTime: 0)
        var (time, written) = (0.0, 0.0)
        let total = 4100
        run(&tracker, time: &time, written: &written, rate: 600, seconds: 0.2, total: total, step: 0.04)
        // Advance to just past warm-up at the true optical write rate.
        let first = run(&tracker, time: &time, written: &written, rate: 137, seconds: 1.36, total: total, step: 0.08)
        let truth = (Double(total) - written) / 137
        let eta = try #require(first.estimatedRemainingSeconds)
        #expect(abs(eta - truth) < 0.05 * truth, "first ETA \(eta) skewed by initial burst vs truth \(truth)")
    }

    @Test func ewmaSmoothsRateStepsBeyondTheRawSlidingWindow() throws {
        var tracker = BurnETATracker(startTime: 0)
        var (time, written) = (0.0, 0.0)
        let total = 50_000
        _ = run(&tracker, time: &time, written: &written, rate: 100, seconds: 10, total: total)
        // Abrupt drop to 25 clusters/s for a full 6 s sliding window: the raw window rate has
        // already reached 25 clusters/s, while the τ = 2 s EWMA still lags measurably above it.
        let afterOneWindow = run(&tracker, time: &time, written: &written, rate: 25, seconds: 6.0, total: total)
        let rawWindowRate = 25.0
        let rawThroughput = rawWindowRate * Double(BD.payloadBytesPerCluster) / 1_000_000
        let eta = try #require(afterOneWindow.estimatedRemainingSeconds)
        let rawWindowETA = (Double(total) - written) / rawWindowRate
        #expect(afterOneWindow.recentThroughputMBs > rawThroughput * 1.15,
                "EWMA should still smooth the step change at t = windowSeconds")
        #expect(eta < rawWindowETA * 0.90,
                "ETA \(eta) should lag raw window ETA \(rawWindowETA) because of EWMA smoothing")
    }

    @Test func backwardsCountOrClockResetsWarmUpAndDiscardsOldAnchor() {
        var tracker = BurnETATracker(startTime: 0)
        var (time, written) = (0.0, 0.0)
        let total = 10_000
        let live = run(&tracker, time: &time, written: &written, rate: 100, seconds: 5, total: total)
        #expect(live.estimatedRemainingSeconds != nil)

        // Count drops from 500 to 100: must withhold estimates until a fresh warm-up completes.
        let dropped = tracker.update(at: time + 0.1, clustersWritten: 100, totalClusters: total)
        #expect(dropped.estimatedRemainingSeconds == nil && dropped.recentThroughputMBs == 0)
        let tooSoon = tracker.update(at: time + 1.0, clustersWritten: 150, totalClusters: total)
        #expect(tooSoon.estimatedRemainingSeconds == nil)
        // After warm-up at a slower 20 clusters/s, the estimate reflects 20 clusters/s, not the old 100.
        time += 0.1
        written = 100
        let recovered = run(&tracker, time: &time, written: &written, rate: 20, seconds: 2.0, total: total)
        let truth = (Double(total) - written) / 20
        #expect(abs((recovered.estimatedRemainingSeconds ?? -1) - truth) < 0.05 * truth)
    }

    @Test func remainingTimeFormatting() {
        let cases: [(Double, String)] = [
            (0, "< 1 s left"), (0.99, "< 1 s left"), (-12, "< 1 s left"),
            (1, "~1 s left"), (1.4, "~1 s left"), (38.2, "~38 s left"), (59.4, "~59 s left"),
            (59.6, "~1 min left"), (60, "~1 min left"), (61, "~1 min 1 s left"), (252, "~4 min 12 s left"),
            (600, "~10 min left"), (3599.4, "~59 min 59 s left"), (3599.6, "~1 h left"), (3600, "~1 h left"),
            (4500, "~1 h 15 min left"), (7170, "~2 h left"), (7200, "~2 h left"), (9000, "~2 h 30 min left"),
            (1e12, "~99 h 59 min left"), (.infinity, "Estimating ETA…"), (.nan, "Estimating ETA…"),
        ]
        for (seconds, text) in cases {
            #expect(BurnETATracker.formatRemaining(seconds) == text, "\(seconds)")
        }
    }

    @Test func elapsedTimeFormatting() {
        let cases: [(Double, String)] = [
            (0, "0:00"), (0.9, "0:00"), (42.9, "0:42"), (65, "1:05"), (727, "12:07"), (3599.9, "59:59"),
            (3600, "1:00:00"), (3912, "1:05:12"), (36_000, "10:00:00"), (-3, "0:00"), (.nan, "0:00"),
            (.infinity, "0:00"), (1e12, "99:59:59"),
        ]
        for (seconds, text) in cases {
            #expect(BurnETATracker.formatElapsed(seconds) == text, "\(seconds)")
        }
    }

    /// A real session on the virtual drive at a simulated 2 MB/s: 64 clusters take about 2.1 s.
    @Test func burnSessionReportsLiveETA() throws {
        let outcome = runBurn(VirtualBurnerTransport(simulatedMBs: 2), .writer(try labWriter()))
        #expect(outcome.error == nil && outcome.last?.stage == .completed)
        let writing = outcome.events.filter { $0.stage == .writing && $0.clustersWritten > 0 }
        #expect(writing.count > 10)
        // Elapsed time only moves forward, across every stage.
        let elapsed = outcome.events.map(\.elapsedSeconds)
        #expect(zip(elapsed, elapsed.dropFirst()).allSatisfy { $0 <= $1 })
        // The sleep-paced virtual drive is never faster than its 2 MB/s (30.5 clusters/s).
        #expect((outcome.last?.elapsedSeconds ?? 0) > 2.05)

        let writingEnded = try #require(writing.last).elapsedSeconds
        for p in writing where p.clustersWritten < p.totalClusters {
            if p.elapsedSeconds < BurnETATracker.warmUpSeconds || p.clustersWritten < BurnETATracker.warmUpClusters {
                #expect(p.estimatedRemainingSeconds == nil, "no estimate during warm-up (\(p.elapsedSeconds) s)")
            } else {
                // Judge each estimate by what then really happened (robust on a loaded machine).
                let actual = writingEnded - p.elapsedSeconds
                let eta = try #require(p.estimatedRemainingSeconds)
                #expect(abs(eta - actual) < 0.5 * actual + 0.5, "\(eta) vs \(actual) at cluster \(p.clustersWritten)")
                #expect(p.recentThroughputMBs > 0.1 && p.recentThroughputMBs < 2.2)
            }
        }
        #expect(writing.contains { $0.estimatedRemainingSeconds != nil && $0.clustersWritten < $0.totalClusters },
                "the estimate appears while clusters are still being written")
        #expect(writing.last?.clustersWritten == 64 && writing.last?.estimatedRemainingSeconds == 0)
        for p in outcome.events where [.synchronizing, .closingTrack, .finalizing].contains(p.stage) {
            #expect(p.estimatedRemainingSeconds == nil, "\(p.stage.label) has no estimate")
        }
        #expect(outcome.last?.estimatedRemainingSeconds == 0)
    }

    @Test func failedAndCancelledBurnsCarryNoEstimate() async throws {
        // A medium error at the 56-cluster batch boundary of a 2 MB/s burn: 56 clusters (14 × 4-cluster
        // batches) take at least 1.8 s, so warm-up is over and an estimate is live when the fault hits.
        let transport = ScriptedTransport(VirtualBurnerTransport(simulatedMBs: 2))
        let faultLBA = UInt32(56 * BD.sectorsPerCluster)
        transport.intercept = { cdb, _ in
            guard cdb[0] == 0xAA, MMCCDB.be32(cdb, 2) == faultLBA else { return nil }
            return .check(0x3, 0x0C, 0x00)
        }
        let failed = runBurn(transport, .writer(try labWriter()))
        #expect(failed.isFailure && failed.last?.clustersWritten == 56)
        #expect(failed.events.contains { $0.estimatedRemainingSeconds != nil }, "an estimate was live before the fault")
        #expect(failed.last?.estimatedRemainingSeconds == nil)

        // A failure before the session starts (through the burner) has the defaults.
        let dir = try scratchDir("eta-empty")
        defer { try? FileManager.default.removeItem(at: dir) }
        let empty = dir.appendingPathComponent("empty.iso")
        try Data().write(to: empty)
        var events: [BurnProgress] = []
        for await p in await OpticalBurner().burn(.isoFile(empty), drive: .virtualDryRun) { events.append(p) }
        #expect(events.count == 1 && events[0].estimatedRemainingSeconds == nil && events[0].elapsedSeconds == 0)
    }
}
