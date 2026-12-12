import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// design-2 §1.5, §2.3 and decision 85: a release while playing restarts the sentence playing
// (requests-6 decision 50) and buys its step (20 characters × the new speed) at once, the
// first size after 3 s heard since the restart, then the grow-with-time ramp; a newer
// release supersedes the old ladder, so an abandoned release costs its step alone. The
// coordinator's side (the anchor at the playhead, the stay that starts again) is played by
// the test.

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
    /// Releases at 1.3×, 1.5× and 1.4× within 5 s while playing: each buys its step; the
    /// First Request waits for 3 s heard at the new speed (the owner: "this should also wait
    /// for 3s"), so a speed tried and left costs its step and nothing more.
    @Test func anAbandonedReleaseCostsOnlyItsStep() async throws {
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

        // 1.3×, restarting sentence 6.
        await harness.scheduler.update(playing(at: 6, rate: 1.3, ramp: .retune(anchor: anchor(6)), stayed: 0))
        await harness.settle()
        await harness.advance(by: 1)
        await answerAll()
        await harness.advance(by: 1)
        // 1.5×, then 1.4×, each restarting sentence 6 again before 3 s were heard.
        await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: 0))
        await harness.settle()
        await harness.advance(by: 1)
        await answerAll()
        await harness.advance(by: 1)
        let releasedAt = harness.clock.now()
        await harness.scheduler.update(playing(at: 6, rate: 1.4, ramp: .retune(anchor: anchor(6)), stayed: 0))
        await harness.settle()
        for _ in 0..<4 {
            await harness.advance(by: 1)
            await answerAll()
        }
        // Under 3 s heard at the new speed: no First Request.
        let beforeFirst = harness.requests.count
        for stayed in [1.0, 2] {
            await harness.scheduler.update(playing(at: 6, rate: 1.4, ramp: .retune(anchor: anchor(6)), stayed: stayed, played: stayed))
            await harness.advance(by: 1)
        }
        #expect(harness.requests.count == beforeFirst)
        await harness.scheduler.update(playing(at: 6, rate: 1.4, ramp: .retune(anchor: anchor(6)), stayed: 3, played: 3))
        await harness.advance(by: 1)
        try #require(harness.requests.count == beforeFirst + 1)
        let first = harness.requests[beforeFirst]
        #expect(first.request.config.serverRate == "1.40")
        #expect(first.request.text.count > RetuneDefaults.firstStepCharacters(atSpeed: 1.4))
        #expect(first.request.text.count <= FirstRequestSize.defaultCharacters)
        #expect(first.at >= releasedAt + 3)

        func sent(at rate: String) -> [ScriptedProvider.Sent] {
            harness.requests.filter { $0.request.config.serverRate == rate }
        }
        // Each speed: its step (the anchor sentence, 20 × the speed), once.
        for (rate, speed) in [("1.30", 1.3), ("1.50", 1.5), ("1.40", 1.4)] {
            let step = try #require(sent(at: rate).first?.request.text)
            #expect(step.hasPrefix(sentences[6].ttsText))
            #expect(step.count <= max(RetuneDefaults.firstStepCharacters(atSpeed: speed), sentences[6].ttsText.count) + 1)
        }
        // The abandoned speeds: the step alone.
        #expect(sent(at: "1.30").count == 1)
        #expect(sent(at: "1.50").count == 1)
        #expect(sent(at: "1.40").count == 2)
    }

    /// A superseded 1,000-character flight never blocks the new step: its text is not
    /// covered for the new speed, and it holds no class slot.
    @Test func aSupersededLongFlightNeverBlocksTheNewStep() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([large])
        // Play from sentence 0: the first size; then, long after (80 s heard: the ramp is
        // over), a piece of the request size.
        await harness.scheduler.update(ListeningDemand(
            bookID: TestBook.id, playhead: anchor(0), activity: .waitingForNetwork(since: harness.clock.now()),
            seekGeneration: 1, ramp: .start(anchor: anchor(0))))
        await harness.settle()
        try #require(harness.requests.count == 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.scheduler.update(playing(at: 0, rate: 1, ramp: .start(anchor: anchor(0)), stayed: 80, played: 3))
        await harness.advance(by: 1)
        try #require(harness.requests.count == 2)
        let long = try #require(await harness.piece(of: 1))
        #expect(harness.requests[1].request.text.count > 500)
        // A release at 1.5× restarting a sentence inside the long flight's text, which is
        // still in flight.
        let inside = long.range.lowerBound + 1
        let sentences = try await harness.sentences()
        await harness.scheduler.update(playing(at: inside, rate: 1.5, ramp: .retune(anchor: anchor(inside)), stayed: 0))
        await harness.advance(by: 1)
        try #require(harness.requests.count == 3)
        #expect(harness.requests[2].request.config.serverRate == "1.50")
        #expect(await harness.piece(of: 2)?.range.lowerBound == inside)
        #expect(harness.requests[2].request.text.count
            <= max(RetuneDefaults.firstStepCharacters(atSpeed: 1.5), sentences[inside].ttsText.count) + 1)
        #expect(harness.requests[2].at - harness.requests[1].at <= 1.0 + 1e-9)
    }

    /// The re-anchor case (design-2 §1.5): when the sentence a restart anchors at is already
    /// in flight for the new speed, the step is skipped and the next step is the first size,
    /// from where that flight ends, after 3 s heard since the restart.
    @Test func aReanchorInsideTheFirstSizePieceSkipsTheStep() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([large])
        await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: 0))
        await harness.settle()
        try #require(harness.requests.count == 1)
        let step = try #require(await harness.piece(of: 0))
        await harness.advance(by: 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.advance(by: 1)
        #expect(harness.requests.count == 1)            // the first size waits for 3 s heard
        await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: 3, played: 3))
        await harness.advance(by: 1)
        try #require(harness.requests.count == 2)
        let first = try #require(await harness.piece(of: 1))
        #expect(first.range.lowerBound == step.range.upperBound)
        // Another restart at 1.5×, at the last sentence of the first-size piece still in
        // flight (here it is one sentence of 68 characters).
        let reanchor = first.range.upperBound - 1
        await harness.scheduler.update(playing(at: reanchor, rate: 1.5, ramp: .retune(anchor: anchor(reanchor)), stayed: 0))
        await harness.advance(by: 1)
        #expect(harness.requests.count == 2)            // nothing for the anchor: it is in flight
        await harness.answer(1, with: Responses.whole(Fixture.audio))
        await harness.advance(by: 1)
        #expect(harness.requests.count == 2)            // the first size waits for 3 s heard again
        await harness.scheduler.update(playing(
            at: reanchor, rate: 1.5, ramp: .retune(anchor: anchor(reanchor)), stayed: 3, played: 3))
        await harness.advance(by: 1)
        try #require(harness.requests.count == 3)
        let next = try #require(await harness.piece(of: 2))
        #expect(next.range.lowerBound == first.range.upperBound)
        #expect(harness.requests[2].request.text.count > RetuneDefaults.firstStepCharacters(atSpeed: 1.5))
    }

    /// A restart anchors at the playhead, but the scheduler does not rely on it: while the
    /// playhead is before the anchor, the sentences before it are never bought for the new
    /// fingerprint (RQ-facade-2).
    @Test func nothingBeforeTheAnchorIsBought() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start([large])
        await harness.scheduler.update(playing(at: 5, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: 0))
        await harness.settle()
        try #require(harness.requests.count == 1)
        let step = try #require(await harness.piece(of: 0))
        #expect(step.range.lowerBound == 6)
        // The step arrives while sentence 5 still plays; the first size waits for 3 s heard.
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.scheduler.update(playing(at: 5, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: 0))
        await harness.advance(by: 1)
        #expect(harness.requests.count == 1)
        // Not even later: nothing before the anchor while the ramp is in force.
        for stayed in [1.0, 2, 3, 4] {
            await harness.scheduler.update(playing(at: 5, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: stayed))
            await harness.advance(by: 1)
        }
        try #require(harness.requests.count >= 2)
        let first = try #require(await harness.piece(of: 1))
        #expect(first.range.lowerBound == step.range.upperBound)
        let sentences = try await harness.sentences()
        #expect(harness.requests.allSatisfy { !$0.request.text.hasPrefix(sentences[5].ttsText) })
    }

    /// requests-6 decision 50: the release restarts the sentence playing, so the coordinator
    /// anchors at the playhead. The new speed is bought its step (that sentence alone), then
    /// the first size once 3 s were heard, then the ramp; a release back to a speed whose
    /// audio is stored buys nothing there.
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
        await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: 0))
        await harness.settle()
        try #require(harness.requests.count == release + 1)
        let step = harness.requests[release].request
        #expect(step.config.serverRate == "1.50")
        #expect(step.text.hasPrefix(sentences[6].ttsText))
        #expect(step.text.count <= max(RetuneDefaults.firstStepCharacters(atSpeed: 1.5), sentences[6].ttsText.count) + 1)
        await harness.answer(release, with: Responses.whole(Fixture.audio))
        // Before 3 s heard at the new speed: nothing more.
        for stayed in [0.0, 1, 2] {
            await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: stayed, played: stayed))
            await harness.advance(by: 1)
        }
        #expect(harness.requests.count == release + 1)
        // At 3 s: the first size.
        await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: 3, played: 3))
        await harness.advance(by: 1)
        try #require(harness.requests.count == release + 2)
        #expect(harness.requests[release + 1].request.text.count <= FirstRequestSize.defaultCharacters)
        await harness.answer(release + 1, with: Responses.whole(Fixture.audio))
        // Then the ramp, once 4 × the time heard is more than what is queued (32 s of
        // fixture audio here): its second piece, at most 225 characters at 1.5×.
        for stayed in [4.0, 5, 6, 7, 8] {
            await harness.scheduler.update(playing(at: 6, rate: 1.5, ramp: .retune(anchor: anchor(6)), stayed: stayed, played: stayed))
            await harness.advance(by: 1)
        }
        let ramp = harness.requests.dropFirst(release + 2)
        #expect(ramp.first.map { $0.request.text.count > FirstRequestSize.defaultCharacters } == true)
        #expect(ramp.allSatisfy { $0.request.text.count <= 225 + 45 })

        // Back to 1× at sentence 6: its audio is stored, so nothing it covers is bought.
        let back = harness.requests.count
        first = back
        await harness.scheduler.update(playing(at: 6, rate: 1, ramp: .retune(anchor: anchor(6)), stayed: 0))
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 10, quiet: 3)
        var rebought: Set<Int> = []
        for (index, piece) in harness.piecesByRequest where index >= back && piece.chapter == 0 { rebought.formUnion(piece.range) }
        #expect(rebought.isDisjoint(with: covered), "\(rebought.sorted())")
        #expect(harness.requests.dropFirst(back).allSatisfy { $0.request.config.serverRate == nil })
    }
}
