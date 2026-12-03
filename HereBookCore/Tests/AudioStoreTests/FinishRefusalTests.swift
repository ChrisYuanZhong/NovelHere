@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// `finish` stores a file as the whole response, so it refuses a file that is not one: one
/// whose bytes a `fail` the index refused has ended broken, and a leftover, which is never
/// completed from its row (`PieceSink`). Otherwise the row would claim every planned
/// sentence for audio that may end after the first, and nobody would buy the rest again.
///
/// The first case was found by a reviewer's random-sequence probe (1,500 seeds of 120 store
/// calls with failing steps), when a `fail` still cut the file to a kept part.
@Suite(.timeLimit(.minutes(1)))
struct FinishRefusalTests {
    let fixture = Fixture()
    let sentences = makeSentences(6)

    @Test func bytesAFailEndedBrokenAreNotStoredAsTheWholeResponse() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(3_000))

        // The transfer broke; the bytes end broken, then the index refuses.
        fixture.index.fail(.remove)
        await #expect(throws: PieceWriteError.index) { try await sink.fail() }
        fixture.index.heal()
        #expect(try await sink.bytes.read(at: 0, maxLength: 10_000).count == 3_000)
        await #expect(throws: PieceReadError.broken) { _ = try await sink.bytes.read(at: 3_000, maxLength: 10) }

        // "The call may be repeated" is about the same call. A `finish` now has a broken
        // transfer under it.
        await #expect(throws: PieceWriteError.notWhole) { _ = try await sink.finish(timing(10, sentences: 3)) }

        #expect(fixture.index.row(planned.id)?.state == .partial)
        let coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(coverage.holes(in: 0..<3) == [0..<3])

        // The sink is still open: the `fail` that was asked for can be repeated.
        try await sink.fail()
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    /// `PieceSink`: "A leftover is never taken for a whole response and never completed
    /// from its row". The store is the only place that knows a sink is a leftover.
    @Test func aLeftoverIsNotStoredAsTheWholeResponse() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        do {
            // Killed after 100 bytes of a three-sentence response.
            let sink = try await fixture.store().openSink(for: planned)
            try await sink.append(audio(100))
        }
        let relaunched = fixture.store()
        let leftover = try #require(try await relaunched.reconcile().leftovers.first)

        await #expect(throws: PieceWriteError.notWhole) {
            _ = try await leftover.sink.finish(timing(10, sentences: 3))
        }

        #expect(fixture.index.row(planned.id)?.state == .partial)
        let coverage = try await relaunched.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(coverage.holes(in: 0..<3) == [0..<3])
        // Still a leftover, still to be ended through `fail`.
        #expect(try await relaunched.reconcile().leftovers.map { $0.sink.pieceID } == [planned.id])
        try await leftover.sink.fail()
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }
}
