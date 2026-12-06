import CoreModel
import Foundation
import Synchronization

public enum RequestClass: Sendable, Hashable, CaseIterable {
    /// Seek or cold start. Same priority as playback, with its own in-flight slot.
    case interactive
    case playback
    /// Proactive buffering and the far part of the ahead buffer.
    case download
    /// A voice-list fetch that carries the key (picker, validation, 试听). It is rate-limited
    /// per key like synthesis, so it takes a slot (PLAN 6.5). The keyless reachability
    /// check is NOT a request class: it carries no key and stays outside the limiter.
    case voiceList
}

extension RequestClass {
    /// Playback and interactive requests are remembered while they wait, and downloads
    /// yield to them.
    var isPlaybackPriority: Bool { self == .playback || self == .interactive }
}

public struct RateLimitTicket: Sendable, Hashable {
    public let id: UInt64
    public let requestClass: RequestClass
    public let startedAt: TimeInterval
}

public enum AcquireResult: Sendable, Equatable {
    case granted(RateLimitTicket)
    /// Denied by the window, the spacing, or (downloads) a waiting playback request. `at`
    /// is the earliest time a retry can succeed; it is always later than now.
    case retry(at: TimeInterval)
    /// Denied by the in-flight limit for this class. Retry after `completed` or `refund`.
    case waitForCompletion
}

public struct RateLimiterConfiguration: Sendable, Equatable {
    public var windowSeconds: TimeInterval = 60
    /// 18: the limit of 20 less the margin of 2.
    public var maxStartsPerWindow = ProviderLimitDefaults.requestsPerMinute - ProviderLimitDefaults.rateLimitSafetyMargin
    public var minSpacingSeconds: TimeInterval = 1
    /// Downloads may use two thirds of the starts: 12 of 18.
    public var downloadMaxStartsPerWindow = RetryDefaults.downloadMaxStartsPerMinute

    public var maxInFlightPlaybackSteady = InFlightDefaults.playbackSteady
    public var maxInFlightPlaybackRefilling = InFlightDefaults.playbackRefilling
    /// The extra in-flight slot that only an interactive request may use.
    public var maxInFlightInteractive = InFlightDefaults.interactiveExtra
    /// Downloads in flight at any time (PLAN 6.5): 2 ...
    public var maxInFlightDownload = RetryDefaults.downloadMaxInFlight
    /// ... and 1 while audio is playing.
    public var maxInFlightDownloadWhilePlaying = RetryDefaults.downloadMaxInFlightWhilePlaying
    public var maxInFlightVoiceList = 1
    /// Requests in flight of every class together, yielded ones included; nil for no such
    /// cap (Azure's). A server that makes one answer at a time (decision 96's "Requests at
    /// Once") would only queue the others, and they would time out in its queue.
    public var maxInFlightTotal: Int?
    public var lowWaterSeconds = BufferThresholds.lowWaterSeconds
    public var refillDeficitSeconds = BufferThresholds.refillDeficitSeconds

    /// A playback or interactive request held back by its in-flight limit for this long
    /// stops further download grants, leaving the link to the request it waits behind.
    /// (One waiting for a window slot or the spacing blocks downloads at once.)
    public var downloadYieldAfterSeconds: TimeInterval = 5
    /// A waiting request that has not retried this long after the time it could have is
    /// forgotten, so an abandoned request cannot block downloads forever.
    public var waiterExpirySeconds: TimeInterval = 5

    /// Minimum download spacing after a 429, slowest first. Each stage lasts
    /// `downloadRecoveryStageSeconds` from its first download, then the next applies.
    public var downloadRecoverySpacings: [TimeInterval] = [15, 7.5, 6]
    public var downloadRecoveryStageSeconds: TimeInterval = 60
    public var maxDownloadSpacingSeconds: TimeInterval = 60

    public init() {}

    /// For a config's editable "requests per minute" (§5.3): the margin of 2 is kept unused
    /// and downloads get two thirds of the rest, so the default 20 gives 18 and 12.
    public init(requestsPerMinute: Int, maxInFlightTotal: Int? = nil) {
        maxStartsPerWindow = max(1, requestsPerMinute - ProviderLimitDefaults.rateLimitSafetyMargin)
        downloadMaxStartsPerWindow = RetryDefaults.downloadMaxStarts(ofStarts: maxStartsPerWindow)
        self.maxInFlightTotal = maxInFlightTotal.map { max(1, $0) }
    }

