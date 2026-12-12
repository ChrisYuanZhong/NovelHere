import CoreModel
import Foundation

/// Seek debounce (PLAN 6.2): no request until the target has been stable for about 600 ms,
/// or 1.5 s from the third seek within 10 s. A request planned for an earlier target that has
/// not been sent is dropped: it holds a `Ticket` that is no longer current. Five quick
/// "下一章" presses therefore cause at most one request.
///
/// A pure value: the caller passes monotonic seconds (`TimeSource`) into every call.
///
/// Three rules here are not in PLAN 6.2. Without them seeking would use up the request
/// starts of the minute, which PLAN 6.5 (18 starts per 60 s) and PLAN 12 ("never empty the
/// limiter") rule out: 20 seeks 3 s apart are 20 first requests in under a minute, and
/// seeks 5 to 8 s apart are a first and a second piece each.
/// - Seeking has a budget of `maxStartsPerWindow` (15) request starts in any rolling 60 s.
///   Every request sent within 60 s of the latest seek counts: the first piece of a seek
///   and the pieces that follow it at the new place (`start` records both).
/// - First pieces come first. A follow-up piece (the second piece after 3 s, the ramp) is
///   sent only when the budget still has room for it beside the first pieces of the seeks
///   to expect: with seeks coming every x seconds, 15 − 60 / x follow-up starts per rolling
///   minute, where x is the longer of the gap between the last two seeks and the time
///   since the last one. Seeks 5 s apart leave 3 a minute, 8 s apart 7; a single seek is
///   not held back (its second piece is due later than 4 s after it anyway).
/// - While seeks keep coming (the 1.5 s debounce is in force), the first requests of two
///   seeks are at least `rapidStartSpacingSeconds` (4 s) apart. Long runs of seeks are thus
///   served evenly, about three in four at 3 s apart, and the seek the listener finally
///   stays at never waits longer than that.
/// A held request is sent when its time comes, if its target is still the current one.
/// Later than 60 s after the latest seek nothing here applies: requests are playback's own.
///
/// **Not every new place is a seek** (design-2 §2.6 F1). A Play (cold start, resume, the
/// reader's open → seek → play) and a retune (a speed commit or an audio-affecting voice
/// edit) are not debounced: the caller asks `budgetReadyTime` instead of `readyTime` and
/// records their starts with `start(now:bypassingDebounce:countsTowardBudget:)`. A
/// retune's ladder starts share the seek budget (`countsTowardBudget`) whenever they come,
/// so 3 of the limiter's 18 starts a minute stay free whatever the number of releases.
public struct SeekDebouncer<Target: Hashable & Sendable>: Sendable, Hashable {
    public struct Configuration: Sendable, Hashable {
        public var debounceSeconds: TimeInterval
        public var rapidDebounceSeconds: TimeInterval
        /// The longer debounce applies from this many seeks ...
        public var rapidSeekCount: Int
        /// ... within this many seconds.
        public var rapidSeekWindowSeconds: TimeInterval
        /// First requests of a seek allowed in any rolling `startWindowSeconds`.
        public var maxStartsPerWindow: Int
        public var startWindowSeconds: TimeInterval
        /// While the longer debounce is in force, first requests of two seeks are at least
        /// this far apart.
        public var rapidStartSpacingSeconds: TimeInterval

        public init(
            debounceSeconds: TimeInterval = SeekBuyingDefaults.debounceSeconds,
            rapidDebounceSeconds: TimeInterval = SeekBuyingDefaults.rapidDebounceSeconds,
            rapidSeekCount: Int = SeekBuyingDefaults.rapidSeekCount,
            rapidSeekWindowSeconds: TimeInterval = SeekBuyingDefaults.rapidSeekWindowSeconds,
            maxStartsPerWindow: Int = SeekBuyingDefaults.maxSeekStartsPerMinute,
            startWindowSeconds: TimeInterval = SeekBuyingDefaults.seekStartWindowSeconds,
            rapidStartSpacingSeconds: TimeInterval = SeekBuyingDefaults.rapidSeekStartSpacingSeconds
        ) {
            self.debounceSeconds = max(debounceSeconds, 0)
            self.rapidDebounceSeconds = max(rapidDebounceSeconds, 0)
            self.rapidSeekCount = max(rapidSeekCount, 1)
            self.rapidSeekWindowSeconds = max(rapidSeekWindowSeconds, 0)
            self.maxStartsPerWindow = max(maxStartsPerWindow, 1)
            self.startWindowSeconds = max(startWindowSeconds, 0)
            self.rapidStartSpacingSeconds = max(rapidStartSpacingSeconds, 0)
        }
    }

