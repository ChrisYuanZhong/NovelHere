import Foundation
import ListeningContracts
import ListeningShared

// Following the renderer: its events, its position turned into sentences, the boundary
// timer, and everything else that is due on the clock.
extension PlaybackCoordinator {
    /// Where the renderer is, in the terms of the book: the unit playing
    /// (`CloudItemPlanner.runIndex`), by its first sentence.
    struct Reading {
        var sentence: SentencePosition
        /// The unit's last sentence.
        var unitLastSentence: Int
        var secondsIntoSentence: TimeInterval
        /// Where the next unit of the same item starts, on the item's timeline.
        var nextBoundary: TimeInterval?
        var itemIndex: Int
        var runIndex: Int
    }

    /// One event of `AudioRenderer.events()`, through the gate: what the reader `start` made
    /// calls for each, and tests call directly.
    func handleRendererEvent(_ event: RendererEvent) async {
        await gate.run {
            await self.receive(event)
            await self.refreshOutputs()
        }
    }

    func receive(_ event: RendererEvent) async {
        switch event {
        case .started(let id):
            await itemStarted(id)
        case .stalled(let id):
            guard queue.contains(where: { $0.id == id }) else { return }
            record(PlaybackDiagnostic.Event(event))
            if stallSince == nil { stallSince = now }
            stayed.setAudible(false, now: now)
            boundaryDeadline = nil
            armTimer()
        case .recovered(let id):
            guard queue.contains(where: { $0.id == id }) else { return }
            record(PlaybackDiagnostic.Event(event))
            stallSince = nil
            stayed.setAudible(true, now: now)
            await follow()
        case .finished(let id):
            await itemEnded(id, failed: false)
        case .failed(let id):
            await itemEnded(id, failed: true)
        case .engineReset(let lastPosition):
            record(PlaybackDiagnostic.Event(event))
            await engineReset(lastPosition: lastPosition)
        case .outputLost(let inARow):
            // Recorded only: the `engineReset` that follows is the answer.
            record(PlaybackDiagnostic.Event(event), value: Double(inARow))
        }
    }

    private func itemStarted(_ id: RenderItemID) async {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        positionBeforeResume = nil
        record(.itemStarted)
        // Everything before it has played out; their `finished` may still be on its way.
        queue.removeFirst(index)
        queue[0].hasStarted = true
        stallSince = nil
        waitingSince = nil
        graceDeadline = nil
        stayed.setAudible(true, now: now)
        // A restart's trace (requests-6 decision 50) closes when the new audio starts.
        if traceKind == .retune, queue[0].cloudRun != nil || queue[0].isLocal { traceStage(.retuneCut) }
        traceAudioStarted(isLocal: queue[0].isLocal)
        clearNoticeIfNewSettingsHeard(queue[0])
        // The command's first audio is heard (a title pause is not audio): from now on a
        // wait is the buffer's (decision 84).
        if !queue[0].isTitlePause { commandAwaitsFirstAudio = false }
        switch queue[0].content {
        case .cloud(let run):
            if lastAudibleWasLocal { record(.cloudVoiceResumed) }
            lastAudibleWasLocal = false
            lastCloudLevel = CloudLevel(pieceID: run.pieceID, levelDBFS: run.speechLevelDBFS)
            await dependencies.pieces.markPlayed([run.pieceID])
        case .local(let item):
            if !lastAudibleWasLocal { record(.localVoiceStarted) }
            lastAudibleWasLocal = true
            speech.lastVoice = item.voice
        case .titlePause:
            break
        }
        // Without a position from the renderer: the item's first unit.
        if !(await follow()),
           let first = reading(at: RenderPosition(item: queue[0].id, sample: queue[0].cloudRun?.plan.startSample ?? 0)) {
            await reach(first.sentence, through: first.unitLastSentence, playedSeconds: 0)
        }
        await fillQueue()
        await afterFill()
    }

