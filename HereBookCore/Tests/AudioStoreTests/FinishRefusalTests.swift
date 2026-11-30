@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// `finish` stores a file as the whole response, so it refuses a file that is not one:
/// `fail(keeping:)` cuts the file before it syncs, renames and indexes, and when one of
/// those later steps throws the sink stays open over the kept part only; and a leftover is
/// never completed from its row (`PieceSink`). Otherwise the row would claim every planned
/// sentence for audio that ends after the first, and nobody would buy the rest again.
///
/// The first case was found by a reviewer's random-sequence probe (1,500 seeds of 120 store
/// calls with failing steps).
@Suite(.timeLimit(.minutes(1)))
struct FinishRefusalTests {
    let fixture = Fixture()
    let sentences = makeSentences(6)

    @Test func aFileTheStoreHasCutIsNotStoredAsTheWholeResponse() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(3_000))

        // The salvage keeps one sentence; the cut is made, the index then refuses.
        fixture.index.fail(.update)
        await #expect(throws: PieceWriteError.index) {
            try await sink.fail(keeping: salvage(planned, keeping: 1, byteCount: 720, seconds: 3))
        }
        fixture.index.heal()
        #expect(await sink.bytes.progress() == PieceByteProgress(availableBytes: 720, hasEnded: true))

        // "The call may be repeated" is about the same call. A `finish` now has 720 bytes
        // of a 3,000-byte response under it.
        await #expect(throws: PieceWriteError.invalidSalvage) { _ = try await sink.finish(timing(10, sentences: 3)) }

        #expect(fixture.index.row(planned.id)?.state == .partial)
        var coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(coverage.holes(in: 0..<3) == [0..<3])

        // The sink is still open: the salvage that was asked for can be repeated.
        let kept = try await sink.fail(keeping: salvage(planned, keeping: 1, byteCount: 720, seconds: 3))
        #expect(kept?.sentences.count == 1)
        coverage = try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        // Sentences 1 and 2 have no audio: they stay holes.
        #expect(coverage.holes(in: 0..<3) == [1..<3])
    }

    /// A salvage that keeps every received byte cuts nothing off: when it could not be
    /// indexed, the file is still all that arrived, and what `finish` may do with it is
    /// what it might have done before.
    @Test func aSalvageThatDroppedNoByteDoesNotBlockFinish() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(3_000))
        fixture.index.fail(.update)
        await #expect(throws: PieceWriteError.index) {
            try await sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 3_000, seconds: 12))
        }
        fixture.index.heal()

        #expect(try await sink.finish(timing(12, sentences: 3)).byteCount == 3_000)
    }

    /// `PieceSink`: "A leftover is never taken for a whole response and never completed
    /// from its row: the caller analyzes its bytes as a cut response and ends it with
    /// `fail(keeping:)`". The store is the only place that knows a sink is a leftover.
    @Test func aLeftoverIsNotStoredAsTheWholeResponse() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        do {
            // Killed after 100 bytes of a three-sentence response.
            let sink = try await fixture.store().openSink(for: planned)
            try await sink.append(audio(100))
        }
        let relaunched = fixture.store()
        let leftover = try #require(try await relaunched.reconcile().leftovers.first)

        await #expect(throws: PieceWriteError.invalidSalvage) {
            _ = try await leftover.sink.finish(timing(10, sentences: 3))
        }

        #expect(fixture.index.row(planned.id)?.state == .partial)
        let coverage = try await relaunched.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(coverage.holes(in: 0..<3) == [0..<3])
        // Still a leftover, still to be ended through `fail`.
        #expect(try await relaunched.reconcile().leftovers.map { $0.sink.pieceID } == [planned.id])
        try await leftover.sink.fail(keeping: nil)
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }
}
