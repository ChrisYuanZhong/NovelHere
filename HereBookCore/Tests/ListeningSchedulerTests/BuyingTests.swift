import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// PLAN 6.2 / 6.3 through the real scheduler: what is bought after a cold start and a seek,
// the seek debounce and budget, and that nothing stored or on its way is bought again.

/// True when no two requests of one config asked for the same sentence.
private func disjoint(_ sent: [ListeningSimulation.SentRecord]) -> Bool {
    var seen: [String: Set<Int>] = [:]
    for record in sent {
        guard let range = record.range else { return false }
        let key = "\(record.configID)/\(record.chapter)"
        for sentence in range where !(seen[key, default: []].insert(sentence).inserted) { return false }
    }
    return true
}

@Suite struct ColdStartTests {
    /// PLAN 6.2 "buy in proportion to how long you stay": one first piece at the target,
    /// nothing more before 3 s of playback, then a target of 4 × the time stayed.
    @Test func aColdStartBuysInProportionToTheStay() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let target = SentencePosition(chapterIndex: 0, sentenceIndex: 20)
        let sim = ListeningSimulation(harness: harness, start: target)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 3)
        #expect(sim.sent.count == 1)
        #expect(sim.sent.first?.range?.lowerBound == target.sentenceIndex)
        // The first request size (design-2 §2.1), or the one sentence that is longer.
        let sentences = try await harness.sentences()
        #expect((sim.sent.first?.characters ?? .max)
            <= max(FirstRequestSize.defaultCharacters, sentences[target.sentenceIndex].characterCount))

        for checkpoint in [10.0, 20, 40, 75] {
            await sim.run(until: start + checkpoint)
            let bought = sim.sent.reduce(0) { $0 + $1.characters }
            // What was played, 4 × the stay ahead, the first piece (100 characters = 20 s),
            // and the request in flight; all at 0.2 s per character.
            let allowed = Int((sim.stayed + 4 * sim.stayed + 20) / 0.2) + 300
            #expect(bought <= allowed, "\(bought) characters bought after \(sim.stayed) s of listening")
        }
        #expect(sim.underruns.isEmpty)
        #expect(disjoint(sim.sent))
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }

    /// PLAN 6.2: "an abandoned seek costs ~160 counted characters at 3 s".
    @Test func aSeekAbandonedAfterThreeSecondsBuysTheFirstPiecesOnly() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let sim = ListeningSimulation(harness: harness, start: SentencePosition(chapterIndex: 0, sentenceIndex: 40))
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 4)
        let counted = sim.sent.reduce(0) { $0 + $1.counted }
        #expect(sim.sent.count <= 2)
        #expect(counted <= 400)
    }
}

/// design-2 §2.2, §2.6 F1: a Play is not debounced and buys first, then the later size after
/// 3 s; a seek while listening is debounced and keeps the grow-with-time ramp.
@Suite struct PlayLadderTests {
    private static let large = SchedulerConfig(
        id: "a", azure: AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", maxRequestCharacters: 1000),
        tier: .f0, requestSize: 1000, keyFingerprint: "fp-a")

