@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// A write that stored part of a chunk before it failed (a disk that fills up in the middle
/// of a chunk; `PosixFiles.write` says "After a throw some of it may be in the file"),
/// followed by a salvage that keeps every byte that was accepted. The file must end up as
/// long as its row says, or the next launch takes the piece for damage and removes it.
@Suite(.timeLimit(.minutes(1)))
struct ShortWriteTests {
    let fixture = Fixture()
    let sentences = makeSentences(6)

    /// Opens a sink, appends 1,440 good bytes, then a chunk of which 300 bytes reach the
    /// file before the write fails with `ENOSPC`. The fault seam makes a step do nothing,
    /// so the bytes that did fit are put into the partial file by hand, at the offset
    /// `pwrite` would have used.
    private func sinkAfterAShortWrite(_ store: AudioStore, _ planned: StoredPiece) async throws -> any PieceSink {
        let sink = try await store.openSink(for: planned)
        try await sink.append(audio(1_440))
        let handle = try FileHandle(forWritingTo: fixture.url(fixture.fileName(of: planned.id) + ".partial"))
        try handle.seekToEnd()
        try handle.write(contentsOf: audio(300, seed: 9))
        try handle.close()
        fixture.faults.fail(.write, code: ENOSPC)
        await #expect(throws: PieceWriteError.io(code: ENOSPC)) { try await sink.append(audio(720, seed: 9)) }
        fixture.faults.clear()
        #expect(await sink.bytes.progress().availableBytes == 1_440)
        return sink
    }

    @Test func aSalvageOfEveryAcceptedByteCutsOffWhatTheFailedWriteLeft() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await sinkAfterAShortWrite(store, planned)

        let kept = try await sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 1_440, seconds: 10))

        #expect(kept?.byteCount == 1_440)
        let row = try #require(fixture.index.row(planned.id))
        #expect(row.state == .complete)
        // The file must be the audio the row describes, not that plus the torn chunk.
        #expect(fixture.contents(row.fileName) == audio(1_440))
        // A store that opens the file anew finds the size its row names.
        #expect(try await readAll(try await fixture.store().bytes(for: planned.id)) == audio(1_440))
    }

    @Test func aCutThatCannotBeMadeLeavesThePiecePartial() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await sinkAfterAShortWrite(store, planned)

        fixture.faults.fail(.truncate, code: EIO)
        await #expect(throws: PieceWriteError.io(code: EIO)) {
            try await sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 1_440, seconds: 10))
        }
        fixture.faults.clear()

        // Not stored with the torn chunk under it.
        #expect(fixture.index.row(planned.id)?.state == .partial)
        #expect(fixture.journal.count("file.rename") == 0)
        let kept = try await sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 1_440, seconds: 10))
        #expect(kept?.byteCount == 1_440)
        #expect(fixture.contents(fixture.fileName(of: planned.id)) == audio(1_440))
    }

    @Test func theSalvagedPieceSurvivesTheNextLaunch() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        do {
            let sink = try await sinkAfterAShortWrite(fixture.store(), planned)
            _ = try await sink.fail(keeping: salvage(planned, keeping: 3, byteCount: 1_440, seconds: 10))
        }
        #expect(fixture.index.row(planned.id)?.state == .complete)

        let relaunched = fixture.store()
        let result = try await relaunched.reconcile()

        // Paid for, salvaged, reported as stored: it must still be there.
        #expect(result.removedRows == 0)
        #expect(fixture.index.row(planned.id)?.state == .complete)
        let coverage = try await relaunched.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(coverage.holes(in: 0..<3) == [])
    }
}
