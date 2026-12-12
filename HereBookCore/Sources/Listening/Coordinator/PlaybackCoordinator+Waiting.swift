import Foundation
import ListeningContracts
import ListeningShared
import TTSControl

// The scheduler's side, waiting for the network, and the hand-off to the on-device voice
// and back (PLAN 6.7 "When the buffer does run out", "Hand-off when the local voice is used").
extension PlaybackCoordinator {
    /// One event of `SynthesisScheduling.events()`, through the gate (the reader `start`
    /// made, and tests).
    func handleSchedulerEvent(_ event: SchedulerEvent) async {
        await gate.run {
            await self.receive(event)
            await self.refreshOutputs()
        }
    }

    func receive(_ event: SchedulerEvent) async {
        switch event {
        case .audio(let audio):
            await receive(audio)
        case .buffer(let level):
            buffer = level
        case .link(let status):
            let previousVoice = link.activeVoice
            let couldHandBack = cloudMayHandBack
            link = status
            // The on-device voice's refresh runs only while a cloud piece may come: armed
            // again, or ended, by the next demand.
            if cloudMayHandBack != couldHandBack, demand.activity.localVoice != nil { await sendDemand(force: true) }
            let couldPlay = lastCloudCanPlay
            lastCloudCanPlay = cloudCanPlay
            // A voice switch the listener asked for, or a quota failover (decision 52).
            await noteActiveVoice(previous: previousVoice)
            // Nothing will come from the cloud: the on-device voice takes the sentences it
            // has not delivered, at once (and right behind what is queued).
            if case .unavailable = status.outlook {
                if waitingSince != nil {
                    await evaluateWaiting()
                } else {
                    await fillQueue()
                    await afterFill()
                }
                return
            }
            // Play First (requests-6 decision 51): the cloud stopped being able to play, so a
            // fallback covering what is next plays at once, with no grace, and a wait with
            // none ends in the on-device voice at once (decision 84: assembly finds the
            // sentence still missing, and `afterFill` evaluates the wait again); or it can
            // play again, so what is queued is chosen again.
            if couldPlay != lastCloudCanPlay { await playFirstChanged() }
        }
    }

    private func receive(_ audio: ChapterAudio) async {
        // A download's chapter playback is not in: not kept (a long download would hold
        // the text of the whole book) and nothing to do for it.
        guard chaptersInUse.contains(audio.chapter.chapterIndex), book?.accept(audio) == true else { return }
        let playing = playingItem?.cloudRun
        await updateQueuedRuns(in: audio)
        // The item playing has new offsets (the response ended, or its estimates moved):
        // the highlight and the boundary timer follow them now, not at the boundary the old
        // ones put next. Paused too, so that the playhead, where a stop or a restart goes on
        // from (`cutPoint`), is where the audio is by the piece's own offsets once it is
        // whole.
        if let playing, let now = playingItem?.cloudRun, now.pieceID == playing.pieceID,
           now.layout != playing.layout || now.plan != playing.plan {
            await follow()
        }
        await revalidateQueue(in: audio)
        await fillQueue()
        await afterFill()
    }

    /// Queued items of a piece follow its newest offsets. A piece gone from `audio` (nothing
    /// of it was kept, or its voice is no longer current; a piece being stored is never
    /// left out, `SynthesisScheduler.chapterAudioSnapshot`): an item of it that has not
    /// started is assembled again; a stored piece's item that plays fails by itself (its
    /// bytes are gone). An arriving piece's item that plays (decision 81: a broken transfer,
    /// a store that did not follow it, a body that is not audio) plays what arrived; nothing
    /// is queued behind it, and its end, however the renderer reports it, resumes playback
    /// at the sentence it was in (`QueuedItem.failureResumePoint`). So it does not matter
    /// whether the renderer or the scheduler reports first, and nothing after the sentence
    /// the audio ran out in is passed over.
    private func updateQueuedRuns(in audio: ChapterAudio) async {
        for index in queue.indices {
            guard case .cloud(var run) = queue[index].content, run.chapterIndex == audio.chapter.chapterIndex else { continue }
            guard let layout = PieceLayout(pieceID: run.pieceID, in: audio, asFallback: run.layout.isFallback) else {
                if !queue[index].hasStarted {
                    await truncateTail(from: index, resumingAt: resumeCursor(for: queue[index], at: index))
                    return
                }
                guard run.layout.isArriving else { continue }
                queue[index].lostItsPiece = true
                await truncateTail(from: index + 1, resumingAt: .fresh(at: queue[index].failureResumePoint))
                return
            }
            // The sentence reached by the estimates of a piece still arriving, which can run
            // ahead of the audio, no longer holds once the piece is whole: the next reading
            // places the position by the piece's own offsets.
            if run.layout.isArriving, !layout.isArriving { queue[index].reached = nil }
            run.layout = layout
            queue[index].content = .cloud(run)
        }
    }

