import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSConfig
import TTSControl
import TTSPlanning

/// Numbers of the download pass (design-3 §6).
enum DownloadTuning {
    /// Text requests one round may start for the download (design-3 §6.1).
    static let textsPerRound = 2
    /// Chapters one step looks at past the first one that still has a request on its way.
    static let chaptersAhead = 2
    /// Below this many free bytes the download waits ("Not enough storage", design-3 §6.7) ...
    static let minimumFreeBytes: Int64 = 200_000_000
    /// ... and free space is read again this often, and at every pass after a trigger.
    static let freeSpaceRecheckSeconds: TimeInterval = 60
    /// The background soft limit (design-3 §5.4): in the background with a task attached
    /// and nothing playing, a 429 whose wait ends later than this moves the download to a
    /// voice with another key (`.busy`, owner question 6).
    static let backgroundSoftLimitSeconds: TimeInterval = 20
}

// Downloads (design-3 §6, §7; FINAL v4): the pass after playback's, its chapters, its
// waits and events, the failover trigger, the holds and playback's fallbacks.
//
// The pass plans the running download only (`setDownload`), one at a time, with the voice
// frozen when the download started or moved (`ConfigRoster.Usable.withFrozenVoice`), never
// the config's live voice and never playback's speed. A download and playback on one key
// share the key's limiter, health and ledger. Same book and same fingerprint: each counts
// the other's requests in flight as covered, so the text is bought once.
extension SynthesisScheduler {
    // MARK: - SynthesisScheduling

    public func setDownload(_ demand: DownloadDemand?) async {
        let previous = download
        download = demand
        if demand?.id != previous?.id || previous == nil {
            downloadChapters.reset(for: demand?.id)
            downloadTurn = false
        } else if let demand, let previous,
                  demand.voice != previous.voice || demand.end != previous.end || demand.fingerprints != previous.fingerprints
                  || demand.start != previous.start {
            downloadChapters.demandChanged()
        }
        await runPass()
    }

    public func setDownloadHolds(_ holds: [DownloadHold]) async {
        downloadHolds = holds
        downloadSources = downloadSources.filter { holds.contains($0.hold) }
        fallbackCache = [:]
        announcedChapters = []
        await runPass()
    }

    public func setDownloadSources(_ sources: [DownloadSource]) async {
        downloadSources = sources
        downloadHolds = sources.map(\.hold)
        fallbackCache = [:]
        // What playback may play (and, under Downloads, buys) changed in every chapter.
        plans.forgetAudio(ofBook: nil)
        audioRevision += 1
        announcedChapters = []
        await runPass()
    }

    public func downloadInFlightProgress() async -> [DownloadInFlight] {
        flights.values.compactMap { flight in
            guard let id = flight.downloadID else { return nil }
            let characters = flight.piece.characterCount
            let expected = Double(characters) * flight.secondsPerCharacter * Double(flight.bytesPerSecond)
            return DownloadInFlight(
                downloadID: id, characters: characters, receivedBytes: flight.bytesReceived,
                expectedBytes: expected.isFinite ? Int(expected) : 0)
        }
    }

    public func downloadEvents() async -> AsyncStream<DownloadEvent> {
        downloadHub.subscribe()
    }

    /// Every download hold retention must respect: those pushed, and the running
    /// download's own (it may run before the facade's holds arrive).
    var allDownloadHolds: [DownloadHold] {
        guard let hold = download?.hold, !downloadHolds.contains(hold) else { return downloadHolds }
        return downloadHolds + [hold]
    }

    // MARK: - The pass

    private enum Step {
        /// A request was started.
        case sent
        /// A check was started, or requests are on their way and nothing more may go now:
        /// the download runs.
        case running
        /// It sends nothing now, for this reason.
        case waiting(DownloadWait, wakeAt: TimeInterval?)
        /// Every sentence of the range is settled.
        case covered
        /// Nothing now and nothing to tell (the stop flag, a monitor that has not reported,
        /// text that can't be read).
        case idle
    }

