import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSControl

// What the scheduler hears besides demand: path reports (rule 1), triggers (rules 1, 2, 4),
// checks (rule 2), rule 5's cancellations, text changes, and its one timer.
extension SynthesisScheduler {
    // MARK: - Path monitor

    /// Starts a new monitor and reads its reports. The reports of an earlier monitor that
    /// arrive late are ignored.
    func startPathMonitor() {
        pathWatcher?.cancel()
        pathGeneration += 1
        pathReportDue = now + SchedulerTuning.pathReportWaitSeconds
        let generation = pathGeneration
        let reports = dependencies.pathMonitor.reports()
        pathWatcher = Task {
            for await report in reports {
                await self.pathReported(report, generation: generation)
            }
        }
    }

    /// Rule 1's guard against a stale report: the gate is told the path is unknown, then a
    /// new monitor reports. Every host then owes a check (rule 2c), so what an earlier check
    /// found no longer holds: a failed one no longer says the cloud can't play
    /// (`LinkStatus.failedCheckInDegraded`) until a check after it fails too. A Play with
    /// the link back is not sent to the on-device voice by a check from before it
    /// (decision 84). The status last sent is forgotten as playback forgets it
    /// (`LinkStatus.forgetPath`), so the one after the new monitor's first report goes out
    /// even when it equals the one from before: playback waits for it.
    func recreatePathMonitor() {
        failedCheckHosts = []
        latestReport = NetworkPathReport(path: .unknown)
        lastLink.forgetPath()
        adviseCancellation(gate.pathChanged(to: .unknown, now: now))
        startPathMonitor()
    }

    private func pathReported(_ report: NetworkPathReport, generation: UInt64) async {
        guard generation == pathGeneration else { return }
        pathReportDue = nil
        latestReport = report
        pathReportsHandled += 1
        dependencies.diagnostics.record(.networkPath(PathDiagnostic(report)))
        adviseCancellation(gate.pathChanged(to: report.path, now: now))
        await runPass()
    }

    /// Rule 5: a request is canceled only when its interface is gone and it has been
    /// silent for 3 s; the gate says which, and when to ask again.
    private func adviseCancellation(_ tokens: [TextToken<String>]) {
        for token in tokens {
            guard let id = flights.first(where: { $0.value.token == token })?.key else { continue }
            advise(id)
        }
    }

    func recheckCancellations() {
        let now = self.now
        for (id, flight) in flights where (flight.recheckAt ?? .infinity) <= now {
            advise(id)
        }
    }

    private func advise(_ id: UInt64) {
        guard let flight = flights[id] else { return }
        switch gate.cancellationAdvice(for: flight.token, now: now) {
        case .leaveRunning:
            flights[id]?.recheckAt = nil
        case .recheck(let at):
            flights[id]?.recheckAt = at
        case .mayCancel:
            flights[id]?.recheckAt = nil
            guard !flight.canceledBecauseNetworkWentAway else { return }
            flights[id]?.canceledBecauseNetworkWentAway = true
            dependencies.provider.cancel(flight.requestID)
        }
    }

    /// The latest report is a satellite-only path (`NWPath.isUltraConstrained`, design-3
    /// §6.3): NovelHere never opts in to one, so nothing is sent, not even a check, whatever
    /// the gate's policy for "no path".
    var isSatelliteOnly: Bool {
        latestReport?.isUltraConstrained == true
    }

    /// The current path monitor has not reported yet, and its time to do so has not run
    /// out: no check and no text now (rule 1).
    var awaitsPathReport: Bool {
        guard let due = pathReportDue else { return false }
        return now < due
    }

    // MARK: - Triggers

    func apply(_ trigger: SchedulerTrigger) {
        let now = self.now
        switch trigger {
        case .playbackCommand(let startsPlayback):
            gate.playbackCommand(now: now, startsPlayback: startsPlayback)
            if startsPlayback {
                heldForSecrets = []
                checkHeldStoreSoon()
                freeSpaceReading = nil
                recreatePathMonitor()
            }
        case .retryTap:
            gate.userRetry(now: now)
            heldForSecrets = []
            checkHeldStoreSoon()
            freeSpaceReading = nil
        case .enteredForeground:
            gate.foreground(now: now)
            freeSpaceReading = nil
            recreatePathMonitor()
        case .resumedFromSuspension:
            gate.resumedFromSuspension(now: now)
            recreatePathMonitor()
        case .protectedDataAvailable:
            heldForSecrets = []
        case .prepareToPlay:
            // Asynchronous (it may read the store): `trigger` runs `prepareToPlay()`.
            break
        }
    }

