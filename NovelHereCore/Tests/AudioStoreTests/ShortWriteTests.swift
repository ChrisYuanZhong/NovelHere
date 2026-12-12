@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// A write that stored part of a chunk before it failed (a disk that fills up in the middle
/// of a chunk; `PosixFiles.write` says "After a throw some of it may be in the file"). The
/// store cannot follow the response any more: nothing of it is kept (decision 81), its
/// readers read the bytes that were accepted and nothing of the torn chunk, and the next
/// launch finds nothing.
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
        #expect(try await sink.bytes.read(at: 0, maxLength: 10_000).count == 1_440)
        return sink
    }

    @Test func aShortWriteIsNeverStored() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await sinkAfterAShortWrite(store, planned)

        await #expect(throws: PieceWriteError.io(code: ENOSPC)) { _ = try await sink.finish(timing(10, sentences: 3)) }
        #expect(fixture.index.row(planned.id)?.state == .partial)
        #expect(fixture.journal.count("file.rename") == 0)
    }

    @Test func readersOfAShortWriteGetTheAcceptedBytesThenLearnTheTransferBroke() async throws {
        let store = fixture.store()
        let planned = plannedPiece(sentences, 0..<3)
        let sink = try await sinkAfterAShortWrite(store, planned)
        let source = sink.bytes
        let waiting = Task { try await source.read(at: 1_440, maxLength: 100) }
        await settle()

        try await sink.fail()

        await #expect(throws: PieceReadError.broken) { _ = try await waiting.value }
        #expect(try await source.read(at: 0, maxLength: 5_000) == audio(1_440))
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
    }

    @Test func nothingOfAShortWriteSurvivesTheNextLaunch() async throws {
        let planned = plannedPiece(sentences, 0..<3)
        do {
            let sink = try await sinkAfterAShortWrite(fixture.store(), planned)
            try await sink.fail()
        }

        let relaunched = fixture.store()
        let result = try await relaunched.reconcile()

        #expect(result.leftovers.isEmpty)
        #expect(fixture.index.rows.isEmpty)
        #expect(fixture.fileNames.isEmpty)
        let coverage = try await relaunched.coverage(bookID: bookA, chapterIndex: 0, fingerprint: voice, sentences: sentences)
        #expect(coverage.holes(in: 0..<3) == [0..<3])
    }
}
