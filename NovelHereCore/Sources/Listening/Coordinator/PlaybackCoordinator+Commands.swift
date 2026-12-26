import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Start, play, pause, stop and close, inside the gate, and what the commands share. Each
// command leaves the renderer, the session and the lifecycle as it says, tells the
// scheduler (`update` and a `.playbackCommand` trigger), and lets `command` publish the
// result. Opening, seeking and new settings have files of their own.
extension PlaybackCoordinator {
    /// `start` inside the gate: the readers of the three event streams, the remote commands,
    /// and the renderer's graph built in the background (the renderer plays at 1x from the
    /// start and always: the speed is a synthesis setting, design-2 §1.7). Building the
    /// graph is the costliest part of a launch (about 220 ms in the simulator, measured),
    /// and nothing but play needs it, which builds it itself when it is not ready yet
    /// (`startRenderer`): so the launch, and an App Intent that only asks, does not wait
    /// for it (PLAN 8 cold start).
    func performStart() async {
        guard !hasStarted else { return }
        hasStarted = true
        let rendererEvents = await dependencies.renderer.events()
        let schedulerEvents = await dependencies.scheduler.events()
        let textChanges = await dependencies.bookText.changes()
        // Readers for the life of the process; each ends when its stream does.
        Task { [weak self] in
            for await event in rendererEvents { await self?.handleRendererEvent(event) }
        }
        Task { [weak self] in
            for await event in schedulerEvents { await self?.handleSchedulerEvent(event) }
        }
        Task { [weak self] in
            for await change in textChanges { await self?.handleTextChange(change) }
        }
        await dependencies.remoteCommands.configure(RemoteCommandConfiguration())
        let renderer = dependencies.renderer
        if let boost = preferences.boost { await renderer.setBoost(boost) }
        track { [weak self] in
            do {
                try await renderer.prepare()
            } catch {
                // Not fatal here: `play` prepares again and reports.
                self?.record(.engineStartFailed, code: Self.rendererError(error).code)
            }
        }
        publishSnapshot()
    }

    // MARK: - Play, pause, stop

    /// - Parameters:
    ///   - remote: the remote command that asked, if one did, for the diagnostics of a play
    ///     whose retries give up.
    ///   - retryingRefusal: whether a `'!pla'` refusal is tried again before it is reported
    ///     (`PlaybackCoordinator.play(retryingRefusal:)`).
    ///
    /// What is being retried (`ActivationRetry`) is let go, as by any command, except a
    /// resume's retries: this play tries at once (and ends them when it starts), and when the
    /// system refuses it with `'!pla'` too, they go on for it (`beginActivationRetry`). In
    /// build 9 a play 4.5 s into them was refused as well; ending them would have left only
    /// the play's 1.5 s of retries. A play carried through an interruption is superseded.
    func performPlay(remote: RemoteCommand? = nil, retryingRefusal: Bool = true) async throws(PlaybackError) -> PlayStart {
        if activationRetry?.purpose != .resume { await cancelActivationRetry() }
        let request = PlayRequest(outcome: PlayOutcome(), remoteCode: remote?.diagnosticCode)
        do throws(PlaybackError) {
            let start = try await startPlaying(request, retryingRefusal: retryingRefusal)
            // Unless they go on for this play, a resume's retries end: it plays (or did).
            if activationRetry?.play?.outcome !== request.outcome { await cancelActivationRetry() }
            return start
        } catch {
            // A refusal thrown at once (`retryingRefusal` false) leaves a resume's retries
            // going; any other failure ends them.
            if !Self.refusedToStartPlaying(error) { await cancelActivationRetry() }
            throw error
        }
    }

