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
//
// How the minutes count (decision 119, Count Only Listening Time): off, on the clock,
// whether audio plays or not; on, only while audio plays out (`isPlayingOut`), holding the
// time left while nothing is heard. `updateSleepTimerClock` keeps the timer counting or
// held at the end of every gate entry (`refreshOutputs`), so each change of what plays
// takes it there; with the setting off it never changes anything.
extension PlaybackCoordinator {
    func performSetSleepTimer(_ setting: SleepTimerSetting?) async {
        await cancelFade()
        switch setting {
        case nil:
            sleepTimer = nil
        case .minutes(let minutes)?:
            let seconds = Double(max(minutes, 0)) * 60
            sleepTimer = SleepTimer(
                setting: .minutes(minutes),
                clock: sleepTimerCounts ? .counting(deadline: now + seconds) : .held(secondsLeft: seconds))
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
    ///
    /// Nothing is read for it. While the playhead's chapter is not held (a change of
    /// pronunciations while paused let go of it, `receive`), its end is not known as a
    /// sentence count; but assembly has left the chapter, so everything of it up to its end
    /// was queued or passed over, and assembly goes back to just behind the last sentence
    /// of it that is queued (with none queued, behind the playhead's unit). The queue that
    /// is filled next reads the chapter, passes over what is left again and finds its end
    /// (`fillQueue`: `.chapterEndForSleep`). The chapter's start would have it said again.
    func applySleepChapterLimit() async {
        guard sleepTimer?.chapterEndsLeft == 1 else { return }
        let chapter = playhead.chapterIndex
        let end: Int
        if let held = book?.chapters[chapter] {
            end = held.sentences.count
        } else {
            let queued = queue.lazy.filter { $0.chapterIndex == chapter }.flatMap(\.sentences).map(\.sentenceIndex).max()
            end = max(queued ?? unitLastSentence, unitLastSentence) + 1
        }
        let endOfChapter = AssemblyCursor(next: SentencePosition(chapterIndex: chapter, sentenceIndex: end))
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

    /// Audio plays out of the renderer: playing, an item started (a chapter title's pause
    /// too), no stall. Loading, a wait for the network or an on-device render, a stall, a
    /// pause, an interruption, a stop and the end are not.
    var isPlayingOut: Bool {
        lifecycle.phase == .playing && stallSince == nil && playingItem != nil
    }

    /// Whether a minutes sleep timer counts down now (decision 119): always, unless Count
    /// Only Listening Time is on and nothing is heard.
    var sleepTimerCounts: Bool {
        !preferences.sleepTimerCountsListeningOnly || isPlayingOut
    }

    /// Keeps a minutes timer counting or held as `sleepTimerCounts` says, its time left
    /// unchanged (decision 119): run at the end of every gate entry, so a pause, an
    /// interruption, a stall or the end holds it, the first audio heard after them counts it
    /// down again from what was left, and turning the setting either way keeps the time left.
    /// Time that is already up as audio stops runs out now (the fade while a stall leaves
    /// the renderer playing, inside an interruption the pause path), rather than waiting at
    /// zero to fade out the next play at once.
    func updateSleepTimerClock() async {
        guard var timer = sleepTimer else { return }
        let counts = sleepTimerCounts
        if !counts, let deadline = timer.deadline, deadline <= now {
            await fireSleepTimer()
            return
        }
        guard timer.setCounting(counts, now: now) else { return }
        sleepTimer = timer
        armTimer()
    }

    /// `.minutes` ran out. Playing: the fade, then the pause. Inside an interruption or the
    /// activation retries of a refused resume or play nothing is audible to fade, but the
    /// time is up all the same: the pause path, so the interruption's end or a retry does not
    /// start playback. With Count Only Listening Time (decision 119) the minutes run out only
    /// while audio plays out, so with the fade, or as audio stops (`updateSleepTimerClock`).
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
    /// they would have had the app been running. Minutes held (decision 119) have no
    /// deadline: a suspension while nothing plays leaves them as they were.
    func fireSleepTimerIfDue() async {
        guard let deadline = sleepTimer?.deadline, deadline <= now else { return }
        await fireSleepTimer()
    }

    /// The last chapter of the timer has played out: paused, and a resume goes on with the
    /// next chapter (the position saved is its start).
    ///
    /// Paused first, then the next chapter is read to save where a resume goes on: the read
    /// has no time limit (decision 121), and the timer must not go on saying Playing over
    /// silence for as long as it takes. Nobody waits to hear anything from it, so it shows
    /// no wait. If it does not come before a command of the listener's takes its place at
    /// the gate, or is not read because the book's chapters did not come when last waited
    /// for (`booksHeldUp`), the playhead stays on the chapter's last sentence, which the
    /// pause saved: a play goes on with the next chapter all the same, since assembly stands
    /// at this one's end.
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
        await enterPausePath()
        // What the timer did is said before the read, which may last.
        await refreshOutputs()
        // Read to save where a resume goes on, not to play.
        if let bookID = book?.bookID, booksHeldUp.contains(bookID), book?.chapters[next] == nil { return }
        if await preparedChapter(next) != nil {
            resetPlayback(at: SentencePosition(chapterIndex: next, sentenceIndex: 0))
            submitPosition()
        }
    }

    /// Nothing follows the last sentence of the book: stopped, paused the PLAN 7 way (the
    /// session kept), the playhead on the last sentence, which the players show finished.
    /// The owner counts the end as a Stop (decision 91): its listening is no longer the
    /// active progress, so it leaves the lock screen, whose Play would now be ignored
    /// (`RemoteGate`), and its listening position goes as a Stop's does: the reading progress
    /// written is the reader's place while a reader shows the book, as the players' Stop over
    /// the reader writes it, else where listening ended unless the book was read elsewhere
    /// since (`StopReadingPlace`). A play then starts as in a stopped book: where the
    /// reader's own Play would while a reader shows it (decision 118; not at its last
    /// sentence), else at the reading progress written now, else at the last sentence; a
    /// reopen at the reading progress. Nothing a failed play leaves can be written as a place
    /// heard (decision 68).
    func beginEndOfBook() async {
        record(.endOfBook)
        await cancelFade()
        await dropQueue()
        await enterPausePath()
        hasEnded = true
        if let bookID = book?.bookID {
            endActiveProgress(of: bookID)
            // As the players' Stop (`AppModel.stopListening`): a reader showing the book hands
            // its last rest, the reading progress written; a play and Continue then start where
            // its own Play would (decision 118). With none, they start from the reading
            // progress written now, not from a reader place left from before the reader closed.
            // The playhead stays on the last sentence, where a seek starts.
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
