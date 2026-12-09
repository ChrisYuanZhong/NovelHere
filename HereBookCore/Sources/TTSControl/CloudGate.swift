import CoreModel
import Foundation

/// The single place that decides whether anything may be sent to a cloud voice (PLAN 6.7).
/// Two owner rules shape it: nothing is retried while there is no internet, and a retry is
/// something that can cost quota.
///
/// **Scopes.** The network path and the waste governor belong to the device; link trust
/// (check schedule, size ladder, size ceiling, loss gap, 5xx spacing) belongs to the host;
/// rate limit, quota, key and config errors belong to the config (`ProviderHealth`).
/// `OnlineFallbackSelector` is fed from the config-owned part only, so network trouble
/// cannot walk the online list.
///
/// **Use.** Ask `nextAction`; it answers "send nothing", "run the free check" or "send one
/// piece of at most n characters". A permit is turned into a token with `beginCheck` /
/// `beginText`, and the outcome is reported with `finishCheck` / `finishText` and that
/// token. Permits and tokens cannot be created outside this module, a permit is refused
/// once anything has changed since it was issued, and `nextAction` never issues a text
/// permit while `offline` or before a required check has passed. So sending text with no
/// path, or on an unproven link, is not something a caller can do by mistake.
///
/// **With the planner.** A text permit carries `planningCaps`: the size cap, the size
/// ceiling, one request in flight outside `healthy`, whether download-class requests may go,
/// the cap on seconds ahead and the size the last response delivered. The caller hands it
/// to the planner unchanged (`AheadPlanner.next(coverage:demand:caps:)`,
/// `HandoffPlanner.limited(by:)`) and sends the piece that comes back; it derives nothing.
/// `beginText` refuses a piece that is larger than the permit allows, so a caller that
/// planned without the caps cannot send a user-size piece during trouble.
/// The sequence, with no suspension point between `nextAction` and `beginText`:
///
///     nextAction -> .sendText(permit)
///     planner.next(..., caps: permit.planningCaps) -> piece
///       (on the on-device voice: HandoffPlanner.limited(by:).step first)
///     limiter.tryAcquire(class of the piece) -> ticket
///     beginText(permit, characters:, isSingleSentence:, counted:, ticket:) -> token; ledger.reserve(counted)
///     ... the request, on the URLSession of permit.session ...
///     AttemptClassifier.classify -> finishText(token, result:) -> settlement
///     limiter.settle(settlement.ticket, refund: settlement.refundLimiterSlot)
///     ledger.settle(reservation, received: settlement.usage.received, lost: settlement.usage.lost)
///     settlement.followUp -> a range that is handed on is excluded for this voice
///
/// `Tests/IntegrationTests/ListeningRig.swift` is this sequence, run against scripted links.
///
/// **What the app tells the gate besides requests.**
/// - Path reports: `pathChanged`. A re-created monitor that has not reported yet is
///   `.unknown`; the gate then asks for a check first and still recognizes a different
///   network when the first report comes.
/// - After the user saved an edit of a config: `register` again (host, tier) with
///   `credentialsChanged: true` when the key, region or URL changed, so that a config in
///   `authFailed` or `configError` is tried again; `setTier` when only the tier was marked.
/// - At launch: `restoreLosses` with every key's `UsageLedger.recentLosses()`,
///   `restoreLinkMemory` with what `linkMemory` returned when it was last saved, and
///   `restoreConfigHealth` with what `configHealthMemory` returned with it.
/// - When the next audio would come from a config before anything plays (a book opened):
///   `prepareToPlay`, which runs the owed check early.
/// - What `TextSettlement.followUp` says about the range of a finished request; ranges
///   handed on go to the planner as `AheadPlanner.Demand.excluded`.
///
/// A plain value: time is passed in as monotonic seconds, randomness through a generator.
public struct CloudGate<ConfigID: Hashable & Sendable>: Sendable, Equatable {
    public struct Policy: Sendable, Equatable {
        /// Rule 3: the first text after trouble, and every probe.
        public var smallPieceCharacters = RequestSize.smallPieceCharacters
        /// Sizes on consecutive clean successes; then the user's size.
        public var recoveryLadder = RetryDefaults.recoveryLadder
        public var sizeCeilingSeconds = RetryDefaults.sizeCeilingSeconds
        public var ceilingRaiseCleanSuccesses = RetryDefaults.ceilingRaiseCleanSuccesses
        public var lossGapLadder = RetryDefaults.lossGapLadder
        public var earlyAttemptSpacingSeconds = RetryDefaults.earlyAttemptSpacingSeconds
        public var fastChecksForEarlyAttempt = RetryDefaults.fastChecksForEarlyAttempt
        public var gapCheckIntervalSeconds = RetryDefaults.gapCheckIntervalSeconds
        public var gapRecoveryCheckIntervalSeconds = RetryDefaults.gapRecoveryCheckIntervalSeconds
        public var serverGapLadder = RetryDefaults.serverGapLadder
        public var briefOfflineSeconds = RetryDefaults.briefOfflineSeconds
        public var hostSilenceBeforeCheckSeconds = RetryDefaults.hostSilenceBeforeCheckSeconds
        public var checkValiditySeconds = RetryDefaults.checkValiditySeconds
        public var checkConnectTimeoutSeconds = RetryDefaults.checkConnectTimeoutSeconds
        public var checkAnswerTimeoutSeconds = RetryDefaults.checkAnswerTimeoutSeconds
        public var downloadMaxInFlight = RetryDefaults.downloadMaxInFlight
        public var downloadMaxInFlightWhilePlaying = RetryDefaults.downloadMaxInFlightWhilePlaying
        public var lowerConfigCap = LowerConfigBuyCap()
        /// Simulator builds: the simulator's path monitor can stick on "no path", so `.none`
        /// is treated as `degraded` (checks run) instead of `offline` (PLAN 6.7 rule 1).
        public var treatNoPathAsDegraded = false

        public init() {}
    }

    public let policy: Policy
    /// The latest path report.
    public private(set) var path = NetworkPath.unknown
    /// Rule 6, for the whole device.
    public private(set) var governor: WasteGovernor

    private var order: [ConfigID] = []
    private var configs: [ConfigID: ConfigEntry] = [:]
    private var links: [HostKey: HostLink] = [:]
    private var texts: [UInt64: TextFlight] = [:]
    private var nextID: UInt64 = 0
    /// Counts every change. A permit is valid only for the count it was issued at.
    private var stamp: UInt64 = 0

    private var offlineSince: TimeInterval?
    private var requestFailedWhileOffline = false
    /// A retry tap or playback command asked for one check although the report says "no path".
    private var forcedCheckPending = false
    /// That check passed: the report was stale. The path counts as available until the
    /// monitor reports something else.
    private var pathOverridden = false
    /// The network of the latest report that named one. Kept across `.unknown` (a
    /// re-created monitor), so that a different network is still recognized as different.
    private var lastKnownIdentity: NetworkIdentity?
    /// Set by `restoreLosses`: until this time a host starts unproven, at the small size.
    private var restoredTroubleUntil: TimeInterval?
    /// Config health restored before its config was registered (`restoreConfigHealth`),
    /// with the time it was restored at; applied by `register`.
    private var pendingHealth: [ConfigID: PendingHealth] = [:]

    public init(policy: Policy = Policy(), governor: WasteGovernor = WasteGovernor()) {
        self.policy = policy
        self.governor = governor
    }

    // MARK: - Configs

    /// Adds a config at the end of the user's order, or updates its host and tier.
    ///
    /// A host seen for the first time starts `healthy` with a check owed: on a cold start
    /// the first text request is always preceded by a check (rule 2c).
    ///
    /// **After an edit.** Call this again when the user saved a config. If the host is a
    /// different one, or `credentialsChanged` is true, the config's own state starts over
    /// as `healthy` with a check owed: what `authFailed`, `configError`, a rate limit or a
    /// quota state said was about the old key, region or URL (PLAN 6.7: "密钥或区域无效"
    /// carries a link to the config; saving the correction is what the user does there).
    /// If only `settingsChanged` is true, a `configError` and the run of piece errors start
    /// over (`ProviderHealth.resetAfterSettingsEdit`); the key's own states stay. Either
    /// way, a piece error or a 400 / 415 answering a request sent before the edit is about
    /// the config as it was and moves nothing (`ConfigEntry.editedAtID`). With the same
    /// host and no such change nothing is forgotten.
    ///
    /// - Parameters:
    ///   - hasSucceededBefore: a text request of this config has ever returned audio
    ///     (persisted by the app). Decides whether a TLS failure is a `configError`. Read
    ///     for a config that is new to the gate only.
    ///   - credentialsChanged: the key was edited. The success history is kept unless the
    ///     host changed too.
    ///   - settingsChanged: something else the server judges a request by was edited (the
    ///     model, the voice, the format, the URL's path; `CloudVoiceConfig.requestSettings`).
    ///   - now: the gate's clock. A new host starts `degraded` after `restoreLosses` only
    ///     while the restored loss is under 10 minutes old; nil (no clock) assumes it is.
    public mutating func register(
        _ config: ConfigID, host: HostKey, tier: ConfigTier = .unknown,
        hasSucceededBefore: Bool = false, isEnabled: Bool = true, credentialsChanged: Bool = false,
        settingsChanged: Bool = false, healthConfiguration: ProviderHealth.Configuration = ProviderHealth.Configuration(),
        now: TimeInterval? = nil
    ) {
        stamp += 1
        var owesCheck = false
        if var entry = configs[config] {
            let hostChanged = entry.host != host
            if hostChanged || credentialsChanged {
                entry.health.resetAfterEdit(keepSuccessHistory: !hostChanged)
                owesCheck = true
            } else if settingsChanged {
                entry.health.resetAfterSettingsEdit()
            }
            if hostChanged || credentialsChanged || settingsChanged { entry.editedAtID = nextID }
            entry.host = host
            entry.health.setTier(tier)
            entry.isEnabled = isEnabled
            configs[config] = entry
        } else {
            order.append(config)
            var health = ProviderHealth(tier: tier, hasSucceededBefore: hasSucceededBefore, configuration: healthConfiguration)
            if let pending = pendingHealth.removeValue(forKey: config) {
                health.restore(pending.memory, now: pending.restoredAt)
            }
            configs[config] = ConfigEntry(host: host, isEnabled: isEnabled, health: health)
        }
        if links[host] == nil {
            var link = HostLink()
            if let until = restoredTroubleUntil, now.map({ $0 < until }) ?? true {
                link.startUnproven(ceiling: policy.smallPieceCharacters, until: until)
            }
            links[host] = link
        }
        if owesCheck {
            links[host]?.mustCheck = true
            links[host]?.verifiedAt = nil
        }
    }

