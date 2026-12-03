import Foundation
import ListeningContracts
import TTSPlanning

/// The endings of a sink: `PieceSink.finish` and `fail`, called by `StoreSink`.
extension AudioStore {
    /// The response ended whole: sync, rename, row to `.complete`.
    ///
    /// Beyond the errors `PieceSink` names: `.io` when an append had failed (the file has
    /// a gap, so it can only be discarded), and `.notWhole` when the file is not a whole
    /// response as far as the store can tell: not one byte arrived, its bytes ended broken
    /// (a `fail` the index refused came first), or it is a leftover (`PieceSink`: never
    /// completed from its row). The row would otherwise claim every
    /// planned sentence for audio that does not hold them. The piece stays partial in all
    /// of these cases; end it with `fail`.
    func finish(_ pieceID: UUID, file: PieceFile, timing: PieceTiming) throws(PieceWriteError) -> StoredPiece {
        let piece = try openPiece(pieceID, file: file)
        file.seal()
        if let code = file.writeFailure { throw .io(code: code) }
        let byteCount = file.length
        guard byteCount > 0, !file.isBroken, !piece.isLeftover else { throw .notWhole }
        return try settle(piece, as: piece.record.completed(timing: timing, byteCount: byteCount))
    }

    /// Nothing is kept (decision 81). Bytes still arriving end broken first, so that a
    /// reader waiting for more learns that the response is not whole after it has read
    /// every byte that arrived, never from an end that would pass for a whole response.
    /// Then the row goes and the file's name: readers that have the file read on until they
    /// let it go, and nobody else finds the piece. When the index refuses, the bytes stay
    /// ended broken and the piece partial; the call may be repeated.
    func fail(_ pieceID: UUID, file: PieceFile) throws(PieceWriteError) {
        let piece = try openPiece(pieceID, file: file)
        file.breakOff()
        do {
            try index.remove(ids: [pieceID])
        } catch {
            note(.writeFailed)
            throw .index
        }
        open[pieceID] = nil
        // A file that cannot be deleted now has no row that keeps it: `reconcile` deletes it.
        try? files.unlink(path(piece.currentName))
        note(.pieceDiscarded, bytes: Int64(file.length))
    }

    /// The sink's piece, if the sink has not ended. `file` tells this sink from another
    /// one that was given the same id later.
    private func openPiece(_ pieceID: UUID, file: PieceFile) throws(PieceWriteError) -> OpenPiece {
        guard let piece = open[pieceID], piece.file === file else { throw .closed }
        return piece
    }

    /// Sync, rename, index. Each step that throws leaves the piece partial and the sink
    /// open, so the call can be repeated; the rename is done once.
    private func settle(_ piece: OpenPiece, as record: PieceRecord) throws(PieceWriteError) -> StoredPiece {
        let id = record.id
        do {
            try piece.file.sync()
            if !piece.isRenamed {
                try files.rename(path(AudioLayout.partialName(record.fileName)), to: path(record.fileName))
                open[id]?.isRenamed = true
                files.syncDirectory(path(AudioLayout.directory(of: record.fileName)))
            }
        } catch {
            note(.writeFailed, code: error.code)
            throw .io(code: error.code)
        }
        do {
            try index.update(record)
        } catch {
            // A row that is gone was deleted with its book: the audio is not put back.
            guard rowExists(id) == false else {
                note(.writeFailed)
                throw .index
            }
            open[id] = nil
            piece.file.remove()
            try? files.unlink(path(record.fileName))
            note(.pieceDiscarded, bytes: Int64(record.piece.byteCount))
            throw .closed
        }
        open[id] = nil
        keepForReaders(piece.file, of: id)
        note(.pieceStored, bytes: Int64(record.piece.byteCount))
        // The row keeps its own `isPinned`, `lastPlayed`, book and chapter (`update`): read
        // them back, without the sentences the record already has.
        var stored = record.piece
        if let row = try? index.summaries(ids: [id]).first {
            stored.bookID = row.bookID
            stored.chapterIndex = row.chapterIndex
            stored.isPinned = row.isPinned
            stored.lastPlayed = row.lastPlayed
        }
        return stored
    }
}
