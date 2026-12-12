import CoreModel
import Foundation
import ListeningContracts
import Testing
@testable import ListeningScheduler

// Owner question 20: a config's own synthesis time, measured on its whole answers (seconds
// from sending to the last byte per character sent), times a download on a voice of
// another service than Azure. Through the real scheduler and the scripted network.

@Suite struct MeasuredSynthesisTests {
    /// The characters of the piece request `index` asks for, while it is in flight.
    private func pieceCharacters(of index: Int, _ harness: SchedulerHarness) async throws -> Int {
        let id = harness.requests[index].request.id
        let flight = try #require(await harness.scheduler.flights.values.first { $0.requestID == id })
        return flight.piece.characterCount
    }

    /// Whole answers add their time and characters; a cut answer and one that took no time
    /// add nothing. Nil below 200 characters, then seconds over characters; gone with the
    /// config.
    @Test func wholeAnswersMeasureTheConfigsTimeUntilItIsRemoved() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        // A first piece of at most 80 characters: below what is needed.
        await harness.start([Configs.withFirstRequestSize(80, Configs.a)])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        let scheduler = harness.scheduler
        let needed = SchedulerTuning.measuredCharactersBeforeUse

        /// Waits for request `index` to be sent.
        func sent(_ index: Int) async throws {
            for _ in 0..<120 where harness.requests.count <= index { await harness.advance(by: 1) }
            try #require(harness.requests.count > index, "\(harness.requests.count) requests")
        }

        /// Answers request `index` whole, after `took` seconds, and plays from its piece, so
        /// the next is bought; its characters.
        func answer(_ index: Int, took: TimeInterval) async throws -> Int {
            try await sent(index)
            let count = try await pieceCharacters(of: index, harness)
            let piece = try #require(await harness.piece(of: index))
            let audio = SchedulerHarness.audio(for: harness.requests[index].request)
            await harness.answer(index, with: Responses.whole(audio, start: 10, end: 10 + took))
            await harness.listen(.playing, at: piece.range.lowerBound, chapter: piece.chapter, stayed: 30)
            return count
        }

        // The first whole answer is measured, but holds fewer characters than needed.
        let firstTook = 1.2
        var characters = try await answer(0, took: firstTook)
        var seconds = firstTook
        try #require(characters < needed)
        #expect(await scheduler.measuredSynthesis["a"]?.characters == characters)
        #expect(await scheduler.measuredSynthesisSecondsPerCharacter(configID: "a") == nil)

        // An answer that took no time adds nothing.
        _ = try await answer(1, took: 0)
        #expect(await scheduler.measuredSynthesis["a"]?.characters == characters)
        #expect(abs((await scheduler.measuredSynthesis["a"]?.seconds ?? 0) - seconds) < 1e-9)

        // Whole answers that took time, until 200 characters are measured.
        var next = 2
        while characters < needed {
            #expect(await scheduler.measuredSynthesisSecondsPerCharacter(configID: "a") == nil)
            try await sent(next)
            let took = 0.4 + 0.02 * Double(try await pieceCharacters(of: next, harness))
            characters += try await answer(next, took: took)
            seconds += took
            next += 1
        }
        let expected = seconds / Double(characters)
        let measured = try #require(await scheduler.measuredSynthesisSecondsPerCharacter(configID: "a"))
        #expect(abs(measured - expected) < 1e-9)
        #expect(await scheduler.measuredSynthesisSecondsPerCharacter(configID: "b") == nil)

        // A cut answer adds nothing.
        try await sent(next)
        await harness.answer(next, with: Responses.cut(Fixture.audio, start: 20, end: 120))
        #expect(await scheduler.measuredSynthesisSecondsPerCharacter(configID: "a") == measured)

        // Removing the config forgets its measurement.
        await scheduler.setConfigs([Configs.b])
        await harness.settle()
        #expect(await scheduler.measuredSynthesisSecondsPerCharacter(configID: "a") == nil)
    }
}