    /// The download pass (design-3 §6.1): after playback's passes, up to 2 requests a round.
    /// True when it started a request.
    func planDownload() async -> Bool {
        downloadWakeAt = nil
        guard let job = download, !forgottenBooks.contains(job.bookID) else { return false }
        var started = false
        for _ in 0..<DownloadTuning.textsPerRound {
            // The facade may have replaced the download while this pass waited.
            guard download?.id == job.id else { return started }
            let step = await downloadStep(job)
            guard download?.id == job.id else { return started }
            switch step {
            case .sent:
                started = true
                reportDownloadRunning(job)
            case .running:
                reportDownloadRunning(job)
                return started
            case .waiting(let wait, let wakeAt):
                reportDownloadWait(wait, wakeAt: wakeAt, job: job)
                return started
            case .covered:
                if !downloadChapters.coveredSent {
                    downloadChapters.coveredSent = true
                    downloadHub.yield(.covered(job.id))
                }
                return started
            case .idle:
                return started
            }
        }
        return started
    }

    /// One decision for the download, in the order of design-3 §6.6.
    private func downloadStep(_ job: DownloadDemand) async -> Step {
        // The ordered stop: no request starts once the flag is up (design-3 §5.3).
        guard !dependencies.downloadStopFlag.isRaised else { return .idle }
        guard let live = roster.usable(job.voice.configID) else {
            return .waiting(roster.all.isEmpty ? .consentWithdrawn : .voiceRemoved, wakeAt: nil)
        }
        guard let config = live.withFrozenVoice(job.voice.synthesis) else { return .waiting(.voiceRemoved, wakeAt: nil) }
        if heldForSecrets.contains(config.id) { return .waiting(.locked, wakeAt: nil) }
        if awaitsPathReport { return .idle }
        if let wait = pathWait(for: job) { return .waiting(wait, wakeAt: nil) }
        if let free = freeBytes(), free < DownloadTuning.minimumFreeBytes {
            let recheck = (freeSpaceReading?.at ?? now) + DownloadTuning.freeSpaceRecheckSeconds
            downloadWakeAt = min(downloadWakeAt ?? recheck, recheck)
            return .waiting(.storage, wakeAt: nil)
        }
        noteFailoverTrigger(config: config, job: job)

        let target = await downloadTarget(job, config: config)
        let view: DownloadChapterView
        switch target {
        case .hole(let found): view = found
        case .inFlight: return .running
        case .covered: return .covered
        case .unreadable: return .idle
        }

        await checkHeldStore(bookID: job.bookID, chapterIndex: view.chapter.chapterIndex, config: config)
        if let until = storeBlockedUntil { return .waiting(.storage, wakeAt: until) }

        let action = gate.nextAction(
            for: config.id, purpose: .buffering, now: now, demand: downloadAudioDemand(job, config: config),
            userSize: requestSize(of: config))
        switch action {
        case .sendNothing(let hold, let wakeAt):
            if let wakeAt { gateWakeAt = min(gateWakeAt ?? wakeAt, wakeAt) }
            guard let wait = Self.downloadWait(for: hold, wakeAt: wakeAt) else { return .running }
            return .waiting(wait, wakeAt: wakeAt)
        case .runReachabilityCheck(let permit):
            startCheck(permit)
            return .running
        case .sendText(let permit):
            let decision = downloadPlanner(for: config).nextBufferingPiece(
                coverage: view.coverage, range: view.range, inFlight: view.inFlight, excluded: view.settledElsewhere,
                downloadRequestsInFlight: flights.values.count { $0.config.id == config.id && $0.priority == .download },
                otherRequestsInFlight: flights.values.count { $0.config.id == config.id && $0.priority != .download },
                isAudioPlaying: demand.activity.isAudible, caps: permit.planningCaps)
            guard case .request(let piece, _) = decision,
                  let id = startDownloadText(piece, permit: permit, config: config, view: view, job: job) else {
                return .running
            }
            await finishSending(id)
            return .sent
        }
    }

    /// Free bytes for important usage, read at most once a minute, and again after a play
    /// command, the retry tap or a return to the foreground (design-3 §6.7).
    private func freeBytes() -> Int64? {
        if let reading = freeSpaceReading, now - reading.at < DownloadTuning.freeSpaceRecheckSeconds { return reading.bytes }
        let bytes = dependencies.freeSpace()
        freeSpaceReading = (now, bytes)
        return bytes
    }

