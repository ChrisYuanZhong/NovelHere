import Foundation

/// Numbers of PLAN 6.5 and 6.7 (draft 6): when the cloud voice may be asked again and how
/// much. Each is defined once, here; `TTSControl` reads them and the planner may too.
///
/// Sizes are characters of TTS text unless a name says "counted": counted characters are
/// what the service bills (a piece of n Chinese characters counts about 2n plus markup).
public enum RetryDefaults {
    // MARK: Rule 1 - no internet, no requests

    /// An `offline` spell shorter than this, in which no request failed, restores the
    /// previous state and size after one passed check.
    public static let briefOfflineSeconds: TimeInterval = 5

    // MARK: Rule 2 - the reachability check

    /// A check is required before text, in any state, when no byte arrived from the host
    /// for this long.
    public static let hostSilenceBeforeCheckSeconds: TimeInterval = 10
    /// A passed check allows a text request for this long.
    public static let checkValiditySeconds: TimeInterval = 5
    /// Time a check may spend connecting (DNS, TCP, TLS).
    public static let checkConnectTimeoutSeconds: TimeInterval = 8
    /// Time a check may wait for the answer on an open connection.
    public static let checkAnswerTimeoutSeconds: TimeInterval = 3
    /// A passed check slower than this is a warning: the next text starts at the small-piece
    /// ladder. [U: needs device data]
    public static let slowCheckSeconds: TimeInterval = 0.5
    /// ... or slower than this many times the running median.
    public static let slowCheckMedianFactor = 3.0

    /// One step of the failed-check retry schedule: until `untilSeconds` after the sequence
    /// started, checks are `intervalSeconds` apart.
    public struct CheckDecayStep: Sendable, Equatable {
        public let untilSeconds: TimeInterval
        public let intervalSeconds: TimeInterval
    }

    /// Failed-check retries while the on-device voice plays or under a minute is buffered:
    /// every 5 s for 30 s, every 10 s until 2 min, every 30 s until 10 min ...
    public static let checkDecay = [
        CheckDecayStep(untilSeconds: 30, intervalSeconds: 5),
        CheckDecayStep(untilSeconds: 120, intervalSeconds: 10),
        CheckDecayStep(untilSeconds: 600, intervalSeconds: 30),
    ]
    /// ... then every 60 s.
    public static let checkDecayFinalIntervalSeconds: TimeInterval = 60
    /// Shortest interval with one to three minutes buffered ("10-30 s, then the same decay").
    public static let checkIntervalFloorShortBufferSeconds: TimeInterval = 10
    /// Shortest interval with more than three minutes buffered, and for a buffering job with
    /// nothing playing ("30 s, then 60 s").
    public static let checkIntervalFloorRelaxedSeconds: TimeInterval = 30
    /// Buffer above which the relaxed interval applies.
    public static let relaxedCheckBufferSeconds: TimeInterval = 180
    /// Failed-check retries of a download in the background under a background task with
    /// nothing playing (design-3 §6.3): every 5 s, without decay.
    public static let backgroundJobCheckIntervalSeconds: TimeInterval = 5

    // MARK: Rules 3 and 4 - sizes and gaps after trouble

    /// Piece sizes on consecutive clean successes after trouble; then the user's size.
    /// The first entry is `RequestSize.smallPieceCharacters`.
    public static let recoveryLadder = [RequestSize.smallPieceCharacters, 150, 300, 600]
    /// How long a size ceiling lasts after the loss that set it.
    public static let sizeCeilingSeconds: TimeInterval = 600
    /// Clean successes at the ceiling that raise it one ladder step.
    public static let ceilingRaiseCleanSuccesses = 3
    /// Minimum wait before the next text request after consecutive losses at the smallest
    /// size. Steps back one level per clean success.
    public static let lossGapLadder: [TimeInterval] = [15, 60, 300, 900, 1800]
    /// At most one early attempt inside a loss gap per this many seconds.
    public static let earlyAttemptSpacingSeconds: TimeInterval = 60
    /// Consecutive fast checks that grant an early attempt. [U]
    public static let fastChecksForEarlyAttempt = 3
    /// Decision 80 (5): inside the loss gap, while the on-device voice stands in, the free check
    /// runs once a minute (during a long outage, once a minute, not the 5 s fast start; a
    /// trigger still checks at once) ...
    public static let gapCheckIntervalSeconds: TimeInterval = 60
    /// ... and once a check passes after a failed one, the checks that confirm the link
    /// came back follow this far apart, so the early attempt comes about 10 s after it.
    public static let gapRecoveryCheckIntervalSeconds: TimeInterval = 5
    /// "Fast" = under this many times the healthy median round trip.
    public static let fastCheckMedianFactor = 2.0

    /// The size ceiling after losing a piece of `characters`: half, never under the small piece.
    public static func sizeCeiling(afterLosing characters: Int) -> Int {
        max(RequestSize.smallPieceCharacters, characters / 2)
    }

