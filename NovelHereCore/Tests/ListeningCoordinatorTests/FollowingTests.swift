import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Following the renderer (PLAN 6.11): highlight at the piece's sentence boundaries, a
/// position write at each, resume at the same sentence; and how items are assembled from
/// stored pieces (PLAN 6.4, 6.9, 6.11).
@MainActor @Suite struct FollowingTests {
    /// Sentence starts of the default fixture piece: 0.13 s, then every 2 s.
    static func start(_ entry: Int) -> TimeInterval { 0.13 + Double(entry) * 2 }

    @Test func theHighlightFollowsTheBoundariesOfThePiece() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.highlighted == harness.sentence(0, 0))
        // The next boundary is due 2.13 s on, at 1x: that is when the position is read.
        #expect(harness.coordinator.boundaryDeadline == 100 + Self.start(1))

        let item = harness.queue[0].id
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(1) + 0.02)))
        await harness.advance(to: 100 + Self.start(1))
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.scheduler.lastDemand?.playhead == harness.sentence(0, 1))
        // Ordinary progress keeps the seek generation.
        #expect(harness.scheduler.lastDemand?.seekGeneration == 1)

        // The timer fired a little early: the position is read again when it is due.
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(2) - 0.5)))
        await harness.advance(to: 100 + Self.start(2))
        #expect(harness.highlighted == harness.sentence(0, 1))
        let deadline = try #require(harness.coordinator.boundaryDeadline)
        #expect(abs(deadline - (100 + Self.start(2) + 0.5)) < 1e-9)
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(2))))
        await harness.advance(to: deadline)
        #expect(harness.highlighted == harness.sentence(0, 2))
        // The last sentence of the item: its end is the next item's `started`.
        #expect(harness.coordinator.boundaryDeadline == nil)

        await harness.finishAndStartNext()
        #expect(harness.highlighted == harness.sentence(0, 3))
    }

    /// PLAN 6.2: the scheduler buys the second piece 3 s after the start and grows the
    /// ahead target with the time stayed, which it hears through the demand only. Inside a
    /// sentence the demand is sent again every second until the ramp is over (75 s).
    @Test func theTimeStayedReachesTheSchedulerInsideASentence() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        harness.scheduler.clear()

        await harness.advance(by: 1)
        let demand = try #require(harness.scheduler.lastDemand)
        #expect(demand.playhead == harness.sentence(0, 0))
        #expect(abs(demand.stayedSeconds - 1) < 1e-9)
        #expect(harness.coordinator.stayRefreshDeadline == harness.clock.now() + 1)

        // Past the ramp only boundaries and commands send it.
        for _ in 0..<76 { await harness.advance(by: 1) }
        #expect(harness.coordinator.stayRefreshDeadline == nil)
        harness.scheduler.clear()
        await harness.advance(by: 1)
        #expect(harness.scheduler.demands.isEmpty)

        // Nothing is refreshed while paused.
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.stayRefreshDeadline == nil)
    }

    @Test func aPositionIsWrittenAtEveryBoundaryAndOnPause() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        let item = harness.queue[0].id
        for entry in 1...3 {
            harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(entry) + 0.1)))
            await harness.advance(to: harness.coordinator.boundaryDeadline!)
        }
        // Paused half way through sentence 4: the last write is that sentence's start.
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(4) + 1)))
        await harness.coordinator.pause()
        await harness.coordinator.positionWriter.flushed()

        let written = harness.positions.saves.map(\.position.utf16Offset)
        let starts = chapter.sentences.map(\.sentence.range.lowerBound)
        #expect(written.last == starts[4])
        // The first: the book had no listening position, and audio starting gives it one
        // (decision 68).
        #expect(written.first == starts[0])
        #expect(Set(written) == Set(starts[0...4]))
        #expect(harness.positions.saves.allSatisfy { $0.chapterTextHash == chapter.textHash })
    }

    @Test func aRelaunchResumesAtTheSameSentence() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(3) + 0.3)))
        await harness.coordinator.pause()
        #expect(harness.highlighted == harness.sentence(0, 3))

        await harness.relaunch()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        #expect(harness.highlighted == harness.sentence(0, 3))
        #expect(harness.coordinator.snapshot.state == .paused)
        _ = try await harness.coordinator.play()
        await harness.settle()
        // The item enters the piece at sentence 3's entry point.
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 3)
    }

    /// The speed is synthesized (the audio is made at it), so the renderer stays at 1x: a
    /// change restarts the sentence playing (requests-6 decision 50) and goes to the
    /// scheduler with the demand.
    @Test func aSpeedChangeRestartsTheSentenceAtTheRendererSpeed() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0, atSeconds: 1.13)
        await harness.coordinator.setRate(2)
        await harness.settle()
        // requests-6 decision 50: the sentence playing starts again, at its beginning.
        #expect(harness.highlighted == harness.sentence(0, 0))
        #expect(harness.coordinator.playedSecondsInSentence == 0)
        #expect(harness.renderer.calls.contains(.stop))
        #expect(harness.coordinator.snapshot.rate == 2)
        #expect(harness.scheduler.lastDemand?.speeds[Fixture.configID] == 2)
        #expect(harness.playbackEvents.contains(.rateChanged))
    }

    @Test func atMostTwoItemsWaitBehindTheOnePlaying() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, (0..<6).map { $0..<($0 + 1) })
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.renderer.items.count == JoinPolicy.itemsQueuedAhead)
        await harness.play(item: 0)
        #expect(harness.renderer.items.count == JoinPolicy.itemsQueuedAhead + 1)
        #expect(harness.queue.filter { !$0.hasStarted }.count == JoinPolicy.itemsQueuedAhead)
    }

    @Test func anItemThatStartsMarksItsPiecePlayed() async throws {
        let harness = Harness(preferences: ListeningPreferences(behind: .keepAll))
        let records = await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.pieces.played.isEmpty)
        await harness.play(item: 0)
        #expect(harness.pieces.played == [[records[0].id]])
        await harness.finishAndStartNext()
        #expect(harness.pieces.played == [[records[0].id], [records[1].id]])
    }

    @Test func aJoinInsideAParagraphIsTrimmedAndAJoinBetweenParagraphsIsNot() async throws {
        // Paragraphs: sentences 0-2 and 3-5. Pieces 0-1, 2, 3-5. Every sentence ends with "。".
        let harness = Harness()
        let records = await harness.store(chapter: 0, [0..<2, 2..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        let plans = harness.queue.compactMap { $0.cloudRun?.plan }
        #expect(plans.count == 3)
        // Piece 0-1 ends inside the paragraph after a sentence end: its padding is the
        // voice's sentence pause and plays whole.
        #expect(plans[0].endSample == nil)
        #expect(harness.renderer.items[0].endSample == nil)
        // Piece 2 is entered 0.05 s before its speech, and ends its paragraph untrimmed.
        let secondStart = try #require(records[1].speechStart)
        #expect(plans[1].startSample == CanonicalAudio.sampleCount(forSeconds: secondStart - JoinPolicy.keptLeadSilenceSeconds))
        #expect(plans[1].endSample == nil)
        // Piece 3-5 begins a paragraph: from its first sample.
        #expect(plans[2].startSample == 0)
        #expect(plans.allSatisfy { $0.fadeInSamples == 0 })
    }

    @Test func aSpokenTitleIsFollowedByItsPause() async throws {
        let harness = Harness(chapters: [Fixture.chapter(0, title: true, paragraphs: [3])])
        let chapter = await harness.chapter(0)
        #expect(chapter.titleSentences == 0..<1)
        await harness.store(chapter: 0, [0..<4])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.queue.count == 3)
        #expect(harness.queue[0].cloudRun?.plan.sentences == [0])
        #expect(harness.queue[1].isTitlePause)
        #expect(harness.queue[2].cloudRun?.plan.firstEntry == 1)
        #expect(harness.queue[2].cloudRun?.plan.fadeInSamples == CanonicalAudio.sampleCount(forSeconds: JoinPolicy.entryFadeInSeconds))
        let pause = try #require(harness.renderer.item(harness.queue[1].id))
        let silence = try #require(try await pause.source.next(maxSamples: 1_000_000))
        #expect(silence.samples.count == CanonicalAudio.sampleCount(forSeconds: JoinPolicy.titlePauseSeconds))
        #expect(silence.samples.allSatisfy { $0 == 0 })
        // The pause keeps the title highlighted; the body's first sentence follows it.
        await harness.finishAndStartNext()
        #expect(harness.highlighted == harness.sentence(0, 0))
        await harness.finishAndStartNext()
        #expect(harness.highlighted == harness.sentence(0, 1))
    }

    @Test func aTitleThatIsNotSpokenIsPassedOverWithoutAPause() async throws {
        let harness = Harness(
            chapters: [Fixture.chapter(0, title: true, paragraphs: [3])],
            preferences: ListeningPreferences(speaksChapterTitles: false))
        let chapter = await harness.chapter(0)
        let records = [Fixture.piece(chapter, sentences: 1..<4)]
        for record in records { harness.pieces.add(record) }
        harness.setAudio(Fixture.audio(chapter, stored: records, speakingTitle: false))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.queue.count == 1)
        #expect(harness.queue[0].cloudRun?.plan.sentences == [1, 2, 3])
        #expect(harness.scheduler.lastDemand?.speaksChapterTitles == false)
    }

    @Test func playbackGoesOnIntoTheNextChapterPassingOverFrontMatter() async throws {
        let harness = Harness(chapters: [
            Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [2], frontMatter: true),
            Fixture.chapter(2, paragraphs: [2]),
        ], preferences: ListeningPreferences(skipsFrontMatter: true))
        await harness.store(chapter: 0, [0..<2])
        await harness.store(chapter: 2, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.queue.map(\.chapterIndex) == [0, 2])
        await harness.play(item: 0)
        await harness.finishAndStartNext()
        #expect(harness.highlighted == harness.sentence(2, 0))
        #expect(harness.nowPlaying.infos.last?.chapterIndex == 2)
        #expect(harness.coordinator.snapshot.chapterIndex == 2)
    }

    @Test func aFailedItemIsAssembledAgainFromTheSentenceItCutOff() async throws {
        let harness = Harness()
        let records = await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        let failing = harness.queue[0].id
        harness.renderer.setPosition(RenderPosition(item: failing, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(1) + 0.5)))
        await harness.advance(to: harness.coordinator.boundaryDeadline!)
        // Its file went away; the scheduler now has the first sentences in another piece.
        let chapter = await harness.chapter(0)
        let replacement = Fixture.piece(chapter, sentences: 0..<3)
        harness.pieces.add(replacement)
        harness.setAudio(Fixture.audio(chapter, stored: [replacement, records[1]], revision: 2))
        harness.renderer.clearCalls()
        await harness.deliver(.failed(failing))

        #expect(harness.renderer.calls.first == .stop)
        #expect(harness.queue.first?.cloudRun?.pieceID == replacement.id)
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
        #expect(harness.highlighted == harness.sentence(0, 1))
    }

    @Test func theSnapshotSaysWhereTheChapterIs() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0, atSeconds: Self.start(2) + 0.5)
        let snapshot = harness.coordinator.snapshot
        #expect(snapshot.sentence?.sentenceIndex == 2)
        #expect(snapshot.voice == .cloud(configID: Fixture.configID, voice: Fixture.voice.voice))
        // Two whole sentences of 2 s, and half a second of the third.
        #expect(abs(snapshot.chapterElapsedSeconds - 4.5) < 1e-9)
        #expect(abs((snapshot.chapterDurationSeconds ?? 0) - (5 * 2 + 2.64)) < 1e-9)
    }
}

/// What the library says changed in a book's text (`BookTextChange`).
@MainActor @Suite struct TextChangeTests {
    @Test func newRulesChangeWhatIsSpokenNext() async throws {
        let harness = Harness(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        harness.setAudio(Fixture.audio(await harness.chapter(0), localOnly: [0..<6]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        harness.text.setRules([ReplacementRule(pattern: "文字", replacement: "字句")], bookID: Fixture.bookID)
        await harness.waitUntil { harness.coordinator.book?.chapters[0]?.sentences[3].ttsText.contains("字句") == true }
        await harness.settle()
        // What was rendered ahead with the old text is rendered again with the new.
        await harness.finishAndStartNext()
        #expect(harness.voices.renders.contains { $0.text.contains("字句") })
    }

    @Test func aRemovedBookIsClosed() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        harness.text.remove(bookID: Fixture.bookID)
        await harness.waitUntil { harness.coordinator.snapshot.state == .idle }
        await harness.settle()
        #expect(harness.coordinator.snapshot.book == nil)
        #expect(harness.session.deactivations == 1)
    }
}
