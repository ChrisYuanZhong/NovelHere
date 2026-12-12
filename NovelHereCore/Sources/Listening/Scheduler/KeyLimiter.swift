import CoreModel
import Foundation
import Synchronization
import TTSControl

/// The rate limiter of one subscription key across edits of its "requests per minute"
/// (PLAN 5.3, 6.5: at most N - 2 starts in any rolling 60 s, N the edited value).
///
/// `SlidingWindowRateLimiter` takes its limit once, so a new limit needs a new one, whose
/// log is empty. The one before is kept, retired, until the starts it logged have left the
/// window and its requests have ended; until then they count against the new limit too
/// (starts in the window, the downloads' share, requests in flight, the spacing), so an
/// edit never opens a fresh window.
///
/// One per key, made with its `KeyResources`. `SynthesisScheduler.startText` takes slots
/// from it; a request settles with the limiter that granted it (`Slot`), so a request sent
/// before an edit ends where it started.
final class KeyLimiter: Sendable {
    /// A granted slot and the limiter it was taken from.
    struct Slot: Sendable {
        let ticket: RateLimitTicket
        let limiter: SlidingWindowRateLimiter

        /// With what `CloudGate.finishText` decided (`TextSettlement.refundLimiterSlot`).
        func settle(refund: Bool) {
            limiter.settle(ticket, refund: refund)
        }

        /// The gate refused the request after the slot was taken: nothing was sent.
        func refund() {
            limiter.refund(ticket)
        }

        /// The request's fingerprint is no longer current (design-2 §1.5): it stops
        /// counting toward its class's requests in flight, so the new settings' first
        /// piece is not held back by it. Its start stays in the window, the spacing after
        /// it stands, and it is settled as before (`SlidingWindowRateLimiter.yieldInFlightSlot`;
        /// a retired limiter's share honors it, since its usage no longer counts the ticket).
        func yieldClassSlot() {
            limiter.yieldInFlightSlot(ticket)
        }
    }

    enum Acquired: Sendable {
        case granted(Slot)
        /// Not now. Ask again at `retryAt`; nil when only the end of a request can change
        /// the answer.
        case refused(retryAt: TimeInterval?)
    }

    private struct State {
        var current: SlidingWindowRateLimiter
        /// Limiters of earlier limits whose starts are still in the window or whose
        /// requests are still in flight; oldest first.
        var retired: [SlidingWindowRateLimiter] = []
        /// Of every slot granted through this limiter, whichever limiter it came from.
        var lastGrantAt: TimeInterval?
    }

    private let clock: any TimeSource
    private let state: Mutex<State>

    init(requestsPerMinute: Int, maxInFlightTotal: Int? = nil, clock: any TimeSource) {
        self.clock = clock
        state = Mutex(State(current: SlidingWindowRateLimiter(
            configuration: RateLimiterConfiguration(requestsPerMinute: requestsPerMinute, maxInFlightTotal: maxInFlightTotal),
            clock: clock)))
    }

    /// Playback wants nothing now: a playback or interactive request told to wait no longer
    /// waits, so it does not hold the downloads back (`SlidingWindowRateLimiter.cancelWaiting`).
    /// Only the current limiter grants, so only it has waiters.
    func cancelPlaybackWaits() {
        let current = state.withLock { $0.current }
        current.cancelWaiting(.playback)
        current.cancelWaiting(.interactive)
    }

    /// The current cap on requests in flight on the key; nil: none.
    var maxInFlightTotal: Int? {
        state.withLock { $0.current.configuration.maxInFlightTotal }
    }

    /// A new limit: the current limiter is retired with its log, and a new one takes the
    /// starts from now on. The same limits change nothing.
    func setLimits(requestsPerMinute: Int, maxInFlightTotal: Int? = nil) {
        let next = RateLimiterConfiguration(requestsPerMinute: requestsPerMinute, maxInFlightTotal: maxInFlightTotal)
        let clock = self.clock
        state.withLock { state in
            guard state.current.configuration != next else { return }
            state.retired.append(state.current)
            state.current = SlidingWindowRateLimiter(configuration: next, clock: clock)
        }
    }

    /// `SlidingWindowRateLimiter.tryAcquire` of the current limiter, after the starts and
    /// requests of the retired ones are counted against its limits.
    func tryAcquire(
        _ requestClass: RequestClass, isPlaying: Bool, bufferedSeconds: TimeInterval = .infinity,
        deficitSeconds: TimeInterval = 0
    ) -> Acquired {
        let now = clock.now()
        return state.withLock { state in
            state.retired.removeAll { limiter in
                let usage = limiter.usage()
                return usage.startsInWindow == 0 && usage.inFlight.values.allSatisfy { $0 == 0 }
            }
            if !state.retired.isEmpty, let refusal = Self.refusal(
                of: requestClass, current: state.current, retired: state.retired, lastGrantAt: state.lastGrantAt,
                isPlaying: isPlaying, bufferedSeconds: bufferedSeconds, deficitSeconds: deficitSeconds, now: now) {
                return refusal
            }
            switch state.current.tryAcquire(
                requestClass, isPlaying: isPlaying, bufferedSeconds: bufferedSeconds, deficitSeconds: deficitSeconds) {
            case .granted(let ticket):
                state.lastGrantAt = now
                return .granted(Slot(ticket: ticket, limiter: state.current))
            case .retry(let at):
                return .refused(retryAt: at)
            case .waitForCompletion:
                return .refused(retryAt: nil)
            }
        }
    }