    private func itemEnded(_ id: RenderItemID, failed: Bool) async {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        record(failed ? .itemFailed : .itemFinished)
        let item = queue[index]
        if failed || item.lostItsPiece {
            // The source threw (a piece removed, a read that failed, a transfer that broke),
            // or the piece was not kept: what it delivered was heard; playback goes on from
            // the sentence it was in, from what is there now.
            let resume = item.failureResumePoint
            await dropQueue()
            resetPlayback(at: resume)
            submitPosition()
            await refreshAudio(chapter: resume.chapterIndex)
            await fillQueue()
            await afterFill()
            return
        }
        queue.removeFirst(index + 1)
        if playingItem == nil {
            stayed.setAudible(false, now: now)
            boundaryDeadline = nil
            armTimer()
        }
        await fillQueue()
        await afterFill()
    }

    /// PLAN 7: the graph was rebuilt and everything queued is gone. Assembly starts again at
    /// the sentence that was playing (in a piece still arriving, at its `cutPoint`); the
    /// renderer plays only if the lifecycle is playing, so a reset while paused stays
    /// paused. With no sentence playing (a wait after the last item played to its end, a
    /// first item not yet started, a title pause) nothing is said again: assembly goes on
    /// where `dropQueue` leaves it.
    private func engineReset(lastPosition: RenderPosition?) async {
        var resume: SentencePosition? = queue.first.map { $0.hasStarted && !$0.isTitlePause } == true ? cutPoint : nil
        if let reading = lastPosition.flatMap(reading(at:)) {
            queue[reading.itemIndex].reached = reading.runIndex
            resume = queue[reading.itemIndex].failureResumePoint
        }
        await dropQueue()
        if let resume { resetPlayback(at: resume) }
        let phase = lifecycle.phase
        guard phase == .playing || phase.isPausedReady else { return }
        await fillQueue()
        guard phase == .playing else { return }
        do throws(PlaybackError) {
            try await startRenderer()
        } catch {
            lastError = error
            await enterPausePath()
            return
        }
        await afterFill()
    }

    // MARK: - Position

    /// Turns a renderer position into a unit of the book with the item's offsets (stored,
    /// or provisional while the response arrives); nil for an item that is not queued or a
    /// title pause. Never goes back within an item, except once its piece is whole: the
    /// estimates of a response still arriving are dropped then (`updateQueuedRuns`).
    func reading(at position: RenderPosition) -> Reading? {
        guard let index = queue.firstIndex(where: { $0.id == position.item }) else { return nil }
        let item = queue[index]
        switch item.content {
        case .cloud(let run):
            let found = CloudItemPlanner.runIndex(atSeconds: position.seconds, plan: run.plan, layout: run.layout)
            let runIndex = min(max(found, item.reached ?? 0), run.plan.sentences.count - 1)
            let entry = run.plan.firstEntry + runIndex
            let start = run.layout.entryStarts.indices.contains(entry) ? run.layout.entryStarts[entry] : 0
            let nextUnit = CloudItemPlanner.nextUnitIndex(after: runIndex, plan: run.plan, layout: run.layout)
            return Reading(
                sentence: SentencePosition(chapterIndex: run.chapterIndex, sentenceIndex: run.plan.sentences[runIndex]),
                unitLastSentence: run.plan.sentences[(nextUnit ?? run.plan.sentences.count) - 1],
                secondsIntoSentence: max(position.seconds - start, 0),
                nextBoundary: nextUnit.map { run.layout.entryStarts[run.plan.firstEntry + $0] }, itemIndex: index,
                runIndex: runIndex)
        case .local(let local):
            return Reading(
                sentence: local.position, unitLastSentence: local.position.sentenceIndex,
                secondsIntoSentence: position.seconds, nextBoundary: nil, itemIndex: index, runIndex: 0)
        case .titlePause:
            return nil
        }
    }

