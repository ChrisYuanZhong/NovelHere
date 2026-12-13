import AudioCodec
import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSConfig
import TTSControl
import TTSPlanning

/// Chooses what to fetch next and fetches it (PLAN 6.2-6.7, 6.12 `SynthesisScheduler`): the
/// one place that turns playback's demand into gate actions, checks, permits, planned
/// pieces, SSML, provider calls, piece sinks, analysis, settlements and diagnostics.
///
/// One per process, made by the `Listening` facade. Called by the coordinator through
/// `SynthesisScheduling` (demand, triggers, chapter audio) and by the facade (configs,
/// settings, resume positions, leftovers at launch). Its timers run on the injected
/// `ListeningClock`; nothing reads the system clock.
///
/// **What it owns.** `CloudGate<String>` (config ids), one `KeyLimiter` and one
/// `UsageLedger` per key fingerprint (`KeyResources`, kept for the process), the fallback order (`CloudGate.selection`), the
/// planners (`AheadPlanner`, `HandoffPlanner`, `SeekDebouncer<SentencePosition>`), the
/// requests in flight with their sinks and analyzers, the path monitor's stream, and the
/// ranges excluded for a voice.
///
/// **One request, in order** (the sequence of `Tests/IntegrationTests/ListeningRig.swift`,
/// with real parts at both ends):
///
///     debouncer.mayRequest -> handoff.step (on the on-device voice) -> planner.wantedPriority
///     gate.nextAction(for: selected config, purpose:, demand: AudioDemand, userSize:)
///       .runReachabilityCheck(permit) -> gate.beginCheck -> probe.probe(ProbeRequest(permit))
///                                        -> gate.finishCheck -> diagnostics .check
///       .sendText(permit) -> planner.next / handoff.limited(by: permit.planningCaps)
///          -> BillableCounter.count(text:config:) -> limiter.tryAcquire
///          -> gate.beginText -> provider.synthesize(SynthesisRequest(token:...))
///          -> ledger.reserve -> debouncer.start           (no suspension point before
///                                                          `synthesize`)
///     receiver events: responseStarted (2xx audio) -> audioStore.openSink + PieceAnalyzer
///                      bytes -> sink.append, gate.noteBytesReceived (also on responseStarted)
///                      finished -> sink.seal (a clean end) or sink.fail (a broken one)
///                      -> analysis -> completion.outcome(audio: check)
///                      -> end the sink (finish / fail)
///                      -> gate.finishText -> limiter.settle, noteRateLimited
///                      -> ledger.settle -> followUp (exclusions, re-sanitize once)
///                      -> link memory, first success, diagnostics .request, .audio event
///
/// **Invariants** (each has a test):
/// - No text leaves outside a `TextPermit`, and none for a purpose whose
///   `NetworkAllowance` the latest path report does not satisfy.
/// - A range that is stored, in flight, unsettled (`AudioStore.unsettledSentenceRanges`) or
///   excluded for the voice is never bought (`CoverageMap.holes(in:inFlight:)`).
/// - A response that is delivering is never aborted; `provider.cancel` is called only on
///   `CloudGate.cancellationAdvice == .mayCancel` after a path change, and that request is
///   settled with `canceledBecauseNetworkWentAway`.
/// - Every byte of a 2xx audio response reaches its sink, whatever happened to the demand
///   since (seek, pause, book closed): the per-request code is not canceled with them.
/// - Every token is settled exactly once with the gate, the limiter and the ledger.
/// - With no path nothing is sent, checked or timed (rule 1): no timer is armed for the
///   gate while `CloudGate.isOffline`.
/// - Timers: at most one wake-up per pending wake time (gate `wakeAt`, check schedule,
///   debounce `readyTime`, rule 5 re-check); planning never polls (only `oneOffSlot`'s
///   wait for a busy key does, every `OneOffSlot.pollSeconds`).
public actor SynthesisScheduler: SynthesisScheduling {
    /// Everything the scheduler is built from. All of it is injected so tests run it
    /// against scripted providers, a scripted path monitor and a manual clock.
    public struct Dependencies: Sendable {
        public var provider: any CloudSpeechProvider
        public var probe: any ReachabilityProbing
        /// `reports()` is called at `start()` and again on every play command, return to
        /// the foreground and resume from suspension (PLAN 6.7 rule 1).
        public var pathMonitor: any NetworkPathMonitoring
        public var audioStore: AudioStore
        public var bookText: any BookTextSource
        /// For every `UsageLedger` (`Storage.UsageRepository` in the app).
        public var usageStore: any UsageStore
        public var linkMemory: any LinkMemoryStore
        public var configSuccess: any ConfigSuccessRecording
        public var diagnostics: any DiagnosticsSink
        /// The monotonic clock of the gate, the limiters, the ledgers and every timer.
        public var clock: any ListeningClock
        /// The wall clock: link memory's `savedAt`, ledger months.
        public var dates: any DateSource
        /// `treatNoPathAsDegraded` in simulator builds (PLAN 6.7 rule 1).
        public var gatePolicy: CloudGate<String>.Policy
        /// Per-config health tuning; tests set `cooldownJitterFraction` to 0.
        public var healthConfiguration: ProviderHealth.Configuration
        /// The process's one stop flag, shared with the download runner (design-3 §5.3):
        /// read before every download request is started; while it is raised none starts.
        public var downloadStopFlag: DownloadStopFlag
        /// Bytes free for important usage on the audio's volume (`FreeSpaceReading`,
        /// design-3 §6.7); nil when it can't be read, which never holds a download.
        public var freeSpace: @Sendable () -> Int64?

        public init(
            provider: any CloudSpeechProvider, probe: any ReachabilityProbing, pathMonitor: any NetworkPathMonitoring,
            audioStore: AudioStore, bookText: any BookTextSource, usageStore: any UsageStore,
            linkMemory: any LinkMemoryStore, configSuccess: any ConfigSuccessRecording,
            diagnostics: any DiagnosticsSink, clock: any ListeningClock, dates: any DateSource,
            gatePolicy: CloudGate<String>.Policy = CloudGate<String>.Policy(),
            healthConfiguration: ProviderHealth.Configuration = ProviderHealth.Configuration(),
            downloadStopFlag: DownloadStopFlag = DownloadStopFlag(), freeSpace: @escaping @Sendable () -> Int64? = { nil }
        ) {
            self.provider = provider
            self.probe = probe
            self.pathMonitor = pathMonitor
            self.audioStore = audioStore
            self.bookText = bookText
            self.usageStore = usageStore
            self.linkMemory = linkMemory
            self.configSuccess = configSuccess
            self.diagnostics = diagnostics
            self.clock = clock
            self.dates = dates
            self.gatePolicy = gatePolicy
            self.healthConfiguration = healthConfiguration
            self.downloadStopFlag = downloadStopFlag
            self.freeSpace = freeSpace
        }
    }

    let dependencies: Dependencies

    // MARK: - State
    //
    // Only the actor's own methods change these; the extensions say who changes what.

    var gate: CloudGate<String>
    var roster = ConfigRoster()
    var keys: [String: KeyResources] = [:]
    var settings = SchedulerSettings.beforeFirstPush
    var resumePositions: [String: TextPosition] = [:]
    var demand = ListeningDemand.idle
    var debouncer = SeekDebouncer<SentencePosition>()
    /// The book and seek generation last handed to the debouncer.
    var debouncedSeek: (bookID: String, generation: UInt64)?
    /// Books named by `forgetBook` and not by an `update` since.
    var forgottenBooks: Set<String> = []
    var plans = ChapterPlans()
    var flights: [UInt64: RequestFlight] = [:]
    var lastFlightID: UInt64 = 0
    /// The config playback buys from; nil while none is usable or the on-device voice was chosen.
    var activeConfigID: String?
    /// `VoicePreference.nextCloud`: the config it chose, held until another choice.
    var heldNextConfigID: String?
    /// Configs whose secrets could not be read (`LocalRequestFailure.secretStoreUnavailable`).
    var heldForSecrets: Set<String> = []
    /// Piece errors per piece and voice (`PieceErrorPolicy`: an undocumented status, a 200
    /// whose body is not audio), until the book's text changes or the book is forgotten.
    var rejections: [RejectionKey: Int] = [:]
    var succeededConfigs: Set<String> = []
    /// Audio of complete pieces per voice: seconds, characters and pieces.
    var measuredAudio: [VoiceFingerprint: MeasuredAudio] = [:]
    /// Each config's whole answers: seconds from sending to the last byte, and their
    /// characters (owner question 20: a download's time on a voice of another service than
    /// Azure).
    var measuredSynthesis: [String: MeasuredSynthesis] = [:]
    var lastCheckRoundTrip: TimeInterval = 0
    /// Hosts whose latest reachability check failed (`LinkStatus.failedCheckInDegraded`,
    /// design-3 §7.3): cleared when a check passes or meets server trouble, and when the
    /// path monitor is re-created (a Play, the foreground, a resume from suspension), after
    /// which every host owes a check.
    var failedCheckHosts: Set<HostKey> = []
    /// The latest hand-off piece sent while the on-device voice played.
    var handoffTarget: (chapter: ChapterKey, target: HandoffPlanner.Target)?
    var latestReport: NetworkPathReport?
    var pathWatcher: Task<Void, Never>?
    var pathGeneration: UInt64 = 0
    /// Set while the current path monitor has not reported: nothing is checked or sent
    /// before this time (`SchedulerTuning.pathReportWaitSeconds`).
    var pathReportDue: TimeInterval?
    var pathReportsHandled = 0
    var isStarted = false

    var isPlanning = false
    var passRequested = false
    /// Raised whenever stored audio, exclusions or requests in flight change: a pass that
    /// loaded before the change loads again before it decides.
    var audioRevision: UInt64 = 0
    var chapterAudioRevision: UInt64 = 0
    /// Raised at every `BookTextChange`: a chapter or an outline read from `BookTextSource`
    /// before the change is not kept in `plans` after it (`sentences(of:)`, decision 121).
    var textGeneration: UInt64 = 0
    /// The chapters being read for planning, those read after a pass stopped waiting for
    /// them, and the ones the round of planning under way, or the last one, asked for
    /// (`chapterForPlanning`, `runPass`).
    var chapterReads: [ChapterKey: ChapterRead] = [:]
    var readChapters: [ChapterKey: ChapterReadResult] = [:]
    var wantedChapters: [ChapterKey: ChapterUrgency] = [:]
    /// The round's download step asked for no chapter only because the new path monitor has
    /// not reported yet (`awaitsPathReport`): the download's chapters being read are kept
    /// (`dropUnwantedChapterReads`), and the pass that follows the report decides.
    var downloadAwaitsPathReport = false
    var lastChapterReadID: UInt64 = 0
    /// How long a caller waits for a chapter before it goes on without it.
    var chapterReadGrace = SchedulerTuning.chapterReadGrace
    /// Chapters whose `ChapterAudio` was sent since the book, the title setting or the
    /// voice order last changed.
    var announcedChapters: Set<ChapterKey> = []
    var lastVoiceOrder: [VoiceFingerprint] = []

    var gateWakeAt: TimeInterval?
    var limiterRetryAt: TimeInterval?
    /// Set while the store is held (`holdStore`): a sink could not be opened, written or
    /// ended for a book that is still there. No text is sent; at this time the store is
    /// checked, and the hold ends only when that check passes. Nil while the store takes
    /// pieces.
    var storeBlockedUntil: TimeInterval?
    var lastRetentionAt: TimeInterval?
    var timerTask: Task<Void, Never>?
    var timerDeadline: TimeInterval?
    /// Each key's usage month when it was last looked at (`noteUsagePeriods`).
    var usagePeriods: [String: UsagePeriod] = [:]
    /// When the earliest of those months ends, on the scheduler's clock: a wake-up.
    var usagePeriodsEndAt: TimeInterval?

    var lastLink = LinkStatus.initial
    /// A planning read of a book's text failed and was recorded; cleared by the next read
    /// that succeeds, so a lasting failure is one diagnostics line, not one per pass.
    var textReadFailureRecorded = false
    var lastBuffer = BufferLevel.empty
    /// The demand moved to another book or seek target since `lastBuffer` was measured:
    /// the next pass measures it at the new place before it chooses a config with it.
    var bufferIsStale = false
    var lastStates: [String: CloudState] = [:]
    let hub = SchedulerEventHub()
    let work = WorkTracker()

    /// Sinks the store refused to end (`PieceWriteError.index`): their ranges stay unsettled
    /// in the store, so they are ended again, with nothing kept, before a store check may
    /// end the hold (`checkHeldStore`).
    var unendedSinks: [UnendedSink] = []

    /// The facade's revision of the configs last pushed (design-2 §8.3). No new text is
    /// planned while it differs from `demand.configRevision`.
    var configsRevision: UInt64 = 0
    /// Seconds to the first audio byte of each config's recent 2xx answers, newest last
    /// (the first-byte fit, design-2 §2.3).
    var firstBytes: [String: [TimeInterval]] = [:]
    /// The scheduler's stages of the startup trace the demand carries (design-2 §2.4).
    var trace = StartupTraceRecorder()

    // Downloads (design-3 §6, §7; FINAL v4), in `SynthesisScheduler+Downloads.swift`.
    /// The running download (`setDownload`); nil when none runs.
    var download: DownloadDemand?
    /// The holds of every download (`setDownloadHolds`, `setDownloadSources`): retention
    /// exempts what they hold.
    var downloadHolds: [DownloadHold] = []
    /// Every download with what playback's fallbacks name (`setDownloadSources`).
    var downloadSources: [DownloadSource] = []
    /// The running download's chapters, its scan and what the runner was last told.
    var downloadChapters = DownloadChapters()
    /// Moves whenever the download's demand is set or its text changes: a download step
    /// that waited across a change writes nothing about, and reports nothing for, the
    /// demand as it is now.
    var downloadGeneration: UInt64 = 0
    /// `DownloadEvent`s for every reader of `downloadEvents()` (C14: a stream of its own, so
    /// `SchedulerEvent`'s exhaustive switches stay): every event after the stream was made,
    /// in order, none dropped; nothing is replayed.
    let downloadHub = StreamBroadcaster<DownloadEvent>()
    /// When the download pass looks again by itself (the free-space recheck).
    var downloadWakeAt: TimeInterval?
    /// The last free-space reading (`Dependencies.freeSpace`) and when it was taken.
    var freeSpaceReading: (at: TimeInterval, bytes: Int64?)?
    #if DEBUG
    /// `SchedulerSettings.injectedDownloadFaults` still to be used.
    var downloadFaultsLeft = 0
    #endif
    /// The next `.download`-class start is the download's: while a background task is
    /// attached, the download and the playing book's far-ahead buffer take turns (design-3
    /// §6.2, §5.4).
    var downloadTurn = false
    /// Playback waits for audio a request already in flight brings (decision 85), as this
    /// round of planning found it: no other request starts, the download's included, until
    /// that audio plays (`SynthesisScheduler.awaitsAudioInFlight`).
    var awaitsAudioInFlight = false
    /// `ChapterAudio.fallbacks` per chapter and current fingerprint, until that chapter's
    /// stored audio changes (`audioChanged(in:)`) or a book-wide change drops them all.
    var fallbackCache: [FallbackKey: [SourcedCoverage]] = [:]
    /// Which of `fallbackCache` were used last: no more than `ChapterPlans.capacity` are kept.
    var fallbackUses = RecentlyUsed<FallbackKey>(capacity: ChapterPlans.capacity)
    /// The settings of the download voices, decoded once per voice (`frozenSettings(of:)`).
    var frozenVoices: [String: CloudVoiceConfig] = [:]

    public init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        gate = CloudGate(policy: dependencies.gatePolicy)
    }

    // MARK: - Set-up (the facade)

    /// Starts the scheduler: restores the loss record (`UsageLedger.recentLosses` of every
    /// key into `CloudGate.restoreLosses`) and link memory (`LinkMemoryStore.load`, aged by
    /// the wall clock, into `restoreLinkMemory`), starts the path monitor and the timer
    /// task. Call once, after the first `setConfigs` and `setSettings`.
    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        var losses: [LossAge] = []
        for resources in keys.values {
            losses += await resources.ledger.recentLosses()
        }
        gate.restoreLosses(losses, now: now)
        if let saved = try? dependencies.linkMemory.loadLinkMemory() {
            let date = dependencies.dates.now()
            gate.restoreLinkMemory(saved.aged(to: date), now: now)
            // Each config's 429 run and quota state (design-3 §6.4), dropped after 24 h and
            // at the start of a new usage month of its key.
            var monthStarts: [String: Date] = [:]
            for config in roster.all {
                guard let key = config.keyFingerprint, let ledger = keys[key]?.ledger else { continue }
                monthStarts[config.id] = await ledger.currentPeriod().start
            }
            let starts = monthStarts
            gate.restoreConfigHealth(saved.agedConfigs(to: date, usageMonthStart: { starts[$0] }), now: now)
        }
        watchTextChanges()
        startPathMonitor()
        await runPass()
    }

    /// The configs in the user's order, after every change (add, edit, reorder, enable,
    /// remove). Registers new and edited configs with the gate (`credentialsChanged` when
    /// the key fingerprint or host differs), removes the ones gone, sets the order, makes
    /// ledgers and limiters per key fingerprint (the smallest `requestsPerMinute` among a
    /// key's configs), and sends `.link`.
    public func setConfigs(_ configs: [SchedulerConfig]) async {
        apply(configs)
        supersedeFlights()
        await updateKeys()
        await runPass()
    }

    /// `setConfigs` tagged with the facade's config revision (design-2 §8.3): an
    /// audio-affecting voice edit raises it, and the coordinator's demand carries the same
    /// number once it has anchored the retune. The scheduler plans no new text while the
    /// two differ, whichever arrived first, so the new fingerprint is never planned without
    /// its anchor nor the anchor with the old fingerprint. `setConfigs(_:)` keeps the
    /// revision last given.
    public func setConfigs(_ configs: [SchedulerConfig], revision: UInt64) async {
        configsRevision = revision
        await setConfigs(configs)
    }

    public func setSettings(_ settings: SchedulerSettings) async {
        #if DEBUG
        if settings.injectedDownloadFaults != self.settings.injectedDownloadFaults {
            downloadFaultsLeft = settings.injectedDownloadFaults
        }
        #endif
        if settings.playFirstOrder != self.settings.playFirstOrder {
            // What playback buys around the buffer and downloads changed (decision 51).
            announcedChapters = []
            forgetFallbacks()
        }
        self.settings = settings
        await runPass()
    }

    /// Each recent book's listening position: retention keeps the resume reserve from it
    /// (PLAN 6.3), when the scheduler runs `AudioStore.applyRetention` after storing pieces.
    public func setResumePositions(_ positions: [String: TextPosition]) async {
        resumePositions = positions
    }

    /// Ends what a killed process left (`AudioStore.reconcile().leftovers`) with nothing
    /// kept (decision 81): a leftover's transfer was never seen to end, so it is a broken
    /// transfer, and its sentences are a hole again, bought again when they are needed. The
    /// ledger booked its request as lost when this launch found it pending. A leftover the
    /// store refuses to end is held as any sink is (`endSink`): the store check ends it
    /// before new text is bought. Called once at launch, off the launch path, after
    /// `setConfigs` and `start`.
    public func discardLeftovers(_ leftovers: [Leftover]) async -> LeftoverReport {
        var report = LeftoverReport()
        for leftover in leftovers {
            let piece = leftover.record.piece
            let chapter = ChapterKey(bookID: piece.bookID, chapterIndex: piece.chapterIndex)
            if await endSink(leftover.sink, in: chapter) {
                report.discarded += 1
            } else {
                report.unsettled += 1
            }
            audioChanged(in: chapter)
        }
        await runPass()
        return report
    }

    /// Does what is due at `clock.now()`: gate actions, timers that have expired, planning.
    /// The scheduler's timer task calls it; tests call it after moving a
    /// `ManualListeningClock`.
    public func runDueWork() async {
        recheckCancellations()
        await refreshDueArrivals()
        await noteUsagePeriods()
        await runPass()
    }

    // MARK: - SynthesisScheduling

    public func update(_ demand: ListeningDemand) async {
        let previous = self.demand
        self.demand = demand
        alignPlayhead()
        noteTrace()
        noteDemand(previous: previous)
        noteSpeeds()
        await runPass()
    }

    public func trigger(_ trigger: SchedulerTrigger) async {
        apply(trigger)
        if trigger == .prepareToPlay { await prepareToPlay() }
        if trigger == .enteredForeground { await noteUsagePeriods() }
        await runPass()
    }

    /// A call outside the scheduler (the voice list, Play Sample) got a successful answer
    /// from `host`: for its link that is a byte from the host and a trigger (PLAN 6.7 rule
    /// 2, "any success on the same host"), which starts a check, never text.
    public func hostAnswered(_ host: String) async {
        gate.hostAnswered(HostKey(host), now: now)
        await runPass()
    }

    public func events() async -> AsyncStream<SchedulerEvent> {
        hub.subscribe()
    }

    /// The chapter is waited for (a grace) but its read is not kept for this: playback's
    /// passes keep the chapters they plan with (`ChapterAsk.isPlanned`).
    public func chapterAudio(for chapter: ChapterKey) async -> ChapterAudio? {
        await ChapterAsk.$isPlanned.withValue(false) { await chapterAudioSnapshot(chapter) }
    }

    /// Stored audio of a book was removed outside the scheduler (requests-6 decision 50's
    /// clear question, Settings → Storage, the voice editor's Delete): everything read
    /// about its audio is forgotten, playback is told again, and planning looks again.
    public func storedAudioRemoved(bookID: String?) async {
        audioChanged(inBook: bookID)
        announcedChapters = []
        await runPass()
    }

    /// The deletion after `forgetBook` failed: the book is still in the library, so it is
    /// planned again (its running download included) as it was before.
    public func bookDeletionFailed(_ bookID: String) async {
        guard forgottenBooks.remove(bookID) != nil else { return }
        await runPass()
    }

    public func forgetBook(_ bookID: String) async {
        forgottenBooks.insert(bookID)
        checkHeldStoreSoon()
        plans.forgetBook(bookID)
        rejections = rejections.filter { $0.key.chapter.bookID != bookID }
        downloadTextChanged(bookID: bookID)
        announcedChapters = announcedChapters.filter { $0.bookID != bookID }
        audioChanged(inBook: bookID)
        if demand.bookID == bookID {
            debouncer.clear()
            debouncedSeek = nil
            handoffTarget = nil
        }
        await runPass()
    }

    /// Seconds per character that a voice's complete pieces measured (PLAN 6: "calibrated
    /// per voice at runtime"), at the speed the fingerprint names (design-2 §1.7): its own
    /// measured pace, else the same voice's measured 1× pace ÷ that speed. Nil until enough
    /// of either was heard to be used. The facade's usage meter turns the rest of an
    /// allowance into hours with it.
    public func measuredSecondsPerCharacter(of fingerprint: VoiceFingerprint) -> Double? {
        measuredPace(fingerprint)
    }

    /// Seconds a config's server took per character to answer, from sending to the last
    /// byte of its whole answers (owner question 20): the Download sheet times a download
    /// on a voice of another service than Azure with it. Nil until its whole answers hold
    /// `SchedulerTuning.measuredCharactersBeforeUse` characters.
    public func measuredSynthesisSecondsPerCharacter(configID: String) -> Double? {
        guard let measured = measuredSynthesis[configID],
              measured.characters >= SchedulerTuning.measuredCharactersBeforeUse, measured.seconds > 0 else { return nil }
        return measured.seconds / Double(measured.characters)
    }

    /// A slot of the key's limiter for one call outside the scheduler (design-2 §7.4: the
    /// voice list, Play Sample), class `.voiceList`, so the call shares the key's starts,
    /// spacing and requests in flight with a book playing on the same key. A key not seen
    /// yet gets its `KeyResources` as `setConfigs` makes them, kept for the process.
    /// A free slot is granted at once, without waiting on the clock; otherwise it waits at
    /// most `waitSeconds` (5 s) on the scheduler's clock, and nil when no slot came ("Azure
    /// is busy"). The caller settles the slot (`OneOffSlot.settle(refund:)`) when its call
    /// ended.
    public func oneOffSlot(
        keyFingerprint: String, terms: KeyTerms = KeyTerms(), waitSeconds: TimeInterval = OneOffSlot.maxWaitSeconds
    ) async -> OneOffSlot? {
        let resources: KeyResources
        if let existing = keys[keyFingerprint] {
            resources = existing
        } else {
            resources = KeyResources(
                fingerprint: keyFingerprint, terms: terms, usageStore: dependencies.usageStore,
                clock: dependencies.clock, dates: dependencies.dates, diagnostics: dependencies.diagnostics)
            keys[keyFingerprint] = resources
        }
        let clock = dependencies.clock
        let deadline = clock.now() + max(waitSeconds, 0)
        while true {
            let now = clock.now()
            let retryAt: TimeInterval?
            switch resources.limiter.tryAcquire(.voiceList, isPlaying: demand.activity.isAudible) {
            case .granted(let slot):
                return OneOffSlot(slot: slot, ledger: resources.ledger)
            case .refused(let at):
                retryAt = at
            }
            guard now < deadline else { return nil }
            // A retry time in the past says nothing new: poll instead of spinning.
            let next = retryAt.flatMap { $0 > now ? $0 : nil } ?? now + OneOffSlot.pollSeconds
            do {
                try await clock.sleep(until: min(next, deadline))
            } catch {
                return nil
            }
        }
    }

    /// "校准用量" (owner question 24): the key's usage this month set to `used`
    /// (`UsageLedger.calibrate`). A key not seen yet gets its `KeyResources` with `terms`,
    /// kept for the process, as `oneOffSlot` makes them.
    public func calibrateUsage(keyFingerprint: String, used: Int, terms: KeyTerms = KeyTerms()) async {
        let resources: KeyResources
        if let existing = keys[keyFingerprint] {
            resources = existing
        } else {
            resources = KeyResources(
                fingerprint: keyFingerprint, terms: terms, usageStore: dependencies.usageStore,
                clock: dependencies.clock, dates: dependencies.dates, diagnostics: dependencies.diagnostics)
            keys[keyFingerprint] = resources
        }
        await resources.ledger.calibrate(used: used)
    }

    /// The key's limiter lets one request at a time be in flight (an OpenAI-compatible
    /// voice's Requests at Once 1): a one-off call that got no slot waited for a piece of a
    /// book, not for the key's rate. False for a key not seen yet.
    public func answersOneAtATime(keyFingerprint: String) -> Bool {
        keys[keyFingerprint]?.limiter.maxInFlightTotal == 1
    }

    // MARK: - For tests and the facade

    /// Returns once every provider event received so far, every check under way and every
    /// planning pass has been dealt with.
    func idle() async {
        await work.idle()
    }

    /// The ledger of a key, for comparing its totals with what the gate settled.
    func ledger(forKey fingerprint: String) -> UsageLedger? {
        keys[fingerprint]?.ledger
    }
}

