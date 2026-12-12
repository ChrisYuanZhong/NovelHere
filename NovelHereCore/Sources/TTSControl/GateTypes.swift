import CoreModel
import Foundation

/// What a text request is for.
public enum TextPurpose: Sendable, Hashable, CaseIterable {
    /// The ahead buffer of what is playing.
    case playback
    /// Seek or cold start.
    case interactive
    /// Proactive buffering jobs and the far part of the ahead buffer (PLAN 6.5 "downloads").
    case buffering

    /// The limiter class a request of this purpose takes its slot in.
    public var requestClass: RequestClass {
        switch self {
        case .playback: .playback
        case .interactive: .interactive
        case .buffering: .download
        }
    }
}

/// Why the gate allows nothing right now.
public enum HoldReason: Sendable, Equatable {
    /// The config is not registered or is disabled.
    case notRegistered
    /// No audio is needed: paused by the user, or the buffer is at its target.
    case notNeeded
    /// Rule 1: the path monitor reports no path.
    case offline
    /// A failed check is waiting for its retry time.
    case waitingForCheck
    case checkInFlight
    /// One request in flight is all this state allows (rule 3), or the download limit is reached.
    case textInFlight
    /// Rule 4: the gap after a loss at the smallest size.
    case lossBackoff
    /// `serverTrouble`: the spacing after a 5xx.
    case serverBackoff
    /// Rule 6: strict mode's 5 minutes after a loss.
    case governor
    /// Buffering waits: while the governor is not normal (the wake time is when the mode
    /// ends by the rolling hour), while this config stands in for a higher one that is only
    /// rate-limited, or for playback's own requests outside `healthy`.
    case downloadsPaused
    /// `rateLimited`: the wait before the next probe.
    case cooldown
    /// `quotaSuspected` / `quotaExhausted`: the probe schedule.
    case quotaSchedule
    /// `authFailed` / `configError`: only a retry tap leads to a request.
    case waitingForUser
}

/// One URLSession per generation (PLAN 6.7 rules 2 and 5). When a permit carries a
/// generation the caller has not used for this host yet, it retires the old session
/// (`finishTasksAndInvalidate`, so responses still arriving finish) and creates a new one.
/// The check and the text request after it carry the same generation, so the check proves
/// DNS, TCP and TLS from scratch and the text request reuses the connection it opened.
/// A timed-out check does not change the generation.
public struct SessionGeneration: Hashable, Sendable, Comparable {
    public let rawValue: UInt64

