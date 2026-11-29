import Foundation

/// The index of stored audio, as `AudioStore` needs it (PLAN 11).
///
/// Implemented by `Storage` on SQLite and by in-memory fakes in tests. Called by
/// `AudioStore` only, from its actor, one call at a time; everything else reaches stored
/// audio through `AudioStore`. The one exception is `BookCatalog.deleteBook`, whose cascade
/// also removes a book's rows here: it is a safety net, run after `AudioStore` has removed
/// the book's audio itself (see `BookCatalog`).
///
/// Invariants:
/// - Every method is one transaction: it happens completely or not at all, and when it
///   returns the change is durable.
/// - Calls are synchronous and may come from any thread.
/// - The index never touches a file. `AudioStore` keeps the two in step: a file is renamed
///   into place before its row says `.complete`, and a row is removed before its file is.
/// - `isPinned` and `lastPlayed` have one writer each, `setPinned` and `markPlayed`.
///   `update` leaves both as they are in the row, whatever the record passed in says: a
///   piece is played and can be pinned while its response is still arriving, and the
///   record a sink completes was built before that.
/// - Records and summaries come back ordered by book, then chapter, then the start of
///   `utf16Range`, then `createdAt`.
public protocol AudioPieceIndex: Sendable {
    /// Adds a row. Throws when a row with the same id exists.
    func insert(_ record: PieceRecord) throws
    /// Replaces the row with the same id, except its `isPinned` and `lastPlayed` (a partial
    /// piece becoming complete, a new alignment). Throws when there is none.
    func update(_ record: PieceRecord) throws
    /// Removes rows; ids without a row are ignored.
    func remove(ids: [UUID]) throws
    func record(id: UUID) throws -> PieceRecord?
    /// The pieces of one chapter with their sentences, every voice and every state: what a
    /// coverage map and the excluded ranges are built from.
    func records(bookID: String, chapterIndex: Int) throws -> [PieceRecord]
    /// Every row of one book, or of the whole library when `bookID` is nil, without
    /// sentences and offsets: reconciliation at launch, the size cap and removing a book
    /// read this.
    func summaries(bookID: String?) throws -> [PieceSummary]
    /// Pinning is a flag (PLAN 11); ids without a row are ignored.
    func setPinned(_ isPinned: Bool, ids: [UUID]) throws
    /// Sets `lastPlayed`; ids without a row are ignored.
    func markPlayed(ids: [UUID], at date: Date) throws
}
