import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
@testable import ListeningScheduler

/// A book deleted while its response is in flight (the facade: `forgetBook`, then
/// `AudioStore.removeBook`, then the book's row). The network delivered the response whole:
/// PLAN 6.7 "200, complete -> used". Deleting a book is the listener's act, not a network
/// cut and not a store failure: no loss is booked, the link stays as it was, and text for
/// the next book is not held.
@Suite struct BookDeletionTests {
    static let otherBook = "0f3b6c1d-2a4e-4b8f-9c7d-5e6f7a8b9c0d"

    /// Request 0 is in flight for `TestBook`; a second book is in the library.
    static func harnessWithARequestInFlight() async throws -> SchedulerHarness {
        let harness = try SchedulerHarness()
        try harness.addBook(otherBook, chapters: TestBook.chapters(count: 1, repeats: 1))
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        return harness
    }

    /// Whatever the deletion did to the response, the request settles as received and
    /// nothing waits on it.
    static func expectNoCost(_ harness: SchedulerHarness, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(harness.requestDiagnostics().map(\.outcome) == [.complete], sourceLocation: sourceLocation)
        let counted = BillableCounter.count(text: harness.requests[0].request.text, config: harness.requests[0].request.config)
        let totals = try #require(await harness.scheduler.ledger(forKey: "fp-a")?.totals(), sourceLocation: sourceLocation)
        #expect(totals == UsageTotals(committed: counted), "ledger \(totals)", sourceLocation: sourceLocation)
        let link = await harness.link()
        #expect(link.state == .healthy, "state \(String(describing: link.state))", sourceLocation: sourceLocation)
        #expect(link.lostInLastHour == 0, sourceLocation: sourceLocation)
        let held = await harness.scheduler.storeBlockedUntil
        #expect(held == nil, "text held until \(String(describing: held))", sourceLocation: sourceLocation)

        // The next book's first piece goes after the seek debounce and the limiter's 1 s
        // spacing from the first request.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, book: otherBook, rate: 1.5)
        await harness.advance(by: 1)
        #expect(harness.requests.count == 2, sourceLocation: sourceLocation)
        #expect(await harness.piece(of: 1)?.chapter == 0, sourceLocation: sourceLocation)
    }

    /// A third of the answer arrives, the book is deleted (its open sink goes with it), then
    /// the rest arrives and the stream ends cleanly. The analysis loses its bytes and the
    /// appends are refused, as for a book that is gone.
    @Test func aResponseArrivingAtTheDeletionCostsNothing() async throws {
        let harness = try await Self.harnessWithARequestInFlight()
        defer { harness.removeFiles() }
        let events = Responses.whole(Fixture.audio, chunks: 3)
        await harness.answer(0, with: Array(events.prefix(2)))
        #expect(await harness.scheduler.flights.values.first?.sink != nil)

        try await harness.deleteBook(TestBook.id)
        await harness.answer(0, with: Array(events.dropFirst(2)))
        try await Self.expectNoCost(harness)
        #expect(try harness.database.audioPieces.summaries(bookID: TestBook.id).isEmpty)
    }

    /// The answer starts after the deletion: the index refuses the piece's row, since the
    /// book's row is gone.
    @Test func aResponseStartingAfterTheDeletionCostsNothing() async throws {
        let harness = try await Self.harnessWithARequestInFlight()
        defer { harness.removeFiles() }
        try await harness.deleteBook(TestBook.id)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        try await Self.expectNoCost(harness)
    }
}
