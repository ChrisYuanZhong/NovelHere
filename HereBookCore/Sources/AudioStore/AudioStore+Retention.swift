import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning

/// What stays stored and what goes (PLAN 6.3): pinning, playing, eviction, removing a book
/// or a voice, and the figures of the storage screen.
extension AudioStore {
    // MARK: - Flags

    /// Pinning is a flag in the index; pinned audio is exempt from every eviction.
    public func setPinned(_ isPinned: Bool, ids: [UUID]) throws(AudioStoreError) {
        guard !ids.isEmpty else { return }
        do {
            try index.setPinned(isPinned, ids: ids)
        } catch {
            throw .index
        }
    }

    /// Pins or unpins all audio of a book, the pieces that are still arriving included.
    public func setPinned(_ isPinned: Bool, bookID: String) throws(AudioStoreError) {
        try setPinned(isPinned, ids: summaries(bookID: bookID).filter { $0.state != .unusable }.map(\.id))
    }

    /// The pieces were played now. With the behind setting "keep everything", what was
    /// heard is pinned as well, so that the size cap spares it and the audiobook builds up
    /// while listening (PLAN 6.3).
    public func markPlayed(_ ids: [UUID], behind: BufferSettings.Behind) throws(AudioStoreError) {
        guard !ids.isEmpty else { return }
        do {
            try index.markPlayed(ids: ids, at: dates.now())
            if behind == .keepAll { try index.setPinned(true, ids: ids) }
        } catch {
            throw .index
        }
    }

    // MARK: - Unusable ranges

    /// Remembers that this voice gave nothing usable for the planned piece's sentences: a
    /// row without a file. For sentences that have no open sink: a piece the service
    /// rejected twice, which never had one. A silent response still has its sink and is
    /// ended with `PieceSink.failAsUnusable`, which cannot lose the verdict between two
    /// transactions;
    /// this call throws `.index` while a row with the piece's id exists. `createdAt` is
    /// this store's clock.
    public func recordUnusable(_ planned: StoredPiece) throws(AudioStoreError) {
        var piece = planned
        piece.createdAt = dates.now()
        let record = PieceRecord(piece: piece, fileName: AudioLayout.fileName(for: piece), state: .partial)
        do {
            try index.insert(record.markedUnusable())
        } catch {
            throw .index
        }
        note(.pieceUnusable)
    }

    // MARK: - Removing

    /// Removes pieces, rows and files together. Ids that have no row are ignored, and so
    /// are pieces whose sink has not ended: those go through their sink.
    @discardableResult
    public func remove(ids: [UUID]) throws(AudioStoreError) -> StoredAudioAmount {
        var rows: [PieceSummary] = []
        for id in ids {
            do {
                if let record = try index.record(id: id) { rows.append(record.summary) }
            } catch {
                throw .index
            }
        }
        return try noteDiscarded(removeStored(rows))
    }

    /// Removes everything stored for a book, as the first step of deleting it (see
    /// `BookCatalog`): the book's open sinks end as if failed with nothing kept, so their
    /// readers get `PieceReadError.removed` and a later `finish` throws `closed`; the rows
    /// go in one transaction; then the book's directory goes, also when no row was left.
    public func removeBook(_ bookID: String) throws(AudioStoreError) {
        let rows = try summaries(bookID: bookID)
        let writing = open.values.filter { $0.record.piece.bookID == bookID }
        do {
            try index.remove(ids: Array(Set(rows.map(\.id) + writing.map(\.record.id))))
        } catch {
            throw .index
        }
        var bytes: Int64 = 0
        for piece in writing {
            open[piece.record.id] = nil
            bytes += Int64(piece.file.length)
            piece.file.remove()
        }
        for row in rows where row.state == .complete {
            dismissReaders(of: row.id)
            bytes += Int64(row.byteCount)
        }
        note(.pieceDiscarded, count: rows.count { $0.state == .complete } + writing.count, bytes: bytes)
        do {
            try files.removeTree(path(AudioLayout.bookDirectory(bookID)))
        } catch {
            note(.writeFailed, code: error.code)
            throw .io(code: error.code)
        }
    }