    /// §6.3: one playback request at steady state, two when below low water or when the
    /// deficit to the ahead target is over two minutes. These are the numbers for a `healthy`
    /// config; in every other state `CloudGate` allows one text request in flight (§6.7
    /// rule 3) and simply issues no second permit.
    public func maxInFlightPlayback(bufferedSeconds: TimeInterval, deficitSeconds: TimeInterval) -> Int {
        bufferedSeconds < lowWaterSeconds || deficitSeconds > refillDeficitSeconds
            ? maxInFlightPlaybackRefilling
            : maxInFlightPlaybackSteady
    }
}

public struct RateLimiterUsage: Sendable, Equatable {
    public var startsInWindow: Int
    public var downloadStartsInWindow: Int
    public var inFlight: [RequestClass: Int]
    /// Non-nil while downloads are slowed after a 429.
    public var downloadSpacingSeconds: TimeInterval?
    /// The oldest start still inside the window. With `startsInWindow` it tells the
    /// `rateLimited` rule whether the per-minute limit was reachable (§6.7 case b).
    public var oldestStartInWindow: TimeInterval?
    /// The cap on starts per window this limiter enforces.
    public var maxStartsPerWindow: Int
    /// Requests still running that gave up their in-flight slot (`yieldInFlightSlot`):
    /// not in `inFlight`, since they no longer count toward their class's limit.
    public var yieldedInFlight: Int = 0

    /// The limiter's log as the 429 rule needs it. `requestsInFlight` is filled in by
    /// `CloudGate` from its own count.
    public var rateLimitContext: RateLimitContext {
        RateLimitContext(
            requestsInFlight: 1, startsInWindow: startsInWindow,
            oldestStartInWindow: oldestStartInWindow, maxStartsPerWindow: maxStartsPerWindow)
    }
}

/// Sliding-window log limiter for one subscription key (§6.5). Create one per key.
///
/// A slot is consumed when a request is sent and refunded only when the request was never
/// sent (`AttemptOutcome.neverSent`, table in §6.7). Reachability checks carry no key and
/// take no slot; a voice-list fetch with the key does (`RequestClass.voiceList`).
///
/// A lock-protected class rather than an actor so a scheduler can check and take a slot
/// without a suspension point. All decisions use the injected clock.
///
/// Priority: a playback or interactive request that was told to retry is remembered as
/// waiting until it is granted, canceled or goes stale; while it waits for a slot, no
/// download is granted, so downloads can never take the slot it was promised.
public final class SlidingWindowRateLimiter: Sendable {
    public let configuration: RateLimiterConfiguration
    private let clock: any TimeSource
    private let state = Mutex(State())

    public init(configuration: RateLimiterConfiguration = RateLimiterConfiguration(), clock: any TimeSource = SystemTimeSource()) {
        self.configuration = configuration
        self.clock = clock
    }

    /// Takes a slot for a request that is about to be sent.
    ///
    /// - Parameters:
    ///   - isPlaying: audio is playing now; limits downloads in flight.
    ///   - bufferedSeconds: audio ahead of the playhead. Defaults to "plenty".
    ///   - deficitSeconds: how far the buffer is below its target.
    public func tryAcquire(
        _ requestClass: RequestClass,
        isPlaying: Bool,
        bufferedSeconds: TimeInterval = .infinity,
        deficitSeconds: TimeInterval = 0
    ) -> AcquireResult {
        let now = clock.now()
        let config = configuration
        return state.withLock { state in
            state.prune(now: now, config: config)

            let inFlight = state.inFlight.values.count { $0 == requestClass }
            let inFlightLimit: Int = switch requestClass {
            case .interactive: config.maxInFlightInteractive
            case .playback: config.maxInFlightPlayback(bufferedSeconds: bufferedSeconds, deficitSeconds: deficitSeconds)
            case .download: isPlaying ? config.maxInFlightDownloadWhilePlaying : config.maxInFlightDownload
            case .voiceList: config.maxInFlightVoiceList
            }
            let overTotal = config.maxInFlightTotal.map { state.inFlight.count + state.yielded.count >= $0 } ?? false
            guard inFlight < inFlightLimit, !overTotal else {
                if requestClass.isPlaybackPriority {
                    let since = state.waiters[requestClass]?.since ?? now
                    state.waiters[requestClass] = Waiter(since: since, retryAt: nil)
                }
                return .waitForCompletion
            }

            var earliest = now
            if let last = state.lastGrantAt {
                earliest = max(earliest, last + config.minSpacingSeconds)
            }
            if let free = state.windowFreeTime(limit: config.maxStartsPerWindow, downloadsOnly: false, config: config) {
                earliest = max(earliest, free)
            }
            if requestClass == .download {
                if let free = state.windowFreeTime(limit: config.downloadMaxStartsPerWindow, downloadsOnly: true, config: config) {
                    earliest = max(earliest, free)
                }
                state.advanceDownloadRecovery(now: now, config: config)
                if let spacing = state.downloadSpacing, let last = state.lastDownloadGrantAt {
                    earliest = max(earliest, last + spacing)
                }
                // The waiting request goes first, then the spacing applies to this one.
                let yieldTo = state.waiters.values
                    .filter { $0.retryAt != nil || now - $0.since >= config.downloadYieldAfterSeconds }
                    .map { max($0.retryAt ?? now, now) + config.minSpacingSeconds }
                    .max()
                if let yieldTo {
                    earliest = max(earliest, yieldTo)
                }
            }

            guard earliest <= now else {
                if requestClass.isPlaybackPriority {
                    let since = state.waiters[requestClass]?.since ?? now
                    state.waiters[requestClass] = Waiter(since: since, retryAt: earliest)
                }
                return .retry(at: earliest)
            }

            state.nextID += 1
            let ticket = RateLimitTicket(id: state.nextID, requestClass: requestClass, startedAt: now)
            state.starts.append(Start(id: ticket.id, time: now, isDownload: requestClass == .download))
            state.inFlight[ticket.id] = requestClass
            state.lastGrantAt = now
            state.waiters[requestClass] = nil
            if requestClass == .download {
                state.lastDownloadGrantAt = now
                if state.downloadSpacing != nil, state.downloadStageStartedAt == nil {
                    state.downloadStageStartedAt = now
                }
            }
            return .granted(ticket)
        }
    }

