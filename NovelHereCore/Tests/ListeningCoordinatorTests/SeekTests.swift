import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Seeks (PLAN 6.11, 8 `Seek` / `Navigate`), track steps and skips (PLAN 6.9): every unit
/// lands on a sentence start, a seek throws the queue away before anything is queued
/// again, and audio inside a piece is entered only at an entry point.
@MainActor @Suite struct SeekTests {
    /// Chapter 0: paragraphs of 3 and 3 sentences, chapter 1: 2 sentences; every sentence
    /// stored, 2 s each.
    static func harness(preferences: ListeningPreferences = ListeningPreferences()) async -> Harness {
        let harness = Harness(
            chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [2])], preferences: preferences)
        await harness.store(chapter: 0, [0..<6])
        await harness.store(chapter: 1, [0..<2])
        await harness.start()
        return harness
    }

    func seek(_ harness: Harness, _ amount: Int, _ unit: SeekUnit, _ direction: SeekDirection = .forward) async throws {
        try await harness.coordinator.seek(SeekRequest(amount: amount, unit: unit, direction: direction))
        await harness.settle()
    }

    @Test func everyUnitLandsOnASentenceStart() async throws {
        let harness = await Self.harness()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        let chapter = await harness.chapter(0)
        let ranges = chapter.sentences.map(\.sentence.range)

        try await seek(harness, 1, .sentence)
        #expect(harness.highlighted == harness.sentence(0, 1))
        try await seek(harness, 1, .paragraph)
        #expect(harness.highlighted == harness.sentence(0, 3))
        try await seek(harness, 1, .paragraph, .backward)
        #expect(harness.highlighted == harness.sentence(0, 0))
        // Characters and words (a CJK character is a word): into sentence 1.
        try await seek(harness, ranges[0].count + 2, .character)
        #expect(harness.highlighted == harness.sentence(0, 1))
        try await seek(harness, ranges[1].count + 2, .word)
        #expect(harness.highlighted == harness.sentence(0, 2))
        // 5 s from the start of sentence 2 (2 s each): the nearest start is sentence 4's.
        try await seek(harness, 5, .second)
        #expect(harness.highlighted == harness.sentence(0, 4))
        try await seek(harness, 1, .chapter)
        #expect(harness.highlighted == harness.sentence(1, 0))
        try await seek(harness, 1, .chapter, .backward)
        #expect(harness.highlighted == harness.sentence(0, 0))
        // A minute reaches past the end of the book: its last sentence.
        try await seek(harness, 1, .minute)
        #expect(harness.highlighted == harness.sentence(1, 1))
        // Every seek moved the seek generation; the position written is the landing.
        #expect(harness.scheduler.lastDemand?.seekGeneration == 10)
        await harness.coordinator.positionWriter.flushed()
        let last = await harness.chapter(1)
        #expect(harness.positions.saves.last?.position == TextPosition(chapterIndex: 1, utf16Offset: last.sentences[1].sentence.range.lowerBound))
        #expect(harness.playbackEvents.filter { $0 == .seeked }.count == 9)
    }

    @Test func secondsAreSecondsOfAudioAtEverySpeed() async throws {
        let harness = await Self.harness(preferences: ListeningPreferences(speeds: .all(2)))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        // The audio is made at the speed, so 4 s at 2x are 4 s of it: two sentences on.
        try await seek(harness, 4, .second)
        #expect(harness.highlighted == harness.sentence(0, 2))
    }

    @Test func previousSentenceAsksForBackFill() async throws {
        let harness = await Self.harness()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(0))
        try await seek(harness, 2, .sentence)
        #expect(harness.scheduler.lastDemand?.previousSentenceRequested == false)
        try await seek(harness, 1, .sentence, .backward)
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.scheduler.lastDemand?.previousSentenceRequested == true)
        // "Repeat Sentence" is amount 0: the start of the same sentence, a new seek.
        let generation = harness.scheduler.lastDemand?.seekGeneration
        try await seek(harness, 0, .sentence, .backward)
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.scheduler.lastDemand?.seekGeneration == generation.map { $0 + 1 })
        #expect(harness.scheduler.lastDemand?.previousSentenceRequested == false)
    }

    /// The buttons' steps with Siri's set apart, so a move by the wrong one shows.
    static let buttonsParagraphSiriSentence = ListeningPreferences(steps: StepSettings(
        skip: SkipStep(amount: 1, unit: .paragraph), bigSkip: SkipStep(amount: 2, unit: .paragraph, kind: .bigSkip),
        siriSkip: SkipStep(amount: 1, unit: .sentence), siriBigSkip: SkipStep(amount: 2, unit: .sentence, kind: .bigSkip)))

    /// requests-9: Previous / Next moves by the buttons' Go Back / Go Forward step, never
    /// by Siri's.
    @Test func previousAndNextMoveByTheButtonsGoBackStep() async throws {
        let steps = StepSettings(skip: SkipStep(amount: 2, unit: .sentence), siriSkip: SkipStep(amount: 1, unit: .paragraph))
        let harness = await Self.harness(preferences: ListeningPreferences(steps: steps))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        try await harness.coordinator.nextTrack()
        #expect(harness.highlighted == harness.sentence(0, 2))
        try await harness.coordinator.previousTrack()
        #expect(harness.highlighted == harness.sentence(0, 0))
        // By time too: 9 seconds of 2 s sentences.
        let seconds = await Self.harness(
            preferences: ListeningPreferences(steps: StepSettings(skip: SkipStep(amount: 9, unit: .second))))
        try await seconds.coordinator.open(bookID: Fixture.bookID)
        try await seconds.coordinator.nextTrack()
        #expect(seconds.highlighted == seconds.sentence(0, 4))
    }

    /// The book has a listening position (opened at its start): a book with none ignores
    /// remote moves (decision 68, `RemoteGateTests`).
    @Test func remoteTracksAreTrackSteps() async throws {
        let harness = await Self.harness(preferences: Self.buttonsParagraphSiriSentence)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.coordinator.handle(.remoteCommand(.nextTrack))
        #expect(harness.highlighted == harness.sentence(0, 3))
        await harness.coordinator.handle(.remoteCommand(.previousTrack))
        #expect(harness.highlighted == harness.sentence(0, 0))
        await harness.coordinator.handle(.remoteCommand(.changePlaybackRate(1.5)))
        #expect(harness.coordinator.snapshot.rate == 1.5)
    }

    /// A car's fast-forward and rewind (decision 59): nothing at the start of a press or a
    /// hold, one Previous / Next step (the buttons' Go Back / Go Forward) at its end.
    @Test func remoteSeeksStepOnceWhenTheyEnd() async throws {
        let harness = await Self.harness(preferences: Self.buttonsParagraphSiriSentence)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.coordinator.handle(.remoteCommand(.seekForward(.began)))
        #expect(harness.highlighted == harness.sentence(0, 0))
        await harness.coordinator.handle(.remoteCommand(.seekForward(.ended)))
        #expect(harness.highlighted == harness.sentence(0, 3))
        await harness.coordinator.handle(.remoteCommand(.seekForward(.began)))
        await harness.coordinator.handle(.remoteCommand(.seekForward(.ended)))
        let twice = try #require(harness.highlighted)
        #expect(twice > harness.sentence(0, 3))
        await harness.coordinator.handle(.remoteCommand(.seekBackward(.began)))
        #expect(harness.highlighted == twice)
        await harness.coordinator.handle(.remoteCommand(.seekBackward(.ended)))
        #expect(harness.highlighted == harness.sentence(0, 3))
    }

    @Test func aTapPlaysFromTheSentenceThatHoldsIt() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        let published = harness.nowPlaying.infos.count
        let chapter = await harness.chapter(0)
        try await harness.coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[4].sentence.range.lowerBound + 5))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 4))
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 4)
        // A seek is published to Now Playing, with the new elapsed time.
        #expect(harness.nowPlaying.infos.count == published + 1)
        #expect(harness.nowPlaying.infos.last?.elapsedSeconds == 8)
    }

    @Test func aSeekThrowsTheQueueAwayBeforeQueueingAgainAndForgetsItsItems() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        let old = harness.queue.map(\.id)
        harness.renderer.clearCalls()
        try await seek(harness, 2, .sentence)

        let calls = harness.renderer.calls
        let stop = try #require(calls.firstIndex(of: .stop))
        let enqueue = try #require(calls.firstIndex { if case .enqueue = $0 { true } else { false } })
        #expect(stop < enqueue)
        // Still playing: the renderer stays in play mode, nothing paused it.
        #expect(!calls.contains(.pause))
        #expect(!harness.queue.contains { old.contains($0.id) })
        // A late event of an item the seek removed changes nothing.
        let played = harness.pieces.played.count
        await harness.deliver(.started(old[0]))
        await harness.deliver(.finished(old[0]))
        #expect(harness.pieces.played.count == played)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.queue.allSatisfy { !old.contains($0.id) })
    }

    @Test func insideAStoredPieceAudioIsEnteredAtADetectedSilence() async throws {
        // Sentence 1's boundary is an estimate; sentence 2's a detected silence.
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6], confidences: [[1, 0.2, 0.9, 1, 1, 1]])
        await harness.start()
        _ = try await harness.openAndPlay()
        let chapter = await harness.chapter(0)

        try await harness.coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[2].sentence.range.lowerBound))
        await harness.settle()
        let atSilence = try #require(harness.queue.first?.cloudRun?.plan)
        #expect(atSilence.firstEntry == 2)
        #expect(atSilence.startSample == CanonicalAudio.sampleCount(forSeconds: 4.13))
        #expect(atSilence.fadeInSamples == CanonicalAudio.sampleCount(forSeconds: JoinPolicy.entryFadeInSeconds))
        #expect(harness.renderer.items.last?.fadeInSamples == atSilence.fadeInSamples)

        // Sentence 1 has no detected silence before it: its unit begins at the piece start.
        try await harness.coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[1].sentence.range.lowerBound))
        await harness.settle()
        let unit = try #require(harness.queue.first?.cloudRun?.plan)
        #expect(unit.firstEntry == 0)
        #expect(unit.startSample == 0)
        #expect(unit.sentences.prefix(2) == [0, 1])
    }

    @Test func aSeekWhilePausedDoesNotPlay() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.pause()
        harness.renderer.clearCalls()
        try await seek(harness, 3, .sentence)
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(0, 3))
        // Within the grace window the new place is queued, ready for play.
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 3)
        harness.renderer.clearCalls()
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.renderer.calls.contains(.play))
        #expect(!harness.renderer.calls.contains(.stop))
    }

    @Test func aPauseThatComesWhileASeekRunsWaitsForIt() async throws {
        let harness = await Self.harness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        let seek = Task { @MainActor in
            try await harness.coordinator.seek(SeekRequest(amount: 2, unit: .sentence, direction: .forward))
        }
        let pause = Task { @MainActor in await harness.coordinator.pause() }
        try await seek.value
        await pause.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.renderer.calls.last == .pause)
        await harness.coordinator.positionWriter.flushed()
        let chapter = await harness.chapter(0)
        #expect(harness.positions.saves.last?.position.utf16Offset == chapter.sentences[2].sentence.range.lowerBound)
    }

    @Test func everyCommandTellsTheScheduler() async throws {
        let harness = await Self.harness()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        harness.scheduler.clear()
        _ = try await harness.coordinator.play()
        await harness.coordinator.pause()
        try await harness.coordinator.togglePlayPause()
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        try await harness.coordinator.nextTrack()
        try await harness.coordinator.previousTrack()
        await harness.coordinator.setRate(1.25)
        await harness.coordinator.setSleepTimer(.endOfChapter)
        await harness.coordinator.setVoicePreference(.onDevice)
        await harness.coordinator.stop()
        await harness.coordinator.closeBook()
        #expect(harness.scheduler.triggers == [
            .playbackCommand(startsPlayback: true), .playbackCommand(startsPlayback: false),
            .playbackCommand(startsPlayback: true),
        ] + Array(repeating: .playbackCommand(startsPlayback: false), count: 8))
        #expect(harness.scheduler.demands.contains { $0.voice == .onDevice })
        #expect(harness.scheduler.lastDemand?.bookID == nil)
        #expect(harness.scheduler.lastDemand?.activity == .idle)
    }
}