    /// Proof that a request belongs to the seek target that was current when it was planned.
    public struct Ticket: Sendable, Hashable {
        public let target: Target
        /// Counts target changes; a ticket of an older generation is superseded.
        public let generation: Int
    }

    public let configuration: Configuration
    /// The latest seek target; nil before the first seek and after `clear()`.
    public private(set) var target: Target?
    public private(set) var generation = 0

    /// When the current target was set.
    private var stableSince: TimeInterval = 0
    /// The debounce chosen when the current target was set.
    private var debounce: TimeInterval = 0
    /// The current target was the third (or later) seek within 10 s.
    private var isRapid = false
    /// Times of recent target changes, for the "three seeks within 10 s" rule.
    private var seekTimes: [TimeInterval] = []
    /// Times at which a seek's first request was sent, for the rolling limit.
    private var startTimes: [TimeInterval] = []
    /// Times at which follow-up requests were sent within 60 s of a seek.
    private var followUpTimes: [TimeInterval] = []
    /// Seconds between the current target's seek and the one before it; nil for the first.
    private var previousSeekGap: TimeInterval?
    private var hasSeeked = false
    private var startedGeneration: Int?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// A seek, skip, chapter change or cold start aimed at `target`. Returns the ticket that
    /// requests for this target must carry. Seeking to the target that is already current
    /// changes nothing: it has been stable since it was first set.
    @discardableResult
    public mutating func seek(to target: Target, at now: TimeInterval) -> Ticket {
        if self.target == target { return Ticket(target: target, generation: generation) }
        let window = configuration.rapidSeekWindowSeconds
        seekTimes.removeAll { now - $0 >= window }
        seekTimes.append(now)
        previousSeekGap = hasSeeked ? max(now - stableSince, 0) : nil
        hasSeeked = true
        self.target = target
        generation += 1
        stableSince = now
        isRapid = seekTimes.count >= configuration.rapidSeekCount
        debounce = isRapid ? configuration.rapidDebounceSeconds : configuration.debounceSeconds
        return Ticket(target: target, generation: generation)
    }

    /// Forgets the target (playback stopped). Outstanding tickets are superseded.
    public mutating func clear() {
        guard target != nil else { return }
        target = nil
        generation += 1
    }

    /// The debounce that applies to the current target: 0.6 s, or 1.5 s when it was the
    /// third (or later) seek within 10 s.
    public var debounceSeconds: TimeInterval { debounce }

    /// False for a ticket whose target has been replaced: its request, if not yet sent, is
    /// dropped.
    public func isCurrent(_ ticket: Ticket) -> Bool {
        target != nil && ticket.generation == generation
    }

    /// Whether the first request of the current target has been recorded.
    public var hasStarted: Bool { target != nil && startedGeneration == generation }

    /// True while the current target was the third (or later) seek within 10 s and is
    /// younger than those 10 s: the listener is still on the way somewhere. The planner
    /// then keeps the first piece small (`AheadPlanner.Demand.seeksKeepComing`).
    public func seeksKeepComing(now: TimeInterval) -> Bool {
        target != nil && isRapid && now - stableSince < configuration.rapidSeekWindowSeconds
    }