/// A piece that got a piece error, for one voice (`PieceErrorPolicy`).
struct RejectionKey: Hashable, Sendable {
    let chapter: ChapterKey
    let fingerprint: VoiceFingerprint
    let sentenceRange: Range<Int>
}

/// The key of `SynthesisScheduler.fallbackCache`: a chapter with its title setting, and
/// the current voice the Short-term Buffer is told apart from.
struct FallbackKey: Hashable, Sendable {
    let text: ChapterPlans.TextKey
    let current: VoiceFingerprint?
}

/// A sink the store refused to end (`PieceWriteError.index`, `SynthesisScheduler.endSink`):
/// a settled response's, one ended on a store failure while its response arrived, or a
/// leftover of a killed process. Its piece is still open in the store, so its range counts
/// as on its way for planning (`AudioStore.unsettledSentenceRanges`) until it is ended
/// with nothing kept.
struct UnendedSink: Sendable {
    let sink: any PieceSink
    let chapter: ChapterKey
}

/// What complete pieces of one voice measured: the voice's seconds per character
/// (`PieceAnalyzer`, `BufferPolicy`), once enough of it was heard.
struct MeasuredAudio: Sendable {
    var seconds: TimeInterval = 0
    var characters = 0
    var pieces = 0
}

/// What one config's whole answers took: seconds from sending to the last byte, and the
/// characters sent (`SynthesisScheduler.measuredSynthesisSecondsPerCharacter`).
struct MeasuredSynthesis: Sendable {
    var seconds: TimeInterval = 0
    var characters = 0
}