    /// The stored audio of one voice in the whole library: what changing or deleting a
    /// config's voice leaves unused. Changes nothing.
    public func audio(of fingerprint: VoiceFingerprint) throws(AudioStoreError) -> StoredAudioAmount {
        Self.amount(of: try summaries(bookID: nil).filter { $0.fingerprint == fingerprint && $0.state == .complete })
    }

    /// Removes the stored audio of one voice, rows and files together, and what was
    /// remembered as unusable for it. Returns what `audio(of:)` reported. A response of
    /// this voice that is still arriving is not touched.
    @discardableResult
    public func removeVoice(_ fingerprint: VoiceFingerprint) throws(AudioStoreError) -> StoredAudioAmount {
        let rows = try summaries(bookID: nil).filter { $0.fingerprint == fingerprint && $0.state != .partial }
        return try noteDiscarded(removeStored(rows))
    }

    // MARK: - Retention

    /// Evicts what the policy allows: audio behind the listening position beyond the
    /// behind setting, then unpinned audio over the size cap, least recently played first.
    /// Pinned audio, the resume reserve of each book in `resumePositions` and what the
    /// playing book still wants ahead are exempt (`BufferPolicy.evictionPlan`, which
    /// decides; this method only carries it out on the `.complete` rows). Returns what went,
    /// in eviction order.
    @discardableResult
    public func applyRetention(
        _ policy: BufferPolicy, resumePositions: [String: TextPosition], playingBookID: String? = nil
    ) throws(AudioStoreError) -> StoredAudioAmount {
        let stored = try summaries(bookID: nil).filter { $0.state == .complete && open[$0.id] == nil }
        let plan = policy.evictionPlan(
            pieces: stored.map(\.retentionPiece), resumePositions: resumePositions, playingBookID: playingBookID)
        guard !plan.all.isEmpty else { return .nothing }
        let rows = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let evicted = try removeStored(plan.all.compactMap { rows[$0] })
        note(.evicted, count: evicted.pieceIDs.count, bytes: evicted.byteCount)
        return evicted
    }

    // MARK: - Figures

    /// Stored audio per book, for one book or the library, in the index's book order.
    /// Only settled audio counts.
    public func storageSummary(bookID: String? = nil) throws(AudioStoreError) -> [BookAudioSummary] {
        var result: [BookAudioSummary] = []
        for row in try summaries(bookID: bookID) where row.state == .complete {
            if result.last?.bookID != row.bookID {
                result.append(BookAudioSummary(bookID: row.bookID))
            }
            let last = result.count - 1
            result[last].pieceCount += 1
            result[last].byteCount += Int64(row.byteCount)
            result[last].seconds += row.duration
            if row.isPinned {
                result[last].pinnedByteCount += Int64(row.byteCount)
                result[last].pinnedSeconds += row.duration
            }
        }
        return result
    }

    // MARK: - Shared

    private func summaries(bookID: String?) throws(AudioStoreError) -> [PieceSummary] {
        do {
            return try index.summaries(bookID: bookID)
        } catch {
            throw .index
        }
    }

    private func noteDiscarded(_ removed: StoredAudioAmount) -> StoredAudioAmount {
        if !removed.pieceIDs.isEmpty {
            note(.pieceDiscarded, count: removed.pieceIDs.count, bytes: removed.byteCount)
        }
        return removed
    }

    private static func amount(of rows: [PieceSummary]) -> StoredAudioAmount {
        StoredAudioAmount(
            pieceIDs: rows.map(\.id),
            byteCount: rows.reduce(0) { $0 + Int64($1.byteCount) },
            seconds: rows.reduce(0) { $0 + $1.duration })
    }
}