    /// The request finished, with or without audio. Frees its in-flight slot (unless it was
    /// yielded already); the start still counts in the window.
    public func completed(_ ticket: RateLimitTicket) {
        let now = clock.now()
        let wakesAll = configuration.maxInFlightTotal != nil
        state.withLock { _ = $0.finish(ticket, now: now, wakesAll: wakesAll) }
    }

    /// The request was never sent (`AttemptOutcome.neverSent`: no path, DNS, connection or
    /// TLS failure, or metrics that show no request start), so the start is removed from the
    /// window. Every other outcome keeps its slot: a request that started may have reached
    /// the server. The one-second spacing after it is kept. A yielded ticket is refunded the
    /// same way. A ticket that is no longer in flight (already completed or refunded) is
    /// ignored: its start stays counted.
    public func refund(_ ticket: RateLimitTicket) {
        let now = clock.now()
        let wakesAll = configuration.maxInFlightTotal != nil
        state.withLock { state in
            guard state.finish(ticket, now: now, wakesAll: wakesAll) else { return }
            state.starts.removeAll { $0.id == ticket.id }
        }
    }

    /// Ends a request with what `CloudGate.finishText` decided: `refund` is true only for a
    /// request that was never sent.
    public func settle(_ ticket: RateLimitTicket, refund shouldRefund: Bool) {
        if shouldRefund { refund(ticket) } else { completed(ticket) }
    }

    /// The request no longer counts toward its class's in-flight limit, and is still
    /// running (design-2 §1.5: a flight of a superseded speed or voice, which is never
    /// canceled, should not hold the slot the new settings' first piece needs).
    ///
    /// Only the in-flight count changes: the start stays in the window and the one-second
    /// spacing after it stands, the ticket is settled later as before (`completed`,
    /// `refund` or `settle`; a refund still takes the start out of the window), and
    /// `usage().inFlight` no longer counts it. A request of the class waiting for the slot
    /// may come back now. A ticket that is not in flight, or was already yielded, is
    /// ignored. Returns true when the slot was yielded by this call.
    @discardableResult
    public func yieldInFlightSlot(_ ticket: RateLimitTicket) -> Bool {
        let now = clock.now()
        return state.withLock { state in
            guard let requestClass = state.inFlight.removeValue(forKey: ticket.id) else { return false }
            state.yielded[ticket.id] = requestClass
            state.freedSlot(of: requestClass, now: now)
            return true
        }
    }

    /// A playback or interactive request that was told to retry has been dropped.
    public func cancelWaiting(_ requestClass: RequestClass) {
        state.withLock { $0.waiters[requestClass] = nil }
    }

