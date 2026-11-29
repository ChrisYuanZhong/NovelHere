import CoreModel
import Foundation

/// PLAN 6.7 rule 6: a cap on losses, as a backstop on top of rules 3 and 4.
///
/// Losses are summed in counted characters over a rolling hour, for the whole device: the
/// link causes them, so walking to another key on the same link must not start from zero.
/// - Above 3,000: **careful** mode. Pieces of at most 150 characters; far-ahead buffering
///   and buffering jobs are paused.
/// - Above 6,000: **strict** mode. Pieces of at most 80 characters, and 5 minutes after
///   each loss before the next text request.
/// - Gaps attach to losses only. After a clean success the next size-capped piece may go
///   at once, so a link that has become good is not held back.
/// - A mode ends after three clean successes in a row and 30 s without a loss. The 30 s
///   are seconds of clean flow: they run from the first clean success after the latest
///   loss. (Counted from the loss itself they would mean nothing in strict mode, where
///   the gap alone is 5 minutes, and three small pieces in one good spell of a bad link
///   would end the mode every time.) Sizes then resume from the size ceiling (`CloudGate`
///   installs it), not from the user's size.
///
/// A plain value with its own loss log. All times are monotonic seconds passed in.
public struct WasteGovernor: Sendable, Equatable {
    public enum Mode: Int, Sendable, Comparable, CaseIterable {
        case normal, careful, strict

        public static func < (lhs: Mode, rhs: Mode) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public struct Configuration: Sendable, Equatable {
        public var windowSeconds = RetryDefaults.wasteWindowSeconds
        public var carefulAboveLostCounted = RetryDefaults.carefulAboveLostCounted
        public var strictAboveLostCounted = RetryDefaults.strictAboveLostCounted
        public var carefulPieceCharacters = RetryDefaults.carefulPieceCharacters
        public var strictPieceCharacters = RetryDefaults.strictPieceCharacters
        public var strictGapAfterLossSeconds = RetryDefaults.strictGapAfterLossSeconds
        public var exitCleanSuccesses = RetryDefaults.governorExitCleanSuccesses
        public var exitQuietSeconds = RetryDefaults.governorExitQuietSeconds

        public init() {}
    }

    /// One loss: when (monotonic seconds) and how many counted characters.
    public struct Loss: Sendable, Equatable {
        public let at: TimeInterval
        public let counted: Int
    }

    public let configuration: Configuration

    /// Losses still inside the window at the latest change, oldest first.
    public private(set) var losses: [Loss] = []
    /// The mode the latest loss put the governor in. Cleared by the exit rule; the mode in
    /// force is never above what the rolling sum supports (`mode(now:)`).
    private var latched = Mode.normal
    private var cleanStreak = 0
    private var lastLossAt: TimeInterval?
    /// Time of the first clean success after the latest loss; nil until there is one.
    private var cleanFlowSince: TimeInterval?
    private var cleanSuccessSinceLastLoss: Bool { cleanFlowSince != nil }

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    // MARK: - Events

    /// A text request was lost. `counted` = the counted characters that bought no audio.
    public mutating func recordLoss(counted: Int, now: TimeInterval) {
        prune(now: now)
        if counted > 0 {
            losses.append(Loss(at: now, counted: counted))
        }
        cleanStreak = 0
        lastLossAt = now
        cleanFlowSince = nil
        latched = max(latched, modeFromSum(now: now))
    }

    /// A complete response that was delivered faster than playback. Returns the mode that
    /// ended with it, if one did: three clean successes in a row, the latest at least 30 s
    /// after the first clean success that followed the latest loss.
    @discardableResult
    public mutating func recordCleanSuccess(now: TimeInterval) -> Mode? {
        prune(now: now)
        cleanStreak += 1
        if cleanFlowSince == nil { cleanFlowSince = now }
        let current = mode(now: now)
        guard latched != .normal, cleanStreak >= configuration.exitCleanSuccesses,
              cleanFlowSince.map({ now - $0 >= configuration.exitQuietSeconds }) ?? true else { return nil }
        latched = .normal
        return current == .normal ? nil : current
    }

