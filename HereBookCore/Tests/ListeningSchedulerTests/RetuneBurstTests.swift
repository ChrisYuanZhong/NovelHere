import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// design-2 §1.5, §2.3: a release while playing buys 20, then the first size, and the later
// size only after the cut and 3 s; a newer release supersedes the old ladder, so an abandoned
// release costs at most 20 + the first size. The coordinator's side (anchor, cut) is played
// by the test.

/// A config whose later requests are 1,000 characters.
private let large = SchedulerConfig(
    id: "a", azure: AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", maxRequestCharacters: 1000),
    tier: .f0, requestSize: 1000, keyFingerprint: "fp-a")

private func playing(
    at sentence: Int, rate: Double, ramp: Ramp?, stayed: TimeInterval, played: TimeInterval = 0
) -> ListeningDemand {
    ListeningDemand(
        bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: sentence),
        playedSecondsInSentence: played, activity: .playing, rate: rate, stayedSeconds: stayed, seekGeneration: 1,
        ramp: ramp)
}

private func anchor(_ sentence: Int) -> SentencePosition {
    SentencePosition(chapterIndex: 0, sentenceIndex: sentence)
}

@Suite struct RetuneBurstTests {
    /// Releases at 1.3×, 1.5× and 1.4× within 5 s while playing.
    @Test func anAbandonedReleaseCostsAtMostTwentyAndTheFirstSize() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([large])
        let sentences = try await harness.sentences()
        func answerAll() async {
            for index in harness.requests.indices where await harness.scheduler.flights.values.contains(where: {
                $0.requestID == harness.requests[index].request.id
            }) {
                await harness.answer(index, with: Responses.whole(Fixture.audio))
            }
        }

        // 1.3×, anchored at sentence 6 while sentence 5 plays at 1×.
        await harness.scheduler.update(playing(at: 5, rate: 1.3, ramp: .retune(anchor: anchor(6), cutDone: false), stayed: 30))
        await harness.settle()
        await harness.advance(by: 1)
        await answerAll()
        await harness.advance(by: 1)
        // 1.5×, then 1.4×, each anchored at sentence 6 again (sentence 5 still plays).
        await harness.scheduler.update(playing(at: 5, rate: 1.5, ramp: .retune(anchor: anchor(6), cutDone: false), stayed: 32))
        await harness.settle()
        await harness.advance(by: 1)
        await answerAll()
        await harness.advance(by: 1)
        await harness.scheduler.update(playing(at: 5, rate: 1.4, ramp: .retune(anchor: anchor(6), cutDone: false), stayed: 34))
        await harness.settle()
        for _ in 0..<4 {
            await harness.advance(by: 1)
            await answerAll()
        }
        // Long before the cut: never a later-size piece.
        for stayed in [40.0, 60, 100] {
            await harness.scheduler.update(playing(at: 5, rate: 1.4, ramp: .retune(anchor: anchor(6), cutDone: false), stayed: stayed))
            await harness.advance(by: 1)
        }
        let beforeCut = harness.requests.count
        // The cut (at sentence 6), then 3 s at the new speed.
        let cutAt = harness.clock.now()
        await harness.scheduler.update(playing(at: 6, rate: 1.4, ramp: .retune(anchor: anchor(6), cutDone: true), stayed: 0))
        await harness.advance(by: 1)
        #expect(harness.requests.count == beforeCut)
        for stayed in [1.0, 2, 3] {
            await harness.scheduler.update(playing(at: 6, rate: 1.4, ramp: .retune(anchor: anchor(6), cutDone: true), stayed: stayed, played: stayed))
            await harness.advance(by: 1)
        }
        try #require(harness.requests.count == beforeCut + 1)
        let later = harness.requests[beforeCut]
        #expect(later.request.config.serverRate == "1.40")
        #expect(later.request.text.count > FirstRequestSize.defaultCharacters)
        #expect(later.at >= cutAt + 3)

