import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Which chapter reads say that they wait (`NowPlayingSnapshot.chapterWait`, decision 121,
/// the release check's finding): the ones the listener waits to hear something from. An
/// open, a play, a seek and a track step do, and so does playback that reaches a chapter
/// while playing, the next one or the chapters read again after a rule change. The reads
/// nobody waits to hear anything from do not: the chapters read again after a change of
/// the text while paused, and the next chapter the sleep timer looks at once it has paused
/// at a chapter's end. A paused player would else say "Loading" and then "Applying
/// replacements…" with nobody waiting for anything. Such a read does say so from the
/// moment a Play is given that has to wait for it, unless the command is about another
/// book. (The reads that are not made at all while nobody waits, a change of
/// pronunciations and the queue kept ready while paused: `UnwaitedChapterReadTests`.)
/// (The open's sign: `ChapterWaitTests.aWaitForAChapterIsPublished`.)
@MainActor @Suite(.timeLimit(.minutes(1))) struct ChapterWaitSignTests {
    /// Two chapters of six sentences; the sign comes after 20 ms and is long after 150.
    private func twoChapters(grace: Duration = .seconds(600)) -> Harness {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3, 3])])
        harness.coordinator.chapterReadGrace = grace
        harness.coordinator.chapterWaitShownAfter = .milliseconds(20)
        harness.coordinator.chapterWaitLongAfter = .milliseconds(150)
        return harness
    }

    /// Whether any snapshot from now until the task is canceled says a chapter is waited for.
    private func watchingForASign(_ harness: Harness) -> Task<Bool, Never> {
        let coordinator = harness.coordinator!
        return Task {
            for await snapshot in coordinator.snapshots() where snapshot.chapterWait != nil { return true }
            return false
        }
    }

    /// Many times the delay of the long sign, with a read held all the while: no sign came.
    private func expectNoSign(_ harness: Harness, _ watch: Task<Bool, Never>) async throws {
        #expect(harness.text.heldChapterCalls == 1)
        try await Task.sleep(for: .milliseconds(500))
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        watch.cancel()
        #expect(await watch.value == false)
    }

    /// Waits for the long sign and returns it (nil when none came in ten seconds).
    private func longSign(_ harness: Harness) async throws -> ChapterWait? {
        for _ in 0..<5_000 where harness.coordinator.snapshot.chapterWait?.isLong != true {
            try await Task.sleep(for: .milliseconds(2))
        }
        return harness.coordinator.snapshot.chapterWait
    }

    /// The first half of chapter 0 is stored and its first item plays; chapter 1 is not
    /// read yet. Returns what is stored.
    private func playingTheFirstHalf(_ harness: Harness) async throws -> [PieceRecord] {
        let first = await harness.store(chapter: 0, [0..<3])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        #expect(harness.coordinator.book?.chapters[1] == nil)
        return first
    }

    /// The rest of chapter 0 arrives (a scheduler event, not a command): the queue goes on
    /// into chapter 1, which does not come. Returns the event's task.
    private func theRestArrives(_ harness: Harness, after first: [PieceRecord]) async -> Task<Void, Never> {
        let chapter0 = await harness.chapter(0)
        let second = Fixture.piece(chapter0, sentences: 3..<6)
        harness.pieces.add(second)
        let audio = Fixture.audio(chapter0, stored: first + [second], revision: 2)
        harness.setAudio(audio)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let event = Task { await coordinator.handleSchedulerEvent(.audio(audio)) }
        await harness.waitUntil { harness.text.heldChapterCalls == 1 }
        return event
    }

    // MARK: - Nobody waits: no sign

    /// Chapter 0 is stored whole and its first item plays, or is paused; then a rule is
    /// saved (pronunciations, or the text when `textChanged`) and the read of chapter 0
    /// again does not come. Returns the change's task.
    private func aRuleIsSaved(_ harness: Harness, playing: Bool, textChanged: Bool) async throws -> Task<Void, Never> {
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        if !playing { await harness.coordinator.pause() }
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == (playing ? .playing : .paused))
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let change: BookTextChange = textChanged ? .textChanged(bookID: Fixture.bookID) : .rulesChanged(bookID: Fixture.bookID)
        let changed = Task { await coordinator.handleTextChange(change) }
        await harness.waitUntil { harness.text.heldChapterCalls == 1 }
        return changed
    }

    /// A text replacement saved while paused: the chapters in use are read again, since what
    /// the players show is the text that changed, without a sign.
    @Test func aTextChangeWhilePausedReadsItsChaptersAgainWithoutASign() async throws {
        let harness = twoChapters()
        let changed = try await aRuleIsSaved(harness, playing: false, textChanged: true)
        // Watched from here: the open and the play before it show their own waits.
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        let watch = watchingForASign(harness)
        try await expectNoSign(harness, watch)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await changed.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    /// End of Chapter with the next chapter held up. Returns the task of the renderer event
    /// that ends the timer's chapter, once the timer's read of the next one waits.
    private func theSleepTimersChapterEnds(_ harness: Harness) async throws -> Task<Void, Never> {
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.coordinator.setSleepTimer(.endOfChapter)
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        #expect(harness.queue.map(\.chapterIndex) == [0])
        #expect(harness.coordinator.book?.chapters[1] == nil)
        #expect(harness.coordinator.snapshot.state == .playing)

        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let ended = harness.queue[0].id
        let event = Task { await coordinator.handleRendererEvent(.finished(ended)) }
        await harness.waitUntil { harness.text.heldChapterCalls == 1 }
        return event
    }

    /// End of Chapter (the release check's finding): when the chapter has played out, the
    /// timer pauses first and only then reads the next chapter, to save where a resume goes
    /// on. With a rule that does not end the players say Paused, not Playing over silence,
    /// and no wait is said: nobody waits to hear anything.
    @Test func theSleepTimerPausesBeforeItLooksAtTheNextChapter() async throws {
        let harness = twoChapters()
        let event = try await theSleepTimersChapterEnds(harness)
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        let watch = watchingForASign(harness)
        try await expectNoSign(harness, watch)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted?.chapterIndex == 0)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await event.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == SentencePosition(chapterIndex: 1, sentenceIndex: 0))
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        await harness.coordinator.positionsWritten()
        #expect(harness.positions.listening[Fixture.bookID]?.position == TextPosition(chapterIndex: 1, utf16Offset: 0))
    }

    /// A Play given while the timer still reads the next chapter takes the gate from that
    /// read: the playhead stayed on the chapter's last sentence, and the play goes on with
    /// the next chapter all the same.
    @Test func aPlayDuringTheSleepTimersLookGoesOnWithTheNextChapter() async throws {
        let harness = twoChapters(grace: .milliseconds(20))
        let event = try await theSleepTimersChapterEnds(harness)
        let coordinator = harness.coordinator!
        let playing = Task { _ = try? await coordinator.play() }
        await event.value
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 1, isLong: true))

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await playing.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.state != .paused)
        #expect(harness.coordinator.assembly.next.chapterIndex == 1)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }

    // MARK: - The listener waits: the sign

    /// While playing, the queue reaches a chapter that does not come: what is queued plays
    /// out and then there is silence, so the wait is said.
    @Test func theNextChapterWhilePlayingShowsTheWait() async throws {
        let harness = twoChapters()
        let first = try await playingTheFirstHalf(harness)
        #expect(harness.coordinator.snapshot.state == .playing)

        let event = await theRestArrives(harness, after: first)
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 1, isLong: true))
        #expect(harness.coordinator.snapshot.state == .playing)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await event.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }

    /// A rule saved while listening that does not end (the review's finding): the read of
    /// the chapters again holds the coordinator's work up, so what is queued plays out and
    /// nothing follows it. The state stays "playing" all the while, and the wait is said,
    /// or the silence would have no word.
    @Test(arguments: [false, true])
    func aRuleChangeWhilePlayingShowsTheWait(textChanged: Bool) async throws {
        let harness = twoChapters()
        let changed = try await aRuleIsSaved(harness, playing: true, textChanged: textChanged)
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 0, isLong: true))
        #expect(harness.coordinator.snapshot.state == .playing)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await changed.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    enum SilentRead: CaseIterable {
        case textChange, sleepTimer
    }

    /// A read nobody waited for is under way (a text replacement saved while paused, or the
    /// sleep timer's look at the next chapter) when the listener gives a Play. The play waits at
    /// the gate for that read, which does not give way yet (the grace here is long): the
    /// read's wait is said from the tap on, though it began without a sign (the review's
    /// finding: the tap looked as if it did nothing until the read gave way).
    @Test(arguments: SilentRead.allCases, Start.allCases)
    func aPlayGivenDuringAReadNobodyWaitedForShowsTheWait(_ read: SilentRead, _ start: Start) async throws {
        let harness = twoChapters()
        let work: Task<Void, Never>
        let chapter: Int
        switch read {
        case .textChange:
            work = try await aRuleIsSaved(harness, playing: false, textChanged: true)
            chapter = 0
        case .sleepTimer:
            work = try await theSleepTimersChapterEnds(harness)
            chapter = 1
        }
        // Watched from here: the open and the play before show their own waits.
        let watch = watchingForASign(harness)
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.coordinator.snapshot.chapterWait == nil)

        let coordinator = harness.coordinator!
        let playing = Task {
            switch start {
            case .play: _ = try? await coordinator.play()
            case .toggle: try? await coordinator.togglePlayPause()
            case .remotePlay: await coordinator.handle(.remoteCommand(.play))
            case .remoteToggle: await coordinator.handle(.remoteCommand(.togglePlayPause))
            }
        }
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: chapter, isLong: true))
        // Still the read of before: the play has not had its turn.
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.coordinator.snapshot.state == .paused)
        watch.cancel()
        #expect(await watch.value == true)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await work.value
        await playing.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.state != .paused)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }

    /// The open of another book given during such a read does not wait for a chapter of
    /// this one (the release check's finding: the players said they waited for a chapter of
    /// the book being left): no sign, and the other book opens when the read has ended.
    @Test func theOpenOfAnotherBookDuringAReadNobodyWaitedForShowsNoWait() async throws {
        let harness = twoChapters()
        harness.text.add(
            bookID: "other", metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [2])])
        let changed = try await aRuleIsSaved(harness, playing: false, textChanged: true)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        let watch = watchingForASign(harness)
        let coordinator = harness.coordinator!
        let opening = Task { try? await coordinator.open(bookID: "other", at: .bookStart) }
        try await expectNoSign(harness, watch)
        #expect(harness.coordinator.book?.bookID == Fixture.bookID)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await changed.value
        await opening.value
        await harness.settle()
        #expect(harness.coordinator.book?.bookID == "other")
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }

    /// The sign once shown is not taken back between the read that gave way to the Play and
    /// the Play's own read of the chapter (the release check's finding: "Paused" and the
    /// error from before showed between "Applying replacements…" and playing). Every
    /// snapshot from the first sign until playback plays says that a chapter is waited for,
    /// and none does afterwards.
    @Test func theSignStaysFromTheTapUntilTheCommandIsCarriedOut() async throws {
        let harness = twoChapters(grace: .milliseconds(40))
        let changed = try await aRuleIsSaved(harness, playing: false, textChanged: true)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        let coordinator = harness.coordinator!
        // Whether a snapshot without the sign came between the first sign and playing.
        // Every snapshot is looked at (`everySnapshot`): `snapshots()` keeps only the
        // newest for a reader that is behind, and a brief one would be merged away.
        let every = coordinator.everySnapshot()
        let watch = Task { () -> Bool in
            var signed = false
            for await snapshot in every {
                if snapshot.chapterWait != nil { signed = true }
                if signed, snapshot.chapterWait == nil, snapshot.state == .paused { return true }
            }
            return false
        }
        let playing = Task { _ = try? await coordinator.play() }
        // The rule change's read gives way to the play, whose own read of the chapter waits.
        await changed.value
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 0, isLong: true))
        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.text.heldChapterCalls == 1)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await playing.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.state != .paused)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.coordinator.chapterWait == nil)
        try await Task.sleep(for: .milliseconds(50))
        watch.cancel()
        #expect(await watch.value == false)
    }

    /// A command that gives way while its chapter is waited for leaves no sign either: the
    /// Stop that takes the gate from the Play's read ends the wait with the Play.
    @Test func aCommandThatGaveWayLeavesNoSign() async throws {
        let harness = twoChapters(grace: .milliseconds(20))
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        await harness.coordinator.pause()
        await harness.settle()
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        // Read by nobody while paused (`UnwaitedChapterReadTests`): in a task, so that a
        // read of it would not hold this test.
        let changed = Task { await coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID)) }
        try await Task.sleep(for: .milliseconds(50))
        let playing = Task { () -> PlaybackError? in
            do throws(PlaybackError) {
                _ = try await coordinator.play()
                return nil
            } catch {
                return error
            }
        }
        #expect(try await longSign(harness) != nil)
        await harness.coordinator.stop()
        await changed.value
        #expect(await playing.value == .gaveWay)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.coordinator.chapterWait == nil)
        #expect(harness.coordinator.listenerCommands.isEmpty)
        #expect(harness.coordinator.listenerCommandsEnded.isEmpty)
    }

    /// A Pause given during such a read is no wait to hear anything: no sign for it.
    @Test func aPauseGivenDuringAReadNobodyWaitedForShowsNoWait() async throws {
        let harness = twoChapters()
        let changed = try await aRuleIsSaved(harness, playing: false, textChanged: true)
        // Watched from here: the open and the play before it show their own waits.
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        let watch = watchingForASign(harness)
        let coordinator = harness.coordinator!
        let pausing = Task { await coordinator.pause() }
        try await expectNoSign(harness, watch)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await changed.value
        await pausing.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }

    /// A rule saved while playing with two chapters in use, neither of which comes. A Pause
    /// takes the gate from the first read; the second chapter is not read in its way for a
    /// grace of its own (the review's finding: each chapter in use held a command up).
    @Test func aRuleChangeThatGaveWayReadsNoFurtherChapterAheadOfTheCommand() async throws {
        let harness = twoChapters(grace: .milliseconds(20))
        let first = try await playingTheFirstHalf(harness)
        let event = await theRestArrives(harness, after: first)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await event.value
        await harness.settle()
        #expect(harness.coordinator.chaptersInUse == [0, 1])

        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let changed = Task { await coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID)) }
        await harness.waitUntil { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: .milliseconds(50))
        await harness.coordinator.pause()
        await changed.value
        // One read was asked for and left when it was canceled; no second one was made.
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
    }

    enum Move: CaseIterable {
        case seekToAPlace, nextChapter
    }

    /// Paused, the listener moves to a chapter that does not come (a tap on a sentence, a
    /// step by a chapter): the playhead stays until it does, and the wait is said.
    @Test(arguments: Move.allCases) func aMoveToAnotherChapterShowsTheWait(_ move: Move) async throws {
        let harness = twoChapters()
        _ = try await playingTheFirstHalf(harness)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.book?.chapters[1] == nil)

        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let moving = Task {
            switch move {
            case .seekToAPlace: try? await coordinator.seek(to: TextPosition(chapterIndex: 1, utf16Offset: 0))
            case .nextChapter: try? await coordinator.seek(SeekRequest(amount: 1, unit: .chapter, direction: .forward))
            }
        }
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 1, isLong: true))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted?.chapterIndex == 0)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await moving.value
        await harness.settle()
        #expect(harness.highlighted?.chapterIndex == 1)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }

    enum Start: CaseIterable {
        case play, toggle, remotePlay, remoteToggle
    }

    /// A change of pronunciations saved while paused leaves the playhead's chapter unread:
    /// nobody waits for it. The Play that follows reads it, from the app or from the lock
    /// screen: that wait is said.
    @Test(arguments: Start.allCases) func aPlayThatReadsItsChapterShowsTheWait(_ start: Start) async throws {
        let harness = twoChapters(grace: .milliseconds(20))
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        await harness.coordinator.pause()
        await harness.settle()
        let watch = watchingForASign(harness)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let changed = Task { await coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.text.heldChapterCalls == 0)
        // Were it read, a Pause would take the gate from that read.
        await harness.coordinator.pause()
        await changed.value
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
        watch.cancel()
        #expect(await watch.value == false)

        let playing = Task {
            switch start {
            case .play: _ = try? await coordinator.play()
            case .toggle: try? await coordinator.togglePlayPause()
            case .remotePlay: await coordinator.handle(.remoteCommand(.play))
            case .remoteToggle: await coordinator.handle(.remoteCommand(.togglePlayPause))
            }
        }
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 0, isLong: true))
        #expect(harness.coordinator.snapshot.state == .paused)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await playing.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
    }
}