    /// F2 (design-2 §2.6, `SchedulerTrigger.prepareToPlay`): the check the next Play would
    /// owe, run now, when that Play would buy from a cloud config. Nothing when the
    /// on-device voice was chosen, no config is usable, the voice already has the playhead's
    /// sentence stored, or the gate owes no check or allows none (`CloudGate.prepareToPlay`).
    func prepareToPlay() async {
        guard demand.voice != .onDevice, !awaitsPathReport, !isSatelliteOnly else { return }
        selectActiveConfig()
        guard let config = activeConfigID.flatMap(roster.usable) else { return }
        if let bookID = demand.bookID, !forgottenBooks.contains(bookID) {
            let chapter = ChapterKey(bookID: bookID, chapterIndex: demand.playhead.chapterIndex)
            if let loaded = await loadChapter(chapter, voices: [config]),
               loaded.audio[config.fingerprint]?.coverage.isCovered(demand.playhead.sentenceIndex) == true {
                return
            }
        }
        guard let permit = gate.prepareToPlay(for: config.id, now: now) else { return }
        startCheck(permit)
    }

    /// What a new demand changes besides itself: the seek debouncer (on a new seek
    /// generation or a new book), a book named again after `forgetBook`, the held choice of
    /// `VoicePreference.nextCloud`, the chapters announced, and whether the buffer level
    /// the configs are chosen with is still about the demand's place.
    func noteDemand(previous: ListeningDemand) {
        if let bookID = demand.bookID {
            forgottenBooks.remove(bookID)
            if debouncedSeek?.bookID != bookID || debouncedSeek?.generation != demand.seekGeneration {
                debouncer.seek(to: demand.playhead, at: now)
                debouncedSeek = (bookID, demand.seekGeneration)
            }
        } else {
            debouncer.clear()
            debouncedSeek = nil
        }
        if demand.bookID != previous.bookID || demand.speaksChapterTitles != previous.speaksChapterTitles {
            announcedChapters = []
        }
        if demand.bookID != previous.bookID || demand.seekGeneration != previous.seekGeneration {
            bufferIsStale = true
        }
        if demand.voice == .nextCloud {
            if previous.voice != .nextCloud { heldNextConfigID = nextConfigBelowActive() }
        } else {
            heldNextConfigID = nil
        }
        if demand.activity.localVoice == nil { handoffTarget = nil }
    }

    /// F1 (design-2 §2.6): a Play (`Ramp.Kind.start`) and a retune are not debounced; only
    /// the shared budget of seek starts holds them. A seek while listening is debounced as
    /// PLAN 6.2 says.
    var bypassesDebounce: Bool {
        switch demand.ramp?.kind {
        case .start?, .retune?: true
        case .seek?, nil: false
        }
    }

    /// Whether the debounce, or for a Play or a retune the budget, lets a request through.
    func debounceAllowsRequest() -> Bool {
        bypassesDebounce ? debouncer.budgetAllows(now: now) : debouncer.mayRequest(now: now)
    }

    /// The startup trace of a new demand (design-2 §2.4): `demandReceived`, and for a Play
    /// or a retune `debounceSkipped` at once.
    func noteTrace() {
        guard trace.noteDemand(demand) else { return }
        recordTrace(.demandReceived)
        if bypassesDebounce { recordTrace(.debounceSkipped) }
    }

    /// Records a stage of the open startup trace, once.
    func recordTrace(_ stage: StartupDiagnostic.Stage, flight: UInt64? = nil, characters: Int? = nil) {
        guard trace.wants(stage, flight: flight, now: now) else { return }
        trace.record(stage, flight: flight, characters: characters, now: now, to: dependencies.diagnostics)
    }

    // MARK: - Checks

    /// Rule 2's free check, run in a task of its own so the actor never waits on the
    /// network.
    func startCheck(_ permit: CheckPermit) {
        guard !isSatelliteOnly, let token = gate.beginCheck(permit, now: now) else { return }
        let request = ProbeRequest(permit)
        let probe = dependencies.probe
        let traced = trace.wants(.checkStarted, now: now)
        if traced { recordTrace(.checkStarted) }
        work.begin()
        Task {
            let result = await probe.probe(request)
            await self.checkFinished(token, request: request, isForced: permit.isForced, result: result, traced: traced)
            self.work.end()
        }
    }