    /// Reads the renderer's position and moves the playhead to its sentence. Nil when the
    /// renderer has no position in a queued item.
    func readPosition() async -> (position: RenderPosition, reading: Reading)? {
        guard let position = await dependencies.renderer.position(), let reading = reading(at: position) else { return nil }
        if let previous = positionBeforeResume, previous.item == position.item, position.sample > previous.sample {
            positionBeforeResume = nil
            record(.itemResumed)
            traceAudioStarted(isLocal: queue[reading.itemIndex].isLocal)
        }
        queue[reading.itemIndex].reached = reading.runIndex
        await reach(reading.sentence, through: reading.unitLastSentence, playedSeconds: reading.secondsIntoSentence)
        return (position, reading)
    }

    /// `readPosition`, then the timer for the next boundary of the item, or for the next
    /// line of the sentence when Show Sentence as Lyrics shows a long one a line at a time
    /// and that comes first (decision 75). True when the renderer gave a position.
    @discardableResult
    func follow() async -> Bool {
        boundaryDeadline = nil
        defer { armTimer() }
        guard let (position, reading) = await readPosition() else { return false }
        guard lifecycle.phase == .playing, stallSince == nil else { return true }
        // The renderer plays at 1x: the item's seconds are the clock's (design-2 §1.7).
        var wait = reading.nextBoundary.map { $0 - position.seconds }
        if preferences.showsSentenceLyrics, let start = lyricLine()?.nextLineStart {
            let toLine = start - playedSecondsInSentence
            wait = min(wait ?? toLine, toLine)
        }
        if let wait { boundaryDeadline = now + max(wait, Self.minimumBoundaryWait) }
        return true
    }

    /// The shortest wait for a boundary: a position read a hair before the boundary does
    /// not turn into a busy loop.
    static let minimumBoundaryWait: TimeInterval = 0.05

    /// A sentence boundary (PLAN 6.11): the highlight, the scheduler and the position writer
    /// hear of it. `last` is the last sentence of the unit `sentence` begins.
    func reach(_ sentence: SentencePosition, through last: Int, playedSeconds: TimeInterval) async {
        playedSecondsInSentence = playedSeconds
        guard sentence != playhead else {
            if last != unitLastSentence {
                // The same unit, known to be longer or shorter now (new offsets).
                unitLastSentence = last
                publishSnapshot()
            }
            return
        }
        let crossedChapter = sentence.chapterIndex != playhead.chapterIndex
        // Listening went on: the place is the playhead's own again (`HeldTextAnchor`).
        heldTextAnchor = nil
        playhead = sentence
        unitLastSentence = last
        submitPosition()
        if crossedChapter {
            // A ramp ends when its chapter is left (design-2 §2.3).
            if let ramp, ramp.anchor.chapterIndex < sentence.chapterIndex { self.ramp = nil }
            await chapterCrossed()
            trimChapters()
        }
        await sendDemand(force: true)
        // The highlight goes out at once. Now Playing extrapolates the time by itself: only
        // a new chapter is published here; the gate's `refreshOutputs` brings any other
        // change.
        if crossedChapter { await publishNowPlaying(force: true) }
        publishSnapshot()
    }

    // MARK: - The queue

    /// Where playback goes on when the audio playing is cut off now (a speed or voice
    /// change, a paused restart, an engine reset, a stop), and the listening position
    /// stored, which a relaunch resumes at: the playhead, the start of the unit playing. In
    /// a piece still arriving, the playing item's `failureResumePoint` instead, the start of
    /// the unit before: there the playhead follows the aligner's estimates, which run ahead
    /// of the audio when the playhead catches up with a slow download, and starting again
    /// at one would pass over the end of the sentence really playing, or a whole sentence
    /// (rule 1). A break in arriving audio goes on from the same place, so one rule decides
    /// where arriving audio is left. Read after `readPosition`, which moves `reached`.
    var cutPoint: SentencePosition {
        guard let item = playingItem, item.cloudRun?.layout.isArriving == true else { return playhead }
        return item.failureResumePoint
    }