    // MARK: Rule 5 - running requests

    /// A text request with no bytes for this long fails. There is no total timeout.
    public static let idleTimeoutSeconds: TimeInterval = 10
    /// After a path change a request may be canceled only if its interface is gone and it
    /// received nothing for this long.
    public static let pathChangeSilenceBeforeCancelSeconds: TimeInterval = 3

    // MARK: Rule 6 - waste governor

    public static let wasteWindowSeconds: TimeInterval = 3600
    /// Counted characters lost in the rolling hour above which careful mode starts: 1,500
    /// Chinese characters, the same text as the 3,000 counted before every character counted
    /// once (decision 98).
    public static let carefulAboveLostCounted = 1_500
    /// ... and above which strict mode starts (6,000 before decision 98).
    public static let strictAboveLostCounted = 3_000
    public static let carefulPieceCharacters = 150
    public static let strictPieceCharacters = RequestSize.smallPieceCharacters
    /// Strict mode: wait after each loss before the next text request.
    public static let strictGapAfterLossSeconds: TimeInterval = 300
    /// A mode ends after this many clean successes in a row ...
    public static let governorExitCleanSuccesses = 3
    /// ... and this long without a loss.
    public static let governorExitQuietSeconds: TimeInterval = 30

    // MARK: States

    /// `serverTrouble`: spacing of pieces after consecutive 5xx answers.
    public static let serverGapLadder: [TimeInterval] = [15, 30, 60, 120, 300]

    /// `rateLimited` case (c), server capacity: wait after the 1st, 2nd, ... consecutive 429.
    public static let capacityCooldownLadder: [TimeInterval] = [30, 60, 120, 240, 240]
    public static let cooldownJitterFraction = 0.2
    /// No probe sooner than this after a 429 (except case a).
    public static let minSecondsAfterRejection: TimeInterval = 30
    /// Case (a): more than one request was in flight. Retry after this ...
    public static let multiFlightRetrySeconds: TimeInterval = 2
    /// ... with one request in flight for this long.
    public static let singleFlightAfter429Seconds: TimeInterval = 600
    /// Case (b): added to the time the oldest send leaves the per-minute window.
    public static let windowRetryMarginSeconds: TimeInterval = 2
    /// While the on-device voice audibly plays because of a rate limit, the top usable
    /// config is probed once per this many seconds.
    public static let localVoiceProbeIntervalSeconds: TimeInterval = 60

    /// `quotaSuspected`: 429 on this many consecutive probes ...
    public static let quotaSuspectProbes = 4
    /// ... spanning at least this long.
    public static let quotaSuspectSpanSeconds: TimeInterval = 600
    /// Probe every 5 min for an hour ...
    public static let quotaFastProbeIntervalSeconds: TimeInterval = 300
    public static let quotaFastPhaseSeconds: TimeInterval = 3600
    /// ... then every 30 min for 6 hours ...
    public static let quotaSlowProbeIntervalSeconds: TimeInterval = 1800
    public static let quotaSlowPhaseSeconds: TimeInterval = 6 * 3600
    /// ... then once a day (plus user playback start, retry tap and the reset day).
    public static let quotaDailyProbeIntervalSeconds: TimeInterval = 24 * 3600

    /// `configError` on a config that has worked: a piece error (an undocumented status,
    /// or a 200 whose body is not audio) on this many pieces in a row with no success in
    /// between (owner, 2026-12-08). The repeat of a piece and network trouble are not
    /// counted.
    public static let pieceErrorsForConfigError = 3

    // MARK: A lower config standing in for a rate-limited one

    /// How far ahead the lower config buys while a higher one is only rate-limited.
    public static let lowerConfigAheadSeconds: TimeInterval = 120
    public static let lowerConfigPieceCharacters = 300

    // MARK: Buffering jobs (PLAN 6.5, 6.7)

    /// Download requests in flight at any time ...
    public static let downloadMaxInFlight = 2
    /// ... and while audio is playing.
    public static let downloadMaxInFlightWhilePlaying = 1

    /// The request starts downloads may use of `starts`, the starts a key's limiter allows
    /// per rolling minute: two thirds, at least one, or downloads would never run on a
    /// small limit (they still yield to any waiting playback request).
    public static func downloadMaxStarts(ofStarts starts: Int) -> Int {
        max(1, starts * 2 / 3)
    }

    /// Download starts per rolling minute at the default limit: 12 of the limiter's 18
    /// (PLAN 6.5). A key with its own requests per minute gets its own share
    /// (`downloadMaxStarts(ofStarts:)`).
    public static let downloadMaxStartsPerMinute = downloadMaxStarts(
        ofStarts: ProviderLimitDefaults.requestsPerMinute - ProviderLimitDefaults.rateLimitSafetyMargin)
}