    /// What the path says before any config is asked (design-3 §6.3, §6.6): satellite
    /// only, cellular data off for HereBook, no path, or an expensive path the download may
    /// not use. Nil when the path lets it go on.
    private func pathWait(for job: DownloadDemand) -> DownloadWait? {
        guard let report = latestReport else { return nil }
        if report.isUltraConstrained { return .satellite }
        if report.unavailableReason == .cellularDenied { return .cellularDenied }
        if gate.isOffline { return .offline }
        if !job.networkAllowance.isSatisfied(by: report) { return .wifi }
        return nil
    }

    /// The gate's reason for sending nothing, as the record shows it (design-3 §6.6). Nil
    /// while the download simply runs (a check or a request on its way).
    static func downloadWait(for hold: HoldReason, wakeAt: TimeInterval?) -> DownloadWait? {
        switch hold {
        case .offline, .waitingForCheck: .offline
        case .checkInFlight, .textInFlight, .notNeeded: nil
        case .lossBackoff, .serverBackoff, .governor: .unreliable
        // With a wake time it is careful or strict mode until the rolling hour clears;
        // without one, playback needs the link (or this config stands in for a higher one).
        case .downloadsPaused: wakeAt == nil ? .listeningFirst : .unreliable
        case .cooldown: .rateLimited
        case .quotaSchedule: .quota
        case .waitingForUser: .rejected
        case .notRegistered: .voiceRemoved
        }
    }