    /// A 429 on the key: downloads slow down from now on (the current limiter).
    func noteRateLimited() {
        state.withLock { $0.current.noteRateLimited() }
    }

    /// The key's log as the 429 rule reads it (`CloudGate.finishText`): the starts and
    /// requests of every limiter still holding some, against the current limit.
    func usage() -> RateLimiterUsage {
        state.withLock { state in
            var usage = state.current.usage()
            for limiter in state.retired {
                let earlier = limiter.usage()
                usage.startsInWindow += earlier.startsInWindow
                usage.downloadStartsInWindow += earlier.downloadStartsInWindow
                usage.inFlight.merge(earlier.inFlight, uniquingKeysWith: +)
                usage.oldestStartInWindow = [usage.oldestStartInWindow, earlier.oldestStartInWindow].compactMap { $0 }.min()
            }
            return usage
        }
    }

    // MARK: - The retired limiters' share

    /// Why the current limits refuse a start once the retired limiters' starts, requests
    /// and last grant are counted; nil when they allow it.
    private static func refusal(
        of requestClass: RequestClass, current: SlidingWindowRateLimiter, retired: [SlidingWindowRateLimiter],
        lastGrantAt: TimeInterval?, isPlaying: Bool, bufferedSeconds: TimeInterval, deficitSeconds: TimeInterval,
        now: TimeInterval
    ) -> Acquired? {
        let config = current.configuration
        let usages = [current.usage()] + retired.map { $0.usage() }
        let inFlight = usages.reduce(0) { $0 + ($1.inFlight[requestClass] ?? 0) }
        let inFlightLimit = switch requestClass {
        case .interactive: config.maxInFlightInteractive
        case .playback: config.maxInFlightPlayback(bufferedSeconds: bufferedSeconds, deficitSeconds: deficitSeconds)
        case .download: isPlaying ? config.maxInFlightDownloadWhilePlaying : config.maxInFlightDownload
        case .voiceList: config.maxInFlightVoiceList
        }
        if inFlight >= inFlightLimit { return .refused(retryAt: nil) }
        if let total = config.maxInFlightTotal,
           usages.reduce(0, { $0 + $1.inFlight.values.reduce(0, +) + $1.yieldedInFlight }) >= total {
            return .refused(retryAt: nil)
        }
        if let last = lastGrantAt, now < last + config.minSpacingSeconds {
            return .refused(retryAt: last + config.minSpacingSeconds)
        }
        // A start leaves the window at its time plus the window; the oldest leaves first.
        let freesAt = usages.compactMap(\.oldestStartInWindow).min().map { $0 + config.windowSeconds }
        let starts = usages.reduce(0) { $0 + $1.startsInWindow }
        let downloads = usages.reduce(0) { $0 + $1.downloadStartsInWindow }
        if starts >= config.maxStartsPerWindow
            || (requestClass == .download && downloads >= config.downloadMaxStartsPerWindow) {
            return .refused(retryAt: freesAt)
        }
        return nil
    }
}

/// A slot of a key's limiter for one call made outside the scheduler (design-2 §7.4: the
/// keyed voice list, Play Sample), from `SynthesisScheduler.oneOffSlot`. Class
/// `.voiceList`: it shares the key's 60 s window, its one-second spacing and its requests
/// in flight with every config on that key.
public struct OneOffSlot: Sendable {
    /// How long `oneOffSlot` waits for a slot before it gives up ("Azure is busy").
    public static let maxWaitSeconds: TimeInterval = 5
    /// How often a wait with no retry time asks the limiter again.
    static let pollSeconds: TimeInterval = 0.25

    let slot: KeyLimiter.Slot
    /// The key's usage ledger: a call that bills reserves its counted characters here
    /// before it is sent (`UsageLedger.reserve(billable:)`) and settles them as a text
    /// request settles (PLAN 6.6), so the monthly figure includes samples.
    public let ledger: UsageLedger

    /// The call ended; call exactly once. `refund` true only when nothing was sent
    /// (`AttemptClassifier.cost(of:).refundsLimiterSlot`: refused by consent, the spend
    /// guard, a missing key): the start leaves the window. False keeps it there.
    public func settle(refund: Bool) {
        slot.settle(refund: refund)
    }
}
