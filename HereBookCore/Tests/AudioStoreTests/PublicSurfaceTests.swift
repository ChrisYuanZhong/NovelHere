import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning

/// What an app-level adapter of the store, its fakes and its previews need: the store's
/// result types can be made outside the module. This file imports `AudioStore` without
/// `@testable`, so it does not compile when one of the initialisers is not public.
@Suite struct PublicSurfaceTests {
    private final class NoSink: PieceSink {
        let pieceID = UUID()
        var bytes: any PieceByteSource { NoBytes() }
        func append(_ data: Data) async throws {}
        func seal() async {}
        func finish(_ timing: PieceTiming) async throws -> StoredPiece { throw PieceWriteError.closed }
        func fail(keeping salvage: SalvagedAudio?) async throws -> StoredPiece? { nil }
        func failAsUnusable() async throws {}
    }

    private struct NoBytes: PieceByteSource {
        func read(at offset: Int, maxLength: Int) async throws -> Data { Data() }
        func progress() async -> PieceByteProgress { PieceByteProgress(availableBytes: 0, hasEnded: true) }
    }

    @Test func resultTypesCanBeBuiltByAFake() {
        let piece = StoredPiece(
            bookID: "book", chapterIndex: 2, utf16Range: 0..<10, sentences: [],
            fingerprint: VoiceFingerprint(serviceFamily: "azure", voice: "v", outputFormat: "f"),
            duration: 0, byteCount: 0, createdAt: Date(timeIntervalSince1970: 0))
        let sink = NoSink()
        let leftover = Leftover(record: PieceRecord(piece: piece, fileName: "a/2/b.mp3", state: .partial), sink: sink)
        #expect(leftover.record.piece == piece)
        #expect(leftover.sink.pieceID == sink.pieceID)

        let reconciliation = Reconciliation(leftovers: [leftover], removedRows: 1, removedFiles: 2, freedBytes: 300)
        #expect(reconciliation.leftovers.count == 1)
        #expect(reconciliation.removedRows == 1 && reconciliation.removedFiles == 2 && reconciliation.freedBytes == 300)
        let nothing = Reconciliation()
        #expect(nothing.leftovers.isEmpty && nothing.removedRows == 0 && nothing.removedFiles == 0 && nothing.freedBytes == 0)

        let summary = BookAudioSummary(
            bookID: "book", pieceCount: 3, byteCount: 4_320, seconds: 30, pinnedByteCount: 1_440, pinnedSeconds: 10)
        #expect(summary.id == "book")
        #expect(summary == BookAudioSummary(
            bookID: "book", pieceCount: 3, byteCount: 4_320, seconds: 30, pinnedByteCount: 1_440, pinnedSeconds: 10))
        #expect(BookAudioSummary(bookID: "empty").pieceCount == 0)
    }
}
