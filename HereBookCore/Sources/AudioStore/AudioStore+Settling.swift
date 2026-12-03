import Foundation
import ListeningContracts
import TTSPlanning

/// The endings of a sink: `PieceSink.finish` and `fail`, called by `StoreSink`.
extension AudioStore {
    /// The response ended whole: sync, rename, row to `.complete`.
    ///
    /// Beyond the errors `PieceSink` names: `.io` when an append had failed (the file has
    /// a gap, so it can only be cut or discarded), and `.invalidSalvage` when the file is
    /// not a whole response as far as the store can tell: not one byte arrived, an earlier
    /// `fail(keeping:)` cut it before a later step threw, or it is a leftover (`PieceSink`:
    /// never completed from its row). The row would otherwise claim every planned sentence
    /// for audio that ends before the last. The piece stays partial in all of these cases;
    /// end it with `fail`.
    func finish(_ pieceID: UUID, file: PieceFile, timing: PieceTiming) throws(PieceWriteError) -> StoredPiece {
        let piece = try openPiece(pieceID, file: file)
        file.seal()
        if let code = file.writeFailure { throw .io(code: code) }
        let byteCount = file.length
        guard byteCount > 0, !file.wasCut, !piece.isLeftover else { throw .invalidSalvage }
        return try settle(piece, as: piece.record.completed(timing: timing, byteCount: byteCount), event: .pieceStored)
    }

    /// The response did not end whole: keep the part named by `salvage` as a complete,
    /// smaller piece, or nothing.
    func fail(_ pieceID: UUID, file: PieceFile, keeping salvage: SalvagedAudio?) throws(PieceWriteError) -> StoredPiece? {
        let piece = try openPiece(pieceID, file: file)
        guard let salvage else {
            // Not sealed first: a reader waiting for bytes must learn that the piece is
            // gone, not take the seal for the end of a response.
            do throws(PieceWriteError) {
                try discard(piece)
            } catch {
                file.seal()
                throw error
            }
            return nil
        }
        file.seal()
        guard salvage.byteCount > 0, salvage.byteCount <= file.length, !salvage.sentences.isEmpty else {
            throw .invalidSalvage
        }
        do {
            try file.cut(to: salvage.byteCount)
        } catch {
            note(.writeFailed, code: error.code)
            throw .io(code: error.code)
        }
        return try settle(piece, as: piece.record.salvaged(salvage), event: .pieceSalvaged)
    }

    /// The sink's piece, if the sink has not ended. `file` tells this sink from another
    /// one that was given the same id later.
    private func openPiece(_ pieceID: UUID, file: PieceFile) throws(PieceWriteError) -> OpenPiece {
        guard let piece = open[pieceID], piece.file === file else { throw .closed }
        return piece
    }

    /// Sync, rename, index. Each step that throws leaves the piece partial and the sink
    /// open, so the call can be repeated; the rename is done once.
    private func settle(
        _ piece: OpenPiece, as record: PieceRecord, event: StorageDiagnostic.Event
    ) throws(PieceWriteError) -> StoredPiece {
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
        note(event, bytes: Int64(record.piece.byteCount))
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

    /// Nothing is kept: the row goes, then the file, and readers learn that it is gone.
    private func discard(_ piece: OpenPiece) throws(PieceWriteError) {
        let id = piece.record.id
        do {
            try index.remove(ids: [id])
        } catch {
            note(.writeFailed)
            throw .index
        }
        note(.pieceDiscarded, bytes: removeFile(of: piece))
    }

    /// The sink has ended with no audio kept and its row is settled: readers learn that
    /// the piece is gone, then the file is deleted. Returns the file's size. A file that
    /// cannot be deleted now has no row that keeps it, so `reconcile` deletes it.
    private func removeFile(of piece: OpenPiece) -> Int64 {
        open[piece.record.id] = nil
        let byteCount = piece.file.length
        piece.file.remove()
        try? files.unlink(path(piece.currentName))
        return Int64(byteCount)
    }
}
