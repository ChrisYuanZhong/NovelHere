import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// A chapter has no time limit (decision 121), so a read of one goes on, for a rule that
/// does not end, for as long as somebody waits for it. The release check found a core kept
/// busy by reads nobody waited for, while paused and after Stop, and a player that lost its
/// sentence and times once the chapters prepared under the old rules were let go. Here:
/// which reads are not made while nobody waits to hear anything, that nothing of playback
/// reads after Stop or after the book is closed, and that the players go on showing the
/// place while its chapter is not held.
@MainActor @Suite(.timeLimit(.minutes(1))) struct UnwaitedChapterReadTests {
    /// Two chapters of six sentences; the sign comes after 20 ms and is long after 150.
    private func twoChapters(grace: Duration = .milliseconds(20)) -> Harness {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3, 3])])
        harness.coordinator.chapterReadGrace = grace
        harness.coordinator.chapterWaitShownAfter = .milliseconds(20)
        harness.coordinator.chapterWaitLongAfter = .milliseconds(150)
        return harness
    }

    /// Chapter 0 is stored whole; paused two seconds into its second sentence's item.
    private func pausedInChapter0(_ harness: Harness) async throws {
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0, atSeconds: 3)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    /// What the players show of the place.
    private struct Shown: Equatable {
        var sentence: HighlightedSentence?
        var text: String?
        var line: String?
        var elapsed: TimeInterval
        var duration: TimeInterval?
        var chapterTitle: String?

        init(_ snapshot: NowPlayingSnapshot) {
            sentence = snapshot.sentence
            text = snapshot.sentenceText
            line = snapshot.sentenceLine
            elapsed = snapshot.chapterElapsedSeconds
            duration = snapshot.chapterDurationSeconds
            chapterTitle = snapshot.chapterTitle
        }
    }

    /// Waits for the long sign (at most ten seconds).
    private func longSign(_ harness: Harness) async throws -> ChapterWait? {
        for _ in 0..<5_000 where harness.coordinator.snapshot.chapterWait?.isLong != true {
            try await Task.sleep(for: .milliseconds(2))
        }
        return harness.coordinator.snapshot.chapterWait
    }

    /// Nothing waits for a chapter now, and nothing starts to in many times the grace,
    /// whatever else comes: a scheduler event, the timer's due work, the keep-ready window's
    /// end.
    private func expectNothingReads(_ harness: Harness) async throws {
        #expect(harness.text.heldChapterCalls == 0)
        let coordinator = harness.coordinator!
        let scheduler = harness.scheduler
        let clock = harness.clock
        let work = Task {
            await coordinator.handleSchedulerEvent(.link(Fixture.healthy))
            if let audio = await scheduler.chapterAudio(for: ChapterKey(bookID: Fixture.bookID, chapterIndex: 0)) {
                await coordinator.handleSchedulerEvent(.audio(audio))
            }
            await coordinator.runDueWork()
            clock.advance(to: clock.now() + 60)
            await coordinator.runDueWork()
        }
        try await Task.sleep(for: .milliseconds(300))
        let held = harness.text.heldChapterCalls
        #expect(held == 0)
        // Not to wait with it for the rest of the suite's time.
        if held != 0 { harness.text.releaseChapters(ofBook: Fixture.bookID) }
        await work.value
        await harness.settle()
    }

    /// Waits until `condition` holds, for ten seconds at most: by the clock, since what is
    /// waited for may run off the main actor or behind other suites' work.
    private func waitFor(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    }

    @MainActor private final class Flag {
        var isSet = false
    }

    /// Runs `work` with the book's chapters held: it must end (it is waited for, for ten
    /// seconds at most: no fixed time in which it has to be done), and no chapter is
    /// waited for when it has. False, with the issue recorded and the chapters released so
    /// that nothing waits for the rest of the suite's time, when it does not.
    private func readsNothing(_ harness: Harness, _ work: @escaping @MainActor () async -> Void) async throws -> Bool {
        let done = Flag()
        let task = Task {
            await work()
            done.isSet = true
        }
        try await waitFor { done.isSet }
        let held = harness.text.heldChapterCalls
        #expect(done.isSet)
        #expect(held == 0)
        let passed = done.isSet && held == 0
        if !passed { harness.text.releaseChapters(ofBook: Fixture.bookID) }
        await task.value
        return passed
    }

    /// A change of pronunciations (`.rulesChanged`) with nobody listening: nothing is read.
    private func pronunciationsChange(_ harness: Harness) async throws -> Bool {
        let coordinator = harness.coordinator!
        return try await readsNothing(harness) { await coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID)) }
    }

    enum Stop: CaseIterable {
        case stop, remoteStop, stopListening, closeBook
    }

    /// A change of the book's text whose chapter does not come: the re-read (made while
    /// paused or stopped too, with no limit) gives way to a Pause, and nothing is known of
    /// the chapter any more, not even a copy for the screens (`BookSession.shownOnly`),
    /// since the text shown is another. What the players show then is what they were last
    /// shown (`ShownPlace`).
    private func theTextChangesAndItsChapterDoesNotCome(_ harness: Harness) async throws {
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let changed = Task { await coordinator.handleTextChange(.textChanged(bookID: Fixture.bookID)) }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: .milliseconds(50))
        await coordinator.pause()
        await changed.value
        await harness.settle()
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
        #expect(harness.coordinator.book?.shownOnly.isEmpty == true)
    }

    // MARK: - The players keep the place (finding 1)

    /// The release check's case. Paused in a chapter, a pronunciation rule that does not end
    /// is saved: the chapter prepared under the old rules is let go. The players go on
    /// showing the sentence, the time and the chapter's length, while paused, while a Play
    /// waits for the chapter ("Applying replacements…": only the wait changes), and after
    /// the Stop that ends the wait.
    @Test(arguments: [Stop.stop, .remoteStop, .stopListening])
    func thePlayersKeepThePlaceWhileItsChapterIsWaitedForAndAfterStop(_ stop: Stop) async throws {
        let harness = twoChapters()
        try await pausedInChapter0(harness)
        let before = Shown(harness.coordinator.snapshot)
        #expect(before.sentence != nil)
        #expect(before.text?.isEmpty == false)
        #expect(before.elapsed > 0)
        #expect((before.duration ?? 0) > before.elapsed)
        let lockScreen = harness.coordinator.nowPlayingInfo()

        harness.text.holdChapters(ofBook: Fixture.bookID)
        guard try await pronunciationsChange(harness) else { return }
        await harness.settle()
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
        #expect(Shown(harness.coordinator.snapshot) == before)
        #expect(harness.coordinator.nowPlayingInfo()?.durationSeconds == lockScreen?.durationSeconds)
        #expect(harness.coordinator.nowPlayingInfo()?.elapsedSeconds == lockScreen?.elapsedSeconds)
        #expect(await harness.coordinator.currentSentenceText() == before.text)

        let coordinator = harness.coordinator!
        let playing = Task { _ = try? await coordinator.play() }
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 0, isLong: true))
        #expect(Shown(harness.coordinator.snapshot) == before)
        #expect(harness.coordinator.snapshot.state == .paused)

        let stopped = try await readsNothing(harness) {
            switch stop {
            case .stop: await coordinator.stop()
            case .remoteStop: await coordinator.handle(.remoteCommand(.stop))
            case .stopListening:
                await coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .fullPlayer)
            case .closeBook: break
            }
        }
        await playing.value
        await harness.settle()
        guard stopped else { return }
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(Shown(harness.coordinator.snapshot) == before)
        #expect(harness.coordinator.snapshot.state == .paused)
        try await expectNothingReads(harness)

        // The chapter comes: the place is shown from it again, the same sentence.
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.book?.chapters[0] != nil)
        #expect(harness.highlighted?.sentenceIndex == before.sentence?.sentenceIndex)
        #expect(harness.coordinator.snapshot.sentenceText?.isEmpty == false)
    }

    /// A change of the text that cannot be read again keeps the sentence's words and the
    /// times, but not its ranges: they were places in the text shown before.
    @Test func aTextChangeThatCannotBeReadKeepsTheWordsButNotTheRanges() async throws {
        let harness = twoChapters()
        try await pausedInChapter0(harness)
        let before = Shown(harness.coordinator.snapshot)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let changed = Task { await coordinator.handleTextChange(.textChanged(bookID: Fixture.bookID)) }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: .milliseconds(50))
        await harness.coordinator.pause()
        await changed.value
        await harness.settle()
        let after = Shown(harness.coordinator.snapshot)
        #expect(after.sentence == nil)
        #expect(after.text == before.text)
        #expect(after.duration == before.duration)
        #expect(after.elapsed == before.elapsed)
    }

    // MARK: - Reads nobody waits for (finding 2)

    /// A change of pronunciations while paused reads nothing: nothing shown depends on it,
    /// and the play that follows reads the chapter. The queue kept ready for a resume does
    /// not read it either.
    @Test func aChangeOfPronunciationsWhilePausedReadsNothing() async throws {
        let harness = twoChapters()
        try await pausedInChapter0(harness)
        #expect(harness.coordinator.lifecycle.phase.isPausedReady)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        guard try await pronunciationsChange(harness) else { return }
        await harness.settle()
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
        #expect(harness.coordinator.lifecycle.phase.isPausedReady)
        try await expectNothingReads(harness)
        #expect(harness.text.leftChapterUrgencies.isEmpty)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.coordinator.snapshot.lastError == nil)

        // Nothing prepared under the old rules is said: the play reads the chapter anew.
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.book?.chapters[0] != nil)
        #expect(harness.coordinator.snapshot.state != .paused)
    }

    /// Paused within the keep-ready window, the queue is filled for an instant resume, but
    /// not across a chapter that is not held: a rule that holds the next chapter up would
    /// keep that read going for as long as the pause. The play reads it.
    @Test func theQueueKeptReadyWhilePausedReadsNoChapterAhead() async throws {
        let harness = twoChapters()
        let first = await harness.store(chapter: 0, [0..<3])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase.isPausedReady)
        #expect(harness.coordinator.book?.chapters[1] == nil)

        // The rest of chapter 0 arrives: the queue goes on to its end, and stops there.
        let chapter0 = await harness.chapter(0)
        let second = Fixture.piece(chapter0, sentences: 3..<6)
        harness.pieces.add(second)
        let audio = Fixture.audio(chapter0, stored: first + [second], revision: 2)
        harness.setAudio(audio)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        guard try await readsNothing(harness, { await coordinator.handleSchedulerEvent(.audio(audio)) }) else { return }
        await harness.settle()
        #expect(harness.queue.contains { $0.cloudRun?.plan.sentences.contains(5) == true })
        #expect(harness.coordinator.assembly.next.chapterIndex == 1)
        #expect(harness.coordinator.book?.chapters[1] == nil)
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.coordinator.snapshot.state == .paused)

        // Playing, the queue reads the chapter it has reached.
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.finishAndStartNext()
        #expect(harness.coordinator.book?.chapters[1] != nil)
    }

    /// The release check's finding: after Stop, and after the book is closed, a core stayed
    /// busy. Whatever read was under way or waited for when the Stop came (a Play's, of a
    /// chapter that a rule holds; or none, the Stop following the rule at once), nothing of
    /// playback waits for a chapter afterwards: not the Stop itself, which in the app puts
    /// the book at its reading progress, and not what comes later.
    @Test(arguments: Stop.allCases, [false, true])
    func nothingReadsAfterStopOrClose(_ stop: Stop, afterAPlay: Bool) async throws {
        let harness = twoChapters()
        try await pausedInChapter0(harness)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        guard try await pronunciationsChange(harness) else { return }
        let coordinator = harness.coordinator!
        var playing: Task<Void, Never>?
        if afterAPlay {
            playing = Task { _ = try? await coordinator.play() }
            try await waitFor { harness.text.heldChapterCalls == 1 }
            #expect(harness.text.heldChapterCalls == 1)
        }

        let stopped = try await readsNothing(harness) {
            switch stop {
            case .stop: await coordinator.stop()
            case .remoteStop: await coordinator.handle(.remoteCommand(.stop))
            case .stopListening: await coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .fullPlayer)
            case .closeBook: await coordinator.closeBook()
            }
        }
        await playing?.value
        await harness.settle()
        guard stopped else { return }
        #expect(harness.text.heldChapterCalls == 0)
        // The Stop is carried out and said: it does not wait for a chapter.
        #expect(harness.coordinator.gate.isIdle)
        #expect(harness.coordinator.readUnderWay == nil)
        if stop == .closeBook {
            #expect(harness.coordinator.snapshot.book == nil)
        } else {
            #expect(harness.coordinator.lifecycle.phase == .stopped)
        }
        try await expectNothingReads(harness)
        // The reader's rest on the book the app stopped, in a chapter that is not held and
        // is not where the playhead is: the chapter that did not come for the Play is not
        // asked for again (`booksHeldUp`). Only after the app's Stop following a Play: the
        // other stops keep the listening position, so the book does not follow the reader
        // at all, and with no Play nothing has said that the chapter does not come.
        if stop == .stopListening, afterAPlay {
            #expect(harness.coordinator.snapshot.hasListeningPosition == false)
            #expect(harness.coordinator.booksHeldUp == [Fixture.bookID])
            harness.coordinator.setReaderBook(Fixture.bookID)
            harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
            guard try await readsNothing(harness, { await coordinator.placeAtReadingPlace() }) else { return }
            #expect(harness.coordinator.playhead.chapterIndex == 0)
            harness.coordinator.setReaderBook(nil)
        } else if stop == .stop || stop == .remoteStop {
            // These keep the listening position: the reader's rest moves nothing and reads
            // nothing, wherever the reader is.
            #expect(harness.coordinator.snapshot.hasListeningPosition == true)
            harness.coordinator.setReaderBook(Fixture.bookID)
            harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
            guard try await readsNothing(harness, { await coordinator.placeAtReadingPlace() }) else { return }
            #expect(harness.text.leftChapterUrgencies.count == (afterAPlay ? 1 : 0))
            harness.coordinator.setReaderBook(nil)
        }
        // A change of pronunciations saved after the Stop reads nothing either.
        guard try await pronunciationsChange(harness) else { return }
        try await expectNothingReads(harness)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    /// The open book with no listening position sits where its next play starts (decision
    /// 68), which may need a chapter that is not held. While the reader shows the book the
    /// place is the reader's: the read is made with no sign and ends when the reader goes.
    /// A read that ended that way says nothing about the chapter (it may be merely slow):
    /// the reader that comes back is read for again, and the place is taken once the
    /// chapter comes.
    @Test func theReadForTheReadersPlaceEndsWhenTheReaderGoes() async throws {
        let harness = twoChapters(grace: .seconds(600))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        #expect(harness.coordinator.snapshot.hasListeningPosition == false)
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
        harness.text.holdChapters(ofBook: Fixture.bookID)

        harness.coordinator.setReaderBook(Fixture.bookID)
        let coordinator = harness.coordinator!
        let placing = Task { await coordinator.placeAtReadingPlace() }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        harness.coordinator.setReaderBook(nil)
        await placing.value
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.coordinator.playhead.chapterIndex == 0)
        #expect(harness.coordinator.snapshot.lastError == nil)

        #expect(harness.coordinator.booksHeldUp.isEmpty)

        // The reader comes back and rests again: its chapter is read for it again, and
        // that read ends with the reader too.
        harness.coordinator.setReaderBook(Fixture.bookID)
        let again = Task { await coordinator.placeAtReadingPlace() }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        #expect(harness.text.heldChapterCalls == 1)
        harness.coordinator.setReaderBook(nil)
        await again.value
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.text.leftChapterUrgencies.count == 2)
        #expect(harness.coordinator.playhead.chapterIndex == 0)

        // The chapter comes: the place is taken.
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        harness.coordinator.setReaderBook(Fixture.bookID)
        await harness.coordinator.placeAtReadingPlace()
        #expect(harness.coordinator.playhead == SentencePosition(chapterIndex: 1, sentenceIndex: 0))
    }

    /// A chapter that did not come for a Play (the Play gave way to a Pause) is not asked
    /// for again by the reader's rest while the rules stay: that is what tells a rule that
    /// does not end from a chapter that is merely not held. A play starts there by itself.
    @Test func aPlaceThatDidNotComeForAPlayIsNotReadAgainUntilAPlay() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        harness.coordinator.setReaderBook(Fixture.bookID)
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        // The play starts at the reader's place, in the chapter that does not come.
        let playing = Task { _ = try? await coordinator.play() }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: .milliseconds(50))
        await harness.coordinator.pause()
        await playing.value
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.coordinator.booksHeldUp == [Fixture.bookID])

        guard try await readsNothing(harness, { await coordinator.placeAtReadingPlace() }) else { return }
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.coordinator.playhead.chapterIndex == 0)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.playhead.chapterIndex == 1)
        #expect(harness.coordinator.booksHeldUp.isEmpty)
    }

    /// The app's Stop with no reader on the book, its reading progress in a chapter that is
    /// not held (read on in the reader, which was closed; then a rule that does not end):
    /// nobody waits for the place, so its chapter is waited for only for the grace. The Stop
    /// ends, nothing reads afterwards, and the chapter is not counted as one that does not
    /// come. The play that follows reads it without a limit and starts there.
    @Test func theStopsPlaceIsLetGoAfterItsGraceWithNoReader() async throws {
        let harness = twoChapters()
        try await pausedInChapter0(harness)
        await harness.coordinator.positionsWritten()
        harness.positions.setReading(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        guard try await pronunciationsChange(harness) else { return }
        let coordinator = harness.coordinator!
        guard try await readsNothing(harness, {
            await coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .fullPlayer)
        }) else { return }
        // Chapter 1 was asked for, and let go.
        #expect(harness.text.leftChapterUrgencies == [.interactive])
        #expect(harness.coordinator.gate.isIdle)
        #expect(harness.coordinator.readUnderWay == nil)
        #expect(harness.coordinator.lifecycle.phase == .stopped)
        #expect(harness.coordinator.booksHeldUp.isEmpty)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.coordinator.snapshot.lastError == nil)
        try await expectNothingReads(harness)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.playhead == SentencePosition(chapterIndex: 1, sentenceIndex: 0))
    }

    // MARK: - A chapter let go while nobody listened (review of the fix)

    /// Paused with the rest of the chapter queued and assembly in the next one, a change of
    /// pronunciations lets go of the chapters. The sleep timer set to the chapter's end
    /// then puts assembly back at that end without reading the chapter, not at its start:
    /// the play goes on, says nothing of the chapter twice, and ends at its end.
    @Test func theSleepTimerSetWhileItsChapterIsNotHeldDoesNotStartTheChapterOver() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.assembly.next.chapterIndex == 1)
        #expect(harness.queue.count == 2)

        await harness.coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID))
        await harness.settle()
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
        await harness.coordinator.setSleepTimer(.endOfChapter)
        await harness.settle()
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
        #expect(harness.coordinator.assembly.next == SentencePosition(chapterIndex: 0, sentenceIndex: 6))

        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.finishAndStartNext()
        #expect(harness.coordinator.assembly.next == SentencePosition(chapterIndex: 0, sentenceIndex: 6))
        #expect(harness.queue.count == 1)
        #expect(harness.queue.first?.cloudRun?.plan.sentences == [3, 4, 5])
        #expect(harness.highlighted == SentencePosition(chapterIndex: 0, sentenceIndex: 3))
        // The last item plays out: the timer pauses at the chapter's end.
        await harness.finishAndStartNext()
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        #expect(harness.coordinator.playhead == SentencePosition(chapterIndex: 1, sentenceIndex: 0))
    }

    /// A change of pronunciations during an interruption reads nothing (nobody listens),
    /// and playback that goes on by itself at the interruption's end reads the chapters in
    /// use first: the playhead never moves on in a chapter that is not held, where the
    /// players had no sentence and no times and no listening position was written.
    @Test func playbackThatResumesAfterAnInterruptionReadsTheChapterLetGoDuringIt() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0, atSeconds: 3)
        let before = harness.highlighted
        await harness.coordinator.handle(.interruptionBegan())
        await harness.settle()
        harness.text.holdChapters(ofBook: Fixture.bookID)
        guard try await pronunciationsChange(harness) else { return }
        #expect(harness.coordinator.book?.chapters.isEmpty == true)

        // The interruption ends and playback resumes: the chapter is waited for, with the
        // sign, as after a rule saved while listening.
        let coordinator = harness.coordinator!
        let resuming = Task { await coordinator.handle(.interruptionEnded(shouldResume: true)) }
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 0, isLong: true))
        #expect(harness.text.heldChapterCalls == 1)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await resuming.value
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.coordinator.book?.chapters[0] != nil)
        #expect(harness.coordinator.snapshot.chapterWait == nil)

        // On into the next sentences of the item: shown and written as ever.
        let item = try #require(harness.queue.first)
        let later = harness.startSeconds(of: item) + 9
        await harness.play(item: 0, atSeconds: later)
        await harness.advance(by: 9)
        let shown = harness.coordinator.snapshot
        #expect(harness.highlighted != nil)
        #expect(harness.highlighted != before)
        #expect(shown.sentenceText?.isEmpty == false)
        #expect(shown.chapterDurationSeconds != nil)
        #expect(shown.chapterElapsedSeconds > 0)
    }

    // MARK: - The place shown while its chapter is not held (second review of the fix)

    /// The times kept of the place are book time: a speed set while nothing is known of the
    /// chapter (the text changed and it did not come) and nothing plays leaves the chapter
    /// as long as it was shown and the place where it was, and the listening time left is
    /// the one at the new speed. (Kept in the listening seconds of the old speed, a chapter
    /// of 40:00 showed 80:00 at 2x.)
    @Test func aSpeedSetWhileTheChapterIsNotHeldKeepsTheTimesShown() async throws {
        let harness = twoChapters()
        try await pausedInChapter0(harness)
        await harness.coordinator.stop()
        await harness.settle()
        #expect(harness.queue.isEmpty)
        let before = harness.coordinator.snapshot
        let leftBefore = try #require(await harness.coordinator.listeningProgress()).chapterSecondsLeft
        #expect(before.chapterElapsedSeconds > 0)
        #expect((before.chapterDurationSeconds ?? 0) > before.chapterElapsedSeconds)
        #expect(leftBefore > 0)

        try await theTextChangesAndItsChapterDoesNotCome(harness)

        await harness.coordinator.setRate(before.audibleSpeed * 2)
        await harness.settle()
        let after = harness.coordinator.snapshot
        // The case: the chapter is still not held, and the speed is another.
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
        #expect(after.audibleSpeed == before.audibleSpeed * 2)
        #expect(after.chapterElapsedSeconds == before.chapterElapsedSeconds)
        #expect(after.chapterDurationSeconds == before.chapterDurationSeconds)
        let leftAfter = try #require(await harness.coordinator.listeningProgress()).chapterSecondsLeft
        #expect(abs(leftAfter - leftBefore / 2) < 1e-6)
    }

    /// The lyric line shown is kept too: with nothing known of the chapter the unit's length
    /// is not known, and the line went back to the sentence's first while the time stayed.
    @Test func theLyricLineShownIsKeptWhileItsChapterIsNotHeld() async throws {
        let long = "春天来了，河边的柳树发出新芽，孩子们在田野里奔跑，老人们坐在门口晒太阳。"
        let lines = LyricLines.split(long)
        #expect(lines.count == 3)
        let chapter = ChapterContent(
            title: "Chapter 0", text: long + Fixture.sentence(0, 1) + Fixture.sentence(0, 2), styleRuns: [])
        let harness = Harness(chapters: [chapter])
        _ = await harness.store(chapter: 0, [0..<3])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        // Into the sentence's second line (0.83 s to 1.83 s of its 2 s, after the piece's
        // 0.13 s of silence).
        await harness.play(item: 0, atSeconds: 0.13 + 1.2)
        await harness.advance(by: 1.2)
        #expect(harness.coordinator.snapshot.sentenceLine == lines[1])
        await harness.coordinator.pause()
        await harness.settle()
        // The keep-ready window ends: nothing is queued, so nothing playing says how long
        // the unit is.
        await harness.advance(by: 60)
        #expect(harness.coordinator.playingItem == nil)
        let before = harness.coordinator.snapshot
        #expect(before.sentenceLine == lines[1])

        harness.coordinator.chapterReadGrace = .milliseconds(20)
        try await theTextChangesAndItsChapterDoesNotCome(harness)
        let after = harness.coordinator.snapshot
        #expect(after.sentenceLine == lines[1])
        #expect(after.sentenceText == before.sentenceText)
        #expect(after.chapterElapsedSeconds == before.chapterElapsedSeconds)
        // Nothing is due in a line that is only kept.
        #expect(harness.coordinator.lyricLine()?.nextLineStart == nil)
    }

    /// A Play the system refused is tried again (`ActivationRetry`), and a change of
    /// pronunciations saved meanwhile reads nothing, since nobody listens then. The retry
    /// that starts playback reads the chapters in use first, waited for with the sign, as
    /// the end of an interruption does: what is queued does not play with the playhead in
    /// a chapter that is not held.
    @Test func aRefusedPlaysRetryReadsTheChapterLetGoWhileItWasRetried() async throws {
        let harness = twoChapters()
        try await pausedInChapter0(harness)
        harness.session.fail(with: .activationFailed(code: PlaybackCoordinator.cannotStartPlayingCode))
        let coordinator = harness.coordinator!
        let playing = Task { _ = try? await coordinator.play() }
        await harness.waitUntil { coordinator.activationRetry != nil }
        await harness.settle()
        #expect(coordinator.activationRetry?.purpose == .play)
        #expect(coordinator.snapshot.state == .paused)

        harness.text.holdChapters(ofBook: Fixture.bookID)
        guard try await pronunciationsChange(harness) else { return }
        #expect(coordinator.book?.chapters.isEmpty == true)

        harness.session.fail(with: nil)
        let retrying = Task { await harness.advance(by: 0.5) }
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 0, isLong: true))
        #expect(harness.text.heldChapterCalls == 1)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await retrying.value
        await playing.value
        await harness.settle()
        #expect(coordinator.activationRetry == nil)
        #expect(coordinator.lifecycle.phase == .playing)
        #expect(coordinator.book?.chapters[0] != nil)
        #expect(coordinator.snapshot.chapterWait == nil)
        #expect(harness.highlighted != nil)
    }

    /// A Play given while the place is read for the reader waits for that read: it is no
    /// longer the reader's alone, shows its wait, and does not end when the reader goes.
    @Test func aPlayGivenDuringTheReadForTheReaderWaitsForIt() async throws {
        let harness = twoChapters(grace: .seconds(600))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
        harness.coordinator.setReaderBook(Fixture.bookID)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let placing = Task { await coordinator.placeAtReadingPlace() }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        let playing = Task { _ = try? await coordinator.play() }
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 1, isLong: true))
        harness.coordinator.setReaderBook(nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.text.leftChapterUrgencies.isEmpty)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await placing.value
        await playing.value
        await harness.settle()
        #expect(harness.coordinator.playhead.chapterIndex == 1)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }
}