    private func checkFinished(
        _ token: CheckToken, request: ProbeRequest, isForced: Bool, result: ProbeResult, traced: Bool
    ) async {
        switch gate.finishCheck(token, result: result.check, now: now) {
        case .passed(let roundTrip)?:
            lastCheckRoundTrip = roundTrip
            failedCheckHosts.remove(token.host)
        case .failed?:
            failedCheckHosts.insert(token.host)
        case .serverTrouble?:
            failedCheckHosts.remove(token.host)
        case nil:
            break
        }
        dependencies.diagnostics.record(.check(CheckDiagnostic(request: request, isForced: isForced, result: result)))
        if traced { recordTrace(.checkFinished) }
        await runPass()
    }

    // MARK: - Text changes

    func watchTextChanges() {
        let source = dependencies.bookText
        Task {
            let changes = await source.changes()
            for await change in changes {
                await self.textChanged(change)
            }
        }
    }

    private func textChanged(_ change: BookTextChange) async {
        let bookID: String? = switch change {
        case .rulesChanged(let bookID), .textChanged(let bookID): bookID
        case .bookReplaced(let bookID), .bookRemoved(let bookID): bookID
        }
        // The shown text changed (decision 121): the chapters may be split otherwise, so the
        // sentence indices of a request in flight are checked against the new sentences
        // before anything is said or recorded under them (`RequestFlight.matches`).
        // Everything else is as for a change of TTS text: what was read of the book is read
        // again, and stored audio serves the sentences whose text it still is, by hash.
        if case .textChanged = change {
            for (id, flight) in flights where bookID == nil || flight.chapter.bookID == bookID {
                flights[id]?.plannedBeforeTextChange = true
            }
        }
        // What a pass is reading of the book right now was served before the change: it is
        // not kept (`sentences(of:)`).
        textGeneration &+= 1
        readChapters = [:]
        plans.forgetBook(bookID)
        // A piece error was about the text as it was: the new text is tried afresh.
        rejections = rejections.filter { bookID != nil && $0.key.chapter.bookID != bookID }
        announcedChapters = announcedChapters.filter { bookID != nil && $0.bookID != bookID }
        audioChanged(inBook: bookID)
        downloadTextChanged(bookID: bookID)
        await runPass()
    }

    // MARK: - The timer

    /// Arms one wake-up for the earliest pending time: the gate's wake time, the end of the
    /// seek debounce, a limiter retry, a rule-5 re-check, the next check of a held store, an
    /// arriving response's held-back refresh. None for the gate, the debounce or the store
    /// while the gate is offline (rule 1: no timers).
    func armTimer() {
        let now = self.now
        var deadlines: [TimeInterval] = []
        if !gate.isOffline {
            if let wake = gateWakeAt { deadlines.append(wake) }
            if demand.activity.wantsAudio {
                if bypassesDebounce {
                    deadlines.append(debouncer.budgetReadyTime(now: now))
                } else if let ready = debouncer.readyTime(now: now) {
                    deadlines.append(ready)
                }
            }
            if let until = storeBlockedUntil { deadlines.append(until) }
            if let retry = limiterRetryAt { deadlines.append(retry) }
            if demand.activity.wantsAudio || download != nil, let due = pathReportDue { deadlines.append(due) }
            if let wake = downloadWakeAt { deadlines.append(wake) }
            if let end = usagePeriodsEndAt { deadlines.append(end) }
        }
        deadlines += flights.values.compactMap(\.recheckAt) + flights.values.compactMap(\.offsetsDueAt)
        let next = deadlines.filter { $0 > now }.min()
        guard next != timerDeadline else { return }
        timerTask?.cancel()
        timerDeadline = next
        guard let next else {
            timerTask = nil
            return
        }
        let clock = dependencies.clock
        timerTask = Task {
            do {
                try await clock.sleep(until: next)
            } catch {
                return
            }
            await self.timerFired(at: next)
        }
    }

    private func timerFired(at deadline: TimeInterval) async {
        guard timerDeadline == deadline else { return }
        timerDeadline = nil
        timerTask = nil
        await runDueWork()
    }
}