        func sent(at rate: String) -> [ScriptedProvider.Sent] {
            harness.requests.filter { $0.request.config.serverRate == rate }
        }
        let abandoned = sent(at: "1.30") + sent(at: "1.50")
        let kept = sent(at: "1.40")
        // Each abandoned speed: the 20 (the anchor sentence) and the first size, nothing more.
        for rate in ["1.30", "1.50"] {
            let requests = sent(at: rate)
            #expect((1...2).contains(requests.count), "\(rate): \(requests.map(\.request.text.count))")
            let twenty = try #require(requests.first?.request.text)
            #expect(twenty.hasPrefix(sentences[6].ttsText))
            #expect(twenty.count <= max(RetuneDefaults.firstStepCharacters, sentences[6].ttsText.count) + 1)
            #expect(requests.allSatisfy { $0.request.text.count <= FirstRequestSize.defaultCharacters })
        }
        // The same texts at 1.4: the bound of design-2 §15, 2 × (counted(20) + counted(first)).
        try #require(kept.count >= 2)
        func counted(_ sent: ScriptedProvider.Sent) -> Int { BillableCounter.count(text: sent.request.text, config: sent.request.config) }
        let bound = 2 * (counted(kept[0]) + counted(kept[1]))
        #expect(abandoned.reduce(0) { $0 + counted($1) } <= bound)
        // Every request before the cut plus 3 s is a 20 or a first-size piece.
        #expect(harness.requests.filter { $0.at < cutAt + 3 }.allSatisfy { $0.request.text.count <= FirstRequestSize.defaultCharacters })
    }

    /// A superseded 1,000-character flight never blocks the new 20: its text is not covered
    /// for the new speed, and it holds no class slot.
    @Test func aSupersededLongFlightNeverBlocksTheNewTwenty() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([large])
        // Play from sentence 0: the first size, then the later size after 3 s.
        await harness.scheduler.update(ListeningDemand(
            bookID: TestBook.id, playhead: anchor(0), activity: .waitingForNetwork(since: harness.clock.now()),
            seekGeneration: 1, ramp: .start(anchor: anchor(0))))
        await harness.settle()
        try #require(harness.requests.count == 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.scheduler.update(playing(at: 0, rate: 1, ramp: .start(anchor: anchor(0)), stayed: 3, played: 3))
        await harness.advance(by: 1)
        try #require(harness.requests.count == 2)
        let long = try #require(await harness.piece(of: 1))
        #expect(harness.requests[1].request.text.count > 500)
        // A release at 1.5× anchored inside the long flight's text, which is still in flight.
        let inside = long.range.lowerBound + 1
        await harness.scheduler.update(playing(at: 2, rate: 1.5, ramp: .retune(anchor: anchor(inside), cutDone: false), stayed: 10))
        await harness.advance(by: 1)
        try #require(harness.requests.count == 3)
        #expect(harness.requests[2].request.config.serverRate == "1.50")
        #expect(await harness.piece(of: 2)?.range == inside..<(inside + 1))
        #expect(harness.requests[2].at - harness.requests[1].at <= 1.0 + 1e-9)
    }

    /// The re-anchor case (design-2 §1.4, §1.5): when the new anchor's sentence is already
    /// in flight for the new speed, the 20 is skipped and the next step is the first size,
    /// from where that flight ends.
    @Test func aReanchorInsideTheFirstSizePieceSkipsTheTwenty() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([large])
        await harness.scheduler.update(playing(at: 5, rate: 1.5, ramp: .retune(anchor: anchor(6), cutDone: false), stayed: 30))
        await harness.settle()
        try #require(harness.requests.count == 1)
        await harness.advance(by: 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        try #require(harness.requests.count == 2)
        let first = try #require(await harness.piece(of: 1))
        #expect(first.range.lowerBound == 7)
        // The playhead passed the anchor with no cut: the anchor moves once, into the text of
        // the first-size piece still in flight.
        let reanchor = first.range.lowerBound + 1
        await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(reanchor), cutDone: false), stayed: 34))
        await harness.advance(by: 1)
        #expect(harness.requests.count == 2)            // nothing for the anchor: it is in flight
        await harness.answer(1, with: Responses.whole(Fixture.audio))
        await harness.advance(by: 1)
        try #require(harness.requests.count == 3)
        let next = try #require(await harness.piece(of: 2))
        #expect(next.range.lowerBound == first.range.upperBound)
        #expect(harness.requests[2].request.text.count > RetuneDefaults.firstStepCharacters)
    }

    /// The coordinator cuts at a boundary ahead of the playhead, so `cutDone` arrives while
    /// the old item still plays the sentence before the anchor: that sentence is never
    /// bought for the new fingerprint (RQ-facade-2).
    @Test func afterTheCutNothingBeforeTheAnchorIsBought() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([large])
        await harness.scheduler.update(playing(at: 5, rate: 1.5, ramp: .retune(anchor: anchor(6), cutDone: false), stayed: 30))
        await harness.settle()
        try #require(harness.requests.count == 1)
        #expect(await harness.piece(of: 0)?.range.lowerBound == 6)
        // The 20 arrives; the coordinator cuts at sentence 6 while sentence 5 still plays.
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.scheduler.update(playing(at: 5, rate: 1.5, ramp: .retune(anchor: anchor(6), cutDone: true), stayed: 0))
        await harness.advance(by: 1)
        try #require(harness.requests.count == 2)
        let first = try #require(await harness.piece(of: 1))
        #expect(first.range.lowerBound == 7)
        // Not even later: nothing before the anchor while the ramp is in force.
        for stayed in [1.0, 2, 3, 4] {
            await harness.scheduler.update(playing(at: 5, rate: 1.5, ramp: .retune(anchor: anchor(6), cutDone: true), stayed: stayed))
            await harness.advance(by: 1)
        }
        let sentences = try await harness.sentences()
        #expect(harness.requests.count >= 2)
        #expect(harness.requests.allSatisfy { !$0.request.text.hasPrefix(sentences[5].ttsText) })
    }

    /// requests-6 decision 50: the release restarts the sentence playing, so the coordinator
    /// anchors at the playhead with the cut already made. The new speed is bought 20 (that
    /// sentence alone), then the first size, then the later size once 3 s were heard; a
    /// release back to a speed whose audio is stored buys nothing there.
    @Test func aRestartBuysTheLadderFromThePlayheadAndAReturnReusesTheStoredSpeed() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([large])
        let sentences = try await harness.sentences()
        // Playing at 1×: the start of the chapter is stored.
        var first = 0
        await harness.scheduler.update(playing(at: 0, rate: 1, ramp: .start(anchor: anchor(0)), stayed: 30))
        let stored1x = await harness.answerDownloads(from: &first, until: harness.clock.now() + 30, quiet: 5)
        var covered: Set<Int> = []
        for index in stored1x where harness.piecesByRequest[index]?.chapter == 0 { covered.formUnion(harness.piecesByRequest[index]!.range) }
        try #require((0...10).allSatisfy(covered.contains))

        // The release to 1.5× while sentence 6 plays: the restart.
        let release = harness.requests.count
        await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6), cutDone: true), stayed: 0))
        await harness.settle()
        try #require(harness.requests.count == release + 1)
        let twenty = harness.requests[release].request
        #expect(twenty.config.serverRate == "1.50")
        #expect(twenty.text.hasPrefix(sentences[6].ttsText))
        #expect(twenty.text.count <= max(RetuneDefaults.firstStepCharacters, sentences[6].ttsText.count) + 1)
        await harness.answer(release, with: Responses.whole(Fixture.audio))
        await harness.advance(by: 1)
        try #require(harness.requests.count == release + 2)
        #expect(harness.requests[release + 1].request.text.count <= FirstRequestSize.defaultCharacters)
        await harness.answer(release + 1, with: Responses.whole(Fixture.audio))
        // Before 3 s heard at the new speed: nothing of the later size.
        await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6), cutDone: true), stayed: 1, played: 1))
        await harness.advance(by: 1)
        #expect(harness.requests.dropFirst(release).allSatisfy { $0.request.text.count <= FirstRequestSize.defaultCharacters })
        for stayed in [2.0, 3, 4] {
            await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6), cutDone: true), stayed: stayed, played: stayed))
            await harness.advance(by: 1)
        }
        #expect(harness.requests.dropFirst(release).contains { $0.request.text.count > FirstRequestSize.defaultCharacters })

        // Back to 1× at sentence 6: its audio is stored, so nothing it covers is bought.
        let back = harness.requests.count
        first = back
        await harness.scheduler.update(playing(at: 6, rate: 1, ramp: .retune(anchor: anchor(6), cutDone: true), stayed: 0))
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 10, quiet: 3)
        var rebought: Set<Int> = []
        for (index, piece) in harness.piecesByRequest where index >= back && piece.chapter == 0 { rebought.formUnion(piece.range) }
        #expect(rebought.isDisjoint(with: covered), "\(rebought.sorted())")
        #expect(harness.requests.dropFirst(back).allSatisfy { $0.request.config.serverRate == nil })
    }
}