    /// A complete response that was slower than playback: not a loss, but it breaks the
    /// run of clean successes.
    public mutating func recordSlowSuccess() {
        cleanStreak = 0
    }

    /// Seeds the log from the persisted loss record (PLAN 6.6: it survives restarts).
    /// `secondsAgo` below zero (the wall clock moved) counts as "just now".
    public mutating func restore(losses restored: [(secondsAgo: TimeInterval, counted: Int)], now: TimeInterval) {
        for loss in restored where loss.counted > 0 && loss.secondsAgo < configuration.windowSeconds {
            losses.append(Loss(at: now - max(0, loss.secondsAgo), counted: loss.counted))
        }
        losses.sort { $0.at < $1.at }
        prune(now: now)
        if let latest = losses.last {
            lastLossAt = max(lastLossAt ?? latest.at, latest.at)
            cleanFlowSince = nil
            cleanStreak = 0
        }
        latched = max(latched, modeFromSum(now: now))
    }

    // MARK: - Answers

    /// Counted characters lost in the rolling hour.
    public func lostInWindow(now: TimeInterval) -> Int {
        losses.reduce(0) { now - $1.at < configuration.windowSeconds ? $0 + $1.counted : $0 }
    }

    /// The mode in force. Thresholds are absolute: above 3,000 careful, above 6,000 strict.
    /// A mode also ends when the losses that caused it have left the hour.
    public func mode(now: TimeInterval) -> Mode {
        min(latched, modeFromSum(now: now))
    }

    /// Caps the piece size the other rules allow: 150 in careful mode, 80 in strict mode.
    public func maxPieceCharacters(_ limit: Int, now: TimeInterval) -> Int {
        switch mode(now: now) {
        case .normal: limit
        case .careful: min(limit, configuration.carefulPieceCharacters)
        case .strict: min(limit, configuration.strictPieceCharacters)
        }
    }

    /// The piece cap of `mode` alone; nil for `normal`.
    public func pieceCharacters(in mode: Mode) -> Int? {
        switch mode {
        case .normal: nil
        case .careful: configuration.carefulPieceCharacters
        case .strict: configuration.strictPieceCharacters
        }
    }

    /// Strict mode: the earliest time of the next text request, 5 minutes after the latest
    /// loss. Nil when no gap applies: outside strict mode, or once a clean success followed
    /// the latest loss.
    public func nextTextTime(now: TimeInterval) -> TimeInterval? {
        guard mode(now: now) == .strict, !cleanSuccessSinceLastLoss, let lastLossAt else { return nil }
        return lastLossAt + configuration.strictGapAfterLossSeconds
    }

    /// When the mode in force ends by time alone: the moment enough losses have left the
    /// rolling hour for the sum to be at or under the mode's threshold (strict then gives
    /// way to careful, careful to normal). Nil in normal mode. Clean successes can end a
    /// mode sooner; nothing but a new loss makes it last longer.
    public func modeEndsByWindowAt(now: TimeInterval) -> TimeInterval? {
        let threshold: Int
        switch mode(now: now) {
        case .normal: return nil
        case .careful: threshold = configuration.carefulAboveLostCounted
        case .strict: threshold = configuration.strictAboveLostCounted
        }
        var sum = lostInWindow(now: now)
        for loss in losses where now - loss.at < configuration.windowSeconds {
            sum -= loss.counted
            if sum <= threshold { return loss.at + configuration.windowSeconds }
        }
        return nil
    }

    /// Buffering jobs run only in normal mode.
    public func allowsDownloads(now: TimeInterval) -> Bool { mode(now: now) == .normal }

    /// So does the far part of the ahead buffer.
    public func allowsFarAheadBuffering(now: TimeInterval) -> Bool { mode(now: now) == .normal }

    // MARK: - Internals

    private func modeFromSum(now: TimeInterval) -> Mode {
        let lost = lostInWindow(now: now)
        if lost > configuration.strictAboveLostCounted { return .strict }
        if lost > configuration.carefulAboveLostCounted { return .careful }
        return .normal
    }

    private mutating func prune(now: TimeInterval) {
        losses.removeAll { now - $0.at >= configuration.windowSeconds }
    }
}