    private func startPlaying(_ request: PlayRequest, retryingRefusal: Bool) async throws(PlaybackError) -> PlayStart {
        guard book != nil else { throw .noBookOpen }
        record(.playRequested)
        await cancelFade()
        if lifecycle.phase == .playing {
            // A Play from Control Center can arrive after the system stopped the engine
            // but before a reset reached the coordinator. Check under the command gate.
            if await dependencies.renderer.isEngineRunning { return playStart }
            await enterPausePath()
            await dependencies.renderer.discardPausedGraph()
        }
        // No listening position: playback starts where the reader's own Play would while a
        // reader shows this book (decision 118, `setReaderPlayStart`: the follow line's
        // sentence in the scrolling text, the page's first in the pages), else at the reader's
        // last place or the reading progress (`readingPlace`, requests-5 decision 38,
        // decision 68), from every play that gets here: the players, Siri, Play Book, the
        // Continue actions, the reader's own. The lock screen and headphones never get here
        // for such a book (`RemoteGate`). Nothing is written for that move: the listening
        // position comes once audio starts (`resumeAudio`, decision 68). A place that cannot
        // be read (its chapter gone) leaves the playhead where it is. Either start is in the
        // stored text (decision 121).
        //
        // A start whose chapter did not come (its read gave way to another command) is
        // another matter: the play ends there, as when the playhead's own chapter does not
        // come. Going on would start the book at the place it happens to sit, and make
        // that its listening position, which the listener did not ask for.
        if let start = await unheardStart() {
            do throws(PlaybackError) {
                let target = try await sentence(atStored: start)
                previousSentenceRequested = false
                await move(to: target, forward: false, submits: false)
            } catch {
                if error == .bookUnavailable(.replacementsUnfinished) { throw error }
            }
        }
        openTrace(.start)
        if hasEnded {
            hasEnded = false
            assembly = .fresh(at: playhead)
        }
        // A voice installed since, or a list that changed: asked again. An on-device voice
        // that failed (a watchdog timeout after a suspension, say) is tried again too.
        speech.isUnavailable = false
        forgetFailedLocalVoices()
        _ = try await loadChapter(playhead.chapterIndex)
        traceStage(.chapterReady)
        try await requireAVoice()
        // The ladder (design-2 §2.2): a start buys the first request size, then the
        // grow-with-time ramp as a jump does (decision 85); when what is queued was made with
        // other settings than the current ones (a speed, voice or edit change made while
        // paused, requests-6 §3.3: by fingerprint, so a config with the same voice and speed
        // resumes), the paused sentence starts again at the new settings with the retune
        // ladder (§1.6). The planner skips a ladder whose anchor is stored.
        try giveWayToPause()
        let retunes = await dropQueueIfStale()
        ramp = retunes ? .retune(anchor: playhead) : .start(anchor: playhead)
        // A Play has the link checked again: the scheduler re-creates its path monitor, every
        // host owes a check, and a check that failed before is forgotten
        // (`SynthesisScheduler.recreatePathMonitor`). Its status saying so arrives only after
        // this command, so the coordinator forgets it too: the Play's own check decides
        // whether the cloud can be reached (decision 84).
        link.failedCheckInDegraded = false
        lastCloudCanPlay = cloudCanPlay
        // F3 (design-2 §2.6): when the playhead needs cloud audio, the scheduler hears of the
        // play before the session and the engine start, so the request goes out while they
        // do. A play that then fails sends the paused demand after it.
        let asksEarly = await needsCloudAudioAtPlayhead()
        if asksEarly {
            var early = demand
            early.activity = .waitingForNetwork(since: now)
            await send(early, force: true)
            await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: true))
        }
        // After a stop Now Playing was cleared; playing the active listening progress shows it
        // again. Another book (one with no listening position, one only opened to read, one
        // that ended) shows it once audio starts (`resumeAudio`), when it becomes the active
        // one: a play that fails, or is refused and retried, leaves it off the lock screen and
        // CarPlay, whose Play it would ignore (`RemoteGate`, decisions 68, 91).
        if isOpenBookActive { showsNowPlaying = true }
        do throws(PlaybackError) {
            try await perform(.play, requestedPlay: request)
        } catch {
            // `'!pla'`: tried again shortly (`ActivationRetry`), and reported only if that
            // fails too; the caller waits for it (`pendingPlayOutcome`).
            guard retryingRefusal, await beginActivationRetry(.play, for: request, after: error) else { throw error }
            return playStart
        }
        await resumeAudio(isPlay: true)
        await sendDemand(force: true)
        if !asksEarly { await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: true)) }
        return playStart
    }

    /// Where a play of the open book starts while it has no listening position (never
    /// listened to, stopped in the app: decision 68, or ended: decision 91): where the reader
    /// showing it would start its own Play (`readerStart`, decision 118), else the reader's
    /// place (`setReadingPlace`); else nil. Such a book otherwise starts where it sits: its
    /// reading progress (`startPlace`), or the last sentence of the book that ended.
    private func unheardStart() async -> TextPosition? {
        guard let book, !book.hasListeningPosition else { return nil }
        if let start = await readerStart(stoppedAt: nil) { return start }
        guard let readingPlace, readingPlace.bookID == book.bookID else { return nil }
        return readingPlace.position
    }

    /// Where the reader showing the open book (`setReaderBook`) would start its own Play
    /// (`setReaderPlayStart`, decision 118), asked now, in the band of this moment, while the
    /// book has no listening position; nil with no reader on it, no start handed in for it,
    /// none given (no text shown yet), or a chapter the book does not have.
    ///
    /// - Parameter stoppedAt: the sentence the app's Stop being carried out stopped at.
    private func readerStart(stoppedAt: TextPosition?) async -> TextPosition? {
        guard let book, !book.hasListeningPosition, readerBookID == book.bookID, let reader = readerPlayStart,
            reader.bookID == book.bookID, let start = await reader.start(stoppedAt),
            book.outline.chapters.indices.contains(start.chapterIndex)
        else { return nil }
        return start
    }

    /// Nothing is queued and the first sentence to say from the playhead on has no audio
    /// yet that cloud audio can still bring (a download Play First plays there needs none).
    private func needsCloudAudioAtPlayhead() async -> Bool {
        guard queue.isEmpty, speech.pending == nil, let source = await sourceAtPlayhead() else { return false }
        guard case .missing = source else { return false }
        if case .unavailable = link.outlook { return false }
        return true
    }

    /// After the renderer started (play, an interruption's end): what was queued before the
    /// pause plays on; with nothing queued, assembly goes on where it stands: the playhead
    /// after a fresh start or an item cut off (`dropQueue`, `resetPlayback`), the sentence
    /// after the last one heard whole after a wait, which is not said again. The caller has
    /// dropped what was queued with settings changed since (`dropQueueIfStale`). A book with
    /// no listening position gets one here, the playhead (decision 68): a play makes it once
    /// audio starts, never one that fails; Now Playing shows from here too.
    ///
    /// - Parameter isPlay: a play command starts (a play, or one the system refused first
    ///   that starts now): until its first audio is heard a wait is the command's
    ///   (`commandAwaitsFirstAudio`, decision 84), and with nothing to resume the cloud
    ///   voice gets that wait even after the on-device voice had taken over. False for a
    ///   resume at an interruption's end, which is not the listener's command: it leaves
    ///   the wait of a command not heard yet (one given during the interruption, or a Play
    ///   it cut short) as it is.
    func resumeAudio(isPlay: Bool) async {
        // An item cut off by the pause plays on: its audio is heard at once.
        if isPlay { commandAwaitsFirstAudio = !(playingItem.map { !$0.isTitlePause } ?? false) }
        // Heard: this book is the one listened to (decision 91), from here on the lock screen.
        // Its listening position is handed in before the book is named active, so the stored
        // name never points at a book with no row.
        let wasActive = isOpenBookActive
        if book?.hasListeningPosition == false {
            submitPosition()
        } else {
            activateOpenBook()
        }
        if !wasActive || !showsNowPlaying {
            showsNowPlaying = true
            await publishNowPlaying(force: true)
        }
        if queue.isEmpty, speech.pending == nil {
            if isPlay { isHandedOff = false }
            await fillQueue()
        } else if playingItem != nil {
            stayed.setAudible(true, now: now)
            await follow()
        }
        await afterFill()
    }

    /// After the renderer started at an interruption's end (or a retry of it): what was
    /// queued with settings changed during the interruption (design-2 §1.6, by fingerprint)
    /// is dropped, so the sentence starts again, and the rest plays on.
    ///
    /// - Parameter forPlay: a play the system refused before (or during) the interruption
    ///   starts with it (`interruptedPlay`, a play that took over a resume's retries): its
    ///   wait is a command's, as `resumeAudio(isPlay:)` says.
    ///
    /// The chapters in use that are not held are read first: a change of pronunciations
    /// during the interruption let go of them and read nothing, since nobody listened
    /// (`receive`). Playback goes on now, so the listener waits for them as after a rule
    /// saved while listening: what is queued plays out meanwhile, and the playhead does not
    /// move into a chapter that is not held, with no sentence to show and no place to write.
    func resumeAfterInterruption(forPlay: Bool) async {
        await readChaptersInUse()
        if await dropQueueIfStale(), ramp?.isRetune != true { ramp = .retune(anchor: playhead) }
        await resumeAudio(isPlay: forPlay)
    }

    /// What `play` committed to: the first item queued, a render under way, or the wait.
    var playStart: PlayStart {
        for item in queue {
            switch item.content {
            case .cloud: return .cloudAudio
            case .local: return .onDeviceVoice
            case .titlePause: continue
            }
        }
        if speech.pending != nil || (isHandedOff && !speech.isUnavailable) { return .onDeviceVoice }
        return .waitingForCloud
    }

    /// "No cloud audio can come and no on-device voice is installed" is the play command's
    /// error, not a silent wait (`PlaybackError.noVoiceAvailable`).
    private func requireAVoice() async throws(PlaybackError) {
        guard let source = await sourceAtPlayhead() else { return }
        let cloudCannotCome: Bool
        switch source {
        case .localOnly:
            cloudCannotCome = true
        case .missing(let afterGrace):
            if afterGrace == nil, case .unavailable = link.outlook { cloudCannotCome = true } else { cloudCannotCome = false }
        case .current, .fallback, .skipped:
            cloudCannotCome = false
        }
        guard cloudCannotCome else { return }
        let installed = await installedLocalVoices()
        let candidates = LocalVoiceSelection.candidates(
            installed: installed, preferredID: preferences.localVoiceID, language: book?.outline.metadata.language,
            excluding: speech.excludedVoices)
        if candidates.isEmpty { throw .noVoiceAvailable }
    }

    /// The Play First source of the first sentence with something to say from the playhead
    /// on, in the playhead's chapter, as a fresh start sees it; nil past its end.
    func sourceAtPlayhead() async -> PlayFirstSource? {
        guard let chapter = await preparedChapter(playhead.chapterIndex) else { return nil }
        let count = chapter.sentences.count
        var index = playhead.sentenceIndex
        while index < count, chapter.isSkipped(index, speakingTitle: preferences.speaksChapterTitles) { index += 1 }
        guard index < count, let audio = book?.audio[chapter.index] else {
            return index < count ? .missing(afterGrace: nil) : nil
        }
        return playFirstSource(forSentence: index, in: audio, previous: .some(nil))
    }

    func performPause() async {
        guard book != nil else { return }
        record(.pauseRequested)
        await cancelFade()
        await enterPausePath()
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    func performToggle(remote: RemoteCommand? = nil, retryingRefusal: Bool = true) async throws(PlaybackError) {
        if lifecycle.phase == .playing {
            await performPause()
        } else {
            _ = try await performPlay(remote: remote, retryingRefusal: retryingRefusal)
        }
    }

    func performStop() async {
        guard book != nil else { return }
        record(.stopRequested)
        await cancelActivationRetry()
        await cancelFade()
        try? await perform(.stop)
        clearWaiting()
        speech.discardAhead()
        clearRetune()
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    /// `stopListening` inside the gate (decision 68): the stored positions are read after
    /// the writer has written what it holds, the reading write decided (`StopReadingPlace`),
    /// and the clear handed to the writer, in order with every listening save. The open book
    /// stops without saving its position and keeps open with none; it sits where its next
    /// play starts: where the reader showing it would start its own Play, told the sentence
    /// it stopped at (decision 118), else at the reading progress. Another book's row only is
    /// cleared, the open book playing on.
    func performStopListening(bookID: String, readerPlace: TextPosition?, from place: ListeningStopPlace) async {
        record(.listeningCleared, code: place.diagnosticCode)
        let (write, reading) = await clearListeningPosition(bookID: bookID, readerPlace: readerPlace)
        // Stopped: no book is listened to until one plays again (decision 91).
        endActiveProgress(of: bookID)
        guard book?.bookID == bookID else { return }
        // The sentence listening stopped at, for the reader's next Play (decision 118), in the
        // stored text: the place kept for a playhead a text change moved (decision 121).
        let playheadPlace = storedPosition(at: playhead)?.position
        let stoppedAt = book?.hasListeningPosition == true ? playheadPlace : nil
        await cancelFade()
        try? await perform(.stopListening)
        clearWaiting()
        speech.discardAhead()
        clearRetune()
        stayed.setAudible(false, now: now)
        sleepTimer = nil
        notice = nil
        noticeDeadline = nil
        expiredNoticeID = nil
        hasEnded = false
        heldTextAnchor = nil
        book?.hasListeningPosition = false
        book?.resumedAt = nil
        let progress = write ?? reading
        if let progress { readingPlace = (bookID, progress) }
        if let start = await readerStart(stoppedAt: stoppedAt) ?? progress {
            // Stopped is said before the book is put where its next play starts when that
            // reads a chapter (`placeUnheard`), which the reader waits for and the Stop
            // does not (with no reader on the book, the chapter's grace at most).
            if book?.chapters[start.chapterIndex] == nil { await refreshOutputs() }
            await placeUnheard(at: start, playheadPlace: playheadPlace)
        }
        armTimer()
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    /// Stop's position work (decision 68), also the end of the book's (decision 91): the
    /// stored positions are read after the writer has written what it holds, the reading
    /// write decided (`StopReadingPlace`), and the clear handed to the writer, in order with
    /// every listening save. Returns the reading place written, if any, and the stored
    /// reading progress. Every position here, `readerPlace` included, is in stored
    /// coordinates (decision 121), so they compare with each other and are written as they are.
    func clearListeningPosition(
        bookID: String, readerPlace: TextPosition?
    ) async -> (write: TextPosition?, reading: TextPosition?) {
        await positionWriter.flushed()
        // A read that fails counts as neither position: the delete still goes.
        let stored = try? await dependencies.positions.positions(bookID: bookID)
        let isOpen = book?.bookID == bookID
        let outline: BookOutline?
        if isOpen {
            outline = book?.outline
        } else {
            outline = try? await dependencies.bookText.outline(bookID: bookID)
        }
        let resolve = { (dated: DatedPosition?) -> TextPosition? in
            guard let dated, let outline, let place = Self.resumePlace(of: dated.stored, in: outline) else { return nil }
            return TextPosition(chapterIndex: place.chapter, utf16Offset: place.offset ?? 0)
        }
        let listening: TextPosition?
        let listeningSavedAt: Date?
        if isOpen, let book {
            let heard = book.hasListeningPosition ? storedPosition(at: playhead) : nil
            listening = heard?.position
            // The stored row's date when it is the playhead's; nil: not written yet (newer).
            listeningSavedAt = heard != nil && stored?.listening?.stored == heard ? stored?.listening?.savedAt : nil
        } else {
            listening = resolve(stored?.listening)
            listeningSavedAt = stored?.listening?.savedAt
        }
        let reading = resolve(stored?.reading)
        let write = StopReadingPlace.decide(
            readerPlace: readerPlace, listening: listening, listeningSavedAt: listeningSavedAt, reading: reading,
            readingSavedAt: stored?.reading?.savedAt)
        positionWriter.clear(
            bookID: bookID, reading: write.map { StopReading(position: $0, ifUnchangedSince: stored?.reading?.savedAt) })
        return (write, reading)
    }

    /// `placeAtReadingPlace` inside the gate: only for an open book with no listening
    /// position that is not heard (nor interrupted) and has no play being retried, which
    /// then sits where a play would start (`unheardStart`: the reader's own Play start while
    /// it shows the book, decision 118), so the players and Where Am I show it. The book that
    /// ended stays on its last sentence, which the players show finished (decision 91): a
    /// play still starts where the reader's would (`unheardStart`).
    func performPlaceAtReadingPlace() async {
        guard let book, !book.hasListeningPosition, !hasEnded, activationRetry == nil else { return }
        switch lifecycle.phase {
        case .idle, .stopped, .pausedReady, .pausedCold:
            guard let start = await unheardStart() else { return }
            await placeUnheard(at: start)
        case .playing, .interrupted:
            return
        }
    }

    /// Moves the playhead of a book with no listening position to the sentence that holds
    /// the stored position `position` (decision 121), writing nothing (decision 68): Stop's
    /// reading progress, and where the reader's Play would start. A chapter that cannot be
    /// read leaves the playhead where it is.
    ///
    /// Nothing is heard for this: it only makes the players show where the next play
    /// starts, and that play moves there itself (`unheardStart`). A chapter has no time
    /// limit (decision 121), and a read nobody waits to hear anything from would go on for
    /// as long as a rule that does not end, so a chapter that is not held is read for it
    /// only when it has to be and may come:
    /// - Not when the playhead is known to be at `position` already (`playheadPlace`, the
    ///   stored place of the playhead where the caller knows it; else the place kept when a
    ///   rule change let go of its chapter): the app's Stop of a book whose reading progress
    ///   is where listening stopped.
    /// - Inside a command the listener waits for (a seek), it is read as that command's.
    /// - Not when a chapter of the book did not come the last time it was waited for, under
    ///   the rules still in effect (`booksHeldUp`): the playhead stays where it is until the
    ///   next play.
    /// - Otherwise it is read, silently. While the reader shows the book the place is the
    ///   reader's, and the read ends when the reader goes (`setReaderBook`) or comes to
    ///   rest again (`placeAtReadingPlace`); such a read says nothing about the book being
    ///   held up, so the next rest reads its own chapter.
    /// - With no reader on the book (the app's Stop, Siri's Where Am I and Get Current
    ///   Sentence) nobody waits for the place, so the chapter is waited for only for
    ///   `chapterReadGrace`, as the scheduler waits for a chapter nothing plans with. A
    ///   chapter comes in milliseconds unless its replacements take long; one that takes
    ///   longer leaves the playhead where it is, and nothing of playback keeps a read
    ///   running that nobody listens or looks for. Not a limit on anything the listener
    ///   asked for: the next play reads the chapter for as long as it takes and starts
    ///   there, and Siri answers with the place that is known.
    func placeUnheard(at position: TextPosition, playheadPlace: TextPosition? = nil) async {
        guard let book else { return }
        let target: SentencePosition
        if book.chapters[position.chapterIndex] != nil || listenerWaitsForChapters {
            guard let found = try? await sentence(atStored: position) else { return }
            target = found
        } else {
            guard (playheadPlace ?? storedPosition(at: playhead)?.position) != position,
                  !booksHeldUp.contains(book.bookID),
                  book.outline.chapters.indices.contains(position.chapterIndex),
                  let chapter = try? await readChapter(
                    bookID: book.bookID, index: position.chapterIndex,
                    for: readerBookID == book.bookID ? .reader : .nobody)
            else { return }
            self.book?.hold(chapter)
            placeTextAnchor(in: chapter)
            let index = chapter.sentenceIndex(containingStored: position.utf16Offset) ?? 0
            target = SentencePosition(chapterIndex: position.chapterIndex, sentenceIndex: index)
        }
        guard target != playhead else { return }
        if !queue.isEmpty { await dropQueue() }
        heldTextAnchor = nil
        resetPlayback(at: target)
        seekGeneration &+= 1
        stayed.reset(now: now)
        await refreshAudio(chapter: target.chapterIndex)
        trimChapters()
    }

    func performClose() async {
        guard book != nil else { return }
        record(.stopRequested)
        // Only a book that goes is closed (`deleteBook`, `.bookRemoved`). Its active listening
        // progress ends once the book is gone (`forgetActiveProgress`, `.bookRemoved`), not
        // here: a deletion that fails keeps it (decision 91).
        // Also when the library removed the book, which is no command.
        await cancelActivationRetry()
        await cancelFade()
        try? await perform(.closeBook)
        clearWaiting()
        speech.discardAhead()
        speech.nothingToSay = []
        clearRetune()
        sleepTimer = nil
        notice = nil
        noticeDeadline = nil
        expiredNoticeID = nil
        book = nil
        isHandedOff = false
        hasEnded = false
        heldTextAnchor = nil
        resetPlayback(at: SentencePosition(chapterIndex: 0, sentenceIndex: 0))
        stayed = StayedTime()
        armTimer()
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    // MARK: - Helpers

    func resetPlayback(at position: SentencePosition) {
        playhead = position
        unitLastSentence = position.sentenceIndex
        playedSecondsInSentence = 0
        assembly = .fresh(at: position)
    }

    /// Forgets a restart and a voice switch under way: an open, a stop or a close.
    func clearRetune() {
        lastRestart = nil
        pendingVoiceChange = nil
        onDeviceChoiceChangedWhilePaused = false
        ramp = nil
    }

    func clearWaiting() {
        waitingSince = nil
        graceDeadline = nil
        stallSince = nil
        boundaryDeadline = nil
        armTimer()
    }

    /// The chapter as held, or read now and held. Reading the playhead's chapter places a
    /// playhead that still counted in its sentences from before a change of the text
    /// (`placeTextAnchor(in:)`, decision 121): a caller reads `playhead` and `assembly` after
    /// this, not before.
    ///
    /// The read has no time limit, and shows its wait when the listener waits to hear
    /// something because of it (`readChapter`). Work the listener does not wait for decides
    /// before it calls this whether its chapter is worth a read that may not end
    /// (`fillQueue`, `receive`, `placeUnheard`).
    func loadChapter(_ index: Int) async throws(PlaybackError) -> PreparedChapter {
        guard let book else { throw .noBookOpen }
        if let chapter = book.chapters[index] { return chapter }
        do throws(BookTextError) {
            let chapter = try await readChapter(bookID: book.bookID, index: index)
            self.book?.hold(chapter)
            placeTextAnchor(in: chapter)
            return chapter
        } catch {
            throw .bookUnavailable(error)
        }
    }

    /// `loadChapter` for assembly, which treats a chapter it cannot have as the end of what
    /// it can queue.
    func preparedChapter(_ index: Int) async -> PreparedChapter? {
        try? await loadChapter(index)
    }

    /// Asks the scheduler for a chapter's audio as it is now (on open, seek and chapter
    /// crossing; events bring every later change).
    func refreshAudio(chapter: Int) async {
        guard let bookID = book?.bookID else { return }
        if let audio = await dependencies.scheduler.chapterAudio(for: ChapterKey(bookID: bookID, chapterIndex: chapter)) {
            book?.accept(audio)
        }
    }

    /// Reads each chapter in use that is not held, for playback that goes on (a rule saved
    /// while listening, the end of an interruption). A read that gave way to a command,
    /// which waits at the gate, is not followed by the chapters left, each for its own
    /// grace: the queue reads a chapter again when playback needs it.
    func readChaptersInUse() async {
        for chapter in chaptersInUse.sorted() where await preparedChapter(chapter) == nil {
            if gate.urgentWorkWaits { break }
        }
    }

    /// Keeps only the chapters the playhead, the queue and assembly are in.
    func trimChapters() {
        book?.keep(only: chaptersInUse)
    }

    /// The chapters the playhead, the queue and assembly are in. Audio of any other chapter
    /// is read fresh when one comes into use (`refreshAudio`).
    var chaptersInUse: Set<Int> {
        var kept: Set<Int> = [playhead.chapterIndex, assembly.next.chapterIndex]
        for item in queue { kept.insert(item.chapterIndex) }
        return kept
    }

    /// Hands the playhead to the position writer (its `cutPoint`: in a piece still
    /// arriving, the unit before, where a relaunch can resume without passing over audio
    /// not heard). For a playhead a change of the text replacements could not put back on
    /// its place, that place (`storedPosition(at:)`, decision 121).
    ///
    /// - Parameter activating: the book becomes the active listening progress (decision 91):
    ///   every write but the last save of a pause or stop (`savePlaybackPosition`), which
    ///   only keeps where it is.
    func submitPosition(activating: Bool = true) {
        guard let book, let stored = storedPosition(at: cutPoint) else { return }
        positionWriter.submit(stored, bookID: book.bookID)
        self.book?.hasListeningPosition = true
        if activating { activateOpenBook() }
    }

    /// Hands the playhead to the position writer when it differs from the last one handed
    /// in, or, with none handed in yet, from where the book was opened to resume: the book
    /// another one replaces. A book opened only to resume (at launch, or by the reader while
    /// no book was open) and never played or moved keeps its row as it was, so its date
    /// does not move it up the library's Recently Read (PLAN 10). A book opened elsewhere
    /// (a chapter, a place in the text) has its place written, as before.
    /// A book with no listening position writes none (decision 68).
    func submitPositionIfMoved() {
        guard let book, book.hasListeningPosition, let stored = storedPosition(at: cutPoint) else { return }
        var handedIn: StoredListeningPosition?
        if case .position(let position)? = positionWriter.latest(bookID: book.bookID) { handedIn = position }
        guard stored != (handedIn ?? book.resumedAt) else { return }
        positionWriter.submit(stored, bookID: book.bookID)
    }
}