    public mutating func remove(_ config: ConfigID) {
        stamp += 1
        configs[config] = nil
        pendingHealth[config] = nil
        order.removeAll { $0 == config }
    }

    /// The user's order, primary first. Unknown ids are ignored; registered ids that are
    /// missing keep their relative order after the listed ones.
    public mutating func setOrder(_ newOrder: [ConfigID]) {
        stamp += 1
        let listed = newOrder.filter { configs[$0] != nil }
        order = listed + order.filter { !listed.contains($0) }
    }

    public mutating func setEnabled(_ isEnabled: Bool, for config: ConfigID) {
        stamp += 1
        configs[config]?.isEnabled = isEnabled
    }

    /// The user marked the key's tier. A config in `quotaSuspected` that is marked S0
    /// becomes `rateLimited` at the last step of the capacity ladder: S0 has no monthly
    /// quota, so that state "is never entered for a config marked S0" (PLAN 6.7).
    mutating func setTier(_ tier: ConfigTier, for config: ConfigID) {
        stamp += 1
        configs[config]?.health.setTier(tier)
    }

    /// Seeds the waste governor from the persisted loss record (`UsageLedger.recentLosses`)
    /// of every key, so a restart inside the hour does not forget what was lost.
    ///
    /// When the youngest of these losses is less than 10 minutes old (the life of a size
    /// ceiling, rule 4), every host that has not been heard from in this process, also one
    /// registered later, starts `degraded` with the ceiling at 80 until that loss is 10
    /// minutes old: a relaunch on a link that has just lost a request begins with a check
    /// and one small piece, not with a cold-start or user-size piece. A host that has
    /// answered since launch is left as it is; what it showed is newer than the record.
    /// The gap ladder itself comes back with `restoreLinkMemory`.
    public mutating func restoreLosses(_ losses: [LossAge], now: TimeInterval) {
        stamp += 1
        governor.restore(losses: losses.map { ($0.secondsAgo, $0.counted) }, now: now)
        guard let youngest = losses.filter({ $0.counted > 0 }).map({ max(0, $0.secondsAgo) }).min(),
              youngest < policy.sizeCeilingSeconds else { return }
        let until = now - youngest + policy.sizeCeilingSeconds
        restoredTroubleUntil = max(restoredTroubleUntil ?? until, until)
        for host in links.keys where links[host]?.isUntouched == true {
            links[host]?.startUnproven(ceiling: policy.smallPieceCharacters, until: until)
        }
    }

    /// What rule 4 remembers about each host that is not at rest: the position on the gap
    /// ladder, the time left until the gap ends, and the size ceiling. The app persists it
    /// (with the wall-clock time) whenever a text request ended in a loss or a clean
    /// success, and hands it back with `restoreLinkMemory` after a relaunch, aged by the
    /// time that passed (`LinkMemory.aged(by:)`). Hosts with nothing to remember are left out.
    public func linkMemory(now: TimeInterval) -> [LinkMemory] {
        links.compactMap { host, link in
            let gate = link.lossGateUntil.map { $0 - now }.flatMap { $0 > 0 ? $0 : nil }
            let ceiling = link.activeCeiling(now: now)
            guard link.lossLevel > 0 || gate != nil || ceiling != nil else { return nil }
            return LinkMemory(
                host: host.host, lossLevel: link.lossLevel, gateOpensInSeconds: gate, ceiling: ceiling,
                ceilingSecondsLeft: ceiling == nil ? 0 : link.ceilingUntil - now,
                ceilingHeldSecondsLeft: max(0, min(link.ceilingHeldUntil, link.ceilingUntil) - now))
        }.sorted { $0.host < $1.host }
    }

    /// Puts back what `linkMemory` returned before the app ended, so a relaunch does not
    /// start rule 4's gap ladder over on a link that is still bad. A remembered host starts
    /// `degraded`: a check, then one small piece, no sooner than the remembered gap allows.
    /// A memory with nothing left in it (`LinkMemory.isSpent`: level 0, its ceiling run out,
    /// no gap) is passed over: the host starts as a cold start does (decision 80).
    /// Hosts may be registered before or after this call.
    public mutating func restoreLinkMemory(_ memory: [LinkMemory], now: TimeInterval) {
        stamp += 1
        for entry in memory where !entry.isSpent {
            let host = HostKey(entry.host)
            var link = links[host] ?? HostLink()
            link.lossLevel = min(max(link.lossLevel, entry.lossLevel), policy.lossGapLadder.count)
            if let opensIn = entry.gateOpensInSeconds, opensIn > 0 {
                link.lossGateUntil = max(link.lossGateUntil ?? 0, now + opensIn)
            }
            if let ceiling = entry.ceiling, entry.ceilingSecondsLeft > 0 {
                link.startUnproven(ceiling: max(ceiling, policy.smallPieceCharacters), until: now + entry.ceilingSecondsLeft)
                link.ceilingHeldUntil = max(link.ceilingHeldUntil, now + entry.ceilingHeldSecondsLeft)
            } else {
                link.degrade(freshSession: false)
            }
            links[host] = link
        }
    }

    // MARK: - The one question

