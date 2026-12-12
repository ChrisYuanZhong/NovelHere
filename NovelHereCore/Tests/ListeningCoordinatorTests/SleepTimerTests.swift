import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// The sleep timer (PLAN 6.9: minutes, end of chapter, N chapters; fade-out) and the end of
/// the book (PLAN 6.11: fade out, stop, position kept at the end). A chapter end and the end
/// of the book come once the last item has played out: they stop at once, nothing is left
/// to fade.
@MainActor @Suite struct SleepTimerTests {
    /// Three chapters of two sentences, each chapter one stored piece.
    static func harness() async -> Harness {
        let harness = Harness(chapters: (0..<3).map { Fixture.chapter($0, paragraphs: [2]) })
        for chapter in 0..<3 { await harness.store(chapter: chapter, [0..<2]) }
        await harness.start()
        return harness
    }

    static let fadeOut = ScriptedRenderer.Call.setOutputGain(0, JoinPolicy.fadeOutSeconds)
    static let levelBack = ScriptedRenderer.Call.setOutputGain(1, 0)

    @Test func minutesFadeOutThenPause() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(15))
        #expect(harness.coordinator.snapshot.sleepTimer?.secondsLeft == 900)
        await harness.advance(to: 999)
        #expect(!harness.renderer.calls.contains(Self.fadeOut))
        harness.renderer.clearCalls()
        await harness.advance(to: 1_000)
        #expect(harness.renderer.calls == [Self.fadeOut])
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))

        await harness.advance(to: 1_000 + JoinPolicy.fadeOutSeconds)
        let calls = harness.renderer.calls
        let pause = try #require(calls.firstIndex(of: .pause))
        let back = try #require(calls.firstIndex(of: Self.levelBack))
        #expect(pause < back)
        #expect(harness.coordinator.snapshot.state == .paused)
        // The PLAN 7 pause: session and Now Playing kept, one task.
        #expect(harness.session.deactivations == 0)
        #expect(harness.tasks.held.count == 1)
    }

    /// The minutes run out during a call: the call's end does not start playback again.
    @Test func minutesThatRunOutDuringAnInterruptionKeepItsEndFromResuming() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(1))
        await harness.coordinator.handle(.interruptionBegan())
        await harness.advance(to: 200)
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    /// As built (PLAN 6.9, no owner decision yet): the minutes run on while paused, a resume
    /// keeps the same deadline, and minutes that run out while paused only end the timer;
    /// the next play has none.
    @Test func minutesRunOnWhilePausedAndRunningOutThenOnlyEndsTheTimer() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(15))
        await harness.advance(to: 200)
        await harness.coordinator.pause()
        await harness.advance(to: 700)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.snapshot.sleepTimer?.secondsLeft == 300)

        await harness.coordinator.pause()
        harness.renderer.clearCalls()
        await harness.advance(to: 1_000)
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        #expect(!harness.renderer.calls.contains(Self.fadeOut))
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.advance(by: 3_600)
        #expect(!harness.renderer.calls.contains(Self.fadeOut))
    }

    /// Minutes that run out while the app is suspended, paused: the timer's task wakes only
    /// with the event that woke the app (a play from the lock screen), which can reach the
    /// coordinator first. The time was up before that play, so the timer ends first and the
    /// play plays on, not faded out and paused at once.
    @Test func minutesThatRanOutUnseenDoNotFadeOutThePlayThatWokeTheApp() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(1))
        await harness.coordinator.pause()
        await harness.advance(to: 150)
        harness.renderer.clearCalls()
        // Suspended: the deadline passes with no due work done, and the play comes first.
        harness.clock.advance(to: 400)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        #expect(harness.renderer.calls.contains(.play))
        await harness.advance(by: JoinPolicy.fadeOutSeconds + 1)
        #expect(!harness.renderer.calls.contains(Self.fadeOut))
        #expect(!harness.renderer.calls.contains(.pause))
        #expect(harness.coordinator.snapshot.state != .paused)
    }

    /// The same inside a call: minutes that ran out unseen keep the call's end from resuming,
    /// as minutes that run out on time do.
    @Test func minutesThatRanOutUnseenDuringACallKeepItsEndFromResuming() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(1))
        await harness.coordinator.handle(.interruptionBegan())
        await harness.settle()
        harness.renderer.clearCalls()
        harness.clock.advance(to: 400)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
    }

    @Test func aCommandDuringTheFadeBringsTheLevelBack() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(1))
        await harness.advance(to: 160)
        harness.renderer.clearCalls()
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        #expect(harness.renderer.calls.first == Self.levelBack)
        await harness.advance(to: 170)
        #expect(!harness.renderer.calls.contains(.pause))
        #expect(harness.coordinator.snapshot.state != .paused)
    }

    @Test func theEndOfTheChapterStopsBeforeTheNextOne() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.queue.map(\.chapterIndex) == [0, 1, 2])
        await harness.coordinator.setSleepTimer(.endOfChapter)
        // What was queued past the chapter's end is dropped before it plays.
        #expect(harness.queue.map(\.chapterIndex) == [0])
        #expect(harness.coordinator.snapshot.sleepTimer?.chapterEndsLeft == 1)

        harness.renderer.clearCalls()
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.renderer.calls.first == .pause)
        #expect(!harness.renderer.calls.contains(Self.fadeOut))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        // A resume goes on with the next chapter.
        #expect(harness.highlighted == harness.sentence(1, 0))
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position == TextPosition(chapterIndex: 1, utf16Offset: 0))
    }

    /// End of Chapter set in the book's last chapter: the book ended, which counts as a
    /// Stop (decision 91), as it does with no timer: no longer the active progress, off the
    /// lock screen, its listening position gone.
    @Test func theTimersLastChapterBeingTheBooksEndsTheBook() async throws {
        let harness = await Self.harness()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.endOfChapter)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.playbackEvents.contains(.endOfBook))
        #expect(harness.coordinator.snapshot.state == .ended)
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.listening[Fixture.bookID] == nil)
    }

    /// After the end, a reader place left from before the reader closed is not where a play
    /// starts: the end puts the reading place where it wrote the reading progress, as a Stop
    /// does, and the reader's rests no longer move the finished book's last sentence.
    @Test func afterTheEndAnOldReaderPlaceIsForgotten() async throws {
        let harness = await Self.harness()
        let early = await harness.chapter(0)
        harness.coordinator.setReaderBook(Fixture.bookID)
        harness.coordinator.setReadingPlace(
            TextPosition(chapterIndex: 0, utf16Offset: early.sentences[1].sentence.range.lowerBound), bookID: Fixture.bookID)
        harness.coordinator.setReaderBook(nil)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 2.2)))
        await harness.advance(to: harness.coordinator.boundaryDeadline!)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .ended)
        #expect(harness.highlighted == harness.sentence(2, 1))
        await harness.coordinator.placeAtReadingPlace()
        #expect(harness.coordinator.snapshot.state == .ended)
        #expect(harness.highlighted == harness.sentence(2, 1))
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.chapterIndex == 2)
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
    }

    /// A reader showing the book at the end hands its place, as to the players' Stop over
    /// the reader: the text read back in an earlier chapter while the voice went on to the
    /// end is the reading progress written and where a play starts, not the last sentence.
    @Test func aReaderShowingTheBookKeepsItsPlaceAtTheEnd() async throws {
        let harness = await Self.harness()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        let early = await harness.chapter(0)
        let readerPlace = TextPosition(chapterIndex: 0, utf16Offset: early.sentences[1].sentence.range.lowerBound)
        harness.coordinator.setReaderBook(Fixture.bookID)
        harness.coordinator.setReadingPlace(readerPlace, bookID: Fixture.bookID)
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 2.2)))
        await harness.advance(to: harness.coordinator.boundaryDeadline!)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .ended)
        #expect(harness.highlighted == harness.sentence(2, 1))
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.listening[Fixture.bookID] == nil)
        #expect(harness.positions.clears.last?.reading?.position == readerPlace)
        #expect(harness.coordinator.readingPlace(of: Fixture.bookID) == readerPlace)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.chapterIndex == 0)
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
    }

    @Test func nChaptersCountTheChapterEndsPlayedThrough() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.chapters(2))
        #expect(harness.queue.map(\.chapterIndex) == [0, 1, 2])
        await harness.finishAndStartNext()
        #expect(harness.highlighted == harness.sentence(1, 0))
        #expect(harness.coordinator.snapshot.sleepTimer?.chapterEndsLeft == 1)
        // Nothing of chapter 2 is queued.
        #expect(harness.queue.map(\.chapterIndex) == [1])
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(!harness.renderer.calls.contains(Self.fadeOut))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(2, 0))
    }

    @Test func theEndOfTheBookStopsAndKeepsTheLastSentence() async throws {
        let harness = await Self.harness()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 2.2)))
        await harness.advance(to: harness.coordinator.boundaryDeadline!)
        #expect(harness.highlighted == harness.sentence(2, 1))
        harness.renderer.clearCalls()
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.playbackEvents.contains(.endOfBook))
        let calls = harness.renderer.calls
        #expect(!calls.contains(Self.fadeOut))
        let stop = try #require(calls.firstIndex(of: .stop))
        let pause = try #require(calls.firstIndex(of: .pause))
        #expect(stop < pause)
        #expect(harness.coordinator.snapshot.state == .ended)
        #expect(harness.highlighted == harness.sentence(2, 1))
        #expect(harness.session.deactivations == 0)
        // Its listening is no longer the active progress (decision 91): off the lock screen.
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        #expect(harness.nowPlaying.clearCount == 1)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.active == nil)
        let chapter = await harness.chapter(2)
        let last = TextPosition(chapterIndex: 2, utf16Offset: chapter.sentences[1].sentence.range.lowerBound)
        #expect(harness.positions.saves.last?.position == last)
        // The end counts as a Stop (decision 91): the listening position goes, the reading
        // progress is written where listening ended.
        #expect(harness.positions.listening[Fixture.bookID] == nil)
        #expect(harness.positions.clears.last?.reading?.position == last)
        #expect(!harness.coordinator.snapshot.hasListeningPosition)

        // Play at the end plays the last sentence again, the active progress again.
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
    }

    @Test func aTimerCanBeCanceled() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(1))
        await harness.coordinator.setSleepTimer(nil)
        await harness.advance(to: 200)
        #expect(!harness.renderer.calls.contains(Self.fadeOut))
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
    }
}
