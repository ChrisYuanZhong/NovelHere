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
/// to fade. Count Only Listening Time (decision 119): the minutes count down only while
/// audio plays out.
@MainActor @Suite struct SleepTimerTests {
    /// Three chapters of two sentences, each chapter one stored piece.
    static func harness(preferences: ListeningPreferences = ListeningPreferences()) async -> Harness {
        let harness = Harness(chapters: (0..<3).map { Fixture.chapter($0, paragraphs: [2]) }, preferences: preferences)
        for chapter in 0..<3 { await harness.store(chapter: chapter, [0..<2]) }
        await harness.start()
        return harness
    }

    static let fadeOut = ScriptedRenderer.Call.setOutputGain(0, JoinPolicy.fadeOutSeconds)
    static let levelBack = ScriptedRenderer.Call.setOutputGain(1, 0)
    /// Count Only Listening Time on (decision 119).
    static let listeningOnly = ListeningPreferences(sleepTimerCountsListeningOnly: true)

    /// A minutes timer's status: `left` seconds, counting or held.
    static func minutes(_ minutes: Int, left: TimeInterval, counting: Bool) -> SleepTimerStatus {
        SleepTimerStatus(setting: .minutes(minutes), secondsLeft: left, isCounting: counting)
    }

    /// Both paths of the reader's Read from Here action must keep the original countdown.
    @Test(arguments: [false, true], [false, true])
    func readFromHerePreservesRemainingMinutes(otherBook: Bool, listeningOnly: Bool) async throws {
        var preferences = ListeningPreferences(playsWithOtherApps: true)
        preferences.sleepTimerCountsListeningOnly = listeningOnly
        let harness = await Self.harness(preferences: preferences)
        harness.session.setOtherAudio(.primary)
        let other = "second book"
        harness.text.add(bookID: other, metadata: BookMetadata(title: "Book", author: nil, language: "zh-CN"),
                         chapters: [Fixture.chapter(0, paragraphs: [2])])
        let chapter = try await harness.text.chapter(bookID: other, index: 0)
        let piece = Fixture.piece(chapter, sentences: 0..<2)
        harness.pieces.add(piece)
        harness.setAudio(Fixture.audio(chapter, stored: [piece]))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(20))
        await harness.advance(by: 180)
        if otherBook {
            let target = TextPosition(chapterIndex: 0, utf16Offset: 0)
            _ = try await harness.coordinator.play(bookID: other, at: .text(target))
        } else {
            try await harness.coordinator.seek(to: TextPosition(chapterIndex: 1, utf16Offset: 0))
            _ = try await harness.coordinator.play()
        }
        try #require(!harness.queue.isEmpty)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.activeBookID == (otherBook ? other : Fixture.bookID))
        #expect(harness.coordinator.snapshot.sleepTimer?.secondsLeft == 1020)
        await harness.coordinator.handle(.enteredBackground)
        await harness.advance(by: 1020)
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        await harness.advance(by: JoinPolicy.fadeOutSeconds + 0.01)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
    }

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

    /// Count Only Listening Time off, the default (decision 119; PLAN 6.9 as built before
    /// it): the minutes run on while paused, a resume keeps the same deadline, and minutes
    /// that run out while paused only end the timer; the next play has none.
    @Test func minutesRunOnWhilePausedAndRunningOutThenOnlyEndsTheTimer() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(15))
        await harness.advance(to: 200)
        await harness.coordinator.pause()
        await harness.advance(to: 700)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 300, counting: true))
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

    /// Either way Count Only Listening Time is set (decision 119): it is the minutes'.
    @Test(arguments: [false, true])
    func theEndOfTheChapterStopsBeforeTheNextOne(listeningOnly: Bool) async throws {
        let harness = await Self.harness(preferences: listeningOnly ? Self.listeningOnly : ListeningPreferences())
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.queue.map(\.chapterIndex) == [0, 1, 2])
        await harness.coordinator.setSleepTimer(.endOfChapter)
        // What was queued past the chapter's end is dropped before it plays.
        #expect(harness.queue.map(\.chapterIndex) == [0])
        #expect(harness.coordinator.snapshot.sleepTimer == SleepTimerStatus(setting: .endOfChapter, chapterEndsLeft: 1))
        // A pause and a resume leave it as it is.
        await harness.coordinator.pause()
        await harness.advance(by: 10)
        #expect(harness.coordinator.snapshot.sleepTimer == SleepTimerStatus(setting: .endOfChapter, chapterEndsLeft: 1))
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.map(\.chapterIndex) == [0])
        #expect(harness.coordinator.snapshot.sleepTimer == SleepTimerStatus(setting: .endOfChapter, chapterEndsLeft: 1))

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

    @Test(arguments: [false, true])
    func nChaptersCountTheChapterEndsPlayedThrough(listeningOnly: Bool) async throws {
        let harness = await Self.harness(preferences: listeningOnly ? Self.listeningOnly : ListeningPreferences())
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.chapters(2))
        #expect(harness.coordinator.snapshot.sleepTimer?.isCounting == true)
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

    // MARK: - Count Only Listening Time (decision 119)

    /// A pause holds the time left, however long it lasts; the next audio heard counts on
    /// from there, and the minutes run out with the fade as before.
    @Test func listeningTimeOnlyHoldsTheMinutesWhilePausedAndAPlayGoesOn() async throws {
        let harness = await Self.harness(preferences: Self.listeningOnly)
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(15))
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 900, counting: true))
        await harness.advance(to: 300)
        await harness.coordinator.pause()
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 700, counting: false))
        await harness.advance(to: 5_000)
        #expect(!harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 700, counting: false))

        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 700, counting: true))
        harness.renderer.clearCalls()
        await harness.advance(by: 699)
        #expect(!harness.renderer.calls.contains(Self.fadeOut))
        await harness.advance(by: 1)
        #expect(harness.renderer.calls.contains(Self.fadeOut))
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        await harness.advance(by: JoinPolicy.fadeOutSeconds)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.renderer.calls.last == Self.levelBack)
    }

    /// A call holds the time left and its end, resuming, counts on; so does the remote stop
    /// (lock screen, Audiobook Stop) until the next play is heard.
    @Test func listeningTimeOnlyHoldsThroughACallAndTheRemoteStop() async throws {
        let harness = await Self.harness(preferences: Self.listeningOnly)
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(5))
        await harness.advance(to: 160)
        await harness.coordinator.handle(.interruptionBegan())
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 240, counting: false))
        await harness.advance(by: 600)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 240, counting: false))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.queue.first?.hasStarted == true)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 240, counting: true))

        await harness.advance(by: 40)
        await harness.coordinator.handle(.remoteCommand(.stop))
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 200, counting: false))
        await harness.advance(by: 1_000)
        #expect(!harness.lifecycleEvents.contains(.sleepTimerFired))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 200, counting: true))
    }

    /// Set while nothing plays (from the player, Siri or the Home Screen): the whole length
    /// waits for the first audio heard, also while a play loads.
    @Test func listeningTimeOnlyWaitsForTheFirstAudio() async throws {
        let harness = await Self.harness(preferences: Self.listeningOnly)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        await harness.coordinator.setSleepTimer(.minutes(5))
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 300, counting: false))
        await harness.advance(by: 60)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.hasStarted == false)
        await harness.advance(by: 2)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 300, counting: false))
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 300, counting: true))
        await harness.advance(by: 10)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 290, counting: true))
    }

    /// A stall holds the time left: nothing is heard; its recovery counts on.
    @Test func listeningTimeOnlyHoldsThroughAStall() async throws {
        let harness = await Self.harness(
            preferences: ListeningPreferences(localVoiceGrace: .never, sleepTimerCountsListeningOnly: true))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(5))
        await harness.advance(to: 110)
        let item = harness.queue[0].id
        await harness.deliver(.stalled(item))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 290, counting: false))
        await harness.advance(by: 100)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 290, counting: false))
        await harness.deliver(.recovered(item))
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 290, counting: true))
    }

    /// The buffer running out holds the time left while NovelHere waits for the network; the
    /// first audio that arrives and is heard counts on.
    @Test func listeningTimeOnlyHoldsWhileWaitingForTheNetwork() async throws {
        let harness = Harness(preferences: ListeningPreferences(localVoiceGrace: .never, sleepTimerCountsListeningOnly: true))
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(5))
        await harness.advance(to: 110)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 290, counting: false))
        await harness.advance(by: 1_000)
        #expect(!harness.lifecycleEvents.contains(.sleepTimerFired))

        let chapter = await harness.chapter(0)
        let more = Fixture.piece(chapter, sentences: 2..<6)
        harness.pieces.add(more)
        await harness.publish(Fixture.audio(chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), more], revision: 2))
        #expect(harness.queue.first?.hasStarted == false)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 290, counting: false))
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 290, counting: true))
    }

    /// The end of the book holds the time left; a play from the end counts on from there.
    @Test func listeningTimeOnlyHoldsAtTheEndOfTheBook() async throws {
        let harness = await Self.harness(preferences: Self.listeningOnly)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(5))
        await harness.advance(by: 2)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .ended)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 298, counting: false))
        await harness.advance(by: 10_000)
        #expect(!harness.lifecycleEvents.contains(.sleepTimerFired))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(5, left: 298, counting: true))
    }

    /// Turned on while a timer runs paused, the time left stands still at what it was;
    /// turned off, it runs on from there. While audio plays, turning it changes nothing.
    @Test func turningTheSettingWhileATimerRunsKeepsItsTimeLeft() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(15))
        await harness.advance(to: 200)
        await harness.coordinator.pause()
        await harness.advance(to: 300)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 700, counting: true))
        await harness.coordinator.apply(Self.listeningOnly)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 700, counting: false))
        await harness.advance(to: 2_000)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 700, counting: false))
        await harness.coordinator.apply(ListeningPreferences())
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 700, counting: true))
        await harness.advance(by: 699)
        #expect(harness.coordinator.snapshot.sleepTimer == Self.minutes(15, left: 1, counting: true))
        await harness.advance(by: 1)
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        #expect(harness.coordinator.snapshot.state == .paused)

        let playing = await Self.harness()
        _ = try await playing.openAndPlay()
        await playing.play(item: 0)
        await playing.coordinator.setSleepTimer(.minutes(15))
        await playing.advance(to: 150)
        await playing.coordinator.apply(Self.listeningOnly)
        #expect(playing.coordinator.sleepTimer?.deadline == 1_000)
        await playing.coordinator.apply(ListeningPreferences())
        #expect(playing.coordinator.sleepTimer?.deadline == 1_000)
    }

    /// Turned off while held and paused, the timer counts on to a new deadline, and that
    /// deadline is armed: nothing else changes the demand then, so no other path arms it, and
    /// the countdown would reach 0:00 with the timer ending only at the next command.
    @Test func turningTheSettingOffWhileHeldArmsTheNewDeadline() async throws {
        let harness = await Self.harness(preferences: Self.listeningOnly)
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(1))
        await harness.advance(by: 30)
        await harness.coordinator.pause()
        await harness.advance(by: 100)
        await harness.coordinator.apply(ListeningPreferences())
        let deadline = try #require(harness.coordinator.sleepTimer?.deadline)
        #expect(deadline == harness.clock.now() + 30)
        #expect(harness.coordinator.armedDeadline.map { $0 <= deadline } == true)
    }

    /// Time that is up just as audio stops (its deadline passed before the timer's task
    /// ran) runs out then, the fade while the stalled renderer plays, rather than waiting
    /// held at zero for the next audio to fade out at once.
    @Test func minutesUpAsAudioStopsRunOutThenRatherThanWaitAtZero() async throws {
        let harness = await Self.harness(preferences: Self.listeningOnly)
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(1))
        harness.renderer.clearCalls()
        // The deadline passes with no due work done, and the stall comes first.
        harness.clock.advance(to: 170)
        await harness.deliver(.stalled(harness.queue[0].id))
        #expect(harness.lifecycleEvents.contains(.sleepTimerFired))
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        #expect(harness.renderer.calls.contains(Self.fadeOut))
        await harness.advance(by: JoinPolicy.fadeOutSeconds)
        #expect(harness.coordinator.snapshot.state == .paused)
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