    @Test func aPlayBuysTheFirstSizeAtOnceThenTheLaterSize() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([Self.large])
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press(ramp: true)
        await harness.settle()
        // No 0.6 s debounce for a Play.
        try #require(harness.requests.count == 1)
        #expect(harness.requests[0].at == start)
        await sim.run(until: start + 8)
        #expect(sim.sent.count >= 2)
        #expect(sim.sent[0].characters <= 100 + 45)
        // The later size after 3 s of playback.
        #expect(sim.sent[1].characters > 500)
        #expect(sim.sent[1].time >= (sim.sent.first.map { $0.time } ?? 0) + 3)
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }

    /// Decision 83: a piece plays once it is whole, so the ladder's later step is sized to be
    /// whole before the first piece has played (the finish fit). At 2× and 3× the first piece
    /// is 8 s and 5.3 s of audio; the later step, sent 3 s into it, is cut to what arrives in
    /// time (no less than a first piece), and the listener never waits after the first
    /// sound. Answers last as long as their text.
    @Test(arguments: [2.0, 3.0])
    func atTwoAndThreeTimesTheLaterStepArrivesBeforeTheFirstPieceRunsOut(rate: Double) async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([Self.large])
        let sim = ListeningSimulation(harness: harness, rate: rate)
        sim.answersOfExactLength = true
        let start = sim.now
        await sim.press(ramp: true)
        await harness.settle()
        await sim.run(until: start + 60)
        try #require(sim.sent.count >= 2)
        let first = sim.sent[0], second = sim.sent[1]
        let firstAudio = Double(first.characters) * SynthesisSeeds.audioSecondsPerCharacter / rate
        let firstSound = first.time + sim.latency(first.characters)
        let secondWhole = second.time + sim.latency(second.characters)
        if ProcessInfo.processInfo.environment["HB_SIM_REPORT"] != nil {
            print(String(format: "ladder at %.0fx: first %d characters (%.1f s of audio, heard from %.1f s), later step %d characters sent at %.1f s, whole at %.1f s (%.1f s before the first piece ends); %d underruns in 60 s, %d requests",
                         rate, first.characters, firstAudio, firstSound - start, second.characters, second.time - start,
                         secondWhole - start, firstSound + firstAudio - secondWhole, sim.underruns.count, sim.sent.count))
        }
        #expect(first.characters <= 100 + 45)
        #expect(second.characters < 1000)
        // Whole before the first piece has played: the listener never waits at the step.
        #expect(secondWhole <= firstSound + firstAudio)
        #expect(sim.underruns.isEmpty, "\(sim.underruns.map { $0 - start })")
        #expect(sim.localVoiceSeconds == 0)
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }

    @Test func aSeekWhileListeningKeepsTheDebounceAndTheStayRamp() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([Self.large])
        let sim = ListeningSimulation(harness: harness)
        await sim.press(ramp: true)
        await sim.run(for: 20)
        let before = sim.sent.count
        let target = SentencePosition(chapterIndex: 1, sentenceIndex: 10)
        sim.ramp = .seek(anchor: target)
        let seekAt = sim.now
        await sim.seek(to: target)
        #expect(harness.requests.count == before)               // debounced
        await sim.run(until: seekAt + 8)
        let after = sim.sent.dropFirst(before)
        #expect(after.first.map { $0.time >= seekAt + 0.5 } == true)
        #expect(after.allSatisfy { $0.characters <= 150 + 45 })    // the first size, then at most a second piece
    }
}

@Suite struct SeekTests {
    /// PLAN 6.2 and 12: five quick "下一章" presses cause at most one request, for the
    /// chapter the listener stays at.
    @Test func fiveRapidChapterSkipsCauseAtMostOneRequest() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 6, repeats: 1))
        defer { harness.removeFiles() }
        await harness.start()
        await harness.scheduler.trigger(.playbackCommand(startsPlayback: true))
        for chapter in 0..<5 {
            await harness.trigger(.playbackCommand(startsPlayback: false))
            await harness.listen(
                .waitingForNetwork(since: harness.clock.now()), at: 0, chapter: chapter, generation: UInt64(chapter + 1))
            await harness.advance(by: 0.3)
        }
        await harness.advance(by: 5)
        #expect(harness.requests.count <= 1)
        #expect(await harness.piece(of: 0)?.chapter == 4)
    }

    /// PLAN 12: 20 seeks 3 s apart buy at most 4,000 counted characters and never use up
    /// the limiter (at most 18 starts, the seek budget 15, in any 60 s).
    @Test func twentySeeksThreeSecondsApart() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 4, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press()
        for seek in 0..<20 {
            await sim.run(until: start + 3 * Double(seek) + 3)
            await sim.seek(to: SentencePosition(chapterIndex: seek % 4, sentenceIndex: (seek * 37) % 90))
        }
        await sim.run(for: 2)
        let counted = sim.sent.reduce(0) { $0 + $1.counted }
        #expect(counted <= 4000)
        #expect(sim.mostStartsInAnyMinute <= 15)
        #expect(disjoint(sim.sent))
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }

    /// PLAN 6.2 back-fill on demand: "上一句" at the seek target buys the run of sentences
    /// before it, at once and interactive.
    @Test func thePreviousSentenceIsBoughtOnlyWhenAskedFor() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let target = 30
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: target)
        await harness.advance(by: 0.6)
        #expect(harness.requests.count == 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.listen(.playing, at: target, stayed: 1)
        await harness.advance(by: 0.5)
        #expect(harness.requests.count == 1)                  // nothing behind without a press

        await harness.listen(.playing, at: target, stayed: 1.5, previousSentence: true)
        // The seek debouncer paces pieces after a seek's first one: about 4.3 s after it.
        await harness.advance(by: 3.5)
        #expect(harness.requests.count == 2)
        let piece = await harness.piece(of: 1)
        #expect(piece?.range.upperBound == target)
    }

    /// Decision 78 (the 22:56:52Z switch of 2026-12-01): "上一句" moves the playhead to the
    /// sentence before; when that sentence has no audio, it is what the listener waits for,
    /// so it is bought first, and the back-fill before it after it. Bought the other way
    /// round, the playhead's piece came behind the seek pacing (about 4.3 s) and the 4 s
    /// grace gave the sentence to the on-device voice although the network worked.
    @Test func previousSentenceIntoAHoleBuysThatSentenceFirst() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let target = 30
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: target)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        #expect(await harness.piece(of: 0)?.range.lowerBound == target)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.listen(.playing, at: target, stayed: 1)
        await harness.advance(by: 1)

        // "上一句": the playhead goes to the sentence before, which has no audio.
        await harness.listen(
            .waitingForNetwork(since: harness.clock.now()), at: target - 1, generation: 2, previousSentence: true)
        await harness.advance(by: 0.7)
        try #require(harness.requests.count == 2)
        let first = try #require(await harness.piece(of: 1))
        #expect(first.range.contains(target - 1))
        // The back-fill before it follows.
        await harness.answer(1, with: Responses.whole(Fixture.audio))
        await harness.listen(.playing, at: target - 1, generation: 2, stayed: 1, previousSentence: true)
        await harness.advance(by: 5)
        try #require(harness.requests.count >= 3)
        let backfill = try #require(await harness.piece(of: 2))
        #expect(backfill.range.upperBound <= first.range.lowerBound)
    }
}

