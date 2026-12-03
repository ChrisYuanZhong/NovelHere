import CoreModel
import Foundation

/// Chooses the cloud config playback should use from the user-ordered list (§5.4).
/// The on-device voice is not part of this list; see `LocalFallbackPolicy`.
public enum OnlineFallbackSelector {
    public struct Entry<ID: Hashable & Sendable>: Sendable {
        public var id: ID
        public var isEnabled: Bool
        public var health: ProviderHealth

        public init(id: ID, isEnabled: Bool = true, health: ProviderHealth) {
            self.id = id
            self.isEnabled = isEnabled
            self.health = health
        }
    }

    public enum Selection<ID: Hashable & Sendable>: Sendable, Equatable {
        case use(ID)
        /// Every enabled config is out for a reason of its own (or none is enabled).
        case noneUsable
    }

    /// - Parameters:
    ///   - configs: the user's order, primary first.
    ///   - current: the config in use, if any.
    ///
    /// Rules, in order:
    /// 1. A config above `current` that is answering again (its own state is `healthy`:
    ///    it answered a probe) wins: move back up. The caller applies the change at a
    ///    paragraph boundary.
    /// 2. `current` stays unless its failure belongs to the config. Network trouble never
    ///    moves the selection: an entry holds only the config-owned health, which has no
    ///    state for it (offline, degraded, recovering and serverTrouble live in `CloudGate`).
    /// 3. Otherwise move down to the next enabled config whose failure is not its own; if
    ///    there is none below, take the first such config anywhere in the list.
    public static func select<ID>(
        configs: [Entry<ID>],
        current: ID?,
        now: TimeInterval,
        bufferedSeconds: TimeInterval
    ) -> Selection<ID> {
        func isCandidate(_ entry: Entry<ID>) -> Bool {
            entry.isEnabled && !entry.health.failureBelongsToConfig(now: now, bufferedSeconds: bufferedSeconds)
        }

        guard let currentIndex = configs.firstIndex(where: { $0.id == current && $0.isEnabled }) else {
            return configs.first(where: isCandidate).map { .use($0.id) } ?? .noneUsable
        }
        if let higher = configs[..<currentIndex].first(where: { $0.isEnabled && $0.health.acceptsRegularRequests }) {
            return .use(higher.id)
        }
        if isCandidate(configs[currentIndex]) {
            return .use(configs[currentIndex].id)
        }
        let below = configs[(currentIndex + 1)...].first(where: isCandidate)
        return (below ?? configs.first(where: isCandidate)).map { .use($0.id) } ?? .noneUsable
    }

    /// PLAN 6.7: while a lower config plays because a higher one is only rate-limited, the
    /// lower one buys at most ~2 minutes ahead in pieces of at most 300 characters. On
    /// return, what it already stored is played out and the higher config's first piece is
    /// aimed at the sentence after it.
    ///
    /// - Returns: the cap for `current`, or nil when no enabled config above it is
    ///   `rateLimited` (a higher config that is over quota, rejected or misconfigured is
    ///   not coming back soon, so the lower one buys normally).
    public static func buyCap<ID>(
        configs: [Entry<ID>], current: ID, cap: LowerConfigBuyCap = LowerConfigBuyCap()
    ) -> LowerConfigBuyCap? {
        guard let currentIndex = configs.firstIndex(where: { $0.id == current }) else { return nil }
        let higherIsRateLimited = configs[..<currentIndex].contains { entry in
            guard entry.isEnabled, case .rateLimited = entry.health.state else { return false }
            return true
        }
        return higherIsRateLimited ? cap : nil
    }
}

/// How far a lower config buys while a higher one is only rate-limited. The planner applies
/// `aheadSeconds` to its buffer target; `CloudGate` applies `maxPieceCharacters` to permits.
public struct LowerConfigBuyCap: Sendable, Equatable {
    /// Seconds of listening ahead of the playhead.
    public var aheadSeconds = RetryDefaults.lowerConfigAheadSeconds
    public var maxPieceCharacters = RetryDefaults.lowerConfigPieceCharacters

    public init() {}
}