    /// A 429 was received on this key. Downloads restart at the slowest recovery spacing;
    /// if they were already slowed, their rate is halved.
    public func noteRateLimited() {
        let config = configuration
        state.withLock { state in
            if let current = state.downloadSpacing {
                state.downloadSpacing = min(current * 2, config.maxDownloadSpacingSeconds)
            } else {
                state.downloadSpacing = config.downloadRecoverySpacings.max()
            }
            state.downloadStageStartedAt = nil
        }
    }

    public func usage() -> RateLimiterUsage {
        let now = clock.now()
        let config = configuration
        return state.withLock { state in
            state.prune(now: now, config: config)
            var inFlight: [RequestClass: Int] = [:]
            for requestClass in state.inFlight.values {
                inFlight[requestClass, default: 0] += 1
            }
            return RateLimiterUsage(
                startsInWindow: state.starts.count,
                downloadStartsInWindow: state.starts.count { $0.isDownload },
                inFlight: inFlight,
                downloadSpacingSeconds: state.downloadSpacing,
                oldestStartInWindow: state.starts.first?.time,
                maxStartsPerWindow: config.maxStartsPerWindow,
                yieldedInFlight: state.yielded.count
            )
        }
    }

    // MARK: - State

    private struct Start {
        let id: UInt64
        let time: TimeInterval
        let isDownload: Bool
    }

    private struct Waiter {
        let since: TimeInterval
        /// When it was told to come back; nil while it waits for an in-flight slot.
        var retryAt: TimeInterval?
    }

    private struct State {
        var nextID: UInt64 = 0
        /// Starts still inside the window, oldest first.
        var starts: [Start] = []
        var inFlight: [UInt64: RequestClass] = [:]
        /// Requests still running that gave up their in-flight slot (`yieldInFlightSlot`):
        /// kept until they are settled.
        var yielded: [UInt64: RequestClass] = [:]
        /// Includes refunded starts: spacing is not refunded.
        var lastGrantAt: TimeInterval?
        var lastDownloadGrantAt: TimeInterval?
        var waiters: [RequestClass: Waiter] = [:]
        var downloadSpacing: TimeInterval?
        var downloadStageStartedAt: TimeInterval?

        /// A start at `s` occupies the window while `s + window > now`; the same expression
        /// gives the retry time, so a retry at that time is never denied by rounding.
        mutating func prune(now: TimeInterval, config: RateLimiterConfiguration) {
            starts.removeAll { $0.time + config.windowSeconds <= now }
            waiters = waiters.filter { waiter in
                waiter.value.retryAt.map { now <= $0 + config.waiterExpirySeconds } ?? true
            }
        }

        /// Frees the in-flight slot; a request of that class waiting for it may come back now.
        /// A yielded ticket has no slot left to free and is only forgotten. False when the
        /// ticket was neither in flight nor yielded. `wakesAll` (a cap on requests of every
        /// class, `maxInFlightTotal`): a request of any class waiting may come back now.
        mutating func finish(_ ticket: RateLimitTicket, now: TimeInterval, wakesAll: Bool = false) -> Bool {
            let requestClass: RequestClass
            if let yieldedClass = yielded.removeValue(forKey: ticket.id) {
                guard wakesAll else { return true }
                requestClass = yieldedClass
            } else {
                guard let flying = inFlight.removeValue(forKey: ticket.id) else { return false }
                requestClass = flying
            }
            if wakesAll {
                for waiting in waiters.keys { freedSlot(of: waiting, now: now) }
            } else {
                freedSlot(of: requestClass, now: now)
            }
            return true
        }

        /// A request of `requestClass` waiting for an in-flight slot may come back now.
        mutating func freedSlot(of requestClass: RequestClass, now: TimeInterval) {
            if waiters[requestClass]?.retryAt == nil {
                waiters[requestClass]?.retryAt = now
            }
        }

        /// When the window next has room under `limit`, or nil if it has room now.
        func windowFreeTime(limit: Int, downloadsOnly: Bool, config: RateLimiterConfiguration) -> TimeInterval? {
            let times = starts.lazy.filter { !downloadsOnly || $0.isDownload }.map(\.time)
            let count = times.count
            guard count >= limit else { return nil }
            guard limit > 0 else { return .infinity }
            return Array(times)[count - limit] + config.windowSeconds
        }

        mutating func advanceDownloadRecovery(now: TimeInterval, config: RateLimiterConfiguration) {
            guard let current = downloadSpacing, let started = downloadStageStartedAt,
                  now >= started + config.downloadRecoveryStageSeconds else { return }
            downloadSpacing = config.downloadRecoverySpacings.filter { $0 < current }.max()
            downloadStageStartedAt = nil
        }
    }
}
