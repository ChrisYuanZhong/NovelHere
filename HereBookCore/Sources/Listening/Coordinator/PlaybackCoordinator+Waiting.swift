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
            // Nothing will come from the cloud: the on-device voice takes the sentences it
            // has not delivered, at once (and right behind what is queued).
            guard case .unavailable = status.outlook else { return }
            if waitingSince != nil {
                await evaluateWaiting()
            } else {
                await fillQueue()
                await afterFill()
            }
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
            guard let layout = PieceLayout(pieceID: run.pieceID, in: audio) else {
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
    /// dropped with everything after them and assembled again: an on-device sentence the
    /// cloud voice now covers at an entry point (hand-off step 4), a cloud item whose piece
    /// no longer serves the sentence it was made for (a voice switch, a removed piece).
    private func revalidateQueue(in audio: ChapterAudio) async {
        let chapter = audio.chapter.chapterIndex
        for index in queue.indices where !queue[index].hasStarted && queue[index].chapterIndex == chapter {
            // The bridge of a pending retune stays until the cut (design-2 §1.4, C4).
            if pendingRetune?.bridge.contains(queue[index].id) == true { continue }
            let stale: Bool
            switch queue[index].content {
            case .local(let item):
                stale = cloudCanTakeOver(at: item.position.sentenceIndex, in: audio)
            case .cloud(let run):
                stale = cloudCandidate(for: run.requestedSentence, in: audio)?.layout.pieceID != run.pieceID
            case .titlePause:
                stale = false
            }
            if stale {
                await truncateTail(from: index, resumingAt: resumeCursor(for: queue[index], at: index))
                return
            }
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