    /// What may be done for `config` right now. Pure: asking twice changes nothing and gives
    /// the same answer. This is the only source of permits.
    ///
    /// In order:
    /// 1. Nothing while no audio is needed (paused by the user, buffer at target).
    /// 2. Rule 1: nothing while `offline`, and no wake time. (One forced check after a
    ///    retry tap or playback command, to catch a stale report.)
    /// 3. Buffering (jobs and the far part of the ahead buffer) waits in careful and strict
    ///    mode (rule 6; the answer carries the time the mode ends by the rolling hour),
    ///    while this config stands in for a higher one that is only rate-limited (PLAN 6.7,
    ///    9), and while playback itself needs the link outside `healthy`.
    /// 4. The config's own wait (`rateLimited`, quota, key, config error).
    /// 5. One request in flight in every state except `healthy` (rule 3).
    /// 6. The gates of rule 4 (loss gap), `serverTrouble` and rule 6 (strict gap). While a
    ///    gate is closed no check runs either; the answer carries the time the gate opens.
    ///    The one early attempt of rule 4 lifts the loss gap for its check and its piece;
    ///    if that check fails the gap stands again. One exception (decision 80): while the
    ///    on-device voice stands in and rule 4's gap is the only gate, the free check runs
    ///    once a minute (and at once after a trigger), and three fast checks after a failed
    ///    one grant the early attempt (`finishCheck`), once per rung of the ladder; then
    ///    the checks stop until the rung changes. No text goes on a timer.
    /// 7. Rule 2: a check first - always outside `healthy`, and in `healthy` when a check is
    ///    owed (cold start, resume, new network) or no byte arrived from the host for 10 s.
    ///    A passed check is valid for 5 s.
    /// 8. Otherwise one piece, capped by the state, the size ceiling and the governor. The
    ///    permit carries the same limits as `PlanningCaps` for the planner
    ///    (`TextPermit.planningCaps`), so the caller derives nothing.
    ///
    /// - Parameter userSize: the "每次请求字数" setting (clamped to `RequestSize.largestRange`, 50...4,096).
    public func nextAction(
        for config: ConfigID, purpose: TextPurpose = .playback, now: TimeInterval, demand: AudioDemand, userSize: Int
    ) -> GateAction<ConfigID> {
        guard let entry = configs[config], entry.isEnabled, let link = links[entry.host] else {
            return .sendNothing(.notRegistered, wakeAt: nil)
        }
        let wanted = purpose == .buffering ? demand.hasUnfinishedBufferingJob : demand.playbackNeedsAudio
        guard wanted, let cadence = CheckSchedule.cadence(for: demand) else {
            return .sendNothing(.notNeeded, wakeAt: nil)
        }

        if isOffline {
            guard forcedCheckPending else { return .sendNothing(.offline, wakeAt: nil) }
            if link.checkInFlight != nil { return .sendNothing(.checkInFlight, wakeAt: nil) }
            return .runReachabilityCheck(checkPermit(host: entry.host, link: link, isForced: true))
        }

        let mode = governor.mode(now: now)
        let linkTrusted = link.phase == .trusted
        let healthy = linkTrusted && entry.health.state == .healthy
        let unrestricted = healthy && mode == .normal
        // PLAN 6.7 / 9 / 5.4: a config that stands in for a higher one that is only
        // rate-limited buys about 2 minutes ahead for playback and nothing else.
        let lowerCap = lowerConfigCap(for: config)

        if purpose == .buffering {
            // Rule 6: in careful and strict mode far-ahead buffering and buffering jobs are
            // paused, whether or not audio plays. Playback's own size-capped requests can
            // end the mode sooner; without them it ends when the losses leave the rolling
            // hour, and that time is the wake time.
            if mode != .normal {
                return .sendNothing(.downloadsPaused, wakeAt: governor.modeEndsByWindowAt(now: now))
            }
            // Jobs pause on rate limiting; the list is not a way to multiply quota.
            if lowerCap != nil {
                return .sendNothing(.downloadsPaused, wakeAt: nil)
            }
            if !unrestricted && demand.playbackNeedsAudio {
                return .sendNothing(.downloadsPaused, wakeAt: nil)
            }
            if unrestricted {
                let limit = demand.isPlaying ? policy.downloadMaxInFlightWhilePlaying : policy.downloadMaxInFlight
                if texts.values.count(where: { $0.purpose == .buffering }) >= limit {
                    return .sendNothing(.textInFlight, wakeAt: nil)
                }
            }
        }

        var gates: [(until: TimeInterval, reason: HoldReason)] = []
        var isProbe = false
        // With the on-device voice playing the buffer has already run out, so "shortly
        // before the buffer runs out" no longer says anything; the once-per-60-s rule does.
        let draining: TimeInterval = !demand.localVoiceActive && (demand.isPlaying || demand.isWaitingForNetwork)
            ? demand.bufferedSeconds : .infinity
        switch entry.health.probeSchedule(
            now: now, bufferedSeconds: draining,
            localVoicePlayingForThis: demand.localVoiceActive && isTopUsable(config)
        ) {
        case .flow:
            break
        case .waitForUser:
            return .sendNothing(.waitingForUser, wakeAt: nil)
        case .probe(let at):
            isProbe = true
            if at > now {
                let isQuota = entry.health.state == .quotaSuspected || entry.health.state == .quotaExhausted
                gates.append((at, isQuota ? .quotaSchedule : .cooldown))
            }
        }

        let singleFlight = !unrestricted || entry.health.requiresSingleFlight(now: now)
        if singleFlight {
            let inFlight = linkTrusted
                ? texts.values.count { $0.token.config == config }
                : texts.values.count { $0.token.host == entry.host }
            if inFlight > 0 { return .sendNothing(.textInFlight, wakeAt: nil) }
        }

        if let until = link.lossGateUntil, until > now, !link.earlyAttemptCredit {
            gates.append((until, .lossBackoff))
        }
        if let until = link.serverGateUntil, until > now {
            gates.append((until, .serverBackoff))
        }
        if let until = governor.nextTextTime(now: now), until > now {
            gates.append((until, .governor))
        }
        if let latest = gates.max(by: { $0.until < $1.until }) {
            // Decision 80 (5): the check is free, so while the on-device voice stands in for
            // the cloud voice inside rule 4's gap, it runs once a minute. A passed one sends
            // no text; three fast ones after a failed one are the early attempt's trigger
            // ("the link has come back"), once per rung of the ladder: once they have
            // granted it, checks stop until the rung changes or the gap opens.
            if gates.count == 1, latest.reason == .lossBackoff, purpose != .buffering, demand.localVoiceActive,
               !link.hasSpentGapAttempt {
                if link.checkInFlight != nil { return .sendNothing(.checkInFlight, wakeAt: nil) }
                let at = max(
                    link.nextCheckTime(now: now, cadence: cadence),
                    link.nextGapCheckTime(
                        now: now, interval: policy.gapCheckIntervalSeconds,
                        confirming: policy.gapRecoveryCheckIntervalSeconds))
                if at > now { return .sendNothing(.lossBackoff, wakeAt: min(at, latest.until)) }
                return .runReachabilityCheck(checkPermit(host: entry.host, link: link, isForced: false))
            }
            return .sendNothing(latest.reason, wakeAt: latest.until)
        }

        let expiresAt = proofExpiresAt(link, healthy: healthy)
        guard now <= expiresAt else {
            if link.checkInFlight != nil { return .sendNothing(.checkInFlight, wakeAt: nil) }
            let at = link.nextCheckTime(now: now, cadence: cadence)
            if at > now { return .sendNothing(.waitingForCheck, wakeAt: at) }
            return .runReachabilityCheck(checkPermit(host: entry.host, link: link, isForced: false))
        }

        let size = RequestSize.clamped(userSize, to: RequestSize.largestRange)
        var linkCap = size
        switch link.phase {
        case .trusted:
            break
        case .unverified:
            // Rule 3: at most 80, and no larger than what the last response delivered.
            linkCap = min(linkCap, policy.smallPieceCharacters, max(1, link.lastDeliveredCharacters ?? .max))
        case .recovering:
            if link.ladderIndex < policy.recoveryLadder.count {
                linkCap = min(linkCap, policy.recoveryLadder[link.ladderIndex])
            }
        case .serverTrouble:
            linkCap = min(linkCap, policy.smallPieceCharacters)
        }
        var ceilingInForce: Int?
        if let ceiling = link.activeCeiling(now: now), ceiling < size, ceiling <= linkCap {
            linkCap = ceiling
            ceilingInForce = ceiling
        }
        var cap = governor.maxPieceCharacters(linkCap, now: now)
        if isProbe { cap = min(cap, entry.health.maxPieceCharacters(userSize: size)) }
        if let lowerCap { cap = min(cap, lowerCap.maxPieceCharacters) }
        // A piece counts as "at the ceiling" only if the ceiling is what limits it.
        let limitedByCeiling = ceilingInForce == cap

        // What the planner is told. Nothing in it is a second rule: every number is one the
        // gate has just applied itself.
        let caps = PlanningCaps(
            maxPieceCharacters: cap,
            sizeCeiling: link.activeCeiling(now: now),
            maxRequestsInFlight: singleFlight ? 1 : nil,
            // A buffering permit is itself the permission for a download-class request. For
            // playback, the far part of the ahead buffer waits unless everything is normal.
            // A config under the lower-config cap sends no download-class request at all.
            allowsDownloads: (purpose == .buffering || unrestricted) && lowerCap == nil,
            maxAheadSeconds: lowerCap?.aheadSeconds,
            lastDeliveredCharacters: link.phase == .unverified ? link.lastDeliveredCharacters : nil)

        return .sendText(TextPermit(
            config: config, host: entry.host, purpose: purpose, maxCharacters: cap, isProbe: isProbe,
            aheadCapSeconds: lowerCap?.aheadSeconds, expiresAt: expiresAt,
            session: SessionGeneration(rawValue: link.generation), planningCaps: caps,
            userSize: size, limitedByCeiling: limitedByCeiling, stamp: stamp))
    }

    // MARK: - Checks

    /// Starts the check a permit allows. Nil when the permit is stale (anything changed
    /// since it was issued) or was already used.
    public mutating func beginCheck(_ permit: CheckPermit, now: TimeInterval) -> CheckToken? {
        guard permit.stamp == stamp, var link = links[permit.host], link.checkInFlight == nil else { return nil }
        stamp += 1
        nextID += 1
        link.checkInFlight = nextID
        if link.checkSequenceStartedAt == nil { link.checkSequenceStartedAt = now }
        links[permit.host] = link
        forcedCheckPending = false
        return CheckToken(
            host: permit.host, session: permit.session, id: nextID, isForced: permit.isForced, epoch: link.checkEpoch)
    }

    /// Reports a finished check.
    /// - Passed: text may follow for 5 s (ask `nextAction` at once). A slow pass (three
    ///   times the running median; over 500 ms while there is no median yet) restarts the
    ///   size ladder of a link that was at full size: "the next text request starts at the
    ///   small-piece ladder instead of the full size". A ladder that is being climbed is
    ///   not restarted, so a link whose checks are always slow still reaches the user's size.
    /// - Failed (no answer, 429, certificate failure): `degraded`, with no loss recorded and
    ///   nothing counted against the limiter, the ledger or the governor. An early attempt
    ///   of rule 4 that this check was for is over: the gap stands again.
    /// - Inside rule 4's gap (decision 80; checks run there only while the on-device voice
    ///   stands in): each check, passed or failed, puts the next a minute later. Three
    ///   consecutive fast passes after a failed check grant the early attempt; the two that
    ///   confirm the first follow 5 s apart. Fast passes with no failure before them grant
    ///   nothing: on a link whose checks pass and whose audio does not arrive, they say
    ///   nothing new. They grant it once per rung of the gap ladder
    ///   (`HostLink.hasSpentGapAttempt`).
    /// - 5xx: `serverTrouble`.
    /// - A certificate failure is a `configError` for every enabled config on the host
    ///   that has never succeeded (a wrong host; PLAN 6.7 state table) and network trouble
    ///   for the others. A check refused by policy (ATS, unsupported URL) is a
    ///   `configError` for every enabled config on the host and says nothing about the link.
    /// - A check that was begun before a resume from suspension or on another network
    ///   (an older session generation) does not pay the check that is owed since: its
    ///   round trip is kept for the median and nothing else is read from it.
    ///
    /// The check never judges a key: its 401 is the expected answer.
    /// Returns nil for an unknown or already finished token.
    @discardableResult
    public mutating func finishCheck(_ token: CheckToken, result: CheckResult, now: TimeInterval) -> CheckVerdict? {
        guard let begunOn = links[token.host], begunOn.checkInFlight == token.id else { return nil }
        stamp += 1
        links[token.host]?.checkInFlight = nil
        let verdict = ReachabilityCheck.verdict(for: result)
        guard token.session.rawValue == begunOn.generation, token.epoch == begunOn.checkEpoch else {
            // Begun before a resume or on another network: it proves nothing about now.
            if case .passed(let roundTrip) = verdict { links[token.host]?.noteRoundTrip(roundTrip) }
            if result == .noPath { staleReportOverrideEnded(now: now) }
            return verdict
        }
        switch result {
        case .certificateFailure:
            for id in order where configs[id]?.host == token.host && configs[id]?.isEnabled == true
                && configs[id]?.health.hasEverSucceeded == false {
                configs[id]?.health.recordConfigError()
            }
        case .refusedByPolicy:
            for id in order where configs[id]?.host == token.host && configs[id]?.isEnabled == true {
                configs[id]?.health.recordConfigError()
            }
            return verdict
        case .answered, .noAnswer, .noPath:
            break
        }
        if token.isForced, isOffline {
            // The forced check of rule 1. With truly no path it fails before a packet
            // leaves, and nothing changes: still offline, no timer.
            guard verdict != .failed else { return verdict }
            // Any answer means the report was stale: the path counts as available until
            // the monitor reports something else.
            pathOverridden = true
            // The check proved its own session: the text after it runs there (rule 2,
            // Connection), not on a new one nothing has proved.
            leaveOffline(now: now, keepingSessionOf: token.host)
        }
        if result == .noPath { staleReportOverrideEnded(now: now) }
        guard var link = links[token.host] else { return verdict }
        let inLossGap = link.isInLossGap(now: now)
        if inLossGap { link.lastGapCheckEndedAt = now }
        switch verdict {
        case .passed(let roundTrip):
            let median = ReachabilityCheck.median(of: link.roundTrips)
            link.verifiedAt = now
            link.mustCheck = false
            link.checkSequenceStartedAt = nil
            link.lastCheckEndedAt = nil
            if ReachabilityCheck.isSlow(roundTrip: roundTrip, median: median), link.phase == .trusted {
                link.ladderIndex = 0
                link.phase = .recovering
            }
            if ReachabilityCheck.isFast(roundTrip: roundTrip, median: median) {
                link.fastCheckStreak += 1
                if inLossGap {
                    link.noteFastCheckInGap(
                        now: now, needed: policy.fastChecksForEarlyAttempt, spacing: policy.earlyAttemptSpacingSeconds)
                } else if link.fastCheckStreak >= policy.fastChecksForEarlyAttempt {
                    link.fastCheckStreak = 0
                    link.grantEarlyAttempt(now: now, spacing: policy.earlyAttemptSpacingSeconds)
                }
            } else {
                link.fastCheckStreak = 0
            }
            link.noteRoundTrip(roundTrip)
            links[token.host] = link

        case .failed:
            link.fastCheckStreak = 0
            if inLossGap { link.gapCheckFailed = true }
            link.lastCheckEndedAt = now
            // Rule 4: the early attempt an event granted ends with its check.
            link.earlyAttemptCredit = false
            link.degrade(freshSession: link.phase != .unverified)
            links[token.host] = link

        case .serverTrouble:
            link.fastCheckStreak = 0
            link.earlyAttemptCredit = false
            link.verifiedAt = nil
            link.checkSequenceStartedAt = nil
            link.lastCheckEndedAt = nil
            link.enterServerTrouble(now: now, ladder: policy.serverGapLadder)
            links[token.host] = link
        }
        return verdict
    }