    /// Items that have not started and are no longer what assembly would queue now are
    /// dropped with everything after them and assembled again (by Play First, requests-6
    /// decision 51), each judged as what an item made in its place would follow
    /// (`resumeCursor`, `entry(for:after:)`):
    /// - an on-device sentence the cloud voice, or a fallback, now covers where it may begin
    ///   (hand-off step 4, generalized to "a fallback plays": after the on-device voice or a
    ///   hand-off only at the piece's start or a detected pause, the hand-back rule);
    /// - a fallback's item current audio now takes over where it may begin (the return at a
    ///   covered boundary), a fallback's item Play First now ranks another fallback above,
    ///   or one whose piece is gone;
    /// - a cloud item whose piece no longer serves the sentence it was made for (a voice
    ///   switch, a speed change, a removed piece), or that a fallback ranked above Current
    ///   now covers.
    func revalidateQueue(in audio: ChapterAudio) async {
        let chapter = audio.chapter.chapterIndex
        for index in queue.indices where !queue[index].hasStarted && queue[index].chapterIndex == chapter {
            let cursor = resumeCursor(for: queue[index], at: index)
            let stale: Bool
            switch queue[index].content {
            case .local(let item):
                let sentence = item.position.sentenceIndex
                if cloudCanTakeOver(at: sentence, in: audio, after: cursor) {
                    stale = true
                } else if case .fallback(let placement) = playFirstSource(
                    forSentence: sentence, in: audio, previous: .some(.onDevice)) {
                    stale = fallbackCanTakeOver(placement, at: sentence, in: audio, after: cursor)
                } else {
                    stale = false
                }
            case .cloud(let run) where run.layout.isFallback:
                stale = isStale(fallbackRun: run, in: audio, after: cursor)
            case .cloud(let run):
                if cloudCandidate(for: run.requestedSentence, in: audio)?.layout.pieceID != run.pieceID {
                    stale = true
                } else if !preferences.playFirstOrder.above(.current).isEmpty,
                          case .fallback(let placement) = playFirstSource(
                              forSentence: run.requestedSentence, in: audio, previous: .some(cursor.playedSource)) {
                    // A fallback ranked above Current covers it.
                    stale = fallbackCanTakeOver(placement, at: run.requestedSentence, in: audio, after: cursor)
                } else {
                    stale = false
                }
            case .titlePause:
                stale = false
            }
            if stale {
                await truncateTail(from: index, resumingAt: cursor)
                return
            }
        }
    }

    /// A fallback's item that has not started is no longer what Play First would queue:
    /// its piece is gone, current audio takes over at its sentence, or Play First now names
    /// another fallback's piece that can be entered there.
    private func isStale(fallbackRun run: CloudRun, in audio: ChapterAudio, after cursor: AssemblyCursor) -> Bool {
        let sentence = run.requestedSentence
        guard PieceLayout(pieceID: run.pieceID, in: audio, asFallback: true)?.isFallback == true else { return true }
        switch playFirstSource(forSentence: sentence, in: audio, previous: .some(cursor.playedSource)) {
        case .current:
            return cloudCanTakeOver(at: sentence, in: audio, after: cursor)
        case .fallback(let placement):
            guard placement.location.pieceID != run.pieceID else { return false }
            return fallbackCanTakeOver(placement, at: sentence, in: audio, after: cursor)
        case .missing(let afterGrace?) where afterGrace.location.pieceID != run.pieceID:
            return fallbackCanTakeOver(afterGrace, at: sentence, in: audio, after: cursor)
        case .missing, .localOnly, .skipped:
            return false
        }
    }

