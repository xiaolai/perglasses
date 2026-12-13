import Foundation
import Testing
@testable import PerglassesCore

@Suite struct IndexingProgressGateTests {
    @Test func microSyncBurstsNeverEmitProgress() {
        var gate = IndexingProgressGate()
        var t: TimeInterval = 0
        let sequence: [(IndexingSample, TimeInterval)] = [
            (IndexingSample(active: true, done: 0, total: 1), 0.0),
            (IndexingSample(active: true, done: 1, total: 1), 0.2),
            (.idle, 0.3),
            (IndexingSample(active: true, done: 0, total: 2), 1.0),
            (IndexingSample(active: true, done: 2, total: 2), 1.5),
            (.idle, 1.6),
            (IndexingSample(active: true, done: 0, total: 5), 2.0),
            (IndexingSample(active: true, done: 5, total: 5), 6.0),
            (.idle, 6.1),
            (IndexingSample(active: true, done: 4, total: 9), 10.0),
            (.idle, 15.0),
        ]

        var emissions: [Int] = []
        for (sample, now) in sequence {
            t = now
            if let pct = gate.update(sample, now: t) {
                emissions.append(pct)
            }
            #expect(gate.nextEvaluationDelay == nil)
        }
        #expect(emissions.isEmpty)
        #expect(gate.visiblePercent == nil)
    }

    @Test func shortBulkPassUnderShowDelayNeverEmits() {
        var gate = IndexingProgressGate()

        #expect(gate.update(IndexingSample(active: true, done: 0, total: 40), now: 0.0) == nil)
        #expect(gate.nextEvaluationDelay == IndexingProgressGate.showDelaySeconds)

        #expect(gate.update(IndexingSample(active: true, done: 20, total: 40), now: 1.2) == nil)
        #expect(abs((gate.nextEvaluationDelay ?? 0) - 1.3) < 1e-6)

        #expect(gate.update(IndexingSample(active: true, done: 40, total: 40), now: 2.4) == nil)
        #expect(abs((gate.nextEvaluationDelay ?? 0) - 0.1) < 1e-6)

        #expect(gate.update(.idle, now: 2.45) == nil)
        #expect(gate.visiblePercent == nil)
        #expect(gate.nextEvaluationDelay == nil)
    }

    @Test func sustainedBulkEmitsMonotonicClampedPercentagesBetween1And99() {
        var gate = IndexingProgressGate()

        #expect(gate.update(IndexingSample(active: true, done: 0, total: 100), now: 0.0) == nil)
        #expect(gate.tick(now: 2.49) == nil)

        // At 2.5s, 0/100 clamps to 1% (never 0%).
        #expect(gate.tick(now: 2.5) == IndexingProgressGate.minDisplayPercent)
        #expect(gate.nextEvaluationDelay == nil)

        // Monotonic forward progress.
        #expect(gate.update(IndexingSample(active: true, done: 42, total: 100), now: 3.0) == 42)
        // Regression from mid-pass total growth or out-of-order event never drops backward.
        #expect(gate.update(IndexingSample(active: true, done: 30, total: 100), now: 3.2) == 42)
        // Completion clamps to 99% (never 100%).
        #expect(gate.update(IndexingSample(active: true, done: 100, total: 100), now: 3.8) == IndexingProgressGate.maxDisplayPercent)
        #expect(gate.visiblePercent == 99)
    }

