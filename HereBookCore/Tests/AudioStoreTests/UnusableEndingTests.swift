@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// `PieceSink.failAsUnusable`: a silent response is discarded and remembered as "not from
/// this voice again" in one index transaction (PLAN 6.7), so that neither a kill nor an
/// index error can lose the verdict between discarding and remembering. The scheduler
/// needs nothing but the sink for it.
@Suite(.timeLimit(.minutes(1)))
struct UnusableEndingTests {
    let fixture = Fixture()
    let sentences = makeSentences(6)

    private func excluded(_ store: AudioStore) async throws -> [Range<Int>] {
        try await store.excludedSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
    }

    private func unsettled(_ store: AudioStore) async -> [Range<Int>] {
        await store.unsettledSentenceRanges(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
    }

    @Test func theRowBecomesTheVerdictInOneTransactionAndTheFileGoes() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 1..<4)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))
        await sink.seal()
        let callsBefore = fixture.journal.entries.count

        try await sink.failAsUnusable()

        let row = try #require(fixture.index.row(planned.id))
        #expect(row.state == .unusable)
        #expect(row.piece.sentences == planned.sentences)
        #expect(row.piece.byteCount == 0 && row.piece.duration == 0)
        #expect(fixture.fileNames.isEmpty)
        // One change of the index, made before the file is touched: there is no moment
        // at which the range is neither arriving nor excluded.
        #expect(Array(fixture.journal.entries.dropFirst(callsBefore)) == ["index.update", "file.unlink"])
        #expect(try await excluded(store) == [1..<4])
        #expect(await unsettled(store) == [])
        #expect(try await store.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences).holes(in: 0..<6) == [0..<6])
        #expect(fixture.events(.pieceUnusable) == [StorageDiagnostic(.pieceUnusable, bytes: 1_440)])
        #expect(fixture.events(.pieceDiscarded).isEmpty)

        // The sink has ended.
        await #expect(throws: PieceWriteError.closed) { try await sink.append(audio(10)) }
        await #expect(throws: PieceWriteError.closed) { _ = try await sink.finish(timing(10, sentences: 3)) }
        await #expect(throws: PieceWriteError.closed) { try await sink.fail(keeping: nil) }
        await #expect(throws: PieceWriteError.closed) { try await sink.failAsUnusable() }
        await #expect(throws: PieceReadError.removed) { _ = try await sink.bytes.read(at: 0, maxLength: 100) }
        await #expect(throws: PieceReadError.removed) { _ = try await store.bytes(for: planned.id) }
    }

    @Test func aWaitingReaderLearnsThatThePieceIsGone() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(100))
        let source = sink.bytes
        let reader = Task { try await source.read(at: 100, maxLength: 50) }
        await settle()

        // Not sealed by the caller: the reader must not take a seal for the end.
        try await sink.failAsUnusable()

        await #expect(throws: PieceReadError.removed) { _ = try await reader.value }
    }

    @Test func anIndexThatRefusesLosesNeitherTheResponseNorTheChanceToRepeat() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))

        fixture.index.fail(.update)
        await #expect(throws: PieceWriteError.index) { try await sink.failAsUnusable() }

        let row = try #require(fixture.index.row(planned.id))
        #expect(row.state == .partial)
        #expect(fixture.fileNames == [row.fileName + ".partial"])
        // Still in flight for every planner: nobody sends these sentences meanwhile.
        #expect(await unsettled(store) == [0..<3])
        // The attempt sealed the sink, as every ending does.
        #expect(await sink.bytes.progress() == PieceByteProgress(availableBytes: 1_440, hasEnded: true))
        #expect(fixture.events(.pieceUnusable).isEmpty)

        fixture.index.heal()
        try await sink.failAsUnusable()
        #expect(fixture.index.row(planned.id)?.state == .unusable)
        #expect(fixture.fileNames.isEmpty)
        #expect(try await excluded(store) == [0..<3])
    }

    @Test func killedBetweenTheVerdictAndRemovingTheFile() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        let store = fixture.store()
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))
        fixture.faults.fail(.unlink, code: EIO)
        try await sink.failAsUnusable()
        fixture.faults.clear()
        #expect(fixture.fileNames.count == 1)

        let relaunched = fixture.store()
        let result = try await relaunched.reconcile()

        // The verdict survives; the file under it is not a leftover and not audio.
        #expect(result.leftovers.isEmpty)
        #expect(result.removedRows == 0)
        #expect(result.removedFiles == 1)
        #expect(fixture.fileNames.isEmpty)
        #expect(fixture.index.row(planned.id)?.state == .unusable)
        #expect(try await excluded(relaunched) == [0..<3])
    }

    @Test func aRowThatVanishedIsNotPutBack() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))
        fixture.index.dropBehindTheStoresBack(planned.id)

        await #expect(throws: PieceWriteError.closed) { try await sink.failAsUnusable() }

        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
        await #expect(throws: PieceReadError.removed) { _ = try await sink.bytes.read(at: 0, maxLength: 100) }
        #expect(fixture.events(.pieceUnusable).isEmpty)
        #expect(fixture.events(.pieceDiscarded) == [StorageDiagnostic(.pieceDiscarded, bytes: 1_440)])
    }

    @Test func aSinkThatHasEndedIsRefused() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))
        let stored = try await sink.finish(timing(10, sentences: 3))

        await #expect(throws: PieceWriteError.closed) { try await sink.failAsUnusable() }

        // Stored audio is not turned into a verdict by this call.
        #expect(fixture.index.row(stored.id)?.state == .complete)
        #expect(fixture.fileNames.count == 1)
    }

    /// A sink opened again for the same id later is another sink: the first one's ending
    /// cannot end it.
    @Test func anOlderSinkForTheSameIDCannotEndANewerOne() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let first = try await store.openSink(for: planned)
        try await first.append(audio(1_440))
        try await first.fail(keeping: nil)
        let second = try await store.openSink(for: planned)
        try await second.append(audio(1_440))

        await #expect(throws: PieceWriteError.closed) { try await first.failAsUnusable() }

        #expect(fixture.index.row(planned.id)?.state == .partial)
        try await second.failAsUnusable()
        #expect(fixture.index.row(planned.id)?.state == .unusable)
    }

    /// A leftover whose bytes turn out to be silence, also one that was renamed before the
    /// process ended: the file is found under the name it has.
    @Test func aLeftoverCanEndAsUnusable() async throws {
        let renamed = plannedPiece(sentences, 0..<3)
        let partial = plannedPiece(sentences, 3..<5)
        do {
            let store = fixture.store()
            let first = try await store.openSink(for: renamed)
            try await first.append(audio(1_440))
            fixture.index.fail(.update)
            await #expect(throws: PieceWriteError.index) { _ = try await first.finish(timing(10, sentences: 3)) }
            fixture.index.heal()
            let second = try await store.openSink(for: partial)
            try await second.append(audio(700))
        }
        #expect(fixture.fileNames.count == 2)

        let relaunched = fixture.store()
        let leftovers = try await relaunched.reconcile().leftovers
        let found: Set<UUID> = Set(leftovers.map(\.record.id))
        #expect(found == [renamed.id, partial.id])
        for leftover in leftovers { try await leftover.sink.failAsUnusable() }

        #expect(fixture.index.rows.map(\.state) == [.unusable, .unusable])
        #expect(fixture.fileNames.isEmpty)
        #expect(try await excluded(relaunched) == [0..<5])
        #expect(try await relaunched.reconcile().leftovers.isEmpty)
    }

    /// The two-step way stays for sentences that have no sink; while the sink's row is
    /// there it cannot be used by mistake.
    @Test func recordingAVerdictBesideAnOpenSinkIsRefused() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        _ = try await store.openSink(for: planned)

        await #expect(throws: AudioStoreError.index) { try await store.recordUnusable(planned) }
        #expect(fixture.index.row(planned.id)?.state == .partial)
    }
}
