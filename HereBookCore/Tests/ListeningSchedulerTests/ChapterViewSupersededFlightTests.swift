import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// design-2 §1.5: only flights of the current fingerprints count as covered; a flight of a
// superseded speed gives up its limiter class slot and holds no share of the healthy cap;
// in the gate's single-flight states the new piece still waits for it.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct ChapterViewSupersededFlightTests {
    @Test func onlyFlightsOfTheCurrentVoicesCountAsInFlight() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let sentences = try await harness.sentences()
        let current = ConfigRoster.voice(Configs.azureA, at: 1.5).fingerprint
        let old = Configs.azureA.fingerprint
        let view = ChapterView(
            chapter: chapterZero, sentences: sentences,
            voices: [ChapterView.Voice(
                configID: "a", fingerprint: current,
                coverage: CoverageMap(chapterIndex: 0, fingerprint: current, sentences: sentences, pieces: []),
                excluded: RangeSet())],
            unsettledByFingerprint: [current: RangeSet(20..<21), old: RangeSet(30..<31)],
            inFlightByFingerprint: [old: RangeSet(0..<5), current: RangeSet(10..<12)])
        #expect(view.inFlight(forVoiceAt: 0) == RangeSet(10..<12).union(RangeSet(20..<21)))
        #expect(!view.inFlight(forVoiceAt: 0).contains(0))
        // Per fingerprint, the superseded one is still there for whoever needs it.
        #expect(view.inFlightByFingerprint[old] == RangeSet(0..<5))
    }

    /// An old-speed flight neither covers its text nor takes the class slot or the healthy
    /// cap: the new speed's piece for the same text goes out a second later (the limiter's
    /// spacing), while the old one is still in flight.
    @Test func anOldSpeedFlightDoesNotCoverTextOrHoldItsSlot() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        let old = try #require(await harness.piece(of: 0))
        // A speed commit while it is in flight (Play after a paused change: the retune's cut
        // is done at once).
        await harness.scheduler.update(ListeningDemand(
            bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0),
            activity: .waitingForNetwork(since: harness.clock.now()), rate: 1.5, seekGeneration: 1,
            ramp: .retune(anchor: SentencePosition(chapterIndex: 0, sentenceIndex: 0))))
        await harness.settle()
        let flight = try #require(await harness.scheduler.flights.values.first)
        #expect(flight.classSlotYielded)
        await harness.advance(by: 1)
        try #require(harness.requests.count == 2)
        #expect(harness.requests[1].request.config.serverRate == "1.50")
        let new = try #require(await harness.piece(of: 1))
        #expect(new.range.lowerBound == old.range.lowerBound)
        // The new speed's flights count for its cap, not the old one's.
        let usage = await harness.scheduler.keys["fp-a"]?.limiter.usage()
        #expect(usage?.inFlight[.interactive] == 1)
    }

    /// In a single-flight state of the gate (here `degraded` after a loss), the new piece
    /// waits for the old flight to settle: the gate's own rule, untouched.
    @Test func inASingleFlightStateTheNewPieceWaitsForTheOldOne() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        await harness.answer(0, with: Responses.noAnswer())
        // The loss gap, then a check and one piece at 1×.
        for _ in 0..<20 where harness.requests.count < 2 { await harness.advance(by: 1) }
        try #require(harness.requests.count == 2)
        let gate = await harness.scheduler.gate
        let state = gate.state(for: "a", now: harness.clock.now())
        #expect(state != .healthy)
        // A speed commit while it is in flight: nothing at the new speed until it settles.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        for _ in 0..<5 { await harness.advance(by: 1) }
        #expect(harness.requests.count == 2)
        await harness.answer(1, with: Responses.whole(Fixture.audio))
        for _ in 0..<10 where harness.requests.count < 3 { await harness.advance(by: 1) }
        try #require(harness.requests.count == 3)
        #expect(harness.requests[2].request.config.serverRate == "1.50")
    }
}