/// How long to wait for the cloud voice before the on-device voice reads (§6.7 "When the
/// buffer does run out"): the type of both waits, "When You Play or Jump" (播放或跳转时,
/// `playStartDefault`) and "When the Buffer Runs Out" (缓冲用尽时, `default`), decision 84.
///
/// Stored as its raw value. The raw values are written out, not taken from the case names,
/// so that renaming a case cannot change what a stored setting means; a new choice is a
/// new raw value.
public enum LocalVoiceGrace: String, Sendable, Hashable, CaseIterable, Codable {
    case immediately = "immediately"
    case seconds4 = "seconds4"
    case seconds10 = "seconds10"
    case seconds30 = "seconds30"
    case minute1 = "minute1"
    case minutes3 = "minutes3"
    case minutes5 = "minutes5"
    case never = "never"

    /// The wait when the buffer runs out while playing on (缓冲用尽时).
    public static let `default` = LocalVoiceGrace.seconds4
    /// The wait after a command of the listener (a Play, a move of the playhead, a change of
    /// speed or voice) with nothing stored where it starts (播放或跳转时, decision 84): long
    /// enough for the whole 100-character First Request on a link down to about 110 kbps.
    public static let playStartDefault = LocalVoiceGrace.seconds10

    /// Nil for `never`.
    public var seconds: TimeInterval? {
        switch self {
        case .immediately: 0
        case .seconds4: 4
        case .seconds10: 10
        case .seconds30: 30
        case .minute1: 60
        case .minutes3: 180
        case .minutes5: 300
        case .never: nil
        }
    }
}

/// What to do when the cloud buffer is empty. Separate from the online list: it does not
/// care why cloud audio is missing, only for how long, and whether the cloud can play at all.
public enum LocalFallbackPolicy {
    /// In the background, after this long with no audio at all, the normal pause path runs
    /// so the app stays resumable: iOS keeps it running there only while it plays (PLAN 6.7).
    public static let pauseAfterSilenceSeconds: TimeInterval = 60

    public enum Decision: Sendable, Equatable {
        /// There is cloud audio to play.
        case playBuffered
        /// Keep the engine running and publish "buffering". `remaining` = seconds until
        /// the decision changes (to the local voice or the pause path); nil when only
        /// cloud audio ends the wait (`never` in the foreground).
        case wait(remaining: TimeInterval?)
        case useLocalVoice
        case runPausePath
    }

    /// - Parameters:
    ///   - bufferedSeconds: cloud audio ahead of the playhead.
    ///   - stalledFor: seconds since the last audio was played with the buffer empty.
    ///   - graceSetting: the wait that applies (a command's or the buffer's, decision 84).
    ///   - cloudCanPlay: whether cloud audio can come now (`CloudPlayability.cloudCanPlay`:
    ///     false with no path, a failed check, the voice's server in trouble...). When it
    ///     can't, nothing is waited for: the on-device voice reads at once, unless the
    ///     setting is `never` (decision 84).
    ///   - isInBackground: the app is in the background. There, with `never` or a wait of a
    ///     minute or more, the pause path runs after `pauseAfterSilenceSeconds` of silence
    ///     (a one-minute wait included). In the foreground the wait is not a pause: it lasts
    ///     the whole grace, and with `never` until cloud audio comes (PLAN 6.7 "When the
    ///     buffer does run out").
    public static func decision(
        bufferedSeconds: TimeInterval, stalledFor: TimeInterval, graceSetting: LocalVoiceGrace, cloudCanPlay: Bool,
        isInBackground: Bool
    ) -> Decision {
        guard bufferedSeconds <= 0 else { return .playBuffered }
        let stalled = max(0, stalledFor)
        let grace = graceSetting.seconds
        let pausesInBackground = isInBackground && (grace ?? .infinity) >= pauseAfterSilenceSeconds
        let pauseAt = pausesInBackground ? pauseAfterSilenceSeconds : nil
        if let pauseAt, stalled >= pauseAt { return .runPausePath }
        if let grace, stalled >= grace || !cloudCanPlay { return .useLocalVoice }
        return .wait(remaining: [grace, pauseAt].compactMap { $0 }.min().map { $0 - stalled })
    }
}
