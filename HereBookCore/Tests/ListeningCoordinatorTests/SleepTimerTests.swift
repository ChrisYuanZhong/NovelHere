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
        #expect(harness.nowPlaying.clearCount == 0)
        await harness.coordinator.positionWriter.flushed()
        let chapter = await harness.chapter(2)
        #expect(harness.positions.saves.last?.position == TextPosition(chapterIndex: 2, utf16Offset: chapter.sentences[1].sentence.range.lowerBound))

        // Play at the end plays the last sentence again.
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
    }

    @Test func aTimerCanBeCancelled() async throws {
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