    /// Where assembly goes on when `item`, at `index` in the queue, and what follows it are
    /// dropped before they start: what an item made in its place follows.
    func resumeCursor(for item: QueuedItem, at index: Int) -> AssemblyCursor {
        if case .titlePause(let pause) = item.content {
            return AssemblyCursor(next: pause.next, titlePauseDue: true, lastSource: item.lastSourceBefore)
        }
        return AssemblyCursor(
            next: item.resumePoint, previous: predecessor(ofItemAt: index), lastSource: item.lastSourceBefore)
    }

    /// What the queued item at `index` is queued right behind: the item before it (none
    /// for the first).
    private func predecessor(ofItemAt index: Int) -> AssemblyCursor.Previous {
        AssemblyCursor.previous(queue.indices.contains(index - 1) ? queue[index - 1] : nil)
    }

    // MARK: - Waiting

    /// Nothing is queued and the next sentence has no audio: waiting for the network, which
    /// is not a pause (checks keep running, playback resumes by itself on the first audio).
    /// The wait runs from the stall, or from the command (a Play, a move, a restart), that
    /// left nothing to play.
    func beginWaiting() async {
        guard lifecycle.phase == .playing else { return }
        if waitingSince == nil {
            waitingSince = stallSince ?? now
            record(.waitingForNetwork, value: buffer.storedAheadSeconds)
        }
        stayed.setAudible(false, now: now)
        await evaluateWaiting()
    }

    /// `LocalFallbackPolicy.decision` with the wait that applies (decision 84): a command's
    /// (`playStartGrace`) until the command's first audio is heard
    /// (`commandAwaitsFirstAudio`), else the buffer's (`localVoiceGrace`). Wait, speak with
    /// the on-device voice, or run the pause path (in
    /// the background only, after 60 s of silence). Nothing to expect from the cloud: the
    /// on-device voice at once, or, with no voice left, a pause with
    /// `PlaybackError.noVoiceAvailable`. The cloud can't play now (no path, a failed check, the
    /// server in trouble, every config out...): the on-device voice at once too, unless the
    /// wait is "never". No on-device voice, or Fall Back to On-Device Voice off (decision 97):
    /// the wait of "never". Run again when the app goes to the background, when either wait
    /// or Fall Back to On-Device Voice changes, and when the cloud stops or starts
    /// being able to play (`receive(_:)`'s `.link`, through `playFirstChanged`).
    func evaluateWaiting() async {
        guard let since = waitingSince, lifecycle.phase == .playing else {
            graceDeadline = nil
            armTimer()
            return
        }
        let now = self.now
        if case .unavailable = link.outlook {
            guard speech.isUnavailable else {
                await handOff()
                return
            }
            // No voice is left either (none installed, or every one failed): the wait
            // would never end. It pauses with the error Play reports for this, and the next
            // Play tries the voices again.
            lastError = .noVoiceAvailable
            await enterPausePath()
            return
        }
        let setting = commandAwaitsFirstAudio ? preferences.playStartGrace : preferences.localVoiceGrace
        // Fall Back to On-Device Voice off (decision 97): the wait of "never".
        let grace = speech.isUnavailable || !preferences.fallsBackToOnDeviceVoice ? .never : setting
        switch LocalFallbackPolicy.decision(
            bufferedSeconds: 0, stalledFor: now - since, graceSetting: grace, cloudCanPlay: cloudCanPlay,
            isInBackground: isInBackground
        ) {
        case .playBuffered:
            graceDeadline = nil
        case .wait(let remaining):
            graceDeadline = remaining.map { now + $0 }
        case .useLocalVoice:
            await handOff()
            return
        case .runPausePath:
            await enterPausePath()
            return
        }
        armTimer()
    }

    /// Hand-off step 2 on: the on-device voice speaks from the playhead until cloud audio
    /// can be entered (the hand-back rule: only at a piece's start or a detected pause,
    /// `entry(for:after:)`). After the wait nothing is joined, but what was heard before it
    /// is still what the next item follows (`AssemblyCursor.lastSource`).
    private func handOff() async {
        isHandedOff = true
        graceDeadline = nil
        assembly.previous = .none
        // The way back to the cloud voice (design-2 §2.2): a first-size piece, then the
        // grow-with-time ramp, from the scheduler's hand-back target on.
        ramp = .seek(anchor: assembly.next)
        await fillQueue()
        await afterFill()
    }
}
