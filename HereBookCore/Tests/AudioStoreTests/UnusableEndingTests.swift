@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// A voice's verdict on a range (`AudioStore.recordUnusable`: a 400 or 415 twice, PLAN 6.7
/// "marked for the next config"): a row without a file. No sink ends as unusable, so a
/// file under such a row is not audio.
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

    /// A file under an `.unusable` row, however it got there (builds before 15 could end a
    /// sink as unusable, and one killed between the row and the file left one): the
    /// verdict stays, and the file is no leftover and not audio.
    @Test func aFileUnderAVerdictIsRemoved() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        let store = fixture.store()
        try await store.recordUnusable(planned)
        let row = try #require(fixture.index.row(planned.id))
        try fixture.plant(row.fileName, audio(1_440))
        #expect(fixture.fileNames.count == 1)

        let relaunched = fixture.store()
        let result = try await relaunched.reconcile()

        #expect(result.leftovers.isEmpty)
        #expect(result.removedRows == 0)
        #expect(result.removedFiles == 1)
        #expect(fixture.fileNames.isEmpty)
        #expect(fixture.index.row(planned.id)?.state == .unusable)
        #expect(try await excluded(relaunched) == [0..<3])
        #expect(await unsettled(relaunched) == [])
    }

    /// A verdict is for sentences that have no sink; while a sink's row is there it cannot
    /// be written by mistake.
    @Test func recordingAVerdictBesideAnOpenSinkIsRefused() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        _ = try await store.openSink(for: planned)

        await #expect(throws: AudioStoreError.index) { try await store.recordUnusable(planned) }
        #expect(fixture.index.row(planned.id)?.state == .partial)
    }
}