    // MARK: - Text

    /// Starts the text request a permit allows. Nil when the permit is stale, expired or
    /// already used; ask `nextAction` again.
    ///
    /// Nil also for a piece that is larger than the permit allows, and then nothing has
    /// changed: the size limits of rules 3, 4 and 6 cannot be passed by a caller that
    /// planned without the permit's caps. A piece is whole sentences, so one sentence may
    /// be longer than the cap: accepted are `characters` up to the cap, up to the longest
    /// sentence the splitter produces (`RequestSize.longestSentenceCharacters`), and any
    /// piece that is a single sentence.
    ///
    /// - Parameters:
    ///   - characters: characters of TTS text in the piece.
    ///   - isSingleSentence: the piece is one sentence (it is sent whole whatever the cap).
    ///   - counted: counted characters of the request (`BillableCounter`), as reserved in
    ///     the ledger.
    ///   - ticket: the limiter slot taken for it. Requiring it here keeps the limiter in
    ///     the path of every text request.
    public mutating func beginText(
        _ permit: TextPermit<ConfigID>, characters: Int, isSingleSentence: Bool = false, counted: Int,
        ticket: RateLimitTicket, now: TimeInterval
    ) -> TextToken<ConfigID>? {
        guard permit.stamp == stamp, now <= permit.expiresAt,
              configs[permit.config] != nil, var link = links[permit.host] else { return nil }
        guard isSingleSentence
                || characters <= max(permit.maxCharacters, RequestSize.longestSentenceCharacters) else { return nil }
        stamp += 1
        nextID += 1
        // An early attempt inside the loss gap is spent by using it, and the 60 s to the
        // next one run from the attempt, not from the event that granted it.
        let isEarlyAttempt = link.lossGateUntil.map { $0 > now } ?? false
        if isEarlyAttempt {
            link.earlyAttemptCredit = false
            link.lastEarlyAttemptAt = now
        }
        links[permit.host] = link
        let token = TextToken(
            config: permit.config, host: permit.host, session: permit.session, ticket: ticket,
            startedAt: now, counted: max(0, counted), id: nextID)
        texts[nextID] = TextFlight(
            token: token, purpose: permit.purpose, characters: max(0, characters),
            cap: permit.maxCharacters, userSize: permit.userSize,
            limitedByCeiling: permit.limitedByCeiling, isEarlyAttempt: isEarlyAttempt,
            troubleEpoch: link.troubleEpoch, startedOn: path.identity?.primary, lastByteAt: nil)
        return token
    }

    /// Bytes of a response arrived. Keeps the host's "last byte" time current (rule 2b)
    /// and the request's own (rule 5: a response that is delivering is never aborted).
    /// Bytes of a request on an older session (it started before a change of network or
    /// before the link degraded, and is finishing) keep that request alive but prove
    /// nothing about the session new requests use.
    public mutating func noteBytesReceived(_ token: TextToken<ConfigID>, now: TimeInterval) {
        guard texts[token.id] != nil else { return }
        stamp += 1
        texts[token.id]?.lastByteAt = now
        links[token.host]?.noteByte(now: now, session: token.session)
    }

    public mutating func finishText(
        _ token: TextToken<ConfigID>, result: TextResult, limiterUsage: RateLimiterUsage? = nil,
        repeatsPieceError: Bool = false, now: TimeInterval
    ) -> TextSettlement? {
        var generator = SystemRandomNumberGenerator()
        return finishText(
            token, result: result, limiterUsage: limiterUsage, repeatsPieceError: repeatsPieceError, now: now,
            using: &generator)
    }

