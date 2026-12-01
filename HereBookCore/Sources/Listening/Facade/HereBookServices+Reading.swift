import CoreModel
import Foundation
import ListeningContracts
import Storage

// The reader's position (PLAN 4.1, 6.11: reading and listening positions are kept apart) and
// both positions for the library's progress.
extension HereBookServices {
    /// How many rows `positions()` reads of each kind: every book's.
    nonisolated static let everyBook = 1_000_000

    /// Where the reader left the book, after the positions handed in so far are written;
    /// nil when it has none. Resolved like the coordinator's resume: in its chapter when that
    /// still has the text the position was saved with; else in the one chapter that has that
    /// text now, at the same offset (a re-import moved it); else at the start of its chapter,
    /// whose text changed; nil when the chapter is gone and no chapter has its text.
    ///
    /// Throws when the database cannot be read, so the reader does not start at the
    /// beginning and write that over the stored position.
    public func readingPosition(bookID: String) async throws(StorageError) -> TextPosition? {
        await readingPositions.flushed()
        guard let saved = try await database.positions.position(bookID: bookID, kind: .reading) else { return nil }
        return try await Self.resolve(saved, books: database.books)
    }

    /// Where listening stopped in the book, found again as `readingPosition` finds the
    /// reading position; nil when the book has none, or its chapter is gone and no chapter
    /// has its text. What the reader marks for a book not open for listening (requests-5
    /// decision 40). As stored: a position the coordinator has still to write is not in it.
    public func listeningPosition(bookID: String) async throws(StorageError) -> TextPosition? {
        guard let saved = try await database.positions.position(bookID: bookID, kind: .listening) else { return nil }
        return try await Self.resolve(saved, books: database.books)
    }

    /// The book's reading and listening positions as stored, with when each was saved, after
    /// the reading positions handed in so far are written: the reader opens at the later one
    /// (requests-5 decision 40). Not resolved; `readingPosition` and `listeningPosition` are.
    public func savedPositions(bookID: String) async throws(StorageError) -> BookPositions {
        await readingPositions.flushed()
        let reading = try await database.positions.position(bookID: bookID, kind: .reading)
        let listening = try await database.positions.position(bookID: bookID, kind: .listening)
        return BookPositions(reading: reading, listening: listening)
    }

    /// Keeps the reader's position with its chapter's text hash. Returns at once: the write
    /// runs after, and positions handed in faster than they are written replace each other
    /// (`ReadingPositionWriter`), so it can be called at every scroll.
    public func saveReadingPosition(_ position: TextPosition, bookID: String) async {
        readingPositions.submit(position, bookID: bookID)
    }

    /// Every book's reading and listening positions by book id, for the library's progress:
    /// now and after every change of a position (the listening one changes at every sentence
    /// while playing). As stored, not resolved; `readingPosition` resolves.
    public func positions() -> AsyncStream<[String: BookPositions]> {
        let repository = database.positions
        let reading = storage.lasting { repository.observeRecent(.reading, limit: Self.everyBook) }
        let listening = storage.lasting { repository.observeRecent(.listening, limit: Self.everyBook) }
        return CombinedStream.make(
            PositionsFold(),
            sources: [
                { update in
                    for await rows in reading { update { $0.reading = rows } }
                },
                { update in
                    for await rows in listening { update { $0.listening = rows } }
                },
            ],
            output: { $0.output })
    }

    /// Off the main actor: a re-imported book's chapters are read whole.
    @concurrent
    nonisolated static func resolve(_ saved: SavedPosition, books: BookRepository) async throws(StorageError)
        -> TextPosition?
    {
        let index = saved.position.chapterIndex
        let atIndex = try books.chapter(bookID: saved.bookID, index: index)
        if atIndex?.textHash == saved.chapterTextHash { return saved.position }
        let same = try books.chapters(bookID: saved.bookID).filter { $0.textHash == saved.chapterTextHash }
        if same.count == 1 { return TextPosition(chapterIndex: same[0].index, utf16Offset: saved.position.utf16Offset) }
        return atIndex == nil ? nil : TextPosition(chapterIndex: index)
    }
}

/// The rows `positions()` has received of each kind.
struct PositionsFold: Sendable {
    var reading: [SavedPosition]?
    var listening: [SavedPosition]?

    var output: [String: BookPositions]? {
        guard let reading, let listening else { return nil }
        var byBook: [String: BookPositions] = [:]
        for row in reading { byBook[row.bookID, default: BookPositions()].reading = row }
        for row in listening { byBook[row.bookID, default: BookPositions()].listening = row }
        return byBook
    }
}
