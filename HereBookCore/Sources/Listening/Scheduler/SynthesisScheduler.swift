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
///   settled with `canceledBecauseNetworkWentAway`.
/// - Every byte of a 2xx audio response reaches its sink, whatever happened to the demand
///   since (seek, pause, book closed): the per-request code is not canceled with them.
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
    /// 400 / 415 answers per piece and voice (`PieceErrorPolicy`).
    var rejections: [RejectionKey: Int] = [:]
    var succeededConfigs: Set<String> = []
    /// Audio of complete pieces per voice: seconds, characters and pieces.
    var measuredAudio: [VoiceFingerprint: MeasuredAudio] = [:]
    var lastCheckRoundTrip: TimeInterval = 0
    /// Hosts whose latest reachability check failed (`LinkStatus.failedCheckInDegraded`,
    /// design-3 §7.3): cleared when a check passes or meets server trouble.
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
    let downloadHub = DownloadEventHub()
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
    /// `ChapterAudio.fallbacks` per chapter, for the audio revision and the current
    /// fingerprint it was built at.
    var fallbackCache: [ChapterPlans.TextKey: (revision: UInt64, current: VoiceFingerprint?, fallbacks: [SourcedCoverage])] = [:]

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

    /// The configs in the user's order, after every change (import, edit, reorder, enable,
    /// remove). Registers new and edited configs with the gate (`credentialsChanged` when
    /// the key fingerprint or host differs), removes the ones gone, sets the order, makes
    /// ledgers and limiters per key fingerprint (the smallest `requestsPerMinute` among a
    /// key's configs), and sends `.link`.
    public func setConfigs(_ configs: [SchedulerConfig]) async {
        let before = roster.fingerprints
        apply(configs)
        supersedeFlights(previous: before)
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
            fallbackCache = [:]
        }
        self.settings = settings
        await runPass()
    }

    /// Each recent book's listening position: retention keeps the resume reserve from it
    /// (PLAN 6.3), when the scheduler runs `AudioStore.applyRetention` after storing pieces.
    public func setResumePositions(_ positions: [String: TextPosition]) async {
        resumePositions = positions
    }

    /// Settles what a killed process left (`AudioStore.reconcile().leftovers`): each
    /// leftover's bytes are analyzed against its planned sentences (TTS text found by hash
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
        // The piece was made at the speed it names, which need not be today's.
        var configs = roster.all.compactMap { config -> (azure: AzureVoiceConfig, key: String)? in
            guard let pushed = config.azure, let key = config.keyFingerprint else { return nil }
            let rate = voice.serverRate.flatMap(Double.init) ?? PlaybackRate.normal
            let azure = ConfigRoster.voice(pushed, at: rate)
            guard azure.fingerprint == voice else { return nil }
            return (azure, key)
        }
        // A download's piece was made with its frozen voice, which the config may no longer
        // have (design-3 §6.1).
        for downloadVoice in downloadSources.flatMap(\.voices) + (download.map { [$0.voice] } ?? [])
        where downloadVoice.fingerprint == voice {
            guard let frozen = roster.usable(downloadVoice.configID)?.withFrozenVoice(downloadVoice.synthesis) else { continue }
            configs.append((frozen.azure, frozen.keyFingerprint))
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
        noteTrace()
        noteDemand(previous: previous)
        noteSpeeds()
        await runPass()
    }

    public func trigger(_ trigger: SchedulerTrigger) async {
        apply(trigger)
        if trigger == .prepareToPlay { await prepareToPlay() }
        await runPass()
    }

    public func events() async -> AsyncStream<SchedulerEvent> {
        hub.subscribe()
    }

    public func chapterAudio(for chapter: ChapterKey) async -> ChapterAudio? {
        await chapterAudioSnapshot(chapter)
    }

    /// Stored audio of a book was removed outside the scheduler (requests-6 decision 50's
    /// clear question, Settings → Storage, the voice editor's Delete): everything read
    /// about its audio is forgotten, playback is told again, and planning looks again.
    public func storedAudioRemoved(bookID: String?) async {
        plans.forgetAudio(ofBook: bookID)
        fallbackCache = [:]
        audioRevision += 1
        announcedChapters = []
        await runPass()
    }

    public func forgetBook(_ bookID: String) async {
        forgottenBooks.insert(bookID)
        checkHeldStoreSoon()
        plans.forgetBook(bookID)
        downloadTextChanged(bookID: bookID)
        fallbackCache = [:]
        announcedChapters = announcedChapters.filter { $0.bookID != bookID }
        audioRevision += 1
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

    /// The pace the scheduler plans with for a fingerprint: `measuredSecondsPerCharacter`,
    /// else the seed (0.200 s per character at 1×) ÷ the fingerprint's speed.
    public func secondsPerCharacterEstimate(of fingerprint: VoiceFingerprint) -> Double {
        secondsPerCharacter(for: fingerprint)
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
                clock: dependencies.clock, dates: dependencies.dates)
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

/// The scheduler's part of the startup trace (design-2 §2.4): the stages between the
/// coordinator's demand and the first audio, measured from the trace's t0 on the same
/// clock and recorded as `DiagnosticEvent.startup` (numbers and enums only). One trace is
/// open at a time: the one the demand carries. Each stage is recorded once; the request,
/// response and arrival stages belong to the first request sent while the trace is open.
/// The coordinator closes a trace (`audioStarted`, `retuneCut`, `gaveUp`); the recorder
/// stops with the first demand that carries another trace or none, and 30 s after t0.
struct StartupTraceRecorder: Sendable {
    /// Seconds after t0 at which the scheduler stops recording a trace (the coordinator
    /// gives up then).
    static let giveUpSeconds: TimeInterval = 30

    struct Open: Sendable {
        let trace: DemandTrace
        let kind: StartupDiagnostic.Kind
        var recorded: Set<StartupDiagnostic.Stage> = []
        /// The gate's reasons for holding text back since the trace opened, in order, each
        /// once (`permitGranted.waitedFor`).
        var waitedFor: [StartupDiagnostic.WaitReason] = []
        /// The flight of the trace's first request.
        var flight: UInt64?
    }

    private(set) var open: Open?

    /// The trace kind a ramp says: a start, a seek or a retune; a start without one.
    static func kind(of ramp: Ramp?) -> StartupDiagnostic.Kind {
        switch ramp?.kind {
        case .seek: .seek
        case .retune: .retune
        case .start, nil: .start
        }
    }

    /// A demand arrived: true when it opened a trace.
    mutating func noteDemand(_ demand: ListeningDemand) -> Bool {
        guard let trace = demand.trace else {
            open = nil
            return false
        }
        guard open?.trace != trace else { return false }
        open = Open(trace: trace, kind: trace.kind ?? Self.kind(of: demand.ramp))
        return true
    }

    /// Whether `stage` is still to be recorded for the open trace (of `flight`, for the
    /// stages of a request).
    func wants(_ stage: StartupDiagnostic.Stage, flight: UInt64? = nil, now: TimeInterval) -> Bool {
        guard let open, !open.recorded.contains(stage), now - open.trace.startedAt <= Self.giveUpSeconds else {
            return false
        }
        if let flight { return open.flight == flight }
        return true
    }

    /// Records `stage` once, `characters` as the stage says (`StartupDiagnostic.characters`).
    mutating func record(
        _ stage: StartupDiagnostic.Stage, flight: UInt64? = nil, characters: Int? = nil, now: TimeInterval,
        to diagnostics: any DiagnosticsSink
    ) {
        guard wants(stage, flight: flight, now: now), var open else { return }
        open.recorded.insert(stage)
        diagnostics.record(.startup(StartupDiagnostic(
            trace: open.trace.id, kind: open.kind, stage: stage, seconds: now - open.trace.startedAt,
            characters: characters, waitedFor: stage == .permitGranted ? open.waitedFor : [])))
        self.open = open
    }

    /// The gate held text back while the trace was open.
    mutating func noteHold(_ reason: HoldReason) {
        guard var open, !open.recorded.contains(.permitGranted) else { return }
        let reason = StartupDiagnostic.WaitReason(reason)
        if !open.waitedFor.contains(reason) { open.waitedFor.append(reason) }
        self.open = open
    }

    /// The trace's first request: its response stages are recorded for this flight.
    mutating func noteRequest(_ flight: UInt64) {
        guard var open, open.flight == nil else { return }
        open.flight = flight
        self.open = open
    }
}
