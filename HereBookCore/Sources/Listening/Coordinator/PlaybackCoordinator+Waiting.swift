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
            link = status
            let couldPlay = lastCloudCanPlay
            lastCloudCanPlay = cloudCanPlay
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
            // Play First (FINAL v4): the cloud stopped being able to play, so a download
            // covering what is next plays at once, with no grace; or it can play again, so
            // what is queued is chosen again.
            guard couldPlay != lastCloudCanPlay, book != nil else { return }
            for chapter in Set(queue.map(\.chapterIndex) + [assembly.next.chapterIndex]).sorted() {
                if let audio = book?.audio[chapter] { await revalidateQueue(in: audio) }
            }
            await fillQueue()
            await afterFill()
        }
    }

    private func receive(_ audio: ChapterAudio) async {
        guard book?.accept(audio) == true else { return }
        let playing = queue.first(where: \.hasStarted)?.cloudRun
        await updateQueuedRuns(in: audio)
        // The item playing has new offsets (the response ended, or its estimates moved):
        // the highlight and the boundary timer follow them now, not at the boundary the old
        // ones put next.
        if let playing, let now = queue.first(where: \.hasStarted)?.cloudRun, now.pieceID == playing.pieceID,
           now.layout != playing.layout || now.plan != playing.plan, lifecycle.phase == .playing {
            await follow()
        }
        await revalidateQueue(in: audio)
        await fillQueue()
        await afterFill()
        await evaluateRetuneCut()
    }

    /// Queued items of a piece follow its newest offsets. A response that ended cut and was
    /// kept in part (PLAN 6.7 rule 5) ends the item at the cut, and what was queued after it
    /// is assembled again from the first sentence it lost.
    private func updateQueuedRuns(in audio: ChapterAudio) async {
        for index in queue.indices {
            guard case .cloud(var run) = queue[index].content, run.chapterIndex == audio.chapter.chapterIndex else { continue }
            let wasArriving = run.layout.isArriving
            guard let layout = PieceLayout(pieceID: run.pieceID, in: audio, asDownload: run.layout.isDownload) else {
                // Old audio a pending retune bridges with (design-2 §1.4, C4): its voice is no
                // longer current, so the chapter's audio no longer lists it; it plays on.
                if pendingRetune?.bridge.contains(queue[index].id) == true { continue }
                // Nothing of it was kept. One that is playing fails by itself (its bytes are
                // gone); one that has not started is assembled again.
                if !queue[index].hasStarted {
                    await truncateTail(from: index, resumingAt: resumeCursor(for: queue[index], at: index))
                    return
                }
                continue
            }
            let kept = layout.entryCount - run.plan.firstEntry
            run.layout = layout
            if wasArriving, !layout.isArriving, kept < run.plan.sentences.count {
                guard kept > 0 else {
                    queue[index].content = .cloud(run)
                    if !queue[index].hasStarted {
                        await truncateTail(from: index, resumingAt: resumeCursor(for: queue[index], at: index))
                        return
                    }
                    continue
                }
                let lost = run.plan.sentences[kept]
                run.plan.sentences.removeSubrange(kept...)
                let title = book?.lastTitleSentence(ofChapter: run.chapterIndex, speaksTitles: preferences.speaksChapterTitles)
                run.plan.endsTitle = run.plan.sentences.last == title
                queue[index].content = .cloud(run)
                await truncateTail(
                    from: index + 1,
                    resumingAt: AssemblyCursor(
                        next: SentencePosition(chapterIndex: run.chapterIndex, sentenceIndex: lost),
                        titlePauseDue: run.plan.endsTitle, previous: .cloud))
                return
            }
            queue[index].content = .cloud(run)
        }
    }

    /// Items that have not started and are no longer what assembly would queue now are
    /// dropped with everything after them and assembled again (by Play First, FINAL v4):
    /// - an on-device sentence the cloud voice, or a download, now covers at an entry point
    ///   (hand-off step 4, generalized to "a download plays");
    /// - a download's item current audio now takes over at an entry point under Current (the
    ///   return at a covered boundary), a download's item Play First now ranks another
    ///   download above, or one whose piece is gone;
    /// - a cloud item whose piece no longer serves the sentence it was made for (a voice
    ///   switch, a removed piece), or that a download now comes before under Downloads.
    func revalidateQueue(in audio: ChapterAudio) async {
        let chapter = audio.chapter.chapterIndex
        for index in queue.indices where !queue[index].hasStarted && queue[index].chapterIndex == chapter {
            // The bridge of a pending retune stays until the cut (design-2 §1.4, C4).
            if pendingRetune?.bridge.contains(queue[index].id) == true { continue }
            let previous = AssemblyCursor.previous(queue.indices.contains(index - 1) ? queue[index - 1] : nil)
            let stale: Bool
            switch queue[index].content {
            case .local(let item):
                let sentence = item.position.sentenceIndex
                if cloudCanTakeOver(at: sentence, in: audio) {
                    stale = true
                } else if case .download(let placement) = playFirstSource(
                    forSentence: sentence, in: audio, previous: .some(.onDevice)) {
                    stale = downloadCanTakeOver(placement, at: sentence, in: audio)
                } else {
                    stale = false
                }
            case .cloud(let run) where run.layout.isDownload:
                stale = isStale(downloadRun: run, in: audio, after: previous)
            case .cloud(let run):
                if cloudCandidate(for: run.requestedSentence, in: audio)?.layout.pieceID != run.pieceID {
                    stale = true
                } else if preferences.playFirst == .downloads,
                          case .download(let placement) = playFirstSource(
                              forSentence: run.requestedSentence, in: audio, previous: .some(AssemblyCursor.playedSource(after: previous))) {
                    stale = downloadCanTakeOver(placement, at: run.requestedSentence, in: audio)
                } else {
                    stale = false
                }
            case .titlePause:
                stale = false
            }
            if stale {
                await truncateTail(from: index, resumingAt: resumeCursor(for: queue[index], at: index))
                return
            }
        }
    }

    /// A download's item that has not started is no longer what Play First would queue:
    /// its piece is gone, current audio takes over at its sentence (Current), or Play First
    /// now names another download's piece that can be entered there.
    private func isStale(downloadRun run: CloudRun, in audio: ChapterAudio, after previous: AssemblyCursor.Previous) -> Bool {
        let sentence = run.requestedSentence
        guard PieceLayout(pieceID: run.pieceID, in: audio, asDownload: true)?.isDownload == true else { return true }
        switch playFirstSource(forSentence: sentence, in: audio, previous: .some(AssemblyCursor.playedSource(after: previous))) {
        case .current:
            return cloudCanTakeOver(at: sentence, in: audio)
        case .download(let placement):
            guard placement.location.pieceID != run.pieceID else { return false }
            return downloadCanTakeOver(placement, at: sentence, in: audio)
        case .missing(let afterGrace?) where afterGrace.location.pieceID != run.pieceID:
            return downloadCanTakeOver(afterGrace, at: sentence, in: audio)
        case .missing, .localOnly, .skipped:
            return false
        }
    }

    /// Where assembly goes on when `item`, at `index` in the queue, and what follows it are
    /// dropped before they start.
    func resumeCursor(for item: QueuedItem, at index: Int) -> AssemblyCursor {
        if case .titlePause(let pause) = item.content {
            return AssemblyCursor(next: pause.next, titlePauseDue: true)
        }
        return AssemblyCursor(
            next: item.resumePoint, previous: AssemblyCursor.previous(queue.indices.contains(index - 1) ? queue[index - 1] : nil))
    }

    // MARK: - Waiting

    /// Nothing is queued and the next sentence has no audio: waiting for the network, which
    /// is not a pause (checks keep running, playback resumes by itself on the first audio).
    /// The wait runs from the stall, or from the seek, that left nothing to play.
    func beginWaiting() async {
        guard lifecycle.phase == .playing else { return }
        if waitingSince == nil {
            waitingSince = stallSince ?? now
            record(.waitingForNetwork, value: buffer.storedAheadSeconds)
        }
        stayed.setAudible(false, now: now)
        await evaluateWaiting()
    }

    /// `LocalFallbackPolicy.decision` with the grace setting: wait, speak with the on-device
    /// voice, or run the pause path. Nothing to expect from the cloud: the on-device voice at
    /// once. No on-device voice: the wait, then the pause path after 60 s of silence.
    func evaluateWaiting() async {
        guard let since = waitingSince, lifecycle.phase == .playing else {
            graceDeadline = nil
            armTimer()
            return
        }
        let now = self.now
        if speech.isUnavailable {
            let pauseAt = since + LocalFallbackPolicy.pauseAfterSilenceSeconds
            if now >= pauseAt {
                await enterPausePath()
            } else {
                graceDeadline = pauseAt
                armTimer()
            }
            return
        }
        if case .unavailable = link.outlook {
            await handOff()
            return
        }
        switch LocalFallbackPolicy.decision(bufferedSeconds: 0, stalledFor: now - since, graceSetting: preferences.localVoiceGrace) {
        case .playBuffered:
            graceDeadline = nil
        case .wait(let remaining):
            graceDeadline = now + remaining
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
    /// can be entered.
    private func handOff() async {
        isHandedOff = true
        graceDeadline = nil
        assembly = AssemblyCursor(next: assembly.next, titlePauseDue: assembly.titlePauseDue)
        // The way back to the cloud voice (design-2 §2.2): a first-size piece, then the
        // grow-with-time ramp, from the scheduler's hand-back target on.
        if pendingRetune == nil { ramp = .seek(anchor: assembly.next) }
        await fillQueue()
        await afterFill()
    }
}