@Suite struct NeverBuyTwiceTests {
    /// Rule 5: a range that is stored or in flight is never asked for again, whatever the
    /// listener does: slow responses while playback moves, seeks back into stored audio
    /// and forward into audio on its way.
    @Test func storedAndInFlightRangesAreNeverBoughtAgain() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 3, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        sim.latency = { 4 + 0.03 * Double($0) }               // a slow link: pieces stay in flight
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 90)
        await sim.seek(to: SentencePosition(chapterIndex: 0, sentenceIndex: 2))     // back into stored audio
        await sim.run(for: 20)
        await sim.seek(to: SentencePosition(chapterIndex: 0, sentenceIndex: 40))    // forward
        await sim.run(for: 30)
        await sim.seek(to: SentencePosition(chapterIndex: 0, sentenceIndex: 41))
        await sim.run(for: 30)
        #expect(sim.sent.count > 10)
        #expect(disjoint(sim.sent))
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }

    /// Rule 5: every byte of a 2xx audio response reaches its sink, whatever happened to
    /// the demand since: a seek elsewhere and a pause do not stop it.
    @Test func aResponseDeliveringWhenThePlayheadMovesKeepsDelivering() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        let events = Responses.whole(Fixture.audio, chunks: 6)
        await harness.answer(0, with: Array(events.prefix(3)))
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 60, generation: 2, rate: 1.5)
        await harness.listen(.paused, at: 60, generation: 2, rate: 1.5)
        await harness.answer(0, with: Array(events.dropFirst(3)))
        #expect(harness.provider.canceled.isEmpty)
        let audio = await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0))
        guard case .stored = audio?.source(forSentence: 0), case .stored = audio?.source(forSentence: 1) else {
            Issue.record("the response that arrived after the seek is not stored")
            return
        }
        #expect(harness.requestDiagnostics().first?.outcome == .complete)
    }
}

@Suite struct ChapterChainTests {
    /// When the rest of the chapter is stored or on its way, buying goes on in the chapter
    /// playback goes on with (`BookOutline.chapterToListen`), passing over front matter.
    @Test func buyingGoesOnInTheNextChapterToListenTo() async throws {
        let rest = Fixture.paragraphs.filter { $0 != Fixture.audioText }
        let chapters = [
            ChapterContent(title: "一", text: Fixture.audioText),
            ChapterContent(title: "版权", text: "本书由某某整理。", isFrontMatter: true),
            ChapterContent(title: "二", text: rest.joined(separator: "\n")),
        ]
        let harness = try SchedulerHarness(chapters: chapters)
        defer { harness.removeFiles() }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 12)
        #expect(sim.playhead.chapterIndex == 0)
        #expect(sim.sent.contains { $0.chapter == 2 && $0.range?.lowerBound == 0 })
        #expect(!sim.sent.contains { $0.chapter == 1 })
    }
}
