import Foundation

/// A snapshot of raw indexing progress fed into `IndexingProgressGate`.
public struct IndexingSample: Sendable, Equatable {
    public let active: Bool
    public let done: Int
    public let total: Int

    public init(active: Bool, done: Int, total: Int) {
        self.active = active
        self.done = max(0, done)
        self.total = max(0, total)
    }

    public static let idle = IndexingSample(active: false, done: 0, total: 0)
}

/// Minimal state driving the macOS menu bar tray icon.
/// Intentionally excludes indexing progress so the tray icon stays calm and never dims, sweeps, or blinks.
public struct TrayIconState: Sendable, Equatable {
    public let paused: Bool
    public let hasUpdate: Bool

    public init(paused: Bool, hasUpdate: Bool) {
        self.paused = paused
        self.hasUpdate = hasUpdate
    }
}

/// Debounce and hysteresis gate for calm background indexing progress presentation.
///
/// - Suppresses transient micro-sync bursts (`total < bulkMinFiles` or duration `< showDelaySeconds`).
/// - Emits strictly monotonic integers clamped to `minDisplayPercent...maxDisplayPercent` (`1...99`),
///   never flashing `0%` or `100%`.
/// - Holds visibility for at least `minVisibleSeconds` once shown and bridges brief idle gaps via
///   `idleGraceSeconds` before hiding cleanly.
public struct IndexingProgressGate: Sendable, Equatable {
    public static let bulkMinFiles = 10
    public static let showDelaySeconds: TimeInterval = 2.5
    public static let minVisibleSeconds: TimeInterval = 1.5
    public static let idleGraceSeconds: TimeInterval = 1.0
    public static let minDisplayPercent = 1
    public static let maxDisplayPercent = 99

    private static let epsilon: TimeInterval = 1e-9

    private enum Phase: Sendable, Equatable {
        case hidden
        case pending(since: TimeInterval)
        case visible(shownAt: TimeInterval, percent: Int)
        case grace(shownAt: TimeInterval, idleSince: TimeInterval, percent: Int)
    }

    private var phase: Phase = .hidden
    private var lastSample: IndexingSample = .idle
    public private(set) var nextEvaluationDelay: TimeInterval?

    public init() {}

    /// Currently visible sustained indexing percentage (`1...99`), or `nil` while suppressed/hidden.
    public var visiblePercent: Int? {
        switch phase {
        case .hidden, .pending:
            return nil
        case .visible(_, let percent), .grace(_, _, let percent):
            return percent
        }
    }

    /// Merges a mid-pass `"sync"` event into an active pass without resetting `done` back to `0`.
    public static func mergeSyncProgress(
        currentDone: Int?,
        currentTotal: Int?,
        newCount: Int
    ) -> (done: Int, total: Int) {
        let added = max(0, newCount)
        if let done = currentDone, let total = currentTotal, total > 0 {
            let safeDone = max(0, done)
            return (done: safeDone, total: max(total, safeDone + added))
        }
        return (done: 0, total: added)
    }

    /// Feeds a new raw indexing sample at timestamp `now` (monotonic seconds) and returns the calm display percentage.
    @discardableResult
    public mutating func update(_ sample: IndexingSample, now: TimeInterval) -> Int? {
        lastSample = sample
        return evaluate(sample: sample, now: now)
    }

    /// Re-evaluates the current sample when the scheduled `nextEvaluationDelay` fires.
    @discardableResult
    public mutating func tick(now: TimeInterval) -> Int? {
        evaluate(sample: lastSample, now: now)
    }

    private mutating func evaluate(sample: IndexingSample, now: TimeInterval) -> Int? {
        let isBulkActive = sample.active && sample.total >= Self.bulkMinFiles
        let isActiveWork = sample.active && sample.total > 0

        switch phase {
        case .hidden:
            if isBulkActive {
                phase = .pending(since: now)
                nextEvaluationDelay = Self.showDelaySeconds
            } else {
                nextEvaluationDelay = nil
            }

        case .pending(let since):
            if isBulkActive {
                let remaining = (since + Self.showDelaySeconds) - now
                if remaining <= Self.epsilon {
                    let pct = Self.clampedPercent(done: sample.done, total: sample.total)
                    phase = .visible(shownAt: now, percent: pct)
                    nextEvaluationDelay = nil
                } else {
                    nextEvaluationDelay = remaining
                }
            } else {
                phase = .hidden
                nextEvaluationDelay = nil
            }

        case .visible(let shownAt, let currentPercent):
            if isActiveWork {
                let nextPercent = max(currentPercent, Self.clampedPercent(done: sample.done, total: sample.total))
                phase = .visible(shownAt: shownAt, percent: nextPercent)
                nextEvaluationDelay = nil
            } else {
                let hideAt = max(shownAt + Self.minVisibleSeconds, now + Self.idleGraceSeconds)
                let remaining = hideAt - now
                if remaining <= Self.epsilon {
                    phase = .hidden
                    nextEvaluationDelay = nil
                } else {
                    phase = .grace(shownAt: shownAt, idleSince: now, percent: currentPercent)
                    nextEvaluationDelay = remaining
                }
            }

        case .grace(let shownAt, let idleSince, let currentPercent):
            if isBulkActive {
                let nextPercent = max(currentPercent, Self.clampedPercent(done: sample.done, total: sample.total))
                phase = .visible(shownAt: shownAt, percent: nextPercent)
                nextEvaluationDelay = nil
            } else {
                let hideAt = max(shownAt + Self.minVisibleSeconds, idleSince + Self.idleGraceSeconds)
                let remaining = hideAt - now
                if remaining <= Self.epsilon {
                    phase = .hidden
                    nextEvaluationDelay = nil
                } else {
                    nextEvaluationDelay = remaining
                }
            }
        }

        return visiblePercent
    }

    private static func clampedPercent(done: Int, total: Int) -> Int {
        guard total > 0 else { return minDisplayPercent }
        let raw = Int((Double(max(0, done)) / Double(total) * 100.0).rounded(.down))
        return min(maxDisplayPercent, max(minDisplayPercent, raw))
    }
}