    /// Reports the outcome of a text request (classify it with `AttemptClassifier`).
    ///
    /// | Outcome | Characters | Slot | Effect |
    /// |---|---|---|---|
    /// | never sent | none | refunded | `degraded` (a check comes first), no loss back-off; rounds of check and unsent text follow the failed-check schedule, which decays until a request is really sent or a trigger comes; policy and first-time TLS failures are a `configError` |
    /// | not fully sent | none | kept | `degraded`, no loss back-off; the same schedule |
    /// | 429 / 401 / 403 | none | kept | the config's own state |
    /// | 5xx | none | kept | `serverTrouble` |
    /// | 400 / 415 | none | kept | `configError` at the first one (the server rejects the voice or the model); never sent again; one sent before the config's last edit moves nothing |
    /// | possibly sent | all lost | kept | loss: rules 4 and 6, `degraded` |
    /// | started then dropped | all lost (nothing of it is kept, decision 81) | kept | loss: rules 4 and 6, `degraded` |
    /// | 200, clean end, body not audio (decision 81) | all lost | kept | rule 6 only; as an undocumented status: piece error (asked once more, then the on-device voice reads the range), `configError` at the third piece in a row with one on a config that has worked (the repeat of a piece is not counted again), or at the first on one that never succeeded; one sent before the config's last edit moves nothing |
    /// | complete | used | kept | success; "clean" if faster than playback; one already in flight when the server rejected the key or the settings does not undo that |
    ///
    /// A loss "at the smallest size" (rule 4's gap) is judged by the piece that was sent:
    /// at most 80 characters, or one sentence under a cap of at most 80. A lost early
    /// attempt keeps the ladder position: the gap of that level starts again from the
    /// loss. A response that delivered nothing leaves one sentence for the next piece
    /// (rule 3: "no larger than what the last response actually delivered").
    ///
    /// A request that was sent before the link last got into trouble and completes
    /// afterward is stored and counted as received, and that is all: it is not "the first
    /// successful text request after degraded", it does not step the gap ladder back, and
    /// it is not a clean success for rule 6.
    ///
    /// - Parameters:
    ///   - limiterUsage: the limiter's log at this moment; read for a 429 only.
    ///   - repeatsPieceError: the request asked again for a piece that got a piece error
    ///     (`PieceFollowUp.retryOnceThenOnDeviceVoice`). Its own piece error is not counted
    ///     again: the run that makes a `configError` is of pieces.
    ///   - generator: jitter of the 429 capacity wait.
    /// - Returns: nil for an unknown or already finished token.
    public mutating func finishText<R: RandomNumberGenerator>(
        _ token: TextToken<ConfigID>, result: TextResult, limiterUsage: RateLimiterUsage? = nil,
        repeatsPieceError: Bool = false, now: TimeInterval, using generator: inout R
    ) -> TextSettlement? {
        guard let flight = texts.removeValue(forKey: token.id) else { return nil }
        stamp += 1
        var link = links[token.host] ?? HostLink()
        var health = configs[token.config]?.health
        let reserved = token.counted
        var settlement = TextSettlement(
            outcome: result.outcome, usage: RequestUsage(reserved: reserved, received: 0, lost: 0),
            refundLimiterSlot: AttemptClassifier.cost(of: result.outcome).refundsLimiterSlot,
            ticket: token.ticket, followUp: .requestAgainThroughGate, wasRateLimited: false)
        var endedGovernorMode: WasteGovernor.Mode?
        // The server rejected the key or the settings (`ConfigEntry.rejectedAtID`).
        var rejected = false

        if result.outcome != .complete, path == .none { requestFailedWhileOffline = true }

        switch result.outcome {
        case .complete:
            settlement.usage.received = reserved
            settlement.followUp = .stored
            link.noteByte(now: now, session: token.session)
            // A piece already in flight when the server rejected the key or the settings
            // (several of one voice often are) proves nothing against the rejection: the
            // voice stays out, and the rejected request is never sent again (owner,
            // 2026-12-08). Its audio is kept.
            if !predatesRejection(token) { health?.recordSuccess(now: now) }
            link.endUnsentSequence()
            // Sent before the link last degraded (a loss, a failed check, a 5xx): it
            // proves nothing about the link as it is now.
            guard flight.troubleEpoch == link.troubleEpoch else { break }
            let clean = result.deliveredFasterThanPlayback
            // The ladder climbs on clean successes, to the rung above the size that was
            // really sent: a piece held down by the governor, by the size of the last
            // delivery or by any other cap proves nothing about a larger rung.
            let nextRung = policy.recoveryLadder.firstIndex { $0 > flight.cap } ?? policy.recoveryLadder.count
            switch link.phase {
            case .trusted:
                break
            case .unverified, .serverTrouble:
                // `recovering` is entered by the first successful text request, never by a check.
                link.phase = .recovering
                link.ladderIndex = clean ? nextRung : 0
                link.serverStep = 0
                link.serverGateUntil = nil
            case .recovering:
                if clean {
                    if flight.cap >= flight.userSize {
                        link.phase = .trusted
                        link.lastLossCeiling = nil
                    } else {
                        link.ladderIndex = nextRung
                    }
                }
            }
            if clean {
                link.lastDeliveredCharacters = nil
                // A clean success means text flows: no gap is open after it ("a link that
                // has become good is not held back"). The level steps back one per clean
                // success - of a piece that is not smaller than the size whose loss opened
                // the gap. A piece cut down to what the last response delivered (rule 3)
                // proves nothing about 80 characters: if it stepped the ladder back, a link
                // that carries 40 characters but not 80 would lose a piece every 15 s for
                // ever. With the level kept, the 80-character loss that follows on such a
                // link steps the ladder further.
                link.openLossGate()
                if flight.cap >= min(policy.smallPieceCharacters, flight.userSize) {
                    link.stepLossLadderBack()
                }
                if flight.limitedByCeiling {
                    link.noteCleanSuccessAtCeiling(
                        raiseAfter: policy.ceilingRaiseCleanSuccesses, ladder: policy.recoveryLadder,
                        userSize: flight.userSize, now: now)
                }
                endedGovernorMode = governor.recordCleanSuccess(now: now)
            } else {
                governor.recordSlowSuccess()
            }

        case .invalidAudio:
            // Decision 81: the transfer ended clean and the body is not audio. The link
            // delivered, so it is no link loss; it is the provider's answer, handled as one
            // the service does not document (`httpStatus`'s `default` below). The service
            // answered 200, so the characters are taken as counted, and they bought nothing.
            settlement.usage.lost = reserved
            link.noteByte(now: now, session: token.session)
            link.endUnsentSequence()
            governor.recordLoss(counted: reserved, now: now)
            if settlePieceError(token, repeated: repeatsPieceError, health: &health, followUp: &settlement.followUp) {
                rejected = true
            }

        case .httpStatus(let status):
            link.noteByte(now: now, session: token.session)
            link.endUnsentSequence()
            switch status {
            case 200..<300:
                // The classifier never produces this; treated as a complete response.
                settlement.usage.received = reserved
                settlement.followUp = .stored
                if !predatesRejection(token) { health?.recordSuccess(now: now) }
            case 429:
                settlement.wasRateLimited = true
                if result.hints.bodyMentionsQuota || result.hints.replenishAfter != nil {
                    health?.recordQuotaExhausted(replenishAfter: result.hints.replenishAfter, now: now)
                } else {
                    var context = limiterUsage?.rateLimitContext ?? .none
                    context.requestsInFlight = 1 + texts.values.count { $0.token.config == token.config }
                    health?.recordRateLimited(
                        retryAfter: result.hints.retryAfter, requestStartedAt: token.startedAt,
                        context: context, now: now, using: &generator)
                }
            case 401:
                health?.recordUnauthorized()
                rejected = true
            case 403:
                if result.hints.bodyMentionsQuota || result.hints.replenishAfter != nil {
                    health?.recordQuotaExhausted(replenishAfter: result.hints.replenishAfter, now: now)
                } else {
                    health?.recordUnauthorized()
                    rejected = true
                }
            case 400, 415:
                // The server rejects the voice or the model (owner, 2026-12-08): the
                // voice's settings are wrong, whatever the text. "Voice settings error" at
                // the first one; the identical request is never sent again, and the
                // selector moves playback to the next server voice. One sent before the
                // last edit is about the settings as they were: the range is asked again.
                guard !predatesEdit(token) else { break }
                health?.recordConfigError()
                rejected = true
            case 500...:
                link.verifiedAt = nil
                link.enterServerTrouble(now: now, ladder: policy.serverGapLadder)
            default:
                // An answer the service does not document (a wrong path, a redirect).
                if settlePieceError(token, repeated: repeatsPieceError, health: &health, followUp: &settlement.followUp) {
                rejected = true
            }
            }

        case .neverSent(let cause):
            if cause == .noPath { staleReportOverrideEnded(now: now) }
            switch cause {
            case .policy:
                health?.recordConfigError()
            case .tls where health?.hasEverSucceeded == false:
                health?.recordConfigError()
            case .canceled:
                break
            case .noPath, .dns, .connection, .tls:
                // A link that is already unproven has a new session already.
                link.degrade(freshSession: link.phase != .unverified)
                link.countUnsentText(now: now)
            }

        case .notFullySent:
            link.degrade(freshSession: link.phase != .unverified)
            link.countUnsentText(now: now)

        case .possiblySent, .startedThenDropped:
            let lost = reserved
            settlement.usage.received = 0
            settlement.usage.lost = lost
            if result.outcome == .startedThenDropped { link.noteByte(now: now, session: token.session) }
            // Rule 3: the next piece is no larger than what this response delivered. One
            // that delivered nothing (no response at all, or a 200 cut at once) leaves one
            // sentence, which the planner makes of 0. A request that was canceled because
            // its network went away (rule 5) delivered nothing for a reason that says
            // nothing about the network that took over: what it did deliver counts, and
            // "nothing" leaves the size unknown, so the small piece.
            let delivered = result.outcome == .startedThenDropped ? max(0, result.deliveredCharacters) : 0
            link.lastDeliveredCharacters = result.canceledBecauseNetworkWentAway && delivered == 0 ? nil : delivered
            governor.recordLoss(counted: lost, now: now)
            // (Before `degrade`: whether the request was sent after the link last got
            // into trouble is read from the count that `degrade` advances.)
            link.lowerCeiling(
                afterLosing: flight.characters, now: now, seconds: policy.sizeCeilingSeconds,
                smallPiece: policy.smallPieceCharacters,
                sentAfterTheLastLoss: flight.troubleEpoch == link.troubleEpoch && !result.canceledBecauseNetworkWentAway)
            link.degrade(freshSession: true)
            link.restartCheckSequence()
            // A loss at the smallest size is what lengthens the gap - judged by the piece
            // that was sent, not by the permit: a 60-character first piece under a
            // full-size permit is such a loss. A request canceled because its network
            // went away counts for rule 6 but not here.
            if !result.canceledBecauseNetworkWentAway,
               min(flight.cap, flight.characters) <= policy.smallPieceCharacters {
                if flight.isEarlyAttempt {
                    link.restartLossGap(now: now, ladder: policy.lossGapLadder)
                } else {
                    link.stepLossLadder(now: now, ladder: policy.lossGapLadder)
                }
            }
        }

        links[token.host] = link
        if let health { configs[token.config]?.health = health }
        if rejected { configs[token.config]?.rejectedAtID = nextID }
        if let ended = endedGovernorMode, let cap = governor.pieceCharacters(in: ended) {
            // Sizes resume from the ceiling, not from the user's size.
            for host in links.keys {
                links[host]?.resumeFromCeiling(cap, now: now, seconds: policy.sizeCeilingSeconds, ladderCount: policy.recoveryLadder.count)
            }
        }
        return settlement
    }

    /// A piece error: an undocumented status, or a 200 whose body is not audio (decision 81).
    /// On a config that never succeeded it is a `configError` at once (a format or path to
    /// fix). On one that has worked, the third piece in a row with no success in between is
    /// a `configError` too (owner, 2026-12-08), and the selector moves playback to the next
    /// server voice as after a 400; fewer are asked once more, then read by the on-device
    /// voice (`PieceErrorPolicy`). The repeat of a piece (`repeated`) is not counted again.
    /// One sent before the config's last edit is about the config as it was: it moves
    /// nothing, and the range is asked again through the gate.
    /// - Returns: true when the config became a `configError` after having worked: the
    ///   server rejected the voice's settings, which pieces already in flight do not undo.
    private func settlePieceError(
        _ token: TextToken<ConfigID>, repeated: Bool, health: inout ProviderHealth?, followUp: inout PieceFollowUp
    ) -> Bool {
        guard var current = health else {
            followUp = .retryOnceThenOnDeviceVoice
            return false
        }
        guard !predatesEdit(token) else { return false }
        defer { health = current }
        guard current.hasEverSucceeded else {
            current.recordConfigError()
            return false
        }
        if !repeated, current.recordPieceError() { return true }
        followUp = .retryOnceThenOnDeviceVoice
        return false
    }

    /// The request was sent before the config's last edit (`ConfigEntry.editedAtID`).
    private func predatesEdit(_ token: TextToken<ConfigID>) -> Bool {
        guard let editedAt = configs[token.config]?.editedAtID else { return false }
        return token.id <= editedAt
    }

    /// The request was in flight when the server rejected its config's key or settings,
    /// and the config is still out for it (`authFailed`, `configError`). A request started
    /// after the rejection (a retry tap's) succeeds as any other, and an edit ends the
    /// state.
    private func predatesRejection(_ token: TextToken<ConfigID>) -> Bool {
        guard let entry = configs[token.config], let rejectedAt = entry.rejectedAtID, token.id <= rejectedAt else {
            return false
        }
        return entry.health.state == .authFailed || entry.health.state == .configError
    }

    // MARK: - Events

