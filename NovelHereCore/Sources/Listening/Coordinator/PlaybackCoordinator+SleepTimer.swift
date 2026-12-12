import Foundation
import ListeningContracts
import ListeningShared

// The sleep timer (PLAN 6.9: minutes, end of chapter, N chapters; short fade-out) and the
// end of the book (PLAN 6.11: stop, position kept at the end). The minutes run out while
// audio plays: `setOutputGain(0, rampSeconds: JoinPolicy.fadeOutSeconds)`, the pause once
// the ramp is over, then `setOutputGain(1, rampSeconds: 0)`. A chapter end and the end of
// the book are reached once the last item has played out: nothing is audible to fade, so
// they stop at once, before the scheduler's next audio can be queued into a renderer that
// plays.
extension PlaybackCoordinator {
    func performSetSleepTimer(_ setting: SleepTimerSetting?) async {
        await cancelFade()
        switch setting {
        case nil:
            sleepTimer = nil
        case .minutes(let minutes)?:
            sleepTimer = SleepTimer(setting: .minutes(minutes), deadline: now + Double(max(minutes, 0)) * 60)
        case .endOfChapter?:
            sleepTimer = SleepTimer(setting: .endOfChapter, chapterEndsLeft: 1)
        case .chapters(let count)?:
            sleepTimer = SleepTimer(setting: .chapters(count), chapterEndsLeft: max(count, 1))
        }
        await applySleepChapterLimit()
        armTimer()
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    /// With one chapter end left, nothing past it stays queued.
    func applySleepChapterLimit() async {
        guard sleepTimer?.chapterEndsLeft == 1 else { return }
        let chapter = playhead.chapterIndex
        let endOfChapter = AssemblyCursor(
            next: SentencePosition(chapterIndex: chapter, sentenceIndex: book?.chapters[chapter]?.sentences.count ?? 0))
        if let index = queue.firstIndex(where: { !$0.hasStarted && $0.chapterIndex != chapter }) {
            await truncateTail(from: index, resumingAt: endOfChapter)
        } else if assembly.next.chapterIndex != chapter {
            assembly = endOfChapter
        }
    }

    /// The playhead entered another chapter by playing on: one chapter end has passed.
    func chapterCrossed() async {
        guard var timer = sleepTimer, let left = timer.chapterEndsLeft else { return }
        timer.chapterEndsLeft = max(left - 1, 1)
        sleepTimer = timer
        await applySleepChapterLimit()
    }

    /// `.minutes` ran out. Playing: the fade, then the pause. Inside an interruption or the
    /// activation retries of a refused resume or play nothing is audible to fade, but the
    /// time is up all the same: the pause path, so the interruption's end or a retry does not
    /// start playback.
    func fireSleepTimer() async {
        sleepTimer = nil
        record(.sleepTimerFired)
        guard lifecycle.phase == .playing else {
            if case .interrupted = lifecycle.phase {
                await enterPausePath()
            } else if activationRetry != nil {
                await enterPausePath()
            }
            return
        }
        await dependencies.renderer.setOutputGain(0, rampSeconds: JoinPolicy.fadeOutSeconds)
        fade = Fade(deadline: now + JoinPolicy.fadeOutSeconds)
        armTimer()
    }

    /// `.minutes` whose deadline has passed run out now, before the command or event at hand
    /// (`noteActivity`). The timer's task does it at the deadline, but in a suspended app it
    /// wakes only with the event that woke the app, and that event can reach the gate
    /// first: a play from the lock screen would start and then fade out and pause, and a
    /// call's end would resume. The time was up before either, so they find it run out, as
    /// they would have had the app been running.
    func fireSleepTimerIfDue() async {
        guard let deadline = sleepTimer?.deadline, deadline <= now else { return }
        await fireSleepTimer()
    }

    /// The last chapter of the timer has played out: paused, and a resume goes on with the
    /// next chapter (the position saved is its start).
    func fireSleepTimerAtChapterEnd() async {
        guard sleepTimer != nil else { return }
        sleepTimer = nil
        record(.sleepTimerFired)
        let next = book?.outline.chapterToListen(after: playhead.chapterIndex, skippingFrontMatter: preferences.skipsFrontMatter)
        // The timer's last chapter was the book's: the book ended, which counts as a Stop
        // (decision 91), as it does with no timer.
        guard let next else {
            await beginEndOfBook()
            return
        }
        if await preparedChapter(next) != nil {
            resetPlayback(at: SentencePosition(chapterIndex: next, sentenceIndex: 0))
            submitPosition()
        }
        await enterPausePath()
    }

    /// Nothing follows the last sentence of the book: stopped, paused the PLAN 7 way (the
    /// session kept), the playhead on the last sentence, which the players show finished.
    /// The owner counts the end as a Stop (decision 91): its listening is no longer the
    /// active progress, so it leaves the lock screen, whose Play would now be ignored
    /// (`RemoteGate`), and its listening position goes as a Stop's does: the reading progress
    /// written is the reader's place while a reader shows the book, as the players' Stop over
    /// the reader writes it, else where listening ended unless the book was read elsewhere
    /// since (`StopReadingPlace`). A play then starts as in a stopped book: at the reader's
    /// place in it, else at the last sentence; a reopen at the reading progress. Nothing a
    /// failed play leaves can be written as a place heard (decision 68).
    func beginEndOfBook() async {
        record(.endOfBook)
        await cancelFade()
        await dropQueue()
        await enterPausePath()
        hasEnded = true
        if let bookID = book?.bookID {
            endActiveProgress(of: bookID)
            // As the players' Stop (`AppModel.stopListening`): a reader showing the book hands
            // its last rest, which stays where a play and Continue start. With none, they start
            // from the reading progress written now, not from a reader place left from before
            // the reader closed. The playhead stays on the last sentence, where a seek starts.
            let readerPlace = readerBookID == bookID ? readingPlace(of: bookID) : nil
            let (write, reading) = await clearListeningPosition(bookID: bookID, readerPlace: readerPlace)
            if readerPlace == nil, let at = write ?? reading { readingPlace = (bookID, at) }
            heldTextAnchor = nil
            book?.hasListeningPosition = false
            book?.resumedAt = nil
        }
        showsNowPlaying = false
        if publishedNowPlaying != nil {
            publishedNowPlaying = nil
            await dependencies.nowPlaying.clear()
        }
    }

    /// The minutes' ramp is over.
    func finishFade() async {
        guard fade != nil else { return }
        fade = nil
        await enterPausePath()
        await dependencies.renderer.setOutputGain(1, rampSeconds: 0)
        armTimer()
    }

    /// A command during the fade: the level comes back at once and nothing is paused for it.
    func cancelFade() async {
        guard fade != nil else { return }
        fade = nil
        await dependencies.renderer.setOutputGain(1, rampSeconds: 0)
        armTimer()
    }
}
