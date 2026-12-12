import CoreModel
import Foundation

/// The pricing tier of a config's key (PLAN 5.3). The API cannot report it; the user sets it.
public enum ConfigTier: String, Sendable, Hashable, CaseIterable, Codable {
    /// Free tier: a monthly quota exists.
    case f0
    /// Paid tier: no monthly quota, so a persistent 429 is never read as "quota used up".
    case s0
    case unknown

    /// `quotaSuspected` is entered only for these (PLAN 6.7).
    public var mayHaveMonthlyQuota: Bool { self != .s0 }
}

/// What was going on when a 429 arrived; decides which wait applies (PLAN 6.7 `rateLimited`).
public struct RateLimitContext: Sendable, Equatable {
    /// Text requests in flight on this config when the 429 arrived, counting the one that
    /// was answered.
    public var requestsInFlight: Int
    /// Request starts in the limiter's rolling minute.
    public var startsInWindow: Int
    /// The oldest of them (monotonic seconds).
    public var oldestStartInWindow: TimeInterval?
    /// The limiter's own cap on starts per minute.
    public var maxStartsPerWindow: Int

    public init(
        requestsInFlight: Int = 1,
        startsInWindow: Int = 0,
        oldestStartInWindow: TimeInterval? = nil,
        maxStartsPerWindow: Int = ProviderLimitDefaults.requestsPerMinute - ProviderLimitDefaults.rateLimitSafetyMargin
    ) {
        self.requestsInFlight = requestsInFlight
        self.startsInWindow = startsInWindow
        self.oldestStartInWindow = oldestStartInWindow
        self.maxStartsPerWindow = maxStartsPerWindow
    }

    /// One request in flight, nothing notable in the limiter's log: server capacity.
    public static let none = RateLimitContext()

    /// "The limiter's log shows the per-minute limit was reachable": NovelHere itself used at
    /// least half of its starts in the last minute (PLAN 6.7 `rateLimited` (b): at least 9
    /// of the 18), so a download burst or another app on the key can have filled the rest.
    public var perMinuteLimitWasReachable: Bool {
        oldestStartInWindow != nil && startsInWindow * 2 >= maxStartsPerWindow
    }
}

/// When a config that is out for a reason of its own may be asked again.
public enum ProbeSchedule: Sendable, Equatable {
    /// `healthy`: requests flow; nothing is a probe.
    case flow
    /// One probe (a real piece of at most 80 characters) is due at this time; a time at or
    /// before now means "now".
    case probe(at: TimeInterval)
    /// `authFailed`, `configError`: nothing is sent until the user asks.
    case waitForUser
}