    public static func < (lhs: SessionGeneration, rhs: SessionGeneration) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Permission to run one reachability check. Only `CloudGate.nextAction` and
/// `CloudGate.prepareToPlay` create it.
public struct CheckPermit: Sendable, Equatable {
    public let host: HostKey
    public let session: SessionGeneration
    /// 8 s to connect, 3 s for the answer on an open connection.
    public let connectTimeoutSeconds: TimeInterval
    public let answerTimeoutSeconds: TimeInterval
    /// Forced by a retry tap or playback command while the report says "no path" (rule 1's
    /// guard against a stale report). With truly no path iOS refuses it before a packet leaves.
    public let isForced: Bool
    let stamp: UInt64
}

/// Permission to send one text request. Only `CloudGate.nextAction` creates it.
public struct TextPermit<ConfigID: Hashable & Sendable>: Sendable, Equatable {
    public let config: ConfigID
    public let host: HostKey
    public let purpose: TextPurpose
    /// The planning cap in characters of TTS text. Pieces are whole sentences, so a single
    /// sentence longer than this is still one piece; 1 means exactly that: one sentence
    /// (after a response that delivered nothing, rule 3). `CloudGate.beginText` refuses
    /// anything larger than this, the longest sentence, or a single sentence.
    public let maxCharacters: Int
    /// The piece is a probe of a config that is rate-limited, over quota or rejected.
    let isProbe: Bool
    /// Non-nil while this config stands in for a higher one that is only rate-limited:
    /// buy at most this far ahead of the playhead.
    let aheadCapSeconds: TimeInterval?
    /// The request must be started by this time: the end of the passed check's 5 s, or of
    /// the 10 s since the host's last byte.
    public let expiresAt: TimeInterval
    public let session: SessionGeneration
    /// Everything the planner needs to know about this permit, ready to hand to
    /// `AheadPlanner.next`, `AheadPlanner.nextBufferingPiece` or `HandoffPlanner.limited(by:)`
    /// unchanged: the size cap (`maxCharacters`), the rule-4 size ceiling while it is in
    /// force, one request in flight outside `healthy`, whether download-class requests may
    /// go, the lower config's cap on seconds ahead (`aheadCapSeconds`), and for the first
    /// text after trouble the size the last response delivered.
    public let planningCaps: PlanningCaps
    let userSize: Int
    let limitedByCeiling: Bool
    let stamp: UInt64
}

/// A reachability check in flight. Only `CloudGate.beginCheck` creates it.
public struct CheckToken: Hashable, Sendable {
    public let host: HostKey
    public let session: SessionGeneration
    let id: UInt64
    let isForced: Bool
    /// `HostLink.checkEpoch` when the check was begun.
    let epoch: UInt64
}

/// What PLAN 6.7 rule 4 remembers about one host across a relaunch: where the link is on
/// the gap ladder, how long the gap still runs, and the size ceiling. `CloudGate.linkMemory`
/// produces it and `CloudGate.restoreLinkMemory` takes it back. Times are seconds from the
/// moment it was taken, so the app stores the wall-clock time with it and ages it on launch.
public struct LinkMemory: Sendable, Equatable, Codable {
    public var host: String
    /// Consecutive losses at the smallest size, less one per clean success (0...5).
    public var lossLevel: Int
    /// Seconds until the next text request may go; nil when no gap is open.
    public var gateOpensInSeconds: TimeInterval?
    /// The size ceiling in force, if any, and how long it lasts.
    public var ceiling: Int?
    public var ceilingSecondsLeft: TimeInterval
    /// Seconds for which that ceiling does not rise on clean successes.
    public var ceilingHeldSecondsLeft: TimeInterval

    public init(
        host: String, lossLevel: Int, gateOpensInSeconds: TimeInterval? = nil, ceiling: Int? = nil,
        ceilingSecondsLeft: TimeInterval = 0, ceilingHeldSecondsLeft: TimeInterval = 0
    ) {
        self.host = host
        self.lossLevel = lossLevel
        self.gateOpensInSeconds = gateOpensInSeconds
        self.ceiling = ceiling
        self.ceilingSecondsLeft = ceilingSecondsLeft
        self.ceilingHeldSecondsLeft = ceilingHeldSecondsLeft
    }

    /// The same memory `seconds` later (the time between saving it and the relaunch). The
    /// gap and the ceiling run out; the ladder position does not, since only a clean
    /// success steps it back.
    public func aged(by seconds: TimeInterval) -> LinkMemory {
        let elapsed = max(0, seconds)
        var copy = self
        copy.gateOpensInSeconds = gateOpensInSeconds.map { $0 - elapsed }.flatMap { $0 > 0 ? $0 : nil }
        copy.ceilingSecondsLeft = max(0, ceilingSecondsLeft - elapsed)
        copy.ceilingHeldSecondsLeft = max(0, ceilingHeldSecondsLeft - elapsed)
        if copy.ceilingSecondsLeft == 0 { copy.ceiling = nil }
        return copy
    }

