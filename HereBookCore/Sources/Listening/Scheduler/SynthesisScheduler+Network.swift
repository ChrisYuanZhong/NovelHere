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
        let generation = pathGeneration
        let reports = dependencies.pathMonitor.reports()
        pathWatcher = Task {
            for await report in reports {
                await self.pathReported(report, generation: generation)
            }
        }
    }

    /// Rule 1's guard against a stale report: the gate is told the path is unknown, then a
    /// new monitor reports.
    func recreatePathMonitor() {
        latestReport = NetworkPathReport(path: .unknown)
        adviseCancellation(gate.pathChanged(to: .unknown, now: now))
        startPathMonitor()
    }

    private func pathReported(_ report: NetworkPathReport, generation: UInt64) async {
        guard generation == pathGeneration else { return }
        latestReport = report
        pathReportsHandled += 1
        dependencies.diagnostics.record(.networkPath(PathDiagnostic(report)))
        adviseCancellation(gate.pathChanged(to: report.path, now: now))
        await runPass()
    }

    /// Rule 5: a request is cancelled only when its interface is gone and it has been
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
            guard !flight.cancelledBecauseNetworkWentAway else { return }
            flights[id]?.cancelledBecauseNetworkWentAway = true
            dependencies.provider.cancel(flight.requestID)
        }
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
                recreatePathMonitor()
            }
        case .retryTap:
            gate.userRetry(now: now)
            heldForSecrets = []
            checkHeldStoreSoon()
        case .enteredForeground:
            gate.foreground(now: now)
            recreatePathMonitor()
        case .resumedFromSuspension:
            gate.resumedFromSuspension(now: now)
            recreatePathMonitor()
        case .protectedDataAvailable:
            heldForSecrets = []
        }
    }

    /// What a new demand changes besides itself: the seek debouncer (on a new seek
    /// generation or a new book), a book named again after `forgetBook`, the held choice of
    /// `VoicePreference.nextCloud`, the chapters announced.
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
        if demand.voice == .nextCloud {
            if previous.voice != .nextCloud { heldNextConfigID = nextConfigBelowActive() }
        } else {
            heldNextConfigID = nil
        }
        if demand.activity.localVoice == nil { handoffTarget = nil }
    }

    // MARK: - Checks

    /// Rule 2's free check, run in a task of its own so the actor never waits on the
    /// network.
    func startCheck(_ permit: CheckPermit) {
        guard let token = gate.beginCheck(permit, now: now) else { return }
        let request = ProbeRequest(permit)
        let probe = dependencies.probe
        work.begin()
        Task {
            let result = await probe.probe(request)
            await self.checkFinished(token, request: request, isForced: permit.isForced, result: result)
            self.work.end()
        }
    }

    private func checkFinished(_ token: CheckToken, request: ProbeRequest, isForced: Bool, result: ProbeResult) async {
        if case .passed(let roundTrip) = gate.finishCheck(token, result: result.check, now: now) {
            lastCheckRoundTrip = roundTrip
        }
        dependencies.diagnostics.record(.check(CheckDiagnostic(request: request, isForced: isForced, result: result)))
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
        case .rulesChanged(let bookID): bookID
        case .bookReplaced(let bookID), .bookRemoved(let bookID): bookID
        }
        plans.forgetBook(bookID)
        announcedChapters = announcedChapters.filter { bookID != nil && $0.bookID != bookID }
        audioRevision += 1
        await runPass()
    }

    // MARK: - The timer

    /// Arms one wake-up for the earliest pending time: the gate's wake time, the end of the
    /// seek debounce, a limiter retry, a rule-5 re-check, the next check of a held store.
    /// None for the gate, the debounce or the store while the gate is offline (rule 1: no
    /// timers).
    func armTimer() {
        let now = self.now
        var deadlines: [TimeInterval] = []
        if !gate.isOffline {
            if let wake = gateWakeAt { deadlines.append(wake) }
            if demand.activity.wantsAudio, let ready = debouncer.readyTime(now: now) { deadlines.append(ready) }
            if let until = storeBlockedUntil { deadlines.append(until) }
            if let retry = limiterRetryAt { deadlines.append(retry) }
        }
        deadlines += flights.values.compactMap(\.recheckAt)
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
