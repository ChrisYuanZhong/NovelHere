import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSConfig
import TTSControl
import TTSPlanning

/// Numbers of the download pass (design-3 §6).
public enum DownloadTuning {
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
    /// voice with another key (`.busy`, owner question 6). Defined once here: the runner
    /// ends the task of a download with no progress for as long and nothing in flight
    /// (`DownloadRunner.Limits.soft`).
    public static let backgroundSoftLimitSeconds: TimeInterval = 20
}

// Downloads (design-3 §6, §7; FINAL v4): the pass after playback's, its chapters, its
// waits and events, the failover trigger and the holds. Playback's fallbacks, which the
// downloads feed, are built in `SynthesisScheduler+Audio.swift`.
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
        downloadGeneration &+= 1
        noteFrozenVoices()
        if let demand, let previous, demand.id == previous.id {
            if demand.voice.fingerprint != previous.voice.fingerprint || demand.fingerprints != previous.fingerprints {
                downloadChapters.voiceChanged(start: demand.start)
            } else if demand.voice != previous.voice || demand.end != previous.end || demand.start != previous.start {
                downloadChapters.demandChanged()
            }
        } else {
            downloadChapters = DownloadChapters()
            downloadTurn = false
            // A download that runs again with the voice it moved to, which has stored
            // nothing since (its cursor is still where it took over): the cursor was found
            // under the old voice's exclusions.
            if let demand, demand.fingerprints.count > 1, demand.voice.from == demand.cursor {
                downloadChapters.voiceChanged(start: demand.start)
            }
        }
        await runPass()
    }

    public func setDownloadHolds(_ holds: [DownloadHold]) async {
        downloadHolds = holds
        downloadSources = downloadSources.filter { holds.contains($0.hold) }
        noteFrozenVoices()
        forgetFallbacks()
        announcedChapters = []
        await runPass()
    }

    public func setDownloadSources(_ sources: [DownloadSource]) async {
        downloadSources = sources
        downloadHolds = sources.map(\.hold)
        noteFrozenVoices()
        // What playback may play (and, under Downloads, buys) changed in every chapter.
        audioChanged(inBook: nil)
        announcedChapters = []
        await runPass()
    }

    public func downloadInFlightProgress() async -> [DownloadInFlight] {
        let now = now
        return flights.values.compactMap { flight in
            guard let id = flight.downloadID else { return nil }
            let characters = flight.piece.characterCount
            let seconds = Double(characters) * flight.secondsPerCharacter
            let expected = seconds * Double(flight.bytesPerSecond)
            return DownloadInFlight(
                downloadID: id, characters: characters, receivedBytes: flight.bytesReceived,
                expectedBytes: expected.isFinite ? Int(expected) : 0, elapsedSeconds: now - flight.sentAt,
                audioSeconds: seconds.isFinite ? seconds : 0)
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

    // MARK: - Frozen voices

    /// The settings a download voice was frozen with (`DownloadVoice.synthesis`), decoded
    /// once per voice; nil when they can't be read. The config supplies the rest
    /// (`ConfigRoster.Usable.withFrozenVoice`).
    func frozenSettings(of voice: DownloadVoice) -> CloudVoiceConfig? {
        if let decoded = frozenVoices[voice.synthesis] { return decoded }
        guard let decoded = try? JSONDecoder().decode(CloudVoiceConfig.self, from: Data(voice.synthesis.utf8)) else {
            return nil
        }
        frozenVoices[voice.synthesis] = decoded
        return decoded
    }

    /// The download's voice on its config (`ConfigRoster.Usable.withFrozenVoice`); nil when
    /// the config is not usable or the frozen settings can't be read.
    private func downloadConfig(_ job: DownloadDemand) -> ConfigRoster.Usable? {
        guard let live = roster.usable(job.voice.configID), let frozen = frozenSettings(of: job.voice) else { return nil }
        return live.withFrozenVoice(frozen)
    }

    /// Keeps the decoded settings of the voices still known (the running download's and
    /// every download source's) and drops the others.
    private func noteFrozenVoices() {
        let known = Set(downloadSources.flatMap(\.voices).map(\.synthesis) + [download?.voice.synthesis].compactMap { $0 })
        frozenVoices = frozenVoices.filter { known.contains($0.key) }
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
        let generation = downloadGeneration
        var started = false
        for _ in 0..<DownloadTuning.textsPerRound {
            // The facade may have replaced or changed the download while this pass waited:
            // what the step found is about the demand as it was (the change's own
            // `runPass` plans the current one).
            guard downloadGeneration == generation else { return started }
            let step = await downloadStep(job)
            if case .sent = step { started = true }
            guard downloadGeneration == generation else { return started }
            switch step {
            case .sent:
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
        guard let frozen = frozenSettings(of: job.voice), let config = live.withFrozenVoice(frozen) else {
            return .waiting(.voiceRemoved, wakeAt: nil)
        }
        if heldForSecrets.contains(config.id) { return .waiting(.locked, wakeAt: nil) }
        if awaitsPathReport {
            // A wait of a moment that ends by itself, with a pass after it: not a round in
            // which the download no longer wants its chapter (`dropUnwantedChapterReads`).
            downloadAwaitsPathReport = true
            return .idle
        }
        if let wait = pathWait(for: job) { return .waiting(wait, wakeAt: nil) }
        if let free = freeBytes(), free < DownloadTuning.minimumFreeBytes {
            let recheck = (freeSpaceReading?.at ?? now) + DownloadTuning.freeSpaceRecheckSeconds
            downloadWakeAt = min(downloadWakeAt ?? recheck, recheck)
            return .waiting(.storage, wakeAt: nil)
        }
        let generation = downloadGeneration
        let view: DownloadChapterView
        switch await downloadTarget(job, config: config) {
        case .covered: return .covered
        case .unreadable, .scanning: return .idle
        // Said, so that a download a slow rule holds does not look as if it ran: the row
        // shows the reader's words for the same wait. Nothing is given up for it (rules
        // have no time limit); the pass that follows the chapter's arrival goes on.
        case .awaitsReplacements: return .waiting(.replacements, wakeAt: nil)
        case .inFlight:
            noteFailoverTrigger(config: config, job: job)
            return .running
        case .hole(let found):
            // Only a download with something left to buy moves to another voice.
            noteFailoverTrigger(config: config, job: job)
            view = found
        }

        await checkHeldStore(bookID: job.bookID, chapterIndex: view.chapter.chapterIndex, config: config)
        guard downloadGeneration == generation else { return .idle }
        if let until = storeBlockedUntil { return .waiting(.storage, wakeAt: until) }
        // Playback waits for a piece in flight: it has the link to itself (decision 85), and
        // the download goes on once that audio plays. A request is on its way and nothing
        // more may go now, so the download runs, as with its own requests in flight: the
        // link is not unhealthy (`DownloadWait.listeningFirst` would say it is).
        if awaitsAudioInFlight { return .running }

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
            // The ordered stop is read again right before the request starts (design-3 §5.3).
            guard case .request(let piece, _) = decision, !dependencies.downloadStopFlag.isRaised,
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
    /// only, cellular data off for NovelHere, no path, or an expensive path the download may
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

    /// Starts the piece on the download's frozen voice, with the download's own network
    /// allowance (design-3 §6.1). Nil when the limiter or the gate refused; nothing was
    /// sent then.
    private func startDownloadText(
        _ piece: PlannedPiece, permit: TextPermit<String>, config: ConfigRoster.Usable, view: DownloadChapterView,
        job: DownloadDemand
    ) -> UInt64? {
        let start = RequestStart(
            piece: piece, config: config, priority: .download, chapter: view.chapter, sentences: view.sentences,
            network: job.networkAllowance, isPlaying: demand.activity.isAudible, downloadID: job.id)
        guard let (id, request, receiver) = beginRequest(start, permit: permit) else { return nil }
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
        return id
    }

    #if DEBUG
    /// `-NHInjectDownloadFault 429:<n>`: the request settles as a 429 with no `Retry-After`,
    /// and the provider is never called.
    private static func deliverInjectedRateLimit(to receiver: FlightReceiver, at now: TimeInterval) {
        receiver.receive(.responseStarted(ResponseHead(status: 429)))
        receiver.receive(.finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 429),
            timing: SynthesisTiming(startedAt: now, responseStartedAt: now, finishedAt: now))))
    }
    #endif

    // MARK: - Failover

    /// The download's voice can't go on (design-3 §6.5): its config is out of
    /// quota (`.quota`) or rejected (`.rejected`), or, in the background under a task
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

    /// Told unless running was the last thing told: after a change of the demand (another
    /// voice, `demandChanged`) nothing is known to have been told, and a wait reported for
    /// the old voice must end on the runner's side.
    private func reportDownloadRunning(_ job: DownloadDemand) {
        guard downloadChapters.reported != .running else { return }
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
        /// Settled chapters were walked as far as one step goes; the next round goes on
        /// from the scan position, after playback's pass.
        case scanning
        case unreadable
        /// The chapter the download goes on with is still being made under its book's
        /// replacements, past `chapterReadGrace` (`chapterForPlanning`).
        case awaitsReplacements
    }

    /// From the first chapter that may still have a hole, in listening order with the
    /// frozen front-matter choice: the first chapter with a hole. Settled chapters move the
    /// scan on (`DownloadChapters.scanChapter`), at most `DownloadChapters.capacity` of them
    /// per step, so a long stretch of stored text never holds playback's planning; a
    /// chapter waiting only for requests on their way does not move it, but the next ones
    /// are looked at, so two requests may be in flight across a chapter boundary.
    /// Once the demand changed during one of its waits, nothing is written or decided
    /// (`.unreadable`).
    private func downloadTarget(_ job: DownloadDemand, config: ConfigRoster.Usable) async -> Target {
        let generation = downloadGeneration
        var chapter: Int? = downloadChapters.scanStart(cursor: job.cursor)
        var movesScan = true
        var looked = 0
        var walked = 0
        while let index = chapter, index <= job.end.chapterIndex {
            let found = await downloadChapterView(index, job: job, config: config)
            guard downloadGeneration == generation else { return .unreadable }
            guard let view = found else {
                // Not while requests of the chapters before it are on their way: the
                // download still runs then.
                let key = ChapterKey(bookID: job.bookID, chapterIndex: index)
                return movesScan && chapterReads[key]?.isOverdue == true ? .awaitsReplacements : .unreadable
            }
            if view.hasHole { return .hole(view) }
            if view.isSettled {
                if movesScan { downloadChapters.scanChapter = index }
            } else {
                movesScan = false
            }
            if !movesScan {
                looked += 1
                if looked > DownloadTuning.chaptersAhead { return .inFlight }
            }
            chapter = await downloadChapter(after: index, of: job)
            guard downloadGeneration == generation else { return .unreadable }
            if movesScan, let next = chapter {
                downloadChapters.scanChapter = next
                walked += 1
                if walked >= DownloadChapters.capacity {
                    passRequested = true
                    return .scanning
                }
            }
        }
        return movesScan ? .covered : .inFlight
    }

    /// The runner's cursor after a stored piece: the start of the first sentence of the
    /// range, from the scan on, that is not stored (in flight counts as not stored, so the
    /// cursor never passes a hole); the end of the range when everything is stored.
    private func downloadCursor(_ job: DownloadDemand) async -> TextPosition? {
        guard let config = downloadConfig(job) else { return nil }
        var chapter: Int? = downloadChapters.scanStart(cursor: job.cursor)
        while let index = chapter, index <= job.end.chapterIndex {
            guard let view = await downloadChapterView(index, job: job, config: config) else { return nil }
            if let first = view.firstUnsettled { return view.position(ofSentence: first, notBefore: job.start) }
            chapter = await downloadChapter(after: index, of: job)
        }
        return job.end
    }

    /// The chapter the download goes on with after `chapter`, in listening order with its
    /// frozen front-matter choice; nil past its end or when the outline can't be read.
    private func downloadChapter(after chapter: Int, of job: DownloadDemand) async -> Int? {
        guard let outline = await downloadOutline(job.bookID),
              let next = outline.chapterToListen(after: chapter, skippingFrontMatter: job.skipsFrontMatter),
              next <= job.end.chapterIndex else { return nil }
        return next
    }

    private func downloadOutline(_ bookID: String) async -> BookOutline? {
        if let outline = downloadChapters.outline, outline.bookID == bookID { return outline }
        let generation = downloadGeneration
        guard let outline = try? await dependencies.bookText.outline(bookID: bookID) else { return nil }
        if downloadGeneration == generation { downloadChapters.outline = outline }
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
            let generation = downloadGeneration
            // Nil also while the chapter waits for the book's replacements: the download
            // goes on when it is there (`chapterForPlanning`).
            guard case .success(let prepared)? = await chapterForPlanning(chapter, urgency: .background) else { return nil }
            sentences = prepared.sentences(speakingTitle: job.speaksChapterTitles)
            if downloadGeneration == generation { downloadChapters.store(sentences, for: key) }
        }
        let range = DownloadChapters.sentenceRange(sentences, chapter: chapterIndex, from: job.start, to: job.end)
        let fingerprints = job.fingerprints.union([config.fingerprint])
        // The flights first, with no wait before the stored audio is read: a flight that
        // settles after this still counts as on its way, and one that settled before has
        // already had the stored audio read again (`audioChanged(in:)`), so no text is
        // bought twice in the gap between the reads.
        var inFlight = RangeSet<Int>()
        for flight in flights.values where flight.chapter == chapter && fingerprints.contains(flight.config.fingerprint) {
            inFlight.formUnion(flight.sentencesInFlight(in: sentences))
        }
        guard let audio = await downloadVoiceAudio(chapter, fingerprints: fingerprints, sentences: sentences),
              let current = audio[config.fingerprint] else { return nil }
        var settled = current.excluded.union(current.onDeviceOnly).union(plans.nothingToSay[chapter] ?? RangeSet())
        let store = dependencies.audioStore
        for fingerprint in fingerprints {
            if fingerprint != config.fingerprint, let other = audio[fingerprint] {
                for index in range where other.coverage.isCovered(index) { settled.insert(contentsOf: index..<index + 1) }
            }
            for open in await store.unsettledSentenceRanges(
                bookID: job.bookID, chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences) {
                inFlight.insert(contentsOf: open)
            }
        }
        return DownloadChapterView(
            chapter: chapter, sentences: sentences, range: range, coverage: current.coverage,
            settledElsewhere: Array(settled.ranges), inFlight: Array(inFlight.ranges))
    }

    /// The download's fingerprints' stored audio and exclusions in a chapter: what the
    /// download's chapters keep until that chapter's audio changes, and one store read for
    /// the rest. Nil when the store can't be read.
    private func downloadVoiceAudio(
        _ chapter: ChapterKey, fingerprints: Set<VoiceFingerprint>, sentences: [TTSSentence]
    ) async -> [VoiceFingerprint: ChapterPlans.VoiceAudio]? {
        var result: [VoiceFingerprint: ChapterPlans.VoiceAudio] = [:]
        var missing: [VoiceFingerprint] = []
        for fingerprint in fingerprints {
            if let kept = downloadChapters.audio(of: chapter, fingerprint: fingerprint) {
                result[fingerprint] = kept
            } else {
                missing.append(fingerprint)
            }
        }
        let revision = audioRevision
        guard let read = await readVoiceAudio(chapter, fingerprints: missing, sentences: sentences) else { return nil }
        for (fingerprint, audio) in read {
            result[fingerprint] = audio
            if revision == audioRevision { downloadChapters.store(audio, of: chapter, fingerprint: fingerprint) }
        }
        return result
    }

    // MARK: - Settling a download's request

    /// A request of a download settled (after `flights[id] = nil`): a stored piece is told
    /// to the runner with the new cursor (design-3 §6.1). A download that no longer runs
    /// (paused, deleted) gets no cursor and keeps its own: a request before this one may
    /// have failed, so the piece's start can lie past a hole, and the next scan skips what
    /// is stored anyway.
    func downloadFlightSettled(_ flight: RequestFlight, stored: StoredPiece?, storedCharacters: Int) async {
        guard let id = flight.downloadID, let stored else { return }
        var cursor: TextPosition?
        if let job = download, job.id == id { cursor = await downloadCursor(job) }
        downloadHub.yield(.stored(
            id, cursor: cursor, characters: storedCharacters, counted: flight.token.counted, bytes: stored.byteCount,
            seconds: stored.duration))
    }

    /// The text of a book changed (rules, re-import, deletion): a download of it scans
    /// again from its cursor.
    func downloadTextChanged(bookID: String?) {
        guard let job = download, bookID == nil || bookID == job.bookID else { return }
        downloadGeneration &+= 1
        downloadChapters.textChanged()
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