    @Test func minVisibleAndIdleGraceHoldThenHideCleanly() {
        // Case A: Idle immediately after showing -> held until shownAt + minVisibleSeconds (1.5s).
        var earlyIdle = IndexingProgressGate()
        #expect(earlyIdle.update(IndexingSample(active: true, done: 15, total: 100), now: 0.0) == nil)
        #expect(earlyIdle.tick(now: 2.5) == 15)

        #expect(earlyIdle.update(.idle, now: 2.6) == 15)
        #expect(abs((earlyIdle.nextEvaluationDelay ?? 0) - 1.4) < 1e-6)
        // Still visible at 3.6s (idleGrace elapsed, but minVisible 1.5s ends at 4.0s).
        #expect(earlyIdle.tick(now: 3.6) == 15)
        #expect(abs((earlyIdle.nextEvaluationDelay ?? 0) - 0.4) < 1e-6)
        // Hides cleanly at 4.0s.
        #expect(earlyIdle.tick(now: 4.0) == nil)
        #expect(earlyIdle.visiblePercent == nil)
        #expect(earlyIdle.nextEvaluationDelay == nil)

        // Case B: Idle after long pass -> held for idleGraceSeconds (1.0s).
        var lateIdle = IndexingProgressGate()
        #expect(lateIdle.update(IndexingSample(active: true, done: 50, total: 100), now: 0.0) == nil)
        #expect(lateIdle.tick(now: 2.5) == 50)
        #expect(lateIdle.update(IndexingSample(active: true, done: 80, total: 100), now: 5.0) == 80)

        #expect(lateIdle.update(.idle, now: 5.0) == 80)
        #expect(abs((lateIdle.nextEvaluationDelay ?? 0) - 1.0) < 1e-6)
        #expect(lateIdle.tick(now: 5.9) == 80)
        #expect(lateIdle.tick(now: 6.0) == nil)
        #expect(lateIdle.nextEvaluationDelay == nil)
    }

    @Test func seamlessRetriggerDuringIdleGraceStaysVisibleWithoutRedelaying() {
        var gate = IndexingProgressGate()
        #expect(gate.update(IndexingSample(active: true, done: 40, total: 100), now: 0.0) == nil)
        #expect(gate.tick(now: 2.5) == 40)
        #expect(gate.update(.idle, now: 5.0) == 40)

        // A 2-file micro-sync during grace does NOT extend grace indefinitely.
        #expect(gate.update(IndexingSample(active: true, done: 1, total: 2), now: 5.3) == 40)
        #expect(abs((gate.nextEvaluationDelay ?? 0) - 0.7) < 1e-6)

        // A real bulk pass (>= 10 files) during grace seamlessly re-enters visible state.
        #expect(gate.update(IndexingSample(active: true, done: 55, total: 100), now: 5.6) == 55)
        #expect(gate.nextEvaluationDelay == nil)

        // After finishing again, hides cleanly after idleGraceSeconds.
        #expect(gate.update(.idle, now: 7.0) == 55)
        #expect(gate.tick(now: 8.0) == nil)
        #expect(gate.nextEvaluationDelay == nil)
    }

    @Test func trayIconStateIsZeroChurnAcrossIndexingUpdates() {
        let idle = TrayIconState(paused: false, hasUpdate: false)
        let duringBulkSync = TrayIconState(paused: false, hasUpdate: false)
        let paused = TrayIconState(paused: true, hasUpdate: false)
        let updateReady = TrayIconState(paused: false, hasUpdate: true)

        #expect(idle == duringBulkSync)
        #expect(idle != paused)
        #expect(idle != updateReady)
        #expect(paused != updateReady)
    }

    @Test func mergeSyncProgressPreservesDoneAndRaisesTotalMidPass() {
        let fresh = IndexingProgressGate.mergeSyncProgress(currentDone: nil, currentTotal: nil, newCount: 14)
        #expect(fresh.done == 0)
        #expect(fresh.total == 14)

        let midPassWithinTotal = IndexingProgressGate.mergeSyncProgress(currentDone: 12, currentTotal: 50, newCount: 5)
        #expect(midPassWithinTotal.done == 12)
        #expect(midPassWithinTotal.total == 50)

        let midPassExpandingTotal = IndexingProgressGate.mergeSyncProgress(currentDone: 45, currentTotal: 50, newCount: 12)
        #expect(midPassExpandingTotal.done == 45)
        #expect(midPassExpandingTotal.total == 57)

        let defensive = IndexingProgressGate.mergeSyncProgress(currentDone: -3, currentTotal: 10, newCount: -2)
        #expect(defensive.done == 0)
        #expect(defensive.total == 10)
    }
}