    /// Throws away everything queued (`AudioRenderer.stop`); what was rendered ahead for it
    /// goes too. Assembly goes on where the audio thrown away would have: an item that
    /// played is cut off, so its sentence is said again from the start of its unit
    /// (`cutPoint`), a fresh start; else the first item, which had not started. With nothing
    /// queued (a wait: the last item played to its end) it goes on where it was, at the
    /// sentence after the one heard whole, not that one again.
    func dropQueue() async {
        if let first = queue.first {
            if first.hasStarted, !first.isTitlePause {
                assembly = .fresh(at: cutPoint)
            } else {
                assembly = resumeCursor(for: first, at: 0)
            }
        }
        await dependencies.renderer.stop()
        queue = []
        speech.discardAhead()
        fillOutcome = .notPlaying
        boundaryDeadline = nil
        stayed.setAudible(false, now: now)
        armTimer()
    }

    /// Ends the items from `index` on before they play (`truncate` at their first sample)
    /// and lets assembly go on from `cursor`.
    func truncateTail(from index: Int, resumingAt cursor: AssemblyCursor) async {
        guard queue.indices.contains(index) else {
            assembly = cursor
            return
        }
        for item in queue[index...] {
            await dependencies.renderer.truncate(item.id, atSample: 0)
        }
        queue.removeSubrange(index...)
        speech.discardAhead()
        assembly = cursor
    }

    // MARK: - Timers

    /// One timer task for the earliest deadline (boundary, stay refresh, grace, keep-ready
    /// window, sleep timer, fade, activation retry), re-armed whenever one changes.
    func armTimer() {
        let next = [
            boundaryDeadline, stayRefreshDeadline, graceDeadline, keepReadyDeadline, fade?.deadline, sleepTimer?.deadline,
            traceDeadline, noticeDeadline, activationRetry?.deadline, rejoin?.deadline, claimDeadline,
        ].compactMap { $0 }.min()
        guard next != armedDeadline else { return }
        timerTask?.cancel()
        timerGeneration &+= 1
        armedDeadline = next
        guard let next else {
            timerTask = nil
            return
        }
        let clock = dependencies.clock
        let generation = timerGeneration
        timerTask = Task { [weak self] in
            do {
                try await clock.sleep(until: next)
            } catch {
                return
            }
            // Past this point the task is nobody's to cancel: work that writes through GRDB
            // does not run in a canceled task.
            guard let self, !Task.isCancelled, self.timerGeneration == generation else { return }
            self.timerTask = nil
            self.armedDeadline = nil
            await self.runDueWork()
        }
    }

    /// What `runDueWork` does inside the gate, in this order: a finished fade, the sleep
    /// timer, the grace, the keep-ready window, an activation retry, a look for the audio of
    /// the app that interrupted, taking the output back from other apps, the next boundary, the
    /// stay refresh, the startup trace's give-up, the notice's end.
    func performDueWork() async {
        let now = self.now
        if let fade, fade.deadline <= now { await finishFade() }
        if let deadline = sleepTimer?.deadline, deadline <= now { await fireSleepTimer() }
        if let deadline = graceDeadline, deadline <= now {
            graceDeadline = nil
            await evaluateWaiting()
        }
        if let deadline = keepReadyDeadline, deadline <= now {
            keepReadyDeadline = nil
            try? await perform(.graceWindowElapsed)
        }
        if let deadline = activationRetry?.deadline, deadline <= now { await runDueActivationRetry() }
        if let deadline = rejoin?.deadline, deadline <= now { await runDueRejoin() }
        if let deadline = claimDeadline, deadline <= now {
            // Entering background cancels foreground hints. Only a recommended
            // interruption end can schedule a claim while already backgrounded.
            await claimAudioIfAlone(interruptionEnded: isInBackground)
        }
        if let deadline = boundaryDeadline, deadline <= now { await follow() }
        if let deadline = stayRefreshDeadline, deadline <= now { await refreshStay() }
        if let deadline = traceDeadline, deadline <= now { traceGaveUp() }
        if let deadline = noticeDeadline, deadline <= now { expireNotice() }
        armTimer()
    }
}