    /// What the gate is told about audio for the download's purpose (PLAN 6.7 rule 2,
    /// design-3 §6.1): the job is unfinished; playback's own need counts only when it buys
    /// from the same config ("waiting: listening comes first"); in the background under a
    /// task with nothing playing, failed checks repeat every 5 s.
    private func downloadAudioDemand(_ job: DownloadDemand, config: ConfigRoster.Usable) -> AudioDemand {
        let audible = demand.activity.isAudible
        let background = job.isTaskAttached && job.isInBackground && !audible
        let sharesConfig = demand.voice != .onDevice && activeConfigID == config.id && demand.bookID != nil
            && demand.activity.wantsAudio
        guard sharesConfig else {
            return AudioDemand(
                isPlaying: audible, bufferedSeconds: .infinity, bufferAtTarget: true, hasUnfinishedBufferingJob: true,
                runsUnderBackgroundTask: background)
        }
        switch demand.activity {
        case .playing:
            let wantsMore = lastBuffer.plannedAheadSeconds < lastBuffer.targetAheadSeconds
            return AudioDemand(
                isPlaying: true, bufferedSeconds: lastBuffer.storedAheadSeconds, bufferAtTarget: !wantsMore,
                hasUnfinishedBufferingJob: true)
        case .waitingForNetwork:
            return AudioDemand(isPlaying: false, isWaitingForNetwork: true, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)
        case .localVoice:
            return AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)
        case .idle, .paused:
            return AudioDemand(
                isPlaying: false, bufferedSeconds: .infinity, bufferAtTarget: true, hasUnfinishedBufferingJob: true,
                runsUnderBackgroundTask: background)
        }
    }

    /// The download's planner: its config's later request size (the first-request size and
    /// the speed ramp are playback's and never apply, design-3 §6.1) at the frozen voice's
    /// pace.
    private func downloadPlanner(for config: ConfigRoster.Usable) -> AheadPlanner {
        AheadPlanner(
            policy: policy(for: config.fingerprint), requestSize: requestSize(of: config),
            audio: AudioLengthModel(perCharacter: secondsPerCharacter(for: config.fingerprint)),
            firstByteSeconds: firstByteEstimate(of: config.id))
    }

    /// Takes the limiter slot and the gate's token and hands the piece to the provider,
    /// with the download's own network allowance (design-3 §6.1). Nil when the stop flag,
    /// the limiter or the gate refused; nothing was sent then.
    private func startDownloadText(
        _ piece: PlannedPiece, permit: TextPermit<String>, config: ConfigRoster.Usable, view: DownloadChapterView,
        job: DownloadDemand
    ) -> UInt64? {
        guard !dependencies.downloadStopFlag.isRaised, let resources = keys[config.keyFingerprint] else { return nil }
        let now = self.now
        let acquired = resources.limiter.tryAcquire(.download, isPlaying: demand.activity.isAudible)
        guard case .granted(let slot) = acquired else {
            if case .refused(let at?) = acquired { limiterRetryAt = min(limiterRetryAt ?? at, at) }
            return nil
        }
        let counted = BillableCounter.count(text: piece.ttsText, config: config.azure)
        guard let token = gate.beginText(
            permit, characters: piece.characterCount, isSingleSentence: piece.sentences.count == 1, counted: counted,
            ticket: slot.ticket, now: now
        ) else {
            slot.refund()
            return nil
        }
        lastFlightID += 1
        let request = SynthesisRequest(
            token: token, text: piece.ttsText, config: config.azure, secret: SecretReference(configID: config.id),
            network: job.networkAllowance)
        let receiver = FlightReceiver(work: work)
        flights[lastFlightID] = RequestFlight(
            id: lastFlightID, token: token, requestID: request.id, config: config, keys: resources, slot: slot,
            piece: piece, priority: .download, purpose: .buffering, chapter: view.chapter, sentences: view.sentences,
            secondsPerCharacter: secondsPerCharacter(for: config.fingerprint), handoff: nil, receiver: receiver,
            downloadID: job.id)
        #if DEBUG
        if downloadFaultsLeft > 0 {
            downloadFaultsLeft -= 1
            Self.deliverInjectedRateLimit(to: receiver, at: now)
        } else {
            dependencies.provider.synthesize(request, to: receiver)
        }
        #else
        dependencies.provider.synthesize(request, to: receiver)
        #endif
        downloadTurn = false
        return lastFlightID
    }

    #if DEBUG
    /// `-HBInjectDownloadFault 429:<n>`: the request settles as a 429 with no `Retry-After`,
    /// and the provider is never called.
    private static func deliverInjectedRateLimit(to receiver: FlightReceiver, at now: TimeInterval) {
        receiver.receive(.responseStarted(ResponseHead(status: 429)))
        receiver.receive(.finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 429),
            timing: SynthesisTiming(startedAt: now, responseStartedAt: now, finishedAt: now))))
    }
    #endif

    // MARK: - Failover

    /// The download's voice can't go on (design-3 §6.5): its config is out of free
    /// characters (`.quota`) or rejected (`.rejected`), or, in the background under a task
    /// with nothing playing, busy for longer than the soft limit (`.busy`). Told to the
    /// runner once per config and reason (`.busy` once per wait); the runner moves the
    /// download to the next voice, or, with none left, the download goes on waiting on its
    /// voice's probe schedule, and the first 200 continues it.
    private func noteFailoverTrigger(config: ConfigRoster.Usable, job: DownloadDemand) {
        var trigger: DownloadChapters.NeedsVoice?
        switch gate.health(for: config.id)?.state {
        case .quotaSuspected?, .quotaExhausted?:
            trigger = .init(configID: config.id, reason: .quota, until: nil)
        case .authFailed?, .configError?:
            trigger = .init(configID: config.id, reason: .rejected, until: nil)
        case .rateLimited(let until, _)?:
            if job.isTaskAttached, job.isInBackground, !demand.activity.isAudible,
               until - now > DownloadTuning.backgroundSoftLimitSeconds {
                trigger = .init(configID: config.id, reason: .busy, until: until)
            }
        case .healthy?, nil:
            break
        }
        guard let trigger else {
            downloadChapters.needsVoiceSent = nil
            return
        }
        guard downloadChapters.needsVoiceSent != trigger else { return }
        downloadChapters.needsVoiceSent = trigger
        downloadHub.yield(.needsVoice(job.id, configID: config.id, reason: trigger.reason))
    }

    // MARK: - Reporting

    private func reportDownloadWait(_ wait: DownloadWait, wakeAt: TimeInterval?, job: DownloadDemand) {
        if case .waiting(let reported, let reportedWake) = downloadChapters.reported, reported == wait,
           Self.sameWake(reportedWake, wakeAt) { return }
        downloadChapters.reported = .waiting(wait, wakeAt: wakeAt)
        downloadHub.yield(.waiting(job.id, wait, wakeAt: wakeAt))
    }

    private func reportDownloadRunning(_ job: DownloadDemand) {
        guard case .waiting = downloadChapters.reported else {
            downloadChapters.reported = .running
            return
        }
        downloadChapters.reported = .running
        downloadHub.yield(.running(job.id))
    }

    /// Wake times within a second of each other are the same for the record.
    private static func sameWake(_ lhs: TimeInterval?, _ rhs: TimeInterval?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case (let lhs?, let rhs?): abs(lhs - rhs) < 1
        default: false
        }
    }

    // MARK: - The download's chapters

    private enum Target {
        /// A chapter with a hole planning may buy.
        case hole(DownloadChapterView)
        /// No hole now, but requests are on their way (or chapters further on were not
        /// looked at yet).
        case inFlight
        /// Every sentence of the range is stored or settled elsewhere.
        case covered
        case unreadable
    }

    /// From the first chapter that may still have a hole, in listening order with the
    /// frozen front-matter choice: the first chapter with a hole. Settled chapters move the
    /// scan on (`DownloadChapters.scanChapter`); a chapter waiting only for requests on
    /// their way does not, but the next ones are looked at, so two requests may be in
    /// flight across a chapter boundary.
    private func downloadTarget(_ job: DownloadDemand, config: ConfigRoster.Usable) async -> Target {
        var chapter = max(downloadChapters.scanChapter ?? job.cursor.chapterIndex, job.cursor.chapterIndex)
        var movesScan = true
        var looked = 0
        while chapter <= job.end.chapterIndex {
            guard let view = await downloadChapterView(chapter, job: job, config: config) else { return .unreadable }
            if view.hasHole { return .hole(view) }
            if view.isSettled {
                if movesScan { downloadChapters.scanChapter = chapter }
            } else {
                movesScan = false
            }
            if !movesScan {
                looked += 1
                if looked > DownloadTuning.chaptersAhead { return .inFlight }
            }
            guard let outline = await downloadOutline(job.bookID),
                  let next = outline.chapterToListen(after: chapter, skippingFrontMatter: job.skipsFrontMatter),
                  next <= job.end.chapterIndex else { break }
            if movesScan { downloadChapters.scanChapter = next }
            chapter = next
        }
        return movesScan ? .covered : .inFlight
    }

    /// The runner's cursor after a stored piece: the start of the first sentence of the
    /// range, from the scan on, that is not stored (in flight counts as not stored, so the
    /// cursor never passes a hole); the end of the range when everything is stored.
    private func downloadCursor(_ job: DownloadDemand) async -> TextPosition? {
        guard let live = roster.usable(job.voice.configID), let config = live.withFrozenVoice(job.voice.synthesis) else {
            return nil
        }
        var chapter = max(downloadChapters.scanChapter ?? job.cursor.chapterIndex, job.cursor.chapterIndex)
        while chapter <= job.end.chapterIndex {
            guard let view = await downloadChapterView(chapter, job: job, config: config) else { return nil }
            if let first = view.firstUnsettled { return view.position(ofSentence: first, notBefore: job.start) }
            guard let outline = await downloadOutline(job.bookID),
                  let next = outline.chapterToListen(after: chapter, skippingFrontMatter: job.skipsFrontMatter),
                  next <= job.end.chapterIndex else { break }
            chapter = next
        }
        return job.end
    }

    private func downloadOutline(_ bookID: String) async -> BookOutline? {
        if let outline = downloadChapters.outline, outline.bookID == bookID { return outline }
        guard let outline = try? await dependencies.bookText.outline(bookID: bookID) else { return nil }
        downloadChapters.outline = outline
        return outline
    }

    /// One chapter of the download as its pass sees it now: its sentences with the frozen
    /// title setting, the current voice's coverage and exclusions, what the download's other
    /// voices stored, and what is on its way for any of its fingerprints.
    private func downloadChapterView(
        _ chapterIndex: Int, job: DownloadDemand, config: ConfigRoster.Usable
    ) async -> DownloadChapterView? {
        let chapter = ChapterKey(bookID: job.bookID, chapterIndex: chapterIndex)
        let key = DownloadChapters.Key(chapter: chapter, speaksTitle: job.speaksChapterTitles)
        let sentences: [TTSSentence]
        if let kept = downloadChapters.sentences(for: key) {
            sentences = kept
        } else {
            guard let prepared = try? await dependencies.bookText.chapter(bookID: job.bookID, index: chapterIndex) else {
                return nil
            }
            sentences = prepared.sentences(speakingTitle: job.speaksChapterTitles)
            downloadChapters.store(sentences, for: key)
        }
        let range = DownloadChapters.sentenceRange(sentences, chapter: chapterIndex, from: job.start, to: job.end)
        guard let current = await downloadVoiceAudio(chapter, fingerprint: config.fingerprint, sentences: sentences) else {
            return nil
        }
        var settled = current.excluded.union(plans.nothingToSay[chapter] ?? RangeSet())
        var inFlight = RangeSet<Int>()
        let store = dependencies.audioStore
        for fingerprint in job.fingerprints.union([config.fingerprint]) {
            if fingerprint != config.fingerprint,
               let other = await downloadVoiceAudio(chapter, fingerprint: fingerprint, sentences: sentences) {
                for index in range where other.coverage.isCovered(index) { settled.insert(contentsOf: index..<index + 1) }
            }
            for open in await store.unsettledSentenceRanges(
                bookID: job.bookID, chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences) {
                inFlight.insert(contentsOf: open)
            }
        }
        let fingerprints = job.fingerprints.union([config.fingerprint])
        for flight in flights.values where flight.chapter == chapter && fingerprints.contains(flight.config.fingerprint) {
            inFlight.insert(contentsOf: flight.piece.sentenceRange)
        }
        return DownloadChapterView(
            chapter: chapter, sentences: sentences, range: range, coverage: current.coverage,
            settledElsewhere: Array(settled.ranges), inFlight: Array(inFlight.ranges))
    }

    /// A fingerprint's stored audio and exclusions in a chapter, kept for the audio
    /// revision it was read at.
    private func downloadVoiceAudio(
        _ chapter: ChapterKey, fingerprint: VoiceFingerprint, sentences: [TTSSentence]
    ) async -> ChapterPlans.VoiceAudio? {
        let revision = audioRevision
        if let kept = downloadChapters.audio(of: chapter, fingerprint: fingerprint, revision: revision) { return kept }
        let store = dependencies.audioStore
        do {
            let coverage = try await store.coverage(
                bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, fingerprint: fingerprint, sentences: sentences)
            let excluded = try await store.excludedSentenceRanges(
                bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, fingerprint: fingerprint, sentences: sentences)
            let audio = ChapterPlans.VoiceAudio(
                coverage: coverage, excluded: RangeSet(excluded).union(plans.unrecordedExclusions(chapter, fingerprint)))
            if revision == audioRevision {
                downloadChapters.store(audio, of: chapter, fingerprint: fingerprint, revision: revision)
            }
            return audio
        } catch {
            return nil
        }
    }

    // MARK: - Settling a download's request

    /// A request of a download settled (after `flights[id] = nil`): a stored piece is told
    /// to the runner with the new cursor (design-3 §6.1). A download that no longer runs
    /// (paused, deleted) gets the piece's start as its cursor: the audio was stored as
    /// ordinary audio or under its hold, and the next scan skips it.
    func downloadFlightSettled(_ flight: RequestFlight, stored: StoredPiece?, storedCharacters: Int) async {
        guard let id = flight.downloadID, let stored else { return }
        var cursor: TextPosition?
        if let job = download, job.id == id { cursor = await downloadCursor(job) }
        let position = cursor ?? TextPosition(
            chapterIndex: flight.chapter.chapterIndex,
            utf16Offset: flight.sentences[flight.piece.sentenceRange.lowerBound].sentence.range.lowerBound)
        downloadHub.yield(.stored(
            id, cursor: position, characters: storedCharacters, counted: flight.token.counted, bytes: stored.byteCount,
            seconds: stored.duration))
    }

    /// The text of a book changed (rules, re-import, deletion): a download of it scans
    /// again from its cursor.
    func downloadTextChanged(bookID: String?) {
        guard let job = download, bookID == nil || bookID == job.bookID else { return }
        downloadChapters.textChanged()
    }

    // MARK: - Playback's fallbacks (requests-6 decision 51 Play First)

    /// The fallback coverage of a chapter (`ChapterAudio.fallbacks`, design-3 §7.3 as
    /// adapted by C2 and requests-6 decision 51): one entry per download and voice that
    /// holds stored audio here, built from the pieces its hold holds; then one Short-term
    /// Buffer entry per other stored fingerprint of the chapter than `current` (the current
    /// voice at its speed), built from the pieces no download holds. Kept for the audio
    /// revision and current fingerprint it was built at.
    func fallbacks(
        for chapter: ChapterKey, sentences: [TTSSentence], current: VoiceFingerprint?
    ) async -> [SourcedCoverage] {
        let key = ChapterPlans.TextKey(chapter: chapter, speaksTitle: demand.speaksChapterTitles)
        let revision = audioRevision
        if let kept = fallbackCache[key], kept.revision == revision, kept.current == current { return kept.fallbacks }
        guard let stored = try? await dependencies.audioStore.storedFingerprints(
            bookID: chapter.bookID, chapterIndex: chapter.chapterIndex) else { return [] }
        let present = Set(stored)
        var result: [SourcedCoverage] = []
        var coverageOf: [VoiceFingerprint: CoverageMap] = [:]
        let sources = downloadSources.filter { Self.hold($0.hold, overlaps: chapter) }
        for source in sources {
            var seen: Set<VoiceFingerprint> = []
            for voice in source.voices where present.contains(voice.fingerprint) && seen.insert(voice.fingerprint).inserted {
                guard let coverage = await storedCoverage(voice.fingerprint, of: chapter, sentences, cache: &coverageOf)
                else { continue }
                let held = coverage.pieces.filter { source.hold.holds($0) }
                guard !held.isEmpty else { continue }
                result.append(SourcedCoverage(
                    origin: .download(source.id), configID: voice.configID, fingerprint: voice.fingerprint,
                    voiceName: voice.displayName, speed: Self.speed(of: voice.fingerprint), madeAt: source.madeAt,
                    coverage: CoverageMap(
                        chapterIndex: chapter.chapterIndex, fingerprint: voice.fingerprint, sentences: sentences,
                        pieces: held)))
            }
        }
        // The Short-term Buffer: other voices and speeds, what no download holds.
        let holds = sources.map(\.hold)
        for fingerprint in stored where fingerprint != current {
            guard let coverage = await storedCoverage(fingerprint, of: chapter, sentences, cache: &coverageOf) else { continue }
            let free = coverage.pieces.filter { piece in !holds.contains { $0.holds(piece) } }
            guard let newest = free.map(\.createdAt).max() else { continue }
            let config = roster.all.first { $0.azure?.voice == fingerprint.voice }
            result.append(SourcedCoverage(
                origin: .buffer, configID: config?.id ?? "", fingerprint: fingerprint, voiceName: fingerprint.voice,
                speed: Self.speed(of: fingerprint), madeAt: newest,
                coverage: CoverageMap(
                    chapterIndex: chapter.chapterIndex, fingerprint: fingerprint, sentences: sentences, pieces: free)))
        }
        if revision == audioRevision { fallbackCache[key] = (revision, current, result) }
        return result
    }

    /// A fingerprint's stored coverage of a chapter, read once per `cache`.
    private func storedCoverage(
        _ fingerprint: VoiceFingerprint, of chapter: ChapterKey, _ sentences: [TTSSentence],
        cache: inout [VoiceFingerprint: CoverageMap]
    ) async -> CoverageMap? {
        if let known = cache[fingerprint] { return known }
        guard let read = try? await dependencies.audioStore.coverage(
            bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, fingerprint: fingerprint, sentences: sentences)
        else { return nil }
        cache[fingerprint] = read
        return read
    }

    /// Sentences some fallback covers in a chapter: what playback leaves unbought when that
    /// source ranks above Current.
    static func covered(by fallbacks: [SourcedCoverage], sentences: [TTSSentence]) -> RangeSet<Int> {
        var result = RangeSet<Int>()
        for index in sentences.indices where fallbacks.contains(where: { $0.coverage.isCovered(index) }) {
            result.insert(contentsOf: index..<index + 1)
        }
        return result
    }

    /// The hold's range reaches into the chapter.
    static func hold(_ hold: DownloadHold, overlaps chapter: ChapterKey) -> Bool {
        guard hold.bookID == chapter.bookID, hold.start.chapterIndex <= chapter.chapterIndex else { return false }
        return hold.end > TextPosition(chapterIndex: chapter.chapterIndex, utf16Offset: 0)
    }
}

extension DownloadDemand {
    /// What the download's requests may use (design-3 §6.1): cellular and other expensive
    /// paths only when the download allows cellular, Low Data Mode always (user-initiated
    /// work), and never a satellite path (the scheduler sends nothing there at all).
    var networkAllowance: NetworkAllowance {
        NetworkAllowance(allowsCellular: allowsCellular, allowsExpensive: allowsCellular, allowsConstrained: true)
    }
}