    /// A report of the path monitor. An identical report changes nothing.
    ///
    /// - `.none`: `offline` for every config. Nothing is sent, checked or timed; responses
    ///   still delivering bytes are left alone.
    /// - A path after `.none`: `degraded` (a check first) - unless the spell was under 5 s
    ///   and no request failed in it, in which case the previous state and size are
    ///   restored after one passed check. The session is retired either way.
    /// - A different network (Wi-Fi <-> cellular, another Wi-Fi network, VPN up or down):
    ///   a check is owed before the next text and a new session is used.
    /// - `.unknown` (the monitor was re-created and has not reported yet) proves nothing:
    ///   a check is owed before the next text. The network of the last report is
    ///   remembered, so when the first report after it names a different network, that is
    ///   a change of network like any other.
    /// - Any change is a trigger: it starts a check, never a text request, and it may grant
    ///   the one early attempt of rule 4.
    ///
    /// - Returns: the text requests in flight. Ask `cancellationAdvice` for each; under
    ///   rule 5 only a request whose interface is gone and that is silent for 3 s may be
    ///   canceled.
    @discardableResult
    public mutating func pathChanged(to newPath: NetworkPath, now: TimeInterval) -> [TextToken<ConfigID>] {
        guard newPath != path else { return [] }
        stamp += 1
        let wasOffline = isOffline
        path = newPath
        pathOverridden = false
        // A forced check is owed until one starts or a path is reported. The monitor the
        // same play command re-creates reports `.unknown` and then, with truly no path,
        // `.none` again: neither has done the check the command forces.
        if newPath != .none, newPath != .unknown { forcedCheckPending = false }

        if newPath == .none {
            if policy.treatNoPathAsDegraded {
                for host in links.keys {
                    guard var link = links[host] else { continue }
                    link.degrade(freshSession: link.phase != .unverified)
                    links[host] = link
                }
            } else if !wasOffline {
                offlineSince = now
                requestFailedWhileOffline = false
            }
        } else if wasOffline {
            leaveOffline(now: now)
        } else {
            // Compared with the last network that was reported, also across `.unknown`.
            // Before any report nothing is known to have changed (and a check is owed anyway).
            let sameNetwork: Bool = if let before = lastKnownIdentity, let after = newPath.identity {
                before.isSameNetwork(as: after)
            } else {
                true
            }
            for host in links.keys {
                guard var link = links[host] else { continue }
                link.restartCheckSequence()
                if newPath == .unknown {
                    link.mustCheck = true
                    link.verifiedAt = nil
                } else if !sameNetwork {
                    link.generation += 1
                    link.mustCheck = true
                    link.verifiedAt = nil
                    link.grantEarlyAttempt(now: now, spacing: policy.earlyAttemptSpacingSeconds)
                }
                links[host] = link
            }
        }
        if let identity = newPath.identity { lastKnownIdentity = identity }
        return texts.values.map(\.token).sorted { $0.id < $1.id }
    }

    /// Rule 5: may this running request be canceled now that the path changed?
    public func cancellationAdvice(for token: TextToken<ConfigID>, now: TimeInterval) -> CancellationAdvice {
        guard let flight = texts[token.id] else { return .leaveRunning }
        return PathChangeCancellation.advice(
            startedOn: flight.startedOn, path: path, lastActivityAt: flight.lastByteAt ?? token.startedAt, now: now)
    }

    /// The app returned to the foreground: a trigger (a check at once where one is being
    /// retried) and possibly the early attempt of rule 4.
    public mutating func foreground(now: TimeInterval) {
        stamp += 1
        trigger(now: now, grantsEarlyAttempt: true)
    }

    /// Any playback command: play, resume, skip, seek, from the app, the lock screen,
    /// headphones or Siri. A trigger; may grant the early attempt; forces one check even
    /// when the report says "no path".
    ///
    /// - Parameter startsPlayback: the command starts or resumes playback (not a skip or
    ///   seek while playing). Only then does it ask for one probe of a config in a quota
    ///   state (`quotaSuspected`: "only when the user starts playback or taps retry").
    public mutating func playbackCommand(now: TimeInterval, startsPlayback: Bool = true) {
        stamp += 1
        trigger(now: now, grantsEarlyAttempt: true)
        if isOffline { forcedCheckPending = true }
        guard startsPlayback else { return }
        for config in order { configs[config]?.health.userStartedPlayback(now: now) }
    }

    /// The retry tap. As a playback command, and it also asks every config that is out for
    /// a reason of its own for one probe (never sooner than the 30 s floor or a wait the
    /// server stated).
    public mutating func userRetry(now: TimeInterval) {
        stamp += 1
        trigger(now: now, grantsEarlyAttempt: true)
        if isOffline { forcedCheckPending = true }
        for config in order { configs[config]?.health.userRetry(now: now) }
    }

    /// The app was resumed after suspension: a check is owed before the next text on every
    /// host (rule 2c). The app re-creates the path monitor and reports its first value.
    public mutating func resumedFromSuspension(now: TimeInterval) {
        stamp += 1
        for host in links.keys {
            links[host]?.mustCheck = true
            links[host]?.verifiedAt = nil
            // A check that was begun before the suspension does not pay this one.
            links[host]?.checkEpoch += 1
        }
        trigger(now: now, grantsEarlyAttempt: false)
    }

    /// Something else got an answer from this host (a keyed voice-list fetch, for example).
    /// It is a trigger; it starts a check, never text. It ran on another session, so it is
    /// not a byte on the session new text requests use (rule 2b).
    public mutating func hostAnswered(_ host: HostKey, now: TimeInterval) {
        guard var link = links[host] else { return }
        stamp += 1
        link.restartCheckSequence()
        links[host] = link
    }

    /// F2 of design-2 §2.6: the reader opened a book, or 听书 or the full player shows one,
    /// and the next audio would come from `config`. When the next Play would owe a
    /// reachability check, this is that check, run now: it is free (no key, no text), and
    /// the connection it opens is the one the text requests after it reuse. Its validity is
    /// unchanged (5 s from passing): a Play later than that checks again, as one round trip
    /// on the warm connection. Use the permit as one from `nextAction`: `beginCheck`, the
    /// probe, `finishCheck`.
    ///
    /// Nil when no check is owed (one passed less than 5 s ago, or a byte arrived in the
    /// last 10 s while `healthy`) or none may run: the config is unknown or off; the path
    /// is `offline` (only a playback command or a retry tap forces a check then); a check
    /// is in flight or waits for its retry time; a gate is closed (rule 4's loss gap,
    /// `serverTrouble`'s spacing, rule 6's strict gap); or the config waits for the user
    /// (`authFailed`, `configError`). Pure, like `nextAction`.
    public func prepareToPlay(for config: ConfigID, now: TimeInterval) -> CheckPermit? {
        guard let entry = configs[config], entry.isEnabled, let link = links[entry.host],
              !isOffline, link.checkInFlight == nil else { return nil }
        if case .waitForUser = entry.health.probeSchedule(now: now, bufferedSeconds: .infinity) { return nil }
        if let until = link.lossGateUntil, until > now, !link.earlyAttemptCredit { return nil }
        if let until = link.serverGateUntil, until > now { return nil }
        if let until = governor.nextTextTime(now: now), until > now { return nil }
        let healthy = link.phase == .trusted && entry.health.state == .healthy
        guard now > proofExpiresAt(link, healthy: healthy),
              link.nextCheckTime(now: now, cadence: .relaxed) <= now else { return nil }
        return checkPermit(host: entry.host, link: link, isForced: false)
    }

    /// The reset day of this config's usage month began: one probe in a quota state.
    public mutating func quotaResetDayBegan(for config: ConfigID, now: TimeInterval) {
        stamp += 1
        configs[config]?.health.quotaResetDayBegan(now: now)
    }

    // MARK: - Answers for the UI, the planner and the selector

    /// True while rule 1 is in force: no path, nothing is sent.
    public var isOffline: Bool {
        path == .none && !policy.treatNoPathAsDegraded && !pathOverridden
    }

    /// PLAN 6.7's state name for one config. `offline` first, then the config's own state,
    /// then the state of the link to its host. Nil for an unknown config.
    public func state(for config: ConfigID, now: TimeInterval) -> CloudState? {
        guard let entry = configs[config] else { return nil }
        if isOffline { return .offline }
        switch entry.health.state {
        case .rateLimited(let until, let consecutive): return .rateLimited(until: until, consecutive: consecutive)
        case .quotaSuspected: return .quotaSuspected
        case .quotaExhausted: return .quotaExhausted
        case .authFailed: return .authFailed
        case .configError: return .configError
        case .healthy: break
        }
        switch links[entry.host]?.phase ?? .trusted {
        case .trusted: return .healthy
        case .unverified: return .degraded
        case .recovering: return .recovering
        case .serverTrouble: return .serverTrouble
        }
    }

    /// The config-owned health: the only thing the online list is walked on.
    public func health(for config: ConfigID) -> ProviderHealth? {
        configs[config]?.health
    }

    /// The user-ordered list as `OnlineFallbackSelector` takes it.
    public func selectorEntries() -> [OnlineFallbackSelector.Entry<ConfigID>] {
        order.compactMap { id in
            configs[id].map { OnlineFallbackSelector.Entry(id: id, isEnabled: $0.isEnabled, health: $0.health) }
        }
    }

    /// The config playback should use (PLAN 5.4). Network trouble never moves it.
    public func selection(current: ConfigID?, now: TimeInterval, bufferedSeconds: TimeInterval) -> OnlineFallbackSelector.Selection<ConfigID> {
        OnlineFallbackSelector.select(configs: selectorEntries(), current: current, now: now, bufferedSeconds: bufferedSeconds)
    }

    /// Non-nil while `config` stands in for a higher config that is only rate-limited: it
    /// buys at most ~2 minutes ahead, in pieces of at most 300 characters.
    public func lowerConfigCap(for config: ConfigID) -> LowerConfigBuyCap? {
        OnlineFallbackSelector.buyCap(configs: selectorEntries(), current: config, cap: policy.lowerConfigCap)
    }

    /// Counted characters lost in the rolling hour ("已发送未收到音频", device-wide).
    public func lostInWindow(now: TimeInterval) -> Int { governor.lostInWindow(now: now) }

    /// Text requests in flight, oldest first.
    public var textsInFlight: [TextToken<ConfigID>] {
        texts.values.map(\.token).sorted { $0.id < $1.id }
    }

    // MARK: - Internals

