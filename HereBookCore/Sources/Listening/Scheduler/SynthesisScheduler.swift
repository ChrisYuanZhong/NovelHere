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
///                      finished -> sink.seal -> analysis -> completion.outcome(audio: verdict)
///                      -> end the sink (finish / fail(keeping:) / failAsUnusable)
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
///   settled with `cancelledBecauseNetworkWentAway`.
/// - Every byte of a 2xx audio response reaches its sink, whatever happened to the demand
///   since (seek, pause, book closed): the per-request code is not cancelled with them.
/// - Every token is settled exactly once with the gate, the limiter and the ledger.
/// - With no path nothing is sent, checked or timed (rule 1): no timer is armed for the
///   gate while `CloudGate.isOffline`.
/// - Timers: at most one wake-up per pending wake time (gate `wakeAt`, check schedule,
///   debounce `readyTime`, rule 5 re-check); nothing polls.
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

        public init(
            provider: any CloudSpeechProvider, probe: any ReachabilityProbing, pathMonitor: any NetworkPathMonitoring,
            audioStore: AudioStore, bookText: any BookTextSource, usageStore: any UsageStore,
            linkMemory: any LinkMemoryStore, configSuccess: any ConfigSuccessRecording,
            diagnostics: any DiagnosticsSink, clock: any ListeningClock, dates: any DateSource,
            gatePolicy: CloudGate<String>.Policy = CloudGate<String>.Policy(),
            healthConfiguration: ProviderHealth.Configuration = ProviderHealth.Configuration()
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
        }
    }

    let dependencies: Dependencies

    // MARK: - State
    //
    // Only the actor's own methods change these; the extensions say who changes what.

    var gate: CloudGate<String>
    var roster = ConfigRoster()
    var keys: [String: KeyResources] = [:]
    var settings = SchedulerSettings()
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
    /// 400 / 415 answers per piece and voice (`PieceErrorPolicy`).
    var rejections: [RejectionKey: Int] = [:]
    var succeededConfigs: Set<String> = []
    /// Audio of complete pieces per voice: seconds, characters and pieces.
    var measuredAudio: [VoiceFingerprint: MeasuredAudio] = [:]
    var lastCheckRoundTrip: TimeInterval = 0
    /// The latest hand-off piece sent while the on-device voice played.
    var handoffTarget: (chapter: ChapterKey, target: HandoffPlanner.Target)?
    var latestReport: NetworkPathReport?
    var pathWatcher: Task<Void, Never>?
    var pathGeneration: UInt64 = 0
    var pathReportsHandled = 0
    var isStarted = false

    var isPlanning = false
    var passRequested = false
    /// Raised whenever stored audio, exclusions or requests in flight change: a pass that
    /// loaded before the change loads again before it decides.
    var audioRevision: UInt64 = 0
    var chapterAudioRevision: UInt64 = 0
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

    var lastLink = LinkStatus.initial
    var lastBuffer = BufferLevel.empty
    var lastStates: [String: CloudState] = [:]
    let hub = SchedulerEventHub()
    let work = WorkTracker()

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
            gate.restoreLinkMemory(saved.aged(to: dependencies.dates.now()), now: now)
        }
        watchTextChanges()
        startPathMonitor()
        await runPass()
    }

    /// The configs in the user's order, after every change (import, edit, reorder, enable,
    /// remove). Registers new and edited configs with the gate (`credentialsChanged` when
    /// the key fingerprint or host differs), removes the ones gone, sets the order, makes
    /// ledgers and limiters per key fingerprint (the smallest `requestsPerMinute` among a
    /// key's configs), and sends `.link`.
    public func setConfigs(_ configs: [SchedulerConfig]) async {
        apply(configs)
        await updateKeys()
        await runPass()
    }

    public func setSettings(_ settings: SchedulerSettings) async {
        self.settings = settings
        await runPass()
    }

    /// Each recent book's listening position: retention keeps the resume reserve from it
    /// (PLAN 6.3), when the scheduler runs `AudioStore.applyRetention` after storing pieces.
    public func setResumePositions(_ positions: [String: TextPosition]) async {
        resumePositions = positions
    }

    /// Settles what a killed process left (`AudioStore.reconcile().leftovers`): each
    /// leftover's bytes are analysed against its planned sentences (TTS text found by hash
    /// in today's chapter) as a cut response, and the sink ended with `fail(keeping:)` —
    /// with `PiecePlanner`-style salvage when a sentence end is confirmed, nil otherwise or
    /// when the chapter text no longer holds the sentences. What was kept is credited to
    /// the ledger that booked its request lost (`creditSalvage`). Called once at launch, off
    /// the launch path, after `setConfigs` and `start`.
    public func salvageLeftovers(_ leftovers: [Leftover]) async -> LeftoverSalvageReport {
        var report = LeftoverSalvageReport()
        for leftover in leftovers {
            let piece = leftover.record.piece
            let outcome = await LeftoverSalvager.salvage(
                leftover, bookText: dependencies.bookText,
                secondsPerCharacter: secondsPerCharacter(for: piece.fingerprint))
            let chapter = ChapterKey(bookID: piece.bookID, chapterIndex: piece.chapterIndex)
            audioChanged(in: chapter)
            switch outcome {
            case .kept(let ttsText):
                report.kept += 1
                await creditSalvage(ttsText: ttsText, voice: piece.fingerprint)
                await publishAudio(chapter)
            case .discarded: report.discarded += 1
            case .unsettled: report.unsettled += 1
            }
        }
        await runPass()
        return report
    }

    /// PLAN 6.6: received is "sentences whose audio was kept". The killed process's request
    /// was booked lost when this launch found it pending; the kept sentences are counted
    /// (`BillableCounter`, as when the request was sent) under a config with the piece's
    /// voice and credited back. A piece names its voice, not its key: the keys of the
    /// configs with that voice are credited in the user's order, each up to what it booked
    /// lost so.
    private func creditSalvage(ttsText: String, voice: VoiceFingerprint) async {
        let configs = roster.all.compactMap { config -> (azure: AzureVoiceConfig, key: String)? in
            guard let azure = config.azure, azure.fingerprint == voice, let key = config.keyFingerprint else { return nil }
            return (azure, key)
        }
        guard let first = configs.first else { return }
        var left = BillableCounter.count(text: ttsText, config: first.azure)
        var credited: Set<String> = []
        for config in configs where left > 0 && credited.insert(config.key).inserted {
            guard let ledger = keys[config.key]?.ledger else { continue }
            left -= await ledger.creditSalvagedOrphans(left)
        }
    }

    /// Does what is due at `clock.now()`: gate actions, timers that have expired, planning.
    /// The scheduler's timer task calls it; tests call it after moving a
    /// `ManualListeningClock`.
    public func runDueWork() async {
        recheckCancellations()
        await runPass()
    }

    // MARK: - SynthesisScheduling

    public func update(_ demand: ListeningDemand) async {
        let previous = self.demand
        self.demand = demand
        noteDemand(previous: previous)
        await runPass()
    }

    public func trigger(_ trigger: SchedulerTrigger) async {
        apply(trigger)
        await runPass()
    }

    public func events() async -> AsyncStream<SchedulerEvent> {
        hub.subscribe()
    }

    public func chapterAudio(for chapter: ChapterKey) async -> ChapterAudio? {
        await chapterAudioSnapshot(chapter)
    }

    public func forgetBook(_ bookID: String) async {
        forgottenBooks.insert(bookID)
        checkHeldStoreSoon()
        plans.forgetBook(bookID)
        announcedChapters = announcedChapters.filter { $0.bookID != bookID }
        audioRevision += 1
        if demand.bookID == bookID {
            debouncer.clear()
            debouncedSeek = nil
            handoffTarget = nil
        }
        await runPass()
    }

    /// Audio seconds per character that a voice's complete pieces measured (PLAN 6:
    /// "calibrated per voice at runtime"); nil until enough of it was heard to be used. The
    /// facade's usage meter turns the rest of an allowance into hours with it.
    public func measuredSecondsPerCharacter(of fingerprint: VoiceFingerprint) -> Double? {
        guard let measured = measuredAudio[fingerprint],
              measured.characters >= SchedulerTuning.measuredCharactersBeforeUse else { return nil }
        return secondsPerCharacter(for: fingerprint)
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

/// A piece that was answered 400 or 415, for one voice (`PieceErrorPolicy`).
struct RejectionKey: Hashable, Sendable {
    let chapter: ChapterKey
    let fingerprint: VoiceFingerprint
    let sentenceRange: Range<Int>
}

/// What complete pieces of one voice measured: the voice's seconds per character
/// (`PieceAnalyzer`, `BufferPolicy`), once enough of it was heard.
struct MeasuredAudio: Sendable {
    var seconds: TimeInterval = 0
    var characters = 0
    var pieces = 0
}
