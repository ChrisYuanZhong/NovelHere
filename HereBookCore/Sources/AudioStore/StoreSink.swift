import Foundation
import ListeningContracts
import TTSPlanning

/// The `PieceSink` of one piece: appends go straight to the piece's file, the endings go
/// through the store, which owns the index.
///
/// Made by `AudioStore.openSink` and, for a leftover, by its reconciliation. It holds no
/// state of its own: whether the sink has ended is the store's knowledge, so a second sink
/// object for the same leftover behaves as the first.
final class StoreSink: PieceSink {
    let pieceID: UUID
    private let file: PieceFile
    private let store: AudioStore

    init(pieceID: UUID, file: PieceFile, store: AudioStore) {
        self.pieceID = pieceID
        self.file = file
        self.store = store
    }

    var bytes: any PieceByteSource { file }

    func append(_ data: Data) async throws {
        try file.append(data)
    }

    func seal() async {
        file.seal()
    }

    func finish(_ timing: PieceTiming) async throws -> StoredPiece {
        try await store.finish(pieceID, file: file, timing: timing)
    }

    @discardableResult
    func fail(keeping salvage: SalvagedAudio?) async throws -> StoredPiece? {
        try await store.fail(pieceID, file: file, keeping: salvage)
    }

    func failAsUnusable() async throws {
        try await store.endAsUnusable(pieceID, file: file)
    }
}