    /// Until when text may go without a check (rule 2): 5 s after a passed check, or 10 s
    /// after the host's last byte while `healthy` and no check is owed.
    private func proofExpiresAt(_ link: HostLink, healthy: Bool) -> TimeInterval {
        let verifiedUntil = link.verifiedAt.map { $0 + policy.checkValiditySeconds } ?? -.infinity
        // A byte proves the session it arrived on: after a new session (another network,
        // the end of an offline spell) only a check or a byte on that session counts.
        let bytesProveUntil = healthy && !link.mustCheck && link.lastByteGeneration == link.generation
            ? link.lastByteAt.map { $0 + policy.hostSilenceBeforeCheckSeconds } ?? -.infinity
            : -.infinity
        return max(verifiedUntil, bytesProveUntil)
    }

    private func checkPermit(host: HostKey, link: HostLink, isForced: Bool) -> CheckPermit {
        CheckPermit(
            host: host, session: SessionGeneration(rawValue: link.generation),
            connectTimeoutSeconds: policy.checkConnectTimeoutSeconds,
            answerTimeoutSeconds: policy.checkAnswerTimeoutSeconds, isForced: isForced, stamp: stamp)
    }

    /// The first enabled config whose key is not rejected, misconfigured or over quota.
    private func isTopUsable(_ config: ConfigID) -> Bool {
        let top = order.first { id in
            guard let entry = configs[id], entry.isEnabled else { return false }
            switch entry.health.state {
            case .healthy, .rateLimited: return true
            case .quotaSuspected, .quotaExhausted, .authFailed, .configError: return false
            }
        }
        return top == config
    }

    private mutating func trigger(now: TimeInterval, grantsEarlyAttempt: Bool) {
        for host in links.keys {
            links[host]?.restartCheckSequence()
            if grantsEarlyAttempt {
                links[host]?.grantEarlyAttempt(now: now, spacing: policy.earlyAttemptSpacingSeconds)
            }
        }
    }

    /// The system itself refused a request for lack of a path while a "no path" report was
    /// being overridden: the report is right after all. Back to `offline`.
    private mutating func staleReportOverrideEnded(now: TimeInterval) {
        guard pathOverridden else { return }
        pathOverridden = false
        offlineSince = now
        requestFailedWhileOffline = true
    }

    /// - Parameter checkedHost: the host whose forced check just passed on its current
    ///   session; that session is kept. Every other host's session is retired.
    private mutating func leaveOffline(now: TimeInterval, keepingSessionOf checkedHost: HostKey? = nil) {
        let brief = (offlineSince.map { now - $0 < policy.briefOfflineSeconds } ?? false) && !requestFailedWhileOffline
        offlineSince = nil
        requestFailedWhileOffline = false
        for host in links.keys {
            guard var link = links[host] else { continue }
            if host != checkedHost { link.generation += 1 }
            link.restartCheckSequence()
            if brief {
                // The previous state and size come back after one passed check.
                link.mustCheck = true
                link.verifiedAt = nil
            } else {
                link.degrade(freshSession: false)
            }
            link.grantEarlyAttempt(now: now, spacing: policy.earlyAttemptSpacingSeconds)
            links[host] = link
        }
    }

    private struct ConfigEntry: Sendable, Equatable {
        var host: HostKey
        var isEnabled: Bool
        var health: ProviderHealth
        /// The latest id handed out (`nextID`) when the server last rejected this config's
        /// key or settings (a 401, a plain 403, a 400 or a 415, or a piece error on the third
        /// piece in a row on a config that has worked). A text request with an id up to it was already
        /// in flight then: its success does not undo the rejection.
        var rejectedAtID: UInt64?
        /// The latest id handed out (`nextID`) when the user last edited the config's key,
        /// host or request settings (`register`). A text request with an id up to it was
        /// sent with the config as it was: its piece error or 400 / 415 moves nothing.
        var editedAtID: UInt64?
    }

    private struct PendingHealth: Sendable, Equatable {
        var memory: ConfigHealthMemory
        var restoredAt: TimeInterval
    }

    private struct TextFlight: Sendable, Equatable {
        let token: TextToken<ConfigID>
        let purpose: TextPurpose
        let characters: Int
        /// The cap the permit carried.
        let cap: Int
        let userSize: Int
        let limitedByCeiling: Bool
        /// The request used the one early attempt of rule 4 (it was sent inside the loss gap).
        let isEarlyAttempt: Bool
        /// `HostLink.troubleEpoch` when the request was sent.
        let troubleEpoch: UInt64
        /// The primary interface when the request was sent.
        let startedOn: NetworkInterface?
        var lastByteAt: TimeInterval?
    }
}

// MARK: - Config health across a relaunch (design-3 §6.4)

extension CloudGate where ConfigID == String {
    /// What each config's own state keeps across a relaunch (`ProviderHealth.memory`): the
    /// run of 429 answers and the quota states, in the user's order, then the memories
    /// restored for configs that have not registered since, aged to `now`. Configs with
    /// nothing to keep are left out, so a config that got a 200 drops out at the next save.
    /// The app saves it with `linkMemory` (`SavedLinkMemory.configs`) on every 429, every
    /// change of a config's state, and the saves `linkMemory` already has.
    public func configHealthMemory(now: TimeInterval) -> [ConfigHealthMemory] {
        let registered = order.compactMap { id in configs[id]?.health.memory(configID: id, now: now) }
        let waiting = pendingHealth.keys.sorted().compactMap { id in
            pendingHealth[id].flatMap { $0.memory.aged(by: now - $0.restoredAt) }
        }
        return registered + waiting
    }

    /// Puts back what `configHealthMemory` returned before the app ended, aged by the wall
    /// clock (`SavedLinkMemory.agedConfigs`), next to `restoreLinkMemory`. Each config takes
    /// its own memory if it has learned nothing in this process (`ProviderHealth.restore`).
    /// Configs may be registered before or after this call: one registered later takes its
    /// memory when it registers.
    public mutating func restoreConfigHealth(_ memory: [ConfigHealthMemory], now: TimeInterval) {
        stamp += 1
        for entry in memory {
            if configs[entry.configID] != nil {
                configs[entry.configID]?.health.restore(entry, now: now)
            } else {
                pendingHealth[entry.configID] = PendingHealth(memory: entry, restoredAt: now)
            }
        }
    }
}