    /// Nothing is left to remember: the ladder is at level 0, no gap is open and no ceiling
    /// is in force (it has run out, PLAN 6.6's 10 minutes). Such a memory starts nothing
    /// (decision 80: build 13 launched `degraded` from one 7 hours old).
    public var isSpent: Bool {
        lossLevel <= 0 && gateOpensInSeconds == nil && (ceiling == nil || ceilingSecondsLeft <= 0)
    }
}

/// What one config's own state keeps across a relaunch (design-3 §6.4): the run of 429
/// answers, and `quotaSuspected` / `quotaExhausted` with the time each was entered. On F0
/// a used-up month looks like a plain 429, and `quotaSuspected` takes four 429 probes over
/// ten minutes, which a download in the background spreads over several launches.
///
/// `ProviderHealth.memory` produces it and `ProviderHealth.restore` takes it back
/// (`CloudGate.configHealthMemory` / `restoreConfigHealth` for every config). Times are
/// seconds before the moment it was taken, as `LinkMemory`'s are: the app stores the
/// wall-clock time with it (`SavedLinkMemory.savedAt`) and ages it on launch with
/// `aged(by:)`. It is dropped after 24 h (`aged(by:)` returns nil), at the start of a new
/// usage month for the config's key (`SavedLinkMemory.agedConfigs`), and on any 200 (the
/// health has nothing left to remember, so the next save leaves it out).
///
/// A key or config error (`authFailed`, `configError`) is not remembered: it waits for the
/// user, and the edit that fixes it starts the config over anyway.
public struct ConfigHealthMemory: Sendable, Equatable, Codable {
    public enum QuotaState: String, Sendable, Hashable, Codable, CaseIterable {
        /// A run of 429 answers, no quota state yet (`rateLimited`).
        case none
        case suspected
        case exhausted
    }

    /// How long a memory is kept after its newest evidence.
    public static let lifetimeSeconds: TimeInterval = 24 * 60 * 60

    /// The config's id (not hashed: it is stored with the config's other rows).
    public var configID: String
    /// 429 answers in a row, counting the first (`ProviderHealth.State.rateLimited`'s
    /// `consecutive`). 0 in the quota states, where the run has ended in its verdict.
    public var consecutive429: Int
    /// The first 429 of the run.
    public var first429SecondsAgo: TimeInterval?
    /// The latest 429 (in the quota states: the latest rejected probe).
    public var last429SecondsAgo: TimeInterval?
    public var quotaState: QuotaState
    /// When `quotaSuspected` or `quotaExhausted` was entered.
    public var quotaEnteredSecondsAgo: TimeInterval?

    public init(
        configID: String, consecutive429: Int, first429SecondsAgo: TimeInterval? = nil,
        last429SecondsAgo: TimeInterval? = nil, quotaState: QuotaState = .none,
        quotaEnteredSecondsAgo: TimeInterval? = nil
    ) {
        self.configID = configID
        self.consecutive429 = max(0, consecutive429)
        self.first429SecondsAgo = first429SecondsAgo
        self.last429SecondsAgo = last429SecondsAgo
        self.quotaState = quotaState
        self.quotaEnteredSecondsAgo = quotaEnteredSecondsAgo
    }

    /// For storage, which keeps the times as wall-clock dates: the memory taken at
    /// `takenAt` from the dates of its events. A date after `takenAt` counts as "just then".
    public init(
        configID: String, consecutive429: Int, first429At: Date?, last429At: Date?,
        quotaState: QuotaState, quotaEnteredAt: Date?, takenAt: Date
    ) {
        func ago(_ date: Date?) -> TimeInterval? { date.map { max(0, takenAt.timeIntervalSince($0)) } }
        self.init(
            configID: configID, consecutive429: consecutive429, first429SecondsAgo: ago(first429At),
            last429SecondsAgo: ago(last429At), quotaState: quotaState, quotaEnteredSecondsAgo: ago(quotaEnteredAt))
    }

    /// For storage: the wall-clock dates of the events, for a memory taken at `takenAt`.
    public func dates(takenAt: Date) -> (first429At: Date?, last429At: Date?, quotaEnteredAt: Date?) {
        func date(_ ago: TimeInterval?) -> Date? { ago.map { takenAt.addingTimeInterval(-$0) } }
        return (date(first429SecondsAgo), date(last429SecondsAgo), date(quotaEnteredSecondsAgo))
    }

    /// The age of the newest evidence it holds; nil when it holds none.
    public var newestSecondsAgo: TimeInterval? {
        [first429SecondsAgo, last429SecondsAgo, quotaEnteredSecondsAgo].compactMap { $0 }.min()
    }

    /// The age of the oldest evidence it holds (where the run or the quota state began).
    public var oldestSecondsAgo: TimeInterval? {
        [first429SecondsAgo, last429SecondsAgo, quotaEnteredSecondsAgo].compactMap { $0 }.max()
    }