/// The part of PLAN 6.7's state table that belongs to **one config**: `rateLimited`,
/// `quotaSuspected`, `quotaExhausted`, `authFailed`, `configError`. These are the only
/// states that walk the online list (PLAN 5.4), and `OnlineFallbackSelector` reads nothing
/// else, so network trouble cannot move the selection.
///
/// Link states (`offline`, `degraded`, `recovering`, `serverTrouble`) live in `CloudGate`,
/// per device and per host. A plain value; `CloudGate` feeds it.
public struct ProviderHealth: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case healthy
        /// `until` = end of the wait; `consecutive` = 429 answers in a row, counting the
        /// first one (so `consecutive - 1` probes were answered with 429).
        case rateLimited(until: TimeInterval, consecutive: Int)
        case quotaSuspected
        case quotaExhausted
        case authFailed
        case configError
    }

    public struct Configuration: Sendable, Equatable {
        /// Probes are real pieces of at most this many characters.
        public var smallPieceCharacters = RequestSize.smallPieceCharacters

        /// Case (c): wait after the 1st, 2nd, ... consecutive 429 with no stated wait.
        public var cooldownLadder = RetryDefaults.capacityCooldownLadder
        public var cooldownJitterFraction = RetryDefaults.cooldownJitterFraction
        /// A `Retry-After` longer than this is cut to it.
        public var maxRetryAfterSeconds: TimeInterval = 3600
        /// No probe sooner than this after a 429 or 403, except case (a).
        public var minSecondsAfterRejection = RetryDefaults.minSecondsAfterRejection
        /// "Shortly before the buffer runs out": probe when this much audio is left.
        public var probeLeadSeconds = BufferThresholds.urgentSeconds
        /// Case (a): more than one request was in flight.
        public var multiFlightRetrySeconds = RetryDefaults.multiFlightRetrySeconds
        public var singleFlightSeconds = RetryDefaults.singleFlightAfter429Seconds
        /// Case (b): the per-minute window and the margin added to it.
        public var windowSeconds: TimeInterval = 60
        public var windowRetryMarginSeconds = RetryDefaults.windowRetryMarginSeconds
        public var localVoiceProbeIntervalSeconds = RetryDefaults.localVoiceProbeIntervalSeconds

        public var quotaSuspectProbes = RetryDefaults.quotaSuspectProbes
        public var quotaSuspectSpanSeconds = RetryDefaults.quotaSuspectSpanSeconds
        public var quotaFastProbeInterval = RetryDefaults.quotaFastProbeIntervalSeconds
        public var quotaFastPhaseSeconds = RetryDefaults.quotaFastPhaseSeconds
        public var quotaSlowProbeInterval = RetryDefaults.quotaSlowProbeIntervalSeconds
        public var quotaSlowPhaseSeconds = RetryDefaults.quotaSlowPhaseSeconds
        public var quotaDailyProbeInterval = RetryDefaults.quotaDailyProbeIntervalSeconds
        /// Piece errors in a row that make a config that has worked a `configError`.
        public var pieceErrorsForConfigError = RetryDefaults.pieceErrorsForConfigError

        public init() {}
    }

    public let configuration: Configuration
    /// Set with `setTier`.
    public private(set) var tier: ConfigTier
    public private(set) var state: State = .healthy
    /// A text request of this config has been answered with audio at least once. A TLS
    /// failure is a `configError` only while this is false; afterward it is network
    /// trouble (captive portal, interception, wrong clock).
    public private(set) var hasEverSucceeded: Bool
    /// Pieces answered with a piece error (an undocumented status, or a 200 whose body is
    /// not audio) since the last success or edit. The repeat of a piece is not counted
    /// again. Network trouble, 429, 401, 403 and 5xx neither count nor reset it.
    public private(set) var pieceErrorsInARow = 0

    private var first429At: TimeInterval?
    private var last429At: TimeInterval?
    /// Time of the latest 429 or quota answer.
    private var lastRejectionAt: TimeInterval?
    /// End of the wait the server itself stated.
    private var serverWaitUntil: TimeInterval?
    /// Case (a): the 30 s floor does not apply to the wait in force.
    private var floorExempt = false
    private var singleFlightUntil: TimeInterval?
    private var quotaEnteredAt: TimeInterval?
    /// `quotaExhausted`: the replenish time the server stated.
    private var quotaStatedProbeAt: TimeInterval?
    /// The user (retry tap, playback start) or the reset day asked for one probe now.
    private var probeRequestedAt: TimeInterval?

    public init(tier: ConfigTier = .unknown, hasSucceededBefore: Bool = false, configuration: Configuration = Configuration()) {
        self.tier = tier
        self.hasEverSucceeded = hasSucceededBefore
        self.configuration = configuration
    }

    // MARK: - Events

    /// A 200 with audio. The first 200 returns any state to `healthy`.
    public mutating func recordSuccess(now: TimeInterval) {
        state = .healthy
        hasEverSucceeded = true
        pieceErrorsInARow = 0
        first429At = nil
        last429At = nil
        lastRejectionAt = nil
        serverWaitUntil = nil
        floorExempt = false
        quotaEnteredAt = nil
        quotaStatedProbeAt = nil
        probeRequestedAt = nil
    }

    public mutating func recordRateLimited(
        retryAfter: TimeInterval?, requestStartedAt: TimeInterval? = nil, context: RateLimitContext = .none, now: TimeInterval
    ) {
        var generator = SystemRandomNumberGenerator()
        recordRateLimited(retryAfter: retryAfter, requestStartedAt: requestStartedAt, context: context, now: now, using: &generator)
    }

    /// A 429 without a quota statement. A 429 costs no characters, but each probe is a request.
    ///
    /// The wait before the next probe: `Retry-After` (or a wait stated in the body) wins if
    /// present. Otherwise
    /// (a) more than one request was in flight: one in flight for 10 minutes, retry after 2 s;
    /// (b) the limiter's log shows the per-minute limit was reachable: until the oldest send
    ///     is 60 s old, plus 2 s;
    /// (c) otherwise server capacity: 30, 60, 120, 240, 240 s (±20%).
    ///
    /// 429 on at least 4 consecutive probes spanning at least 10 minutes leads to
    /// `quotaSuspected`, but only for a tier that may have a monthly quota (F0 or unknown).
    ///
    /// - Parameters:
    ///   - requestStartedAt: when the answered request was sent. A 429 for a request that was
    ///     already in flight when the previous 429 arrived is the same burst: no ladder step.
    ///   - generator: supplies the jitter of case (c) only.
    public mutating func recordRateLimited<R: RandomNumberGenerator>(
        retryAfter: TimeInterval?,
        requestStartedAt: TimeInterval? = nil,
        context: RateLimitContext = .none,
        now: TimeInterval,
        using generator: inout R
    ) {
        defer {
            lastRejectionAt = now
            probeRequestedAt = nil
        }
        let serverWait = usableRetryAfter(retryAfter)
        if context.requestsInFlight > 1 {
            singleFlightUntil = now + configuration.singleFlightSeconds
        }

        switch state {
        case .quotaSuspected, .quotaExhausted:
            // Not counted; the quota probe schedule continues from this answer.
            quotaStatedProbeAt = nil
            serverWaitUntil = serverWait.map { now + $0 }

        case .rateLimited(let until, let consecutive):
            let sameBurst: Bool = if let requestStartedAt, let last429At {
                requestStartedAt < last429At
            } else {
                !floorExempt && (last429At.map { now - $0 < configuration.minSecondsAfterRejection } ?? false)
            }
            // A 429 inside the wait the server asked for only repeats what it already said.
            let insideServerWait = serverWaitUntil.map { now < $0 } ?? false
            if sameBurst || insideServerWait {
                let fromServer = serverWait.map { now + $0 }
                if let fromServer { serverWaitUntil = max(serverWaitUntil ?? fromServer, fromServer) }
                state = .rateLimited(until: max(until, fromServer ?? until), consecutive: consecutive)
                return
            }
            let count = consecutive + 1
            if tier.mayHaveMonthlyQuota, count - 1 >= configuration.quotaSuspectProbes,
               let first = first429At, now - first >= configuration.quotaSuspectSpanSeconds {
                state = .quotaSuspected
                quotaEnteredAt = now
                quotaStatedProbeAt = nil
                serverWaitUntil = serverWait.map { now + $0 }
                last429At = now
                return
            }
            enterRateLimited(consecutive: count, serverWait: serverWait, context: context, now: now, using: &generator)

        case .healthy, .authFailed, .configError:
            first429At = now
            enterRateLimited(consecutive: 1, serverWait: serverWait, context: context, now: now, using: &generator)
        }
    }

    /// A 429 or 403 whose body mentions quota or a replenish time. A stated time sets the
    /// next probe. (Not expected on the Azure host: it documents a plain 429 for both.)
    public mutating func recordQuotaExhausted(replenishAfter: TimeInterval?, now: TimeInterval) {
        if state != .quotaSuspected && state != .quotaExhausted {
            quotaEnteredAt = now
        }
        state = .quotaExhausted
        quotaStatedProbeAt = usableWait(replenishAfter).map { now + $0 }
        serverWaitUntil = nil
        lastRejectionAt = now
        probeRequestedAt = nil
    }

    /// A 401 (or a 403 that says nothing about quota) on a text request. Never call this
    /// for the reachability check's 401.
    public mutating func recordUnauthorized() {
        state = .authFailed
        probeRequestedAt = nil
    }

    /// Malformed URL, ATS refusal, a TLS failure on a config that has never succeeded, a
    /// 400 / 415 (the server rejects the voice or the model), or a piece error on a config
    /// that has never succeeded (the third in a row on one that has: `recordPieceError`).
    public mutating func recordConfigError() {
        state = .configError
        probeRequestedAt = nil
    }

    /// A piece error on a config that has worked: an answer the service does not document
    /// (a 404 "model not found", a redirect), or a 200 whose body is not audio. The third
    /// piece in a row with no success in between is a `configError` (owner, 2026-12-08):
    /// the voice is set up wrong for now, and the selector moves playback to the next
    /// server voice. Fewer are the piece's own trouble (`PieceErrorPolicy`). Called once
    /// per piece: `CloudGate` does not call it for the repeat of a piece that got one.
    /// - Returns: true when this answer made the config a `configError`.
    @discardableResult
    public mutating func recordPieceError() -> Bool {
        pieceErrorsInARow += 1
        guard pieceErrorsInARow >= configuration.pieceErrorsForConfigError else { return false }
        recordConfigError()
        return true
    }

    /// The user marked the key's tier. `quotaSuspected` "is never entered for a config
    /// marked S0 (no monthly quota: persistent 429 stays `rateLimited`)": a config that is
    /// in it when it is marked S0 becomes `rateLimited` at the last step of the capacity
    /// ladder, counted from its latest 429. `quotaExhausted` stays: the server said so.
    public mutating func setTier(_ newTier: ConfigTier) {
        tier = newTier
        guard !newTier.mayHaveMonthlyQuota, state == .quotaSuspected else { return }
        let ladder = configuration.cooldownLadder
        let last = lastRejectionAt ?? quotaEnteredAt ?? 0
        state = .rateLimited(until: last + (ladder.last ?? 0), consecutive: max(ladder.count, 1))
        last429At = last
        quotaEnteredAt = nil
        quotaStatedProbeAt = nil
        floorExempt = false
    }

    /// The user saved an edit of the config (key, region, URL): everything this state
    /// machine learned was about the config as it was. Back to `healthy`; `CloudGate`
    /// asks for a check before the first request.
    ///
    /// - Parameter keepSuccessHistory: false when the host changed, so that a TLS failure
    ///   on the new host is a `configError` again.
    public mutating func resetAfterEdit(keepSuccessHistory: Bool) {
        let succeeded = keepSuccessHistory && hasEverSucceeded
        self = ProviderHealth(tier: tier, hasSucceededBefore: succeeded, configuration: configuration)
    }

    /// The user saved an edit of what the server judges a request by other than the key and
    /// the host (the model, the voice, the format, the URL's path, the extra fields): a
    /// `configError` and the run of piece errors were about the settings as they were, so
    /// the config is `healthy` again and the count starts over. The key's own states
    /// (`authFailed`, a rate limit, a quota state) are about the key and stay.
    public mutating func resetAfterSettingsEdit() {
        pieceErrorsInARow = 0
        guard state == .configError else { return }
        state = .healthy
        probeRequestedAt = nil
    }

    /// The retry tap: one probe at once in every state that is not `healthy`, but never
    /// sooner than the 30 s floor or the wait the server stated.
    public mutating func userRetry(now: TimeInterval) {
        if state != .healthy { probeRequestedAt = now }
    }

    /// The user started playback: one probe in the quota states (PLAN 6.7 `quotaSuspected`).
    public mutating func userStartedPlayback(now: TimeInterval) {
        if state == .quotaSuspected || state == .quotaExhausted { probeRequestedAt = now }
    }

    /// The reset day of the usage month began: one probe in the quota states.
    public mutating func quotaResetDayBegan(now: TimeInterval) {
        if state == .quotaSuspected || state == .quotaExhausted { probeRequestedAt = now }
    }

    // MARK: - Across a relaunch (design-3 §6.4)

    /// What a relaunch should not forget: the run of 429 answers and the quota states, with
    /// their times as seconds before `now`. Nil while there is nothing to keep: `healthy`
    /// (a 200 ended the run), or a key or config error, which waits for the user.
    public func memory(configID: String, now: TimeInterval) -> ConfigHealthMemory? {
        func ago(_ time: TimeInterval?) -> TimeInterval? { time.map { max(0, now - $0) } }
        switch state {
        case .healthy, .authFailed, .configError:
            return nil
        case .rateLimited(_, let consecutive):
            return ConfigHealthMemory(
                configID: configID, consecutive429: consecutive, first429SecondsAgo: ago(first429At),
                last429SecondsAgo: ago(last429At ?? lastRejectionAt))
        case .quotaSuspected, .quotaExhausted:
            return ConfigHealthMemory(
                configID: configID, consecutive429: 0, first429SecondsAgo: ago(first429At),
                last429SecondsAgo: ago(lastRejectionAt ?? last429At),
                quotaState: state == .quotaSuspected ? .suspected : .exhausted,
                quotaEnteredSecondsAgo: ago(quotaEnteredAt))
        }
    }

    /// Puts back what `memory` returned before the app ended, already aged to the wall
    /// clock (`ConfigHealthMemory.aged(by:)`). `now` is this process's clock.
    ///
    /// - Only a config that has learned nothing in this process takes it (`healthy`, no
    ///   429 seen): what it learned since launch is newer.
    /// - A run of 429s comes back as `rateLimited` with its count and first time, so the
    ///   next 429 counts on from it toward `quotaSuspected`. The wait before the next probe
    ///   is the capacity ladder's step for that count from the last 429, never sooner than
    ///   the 30 s floor.
    /// - `quotaSuspected` comes back only for a tier that may have a monthly quota: an S0
    ///   config gets `rateLimited` at the last step of the ladder instead, as `setTier`
    ///   does. `quotaExhausted` comes back on every tier (the server said so); the probe
    ///   schedule runs from its last rejected probe. A replenish time the server stated is
    ///   not kept.
    public mutating func restore(_ memory: ConfigHealthMemory, now: TimeInterval) {
        guard state == .healthy, first429At == nil, lastRejectionAt == nil, !memory.isEmpty else { return }
        func time(_ ago: TimeInterval?) -> TimeInterval? { ago.map { now - max(0, $0) } }
        let first = time(memory.first429SecondsAgo)
        let last = time(memory.last429SecondsAgo) ?? time(memory.quotaEnteredSecondsAgo) ?? first ?? now
        let ladder = configuration.cooldownLadder

        switch memory.quotaState {
        case .exhausted:
            state = .quotaExhausted
            quotaEnteredAt = time(memory.quotaEnteredSecondsAgo) ?? last
            first429At = first
            last429At = last
            lastRejectionAt = last
        case .suspected where tier.mayHaveMonthlyQuota:
            state = .quotaSuspected
            quotaEnteredAt = time(memory.quotaEnteredSecondsAgo) ?? last
            first429At = first
            last429At = last
            lastRejectionAt = last
        case .suspected:
            state = .rateLimited(until: last + (ladder.last ?? 0), consecutive: max(ladder.count, 1))
            first429At = first
            last429At = last
            lastRejectionAt = last
        case .none:
            let consecutive = max(1, memory.consecutive429)
            let step = ladder.isEmpty ? 0 : ladder[min(consecutive, ladder.count) - 1]
            state = .rateLimited(until: last + step, consecutive: consecutive)
            first429At = first ?? last
            last429At = last
            lastRejectionAt = last
        }
    }

    // MARK: - Answers

    /// True when requests flow normally. Only then may a lower config hand playback back.
    public var acceptsRegularRequests: Bool { state == .healthy }

    /// One text request in flight: in every state except `healthy`, and for 10 minutes
    /// after a 429 that arrived with several in flight (case a).
    public func requiresSingleFlight(now: TimeInterval) -> Bool {
        state != .healthy || (singleFlightUntil.map { now < $0 } ?? false)
    }

    /// When the next probe is due.
    ///
    /// - `rateLimited`: the earlier of the wait and "shortly before the buffer runs out",
    ///   never under 30 s after the 429 except case (a), never inside a wait the server
    ///   stated. While the on-device voice audibly plays because of this rate limit
    ///   (`localVoicePlayingForThis`, for the top usable config only): once per 60 s.
    /// - `quotaSuspected` / `quotaExhausted`: every 5 min for an hour, every 30 min for the
    ///   next 6 hours, then once a day; at once when the user starts playback or taps retry
    ///   and on the reset day; a replenish time the server stated replaces the schedule.
    /// - `authFailed` / `configError`: only when the user taps retry.
    ///
    /// - Parameter bufferedSeconds: audio ahead of the playhead, assumed to drain in real
    ///   time; `.infinity` when nothing is playing.
    public func probeSchedule(now: TimeInterval, bufferedSeconds: TimeInterval, localVoicePlayingForThis: Bool = false) -> ProbeSchedule {
        switch state {
        case .healthy:
            return .flow

        case .authFailed, .configError:
            return probeRequestedAt.map { .probe(at: $0) } ?? .waitForUser

        case .rateLimited(let until, _):
            let floor = probeFloor(until: until)
            if let requested = probeRequestedAt { return .probe(at: max(requested, floor)) }
            var time = min(until, now + max(0, bufferedSeconds - configuration.probeLeadSeconds))
            if localVoicePlayingForThis, let last = lastRejectionAt {
                time = min(time, last + configuration.localVoiceProbeIntervalSeconds)
            }
            return .probe(at: max(time, floor))

        case .quotaSuspected, .quotaExhausted:
            let floor = max(rejectionFloor, serverWaitUntil ?? -.infinity)
            if let requested = probeRequestedAt { return .probe(at: max(requested, floor)) }
            if let stated = quotaStatedProbeAt { return .probe(at: max(stated, floor)) }
            let entered = quotaEnteredAt ?? now
            let last = max(lastRejectionAt ?? entered, entered)
            let age = last - entered
            let interval: TimeInterval = if age < configuration.quotaFastPhaseSeconds {
                configuration.quotaFastProbeInterval
            } else if age < configuration.quotaFastPhaseSeconds + configuration.quotaSlowPhaseSeconds {
                configuration.quotaSlowProbeInterval
            } else {
                configuration.quotaDailyProbeInterval
            }
            return .probe(at: max(last + interval, floor))
        }
    }

    /// Largest piece this config's own state allows: the user's size when `healthy`, a
    /// probe of at most 80 characters otherwise.
    public func maxPieceCharacters(userSize: Int) -> Int {
        state == .healthy ? userSize : min(userSize, configuration.smallPieceCharacters)
    }

    /// True when the reason this config cannot serve playback is the config's own (PLAN 5.4):
    /// rate-limited past the point where the buffer runs out, quota suspected or exhausted,
    /// key rejected, misconfigured. Network trouble is not represented here at all.
    public func failureBelongsToConfig(now: TimeInterval, bufferedSeconds: TimeInterval) -> Bool {
        switch state {
        case .healthy:
            false
        case .rateLimited:
            now + max(0, bufferedSeconds) < (rateLimitEndsAt ?? now)
        case .quotaSuspected, .quotaExhausted, .authFailed, .configError:
            true
        }
    }

    /// While `rateLimited`: the earliest time a request may go again, the wait itself
    /// raised to the floors the probe schedule keeps (30 s after the last 429 except case
    /// (a), and any wait the server stated). The selector, the UI's countdown and the
    /// "buffer will not last the wait" test judge by this, not by the bare wait. Nil in
    /// every other state.
    public var rateLimitEndsAt: TimeInterval? {
        guard case .rateLimited(let until, _) = state else { return nil }
        return max(until, probeFloor(until: until))
    }

    // MARK: - Internals

    private var rejectionFloor: TimeInterval {
        (lastRejectionAt ?? -.infinity) + configuration.minSecondsAfterRejection
    }

    /// No probe of a rate-limited config goes before this.
    private func probeFloor(until: TimeInterval) -> TimeInterval {
        max(floorExempt ? until : rejectionFloor, serverWaitUntil ?? -.infinity)
    }

    private mutating func enterRateLimited<R: RandomNumberGenerator>(
        consecutive: Int, serverWait: TimeInterval?, context: RateLimitContext, now: TimeInterval, using generator: inout R
    ) {
        last429At = now
        serverWaitUntil = serverWait.map { now + $0 }
        floorExempt = false
        let wait: TimeInterval
        if let serverWait {
            wait = serverWait
        } else if context.requestsInFlight > 1 {
            wait = configuration.multiFlightRetrySeconds
            floorExempt = true
        } else if context.perMinuteLimitWasReachable, let oldest = context.oldestStartInWindow {
            wait = max(0, oldest + configuration.windowSeconds - now) + configuration.windowRetryMarginSeconds
        } else {
            wait = capacityCooldown(consecutive: consecutive, using: &generator)
        }
        state = .rateLimited(until: now + wait, consecutive: consecutive)
    }

    private func usableWait(_ seconds: TimeInterval?) -> TimeInterval? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    private func usableRetryAfter(_ retryAfter: TimeInterval?) -> TimeInterval? {
        usableWait(retryAfter).map { min($0, configuration.maxRetryAfterSeconds) }
    }

    private func capacityCooldown<R: RandomNumberGenerator>(consecutive: Int, using generator: inout R) -> TimeInterval {
        let ladder = configuration.cooldownLadder
        guard !ladder.isEmpty else { return 0 }
        let base = ladder[min(max(consecutive, 1), ladder.count) - 1]
        let jitter = configuration.cooldownJitterFraction
        guard jitter > 0 else { return base }
        return base * (1 + Double.random(in: -jitter...jitter, using: &generator))
    }
}