/// Trust in the link to one host: the part of PLAN 6.7 that is neither the device's (path,
/// governor) nor the config's.
struct HostLink: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        /// `healthy`.
        case trusted
        /// `degraded`: no text until a check passes.
        case unverified
        /// The size ladder is being climbed.
        case recovering
        case serverTrouble
    }

    static let roundTripSamples = 15

    var phase = Phase.trusted
    /// Index into the recovery ladder of the next piece.
    var ladderIndex = 0
    /// A check is owed before the next text whatever the state: cold start, resume from
    /// suspension, a new network, the end of a brief offline spell.
    var mustCheck = true
    var verifiedAt: TimeInterval?
    /// When the host last delivered a byte of a text response, and the session it was on.
    var lastByteAt: TimeInterval?
    var lastByteGeneration: UInt64 = 0
    /// Characters the last dropped response delivered (rule 3).
    var lastDeliveredCharacters: Int?
    /// One URLSession per value.
    var generation: UInt64 = 1
    /// Counts the times the link got into trouble (`degraded`, `serverTrouble`). A text
    /// request that was sent under an older count proves nothing about the link when it
    /// completes.
    var troubleEpoch: UInt64 = 0
    /// Counts resumes from suspension. With `generation` it tells whether a check that
    /// ends now was begun for the link as it is now.
    var checkEpoch: UInt64 = 0

    // Rule 4
    /// Consecutive losses at the smallest size, less one per clean success.
    var lossLevel = 0
    var lossGateUntil: TimeInterval?
    var earlyAttemptCredit = false
    var lastEarlyAttemptAt: TimeInterval?
    var ceiling: Int?
    var ceilingUntil: TimeInterval = 0
    var cleanSuccessesAtCeiling = 0
    /// Until this time the ceiling does not rise on clean successes (see `lowerCeiling`).
    var ceilingHeldUntil: TimeInterval = 0
    /// The ceiling the latest loss set; nil once the user's size was proven again.
    var lastLossCeiling: Int?

    // serverTrouble
    var serverStep = 0
    var serverGateUntil: TimeInterval?

    // Rule 2
    var checkInFlight: UInt64?
    /// Start of the current run of failed checks; nil when the next check may go at once.
    var checkSequenceStartedAt: TimeInterval?
    /// When the latest failed check of the run ended. Intervals run from the end of one
    /// check to the start of the next, so a check that takes its whole timeout does not
    /// shorten the pause after it.
    var lastCheckEndedAt: TimeInterval?
    /// Start of the current run of text requests that failed before they were sent, and
    /// the time of the latest. A passed check does not end the run (the check passes and
    /// the text still does not leave); a request that really was sent does, and a trigger.
    var unsentSequenceStartedAt: TimeInterval?
    var lastUnsentAt: TimeInterval?
    var roundTrips: [TimeInterval] = []
    var fastCheckStreak = 0

    // Rule 4 with rule 2 (decision 80): checks inside the loss gap while the on-device
    // voice stands in.
    /// When the last check inside the gap ended, passed or failed; nil after a trigger.
    var lastGapCheckEndedAt: TimeInterval?
    /// A check inside the gap failed since the gap opened or since the early attempt the
    /// last three fast checks granted: fast checks now say the link came back.
    var gapCheckFailed = false
    /// The rung of the gap ladder (`lossLevel`) at which checks inside the gap last granted
    /// the early attempt. They grant it once per rung: a link whose text is always lost and
    /// whose checks fail and pass in turn (patchy cellular) is otherwise sent a paid piece
    /// every 70 s or so, on the check schedule (review finding voice-code-2). With it, the
    /// steady state with every text lost stays rule 6's 2 requests an hour.
    var gapAttemptGrantedAtLevel: Int?

    /// The checks inside the gap have granted their early attempt at this rung: they stop
    /// until the rung changes or the gap opens.
    var hasSpentGapAttempt: Bool {
        gapAttemptGrantedAtLevel == lossLevel
    }

    /// Nothing has been learned about the host in this process: no check passed, no byte
    /// arrived, nothing was lost.
    var isUntouched: Bool {
        phase == .trusted && verifiedAt == nil && lastByteAt == nil && lossLevel == 0 && ceiling == nil
            && roundTrips.isEmpty && troubleEpoch == 0
    }

    /// When the next check may start: at once, unless a failed check or a text request
    /// that was never sent is being retried.
    func nextCheckTime(now: TimeInterval, cadence: CheckCadence) -> TimeInterval {
        var time = now
        if let started = checkSequenceStartedAt, let ended = lastCheckEndedAt {
            time = max(time, ended + CheckSchedule.interval(elapsed: ended - started, cadence: cadence))
        }
        if let started = unsentSequenceStartedAt, let last = lastUnsentAt {
            time = max(time, last + CheckSchedule.interval(elapsed: last - started, cadence: cadence))
        }
        return time
    }

    /// Rule 4's gap is closed at `now`.
    func isInLossGap(now: TimeInterval) -> Bool {
        lossGateUntil.map { $0 > now } ?? false
    }

    /// When the next check inside the loss gap may start (decision 80): `interval` after the
    /// end of the previous one, passed or failed; `confirming` after it while fast passes
    /// that follow a failed check are confirming that the link came back; at once when none
    /// ran since the gap opened or since a trigger.
    func nextGapCheckTime(now: TimeInterval, interval: TimeInterval, confirming: TimeInterval) -> TimeInterval {
        guard let ended = lastGapCheckEndedAt else { return now }
        return max(now, ended + (gapCheckFailed && fastCheckStreak > 0 ? confirming : interval))
    }

    /// A fast check passed inside the loss gap (`fastCheckStreak` already counts it). After
    /// a failed check it is evidence that the link came back: the `needed`-th in a row
    /// grants the early attempt (at most once per `spacing`; until it can be granted, each
    /// further fast pass asks again), once per rung of the ladder (`hasSpentGapAttempt`).
    mutating func noteFastCheckInGap(now: TimeInterval, needed: Int, spacing: TimeInterval) {
        guard gapCheckFailed, fastCheckStreak >= needed, !hasSpentGapAttempt else { return }
        grantEarlyAttempt(now: now, spacing: spacing)
        if earlyAttemptCredit {
            gapCheckFailed = false
            fastCheckStreak = 0
            gapAttemptGrantedAtLevel = lossLevel
        }
    }

    /// A gap opened, started again or ended: the checks inside it start from nothing.
    mutating func forgetGapChecks() {
        lastGapCheckEndedAt = nil
        gapCheckFailed = false
        fastCheckStreak = 0
    }

    /// A trigger: the next check goes at once and the decay starts over (also inside the
    /// loss gap, decision 80).
    mutating func restartCheckSequence() {
        checkSequenceStartedAt = nil
        lastCheckEndedAt = nil
        lastGapCheckEndedAt = nil
        endUnsentSequence()
    }

    /// A text request failed before it was (fully) sent. Nothing was lost and no gap
    /// opens, but each round of check and text is a new connection attempt: the next
    /// check follows the failed-check schedule, counted from the first such failure.
    mutating func countUnsentText(now: TimeInterval) {
        if unsentSequenceStartedAt == nil { unsentSequenceStartedAt = now }
        lastUnsentAt = now
    }

    mutating func endUnsentSequence() {
        unsentSequenceStartedAt = nil
        lastUnsentAt = nil
    }

    /// A byte of a text response arrived. It counts as "a byte from the host" (rule 2b)
    /// only when the request runs on the session new requests use.
    mutating func noteByte(now: TimeInterval, session: SessionGeneration) {
        guard session.rawValue == generation else { return }
        lastByteAt = now
        lastByteGeneration = generation
    }

    mutating func noteRoundTrip(_ roundTrip: TimeInterval) {
        roundTrips = Array((roundTrips + [roundTrip]).suffix(Self.roundTripSamples))
    }

    /// To `degraded`. Nothing is recorded as lost by this.
    mutating func degrade(freshSession: Bool) {
        if freshSession { generation += 1 }
        phase = .unverified
        ladderIndex = 0
        verifiedAt = nil
        troubleEpoch += 1
    }

    /// A relaunch with trouble on record: `degraded`, and no piece above `ceiling` until
    /// `until`. An existing lower ceiling or later end is kept.
    mutating func startUnproven(ceiling restored: Int, until: TimeInterval) {
        if phase == .trusted { degrade(freshSession: false) }
        ceiling = min(ceilingUntil > 0 ? ceiling ?? restored : restored, restored)
        ceilingUntil = max(ceilingUntil, until)
        cleanSuccessesAtCeiling = 0
    }

    mutating func enterServerTrouble(now: TimeInterval, ladder: [TimeInterval]) {
        phase = .serverTrouble
        troubleEpoch += 1
        ladderIndex = 0
        guard !ladder.isEmpty else { return }
        serverStep = min(serverStep + 1, ladder.count)
        serverGateUntil = now + ladder[serverStep - 1]
    }

    func activeCeiling(now: TimeInterval) -> Int? {
        now < ceilingUntil ? ceiling : nil
    }

    /// After losing a piece of size S the ceiling is max(80, S/2) for 10 minutes.
    ///
    /// **The hold.** PLAN 6.7 rule 4 says both "the ceiling is max(80, S/2) for 10 minutes"
    /// and "the ceiling rises one step per three clean successes at it". After a first
    /// loss the second sentence applies. When a piece above the smallest size is then lost
    /// at a size above the ceiling the previous loss set, before the user's size was proven
    /// again, the link has shown that it carries the smaller sizes and cuts the larger
    /// ones: the first sentence applies and the new ceiling stays for its 10 minutes.
    /// Without this, such a link gets the size that just failed again every three pieces
    /// and loses 4,000 to 6,000 counted characters an hour, which rule 6 does not cap.
    ///
    /// - Parameter sentAfterTheLastLoss: false for a request that was already in flight
    ///   when the previous loss happened, or that was canceled because its network went
    ///   away (rule 5); neither was a new try of that size, so neither holds anything.
    mutating func lowerCeiling(
        afterLosing characters: Int, now: TimeInterval, seconds: TimeInterval, smallPiece: Int, sentAfterTheLastLoss: Bool
    ) {
        let new = RetryDefaults.sizeCeiling(afterLosing: characters)
        let failedAboveTheLastCeiling = sentAfterTheLastLoss && (lastLossCeiling.map { characters > $0 } ?? false)
        ceiling = min(activeCeiling(now: now) ?? new, new)
        ceilingUntil = now + seconds
        cleanSuccessesAtCeiling = 0
        ceilingHeldUntil = characters > smallPiece && failedAboveTheLastCeiling ? ceilingUntil : 0
        lastLossCeiling = ceiling
    }

    /// The ceiling rises one ladder step per three clean successes at it; above the ladder
    /// (or at the user's size) it is gone. A held ceiling does not rise.
    mutating func noteCleanSuccessAtCeiling(raiseAfter: Int, ladder: [Int], userSize: Int, now: TimeInterval) {
        guard let current = activeCeiling(now: now), now >= ceilingHeldUntil else { return }
        cleanSuccessesAtCeiling += 1
        guard cleanSuccessesAtCeiling >= raiseAfter else { return }
        cleanSuccessesAtCeiling = 0
        if let next = ladder.first(where: { $0 > current }), next < userSize {
            ceiling = next
        } else {
            ceiling = nil
            ceilingUntil = 0
        }
    }

    /// The waste governor left a mode: sizes resume from the ceiling, not from the user's
    /// size. The ceiling is the mode's own cap - the size that has just been proven - unless
    /// a lower one is in force, and it lasts ten minutes from now.
    mutating func resumeFromCeiling(_ cap: Int, now: TimeInterval, seconds: TimeInterval, ladderCount: Int) {
        ceiling = min(activeCeiling(now: now) ?? cap, cap)
        ceilingUntil = now + seconds
        cleanSuccessesAtCeiling = 0
        if phase == .trusted {
            phase = .recovering
            ladderIndex = ladderCount
        }
    }

    mutating func stepLossLadder(now: TimeInterval, ladder: [TimeInterval]) {
        guard !ladder.isEmpty else { return }
        lossLevel = min(lossLevel + 1, ladder.count)
        lossGateUntil = now + ladder[lossLevel - 1]
        earlyAttemptCredit = false
        forgetGapChecks()
    }

    /// A lost early attempt: "the ladder position is kept". The gap of the level the
    /// link is at starts again from this loss, and never ends sooner than it would have.
    mutating func restartLossGap(now: TimeInterval, ladder: [TimeInterval]) {
        guard lossLevel > 0, !ladder.isEmpty else {
            stepLossLadder(now: now, ladder: ladder)
            return
        }
        lossGateUntil = max(lossGateUntil ?? now, now + ladder[min(lossLevel, ladder.count) - 1])
        earlyAttemptCredit = false
        // A lost early attempt: another one from checks needs a new failure first, and
        // after one that checks granted they grant none at this rung
        // (`gapAttemptGrantedAtLevel` is kept), so the link is not tried again on the check
        // schedule.
        forgetGapChecks()
    }

    /// A clean success means text flows, so no gap is open after it.
    mutating func openLossGate() {
        lossGateUntil = nil
        earlyAttemptCredit = false
        forgetGapChecks()
        gapAttemptGrantedAtLevel = nil
    }

    /// One level back per clean success of a piece of the smallest size or more.
    mutating func stepLossLadderBack() {
        lossLevel = max(0, lossLevel - 1)
    }

    /// Rule 4: one early attempt inside the loss gap, at most once per 60 s - counted from
    /// the last grant and, once it was used, from the attempt itself (`beginText` moves
    /// `lastEarlyAttemptAt`). The ladder position is kept.
    mutating func grantEarlyAttempt(now: TimeInterval, spacing: TimeInterval) {
        guard let until = lossGateUntil, until > now else { return }
        if let last = lastEarlyAttemptAt, now - last < spacing { return }
        earlyAttemptCredit = true
        lastEarlyAttemptAt = now
    }
}