    /// Nothing worth restoring: no 429 and no quota state.
    public var isEmpty: Bool { consecutive429 == 0 && quotaState == .none }

    /// The same memory `seconds` later. Nil once its newest evidence is more than 24 h
    /// old, or when it is empty. A negative time (the wall clock was set back) counts as
    /// no time passed.
    public func aged(by seconds: TimeInterval) -> ConfigHealthMemory? {
        let elapsed = max(0, seconds.isFinite ? seconds : 0)
        var copy = self
        copy.first429SecondsAgo = first429SecondsAgo.map { $0 + elapsed }
        copy.last429SecondsAgo = last429SecondsAgo.map { $0 + elapsed }
        copy.quotaEnteredSecondsAgo = quotaEnteredSecondsAgo.map { $0 + elapsed }
        guard !copy.isEmpty, let newest = copy.newestSecondsAgo, newest <= Self.lifetimeSeconds else { return nil }
        return copy
    }

    /// True when the memory began before `date`, given that it was taken at `takenAt`: at
    /// the start of a new usage month for the key, what it says about the quota is over.
    public func began(before date: Date, takenAt: Date) -> Bool {
        guard let oldest = oldestSecondsAgo else { return false }
        return takenAt.addingTimeInterval(-oldest) < date
    }
}

/// A text request in flight. Only `CloudGate.beginText` creates it; provider entry points
/// should take one, so no text can be sent without the gate's permission.
public struct TextToken<ConfigID: Hashable & Sendable>: Hashable, Sendable {
    public let config: ConfigID
    public let host: HostKey
    public let session: SessionGeneration
    /// The limiter slot the request holds. Settle it with `TextSettlement.refundLimiterSlot`.
    public let ticket: RateLimitTicket
    public let startedAt: TimeInterval
    /// Counted characters reserved for the request.
    public let counted: Int
    let id: UInt64
}

/// What the gate allows next for one config.
public enum GateAction<ConfigID: Hashable & Sendable>: Sendable, Equatable {
    /// Send nothing. `wakeAt` is when to ask again; nil means only an event can change the
    /// answer, so no timer is needed. It is always nil while `offline`.
    case sendNothing(HoldReason, wakeAt: TimeInterval?)
    /// Run the free check (no key, no text) and report it with `finishCheck`.
    case runReachabilityCheck(CheckPermit)
    /// Send one piece of at most `maxCharacters`, at once.
    case sendText(TextPermit<ConfigID>)
}

/// What to do with the text of a finished request.
public enum PieceFollowUp: Sendable, Equatable {
    /// The audio is stored; nothing to do.
    case stored
    /// The range is a hole again (a dropped response keeps nothing, decision 81). It is
    /// requested again through the gate, never directly.
    case requestAgainThroughGate
    /// An undocumented status, or a 200 whose body is not audio (decision 81), on a config
    /// that has worked: asked once more, then the range is read by the on-device voice,
    /// never by the next server voice (`PieceErrorPolicy`). Not given for such an answer on
    /// the third piece in a row, which makes the config a `configError` instead.
    case retryOnceThenOnDeviceVoice
}

/// The result of `CloudGate.finishText`: what the request cost and what happens next.
public struct TextSettlement: Sendable, Equatable {
    public var outcome: AttemptOutcome
    /// The three ledger figures (PLAN 6.6). Pass `received` and `lost` to `UsageLedger.settle`.
    public var usage: RequestUsage
    /// True only when the request was never sent. Pass to `SlidingWindowRateLimiter.settle`.
    public var refundLimiterSlot: Bool
    public var ticket: RateLimitTicket
    public var followUp: PieceFollowUp
    /// A 429 was received: call `SlidingWindowRateLimiter.noteRateLimited()`.
    public var wasRateLimited: Bool
}

/// PLAN 6.7's state names, for one config, for the UI and the diagnostics log.
public enum CloudState: Sendable, Equatable {
    case healthy
    case offline
    case degraded
    case recovering
    case serverTrouble
    case rateLimited(until: TimeInterval, consecutive: Int)
    case quotaSuspected
    case quotaExhausted
    case authFailed
    case configError
}