extension SeekTests {
    @Test func detectedPDFChapterStepsUseStoredHeadingOffsets() async throws {
        let harness = await Self.harness()
        let coordinator = try #require(harness.coordinator)
        try await coordinator.open(bookID: Fixture.bookID)
        var outline = try #require(coordinator.book?.outline)
        let chapter = await harness.chapter(0)
        let start = chapter.sentences[3].storedRange.lowerBound
        outline.format = .pdf
        outline.toc = [
            TOCEntry(title: "Chapter 1", chapterIndex: 0),
            TOCEntry(title: "1.1 First", level: 1, chapterIndex: 0, utf16Offset: start),
            TOCEntry(title: "Chapter 2", chapterIndex: 1)
        ]
        outline.pdfNavigation = PDFNavigation(outline.toc)
        await coordinator.updatePDFNavigation(outline)
        #expect(coordinator.snapshot.chapterTitle == "Chapter 1")
        try await seek(harness, 1, .chapter)
        #expect(harness.highlighted == harness.sentence(0, 3))
        #expect(coordinator.snapshot.chapterTitle == "1.1 First")
        try await seek(harness, 1, .chapter)
        #expect(coordinator.snapshot.chapterTitle == "Chapter 2")
        try await seek(harness, 1, .chapter, .backward)
        #expect(coordinator.snapshot.chapterTitle == "1.1 First")
    }
}
