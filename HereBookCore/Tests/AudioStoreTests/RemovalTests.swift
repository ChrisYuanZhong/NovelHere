@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// Removing pieces and whole books: rows and files go together.
@Suite(.timeLimit(.minutes(1)))
struct RemovalTests {
    let fixture = Fixture()
    let sentences = makeSentences(8)

    @Test func removingABookEndsItsOpenSinksAndDeletesItsDirectory() async throws {
        let store = fixture.store()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<2))
        let storedReader = try await store.bytes(for: stored.id)
        let arrivingPiece = plannedPiece(sentences, 2..<4, chapter: 1)
        let arriving = try await store.openSink(for: arrivingPiece)
        try await arriving.append(audio(720))
        let source = arriving.bytes
        let suspended = Task { try await source.read(at: 720, maxLength: 100) }
        try await store.recordUnusable(plannedPiece(sentences, 4..<5))
        let other = try await storeComplete(store, plannedPiece(sentences, 0..<2, book: bookB))
        await settle()

        try await store.removeBook(bookA)

        // Readers of the response that was arriving, suspended or not, and of stored audio.
        await #expect(throws: PieceReadError.removed) { _ = try await suspended.value }
        await #expect(throws: PieceReadError.removed) { _ = try await source.read(at: 0, maxLength: 10) }
        await #expect(throws: PieceReadError.removed) { _ = try await storedReader.read(at: 0, maxLength: 10) }
        // The sink has ended as if failed with nothing kept.
        await #expect(throws: PieceWriteError.closed) { try await arriving.append(audio(10)) }
        await #expect(throws: PieceWriteError.closed) { _ = try await arriving.finish(timing(5, sentences: 2)) }
        await #expect(throws: PieceWriteError.closed) { try await arriving.fail(keeping: nil) }
        // All three kinds of row are gone, and the directory with them.
        #expect(fixture.index.rows.map(\.id) == [other.id])
        #expect(!fixture.exists(bookA))
        #expect(fixture.fileNames == [fixture.fileName(of: other.id)])
        #expect(await store.unsettledSentenceRanges(bookID: bookA, chapterIndex: 1, fingerprint: voice, sentences: sentences) == [])
        // Rows before files.
        #expect(fixture.journal.only("index.remove", "file.unlink") == ["index.remove", "file.unlink"])
        #expect(fixture.events(.pieceDiscarded) == [StorageDiagnostic(.pieceDiscarded, count: 2, bytes: 2_160)])
    }

    @Test func removingABookDeletesItsDirectoryEvenWhenNoRowIsLeft() async throws {
        let store = fixture.store()
        try fixture.plant("\(bookA)/3/\(UUID().uuidString.lowercased()).mp3", audio(500))
        #expect(fixture.exists(bookA))

        try await store.removeBook(bookA)
        // And a book that never had audio is not an error.
        try await store.removeBook(bookB)

        #expect(!fixture.exists(bookA))
    }

    @Test func aBookIsNotHalfRemovedWhenTheIndexRefuses() async throws {
        let store = fixture.store()
        let stored = try await storeComplete(store, plannedPiece(sentences, 0..<2))
        let arriving = try await store.openSink(for: plannedPiece(sentences, 2..<4))
        try await arriving.append(audio(720))

        fixture.index.fail(.remove)
        await #expect(throws: AudioStoreError.index) { try await store.removeBook(bookA) }

        #expect(fixture.fileNames.count == 2)
        #expect(fixture.index.rows.count == 2)
        try await arriving.append(audio(720))
        #expect(try await readAll(try await store.bytes(for: stored.id)) == audio(1_440))

        fixture.index.heal()
        try await store.removeBook(bookA)
        #expect(fixture.index.rows.isEmpty)
        #expect(!fixture.exists(bookA))
    }

    @Test func aDirectoryThatCannotBeDeletedIsReported() async throws {
        let store = fixture.store()
        try await storeComplete(store, plannedPiece(sentences, 0..<2))

        fixture.faults.fail(.unlink, code: EBUSY)
        await #expect(throws: AudioStoreError.io(code: EBUSY)) { try await store.removeBook(bookA) }

        // The rows are gone; the files are orphans for the next reconciliation.
        #expect(fixture.index.rows.isEmpty)
        fixture.faults.clear()
        #expect(try await store.reconcile().removedFiles == 1)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func removingPiecesByIDRemovesRowsAndFilesTogether() async throws {
        let store = fixture.store()
        let first = try await storeComplete(store, plannedPiece(sentences, 0..<2), bytes: audio(1_000), seconds: 4)
        let second = try await storeComplete(store, plannedPiece(sentences, 2..<4), bytes: audio(2_000), seconds: 8)
        let third = try await storeComplete(store, plannedPiece(sentences, 4..<6), bytes: audio(3_000), seconds: 12)
        let unusable = plannedPiece(sentences, 6..<7)
        try await store.recordUnusable(unusable)
        let arrivingPiece = plannedPiece(sentences, 7..<8)
        let arriving = try await store.openSink(for: arrivingPiece)
        try await arriving.append(audio(720))

        let removed = try await store.remove(ids: [first.id, third.id, unusable.id, arrivingPiece.id, UUID()])

        #expect(removed == StoredAudioAmount(pieceIDs: [first.id, third.id], byteCount: 4_000, seconds: 16))
        // The response that is arriving is only ever ended through its sink.
        #expect(Set(fixture.index.rows.map(\.id)) == [second.id, arrivingPiece.id])
        #expect(fixture.fileNames.count == 2)
        #expect(try await arriving.finish(timing(3, sentences: 1)).byteCount == 720)
        #expect(fixture.events(.pieceDiscarded) == [StorageDiagnostic(.pieceDiscarded, count: 2, bytes: 4_000)])
    }
}