    /// The time from which a request for the current target may be sent; nil without a
    /// target. Before the first request this is the end of the debounce, or later: 4 s after
    /// the previous seek's first request while seeks keep coming, and when the rolling
    /// budget of seek starts is used up. For the pieces after the first it is the time at
    /// which the budget has room for a follow-up piece (see the type's description); later
    /// than 60 s after the seek it is in the past.
    public func readyTime(now: TimeInterval) -> TimeInterval? {
        guard target != nil else { return nil }
        let window = configuration.startWindowSeconds
        let limit = configuration.maxStartsPerWindow
        let stable = stableSince + debounce
        // "Still in the window" is written as `start + window > now` everywhere, the same
        // sum that gives the time a start leaves it, so the two never disagree by rounding.
        let followUps = followUpTimes.filter { $0 + window > now }
        let recent = (startTimes.filter { $0 + window > now } + followUps).sorted()
        var ready = stable
        // Room appears when the oldest start that still counts leaves the window.
        if recent.count >= limit { ready = max(ready, recent[recent.count - limit] + window) }

        guard hasStarted else {
            if isRapid, let last = startTimes.last {
                ready = max(ready, last + configuration.rapidStartSpacingSeconds)
            }
            return ready
        }
        // A follow-up piece. Long after the seek the budget is not asked.
        let seekBudgetEnds = stableSince + window
        guard now < seekBudgetEnds else { return stable }
        // First pieces that must still fit beside this follow-up and those already sent.
        let room = limit - followUps.count - 1
        if room <= 0, let oldest = followUps.first {
            ready = max(ready, oldest + window)
        } else if room > 0 {
            // Seeks may come no faster than one per `pace` for the budget to hold.
            let pace = window / TimeInterval(room)
            if (previousSeekGap ?? 0) < pace { ready = max(ready, stableSince + pace) }
        }
        return min(ready, max(seekBudgetEnds, stable))
    }

    /// True when a request for the current target may be sent at `now`.
    public func mayRequest(now: TimeInterval) -> Bool {
        guard let ready = readyTime(now: now) else { return false }
        return now >= ready
    }

    /// When the rolling budget of seek starts has room for one more: `now` while fewer
    /// than `maxStartsPerWindow` starts counted in the last `startWindowSeconds`, else when
    /// the oldest that still counts leaves the window. A Play or a retune waits for this
    /// alone, never for the debounce or the spacing of seeks (F1).
    public func budgetReadyTime(now: TimeInterval) -> TimeInterval {
        let window = configuration.startWindowSeconds
        let limit = configuration.maxStartsPerWindow
        let recent = (startTimes + followUpTimes).filter { $0 + window > now }.sorted()
        guard recent.count >= limit else { return now }
        return max(now, recent[recent.count - limit] + window)
    }

    /// True when the budget has room now (`budgetReadyTime`).
    public func budgetAllows(now: TimeInterval) -> Bool {
        budgetReadyTime(now: now) <= now
    }

    /// Records that a request for the current target is being sent now, and returns its
    /// ticket. Nil when no request may be sent yet (`mayRequest`). Call it for every request
    /// that is sent: the first one for a target counts as a seek start, the following ones
    /// as follow-up starts while they fall within 60 s of the seek. Both use the same
    /// rolling budget.
    ///
    /// - `bypassingDebounce`: a Play's or a retune's request, which `budgetAllows` let
    ///   through (F1); it is recorded the same way.
    /// - `countsTowardBudget`: a retune's ladder step, which counts in the budget even
    ///   later than 60 s after the latest seek.
    public mutating func start(
        now: TimeInterval, bypassingDebounce: Bool = false, countsTowardBudget: Bool = false
    ) -> Ticket? {
        guard let target, bypassingDebounce || mayRequest(now: now) else { return nil }
        let window = configuration.startWindowSeconds
        startTimes.removeAll { $0 + window <= now }
        followUpTimes.removeAll { $0 + window <= now }
        if !hasStarted {
            startTimes.append(now)
            startedGeneration = generation
        } else if now - stableSince < window || countsTowardBudget {
            followUpTimes.append(now)
        }
        return Ticket(target: target, generation: generation)
    }
}
