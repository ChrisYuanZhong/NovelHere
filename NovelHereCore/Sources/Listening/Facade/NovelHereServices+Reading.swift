import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import Storage

// The reader's position (PLAN 4.1, 6.11: reading and listening positions are kept apart) and
// both positions for the library's progress.
//
// Every position here, taken or handed out, is in STORED coordinates (decision 121): an
// offset into the chapter's text as imported, which the rows, the chapter lengths of the
// outline and the text hashes are about, whatever text replacements the book has. The reader
// converts with the `OffsetMap` of the chapter it displays (`BookLibrary.shownChapter`):
// stored to shown after loading a chapter, shown to stored before it calls. Nothing is
// converted here, so a position handed in around a change of the rules means the same place
// before and after it.
extension NovelHereServices {
    /// How many rows `positions()` reads of each kind: every book's.
    nonisolated static let everyBook = 1_000_000

    /// Where the reader left the book, after the positions handed in so far are written;
    /// nil when it has none. Resolved like the coordinator's resume: in its chapter when that
    /// still has the text the position was saved with; else in the one chapter that has that
    /// text now, at the same offset (a re-import moved it); else at the start of its chapter,
    /// whose text changed; nil when the chapter is gone and no chapter has its text. A
    /// stored position (decision 121).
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
    /// has its text. A stored position (decision 121): the start, in the stored text, of the
    /// sentence listening stood at. What the reader marks for a book not open for listening (requests-5
    /// decision 40). After the listening positions handed to the coordinator's writer so far
    /// are written; none for a book Stop cleared in this process, also while that clear is
    /// pending or after it failed (decision 68).
    public func listeningPosition(bookID: String) async throws(StorageError) -> TextPosition? {
        await coordinator.positionsWritten()
        guard !coordinator.isListeningCleared(bookID: bookID),
            let saved = try await database.positions.position(bookID: bookID, kind: .listening)
        else { return nil }
        return try await Self.resolve(saved, books: database.books)
    }

    /// The book's reading and listening positions as stored, with when each was saved, after
    /// the positions handed in so far (reading and listening) are written: the reader keeps
    /// its reading progress by them (decision 68, `LastProgress`). No listening position for
    /// a book Stop cleared in this process. Not resolved; `readingPosition` and
    /// `listeningPosition` are. Stored positions (decision 121).
    public func savedPositions(bookID: String) async throws(StorageError) -> BookPositions {
        await readingPositions.flushed()
        await coordinator.positionsWritten()
        let reading = try await database.positions.position(bookID: bookID, kind: .reading)
        let listening = coordinator.isListeningCleared(bookID: bookID)
            ? nil : try await database.positions.position(bookID: bookID, kind: .listening)
        return BookPositions(reading: reading, listening: listening)
    }

    /// Stop in the app (requests-10b/10c, decision 68): the reader's reading saves handed in
    /// so far land first, then the coordinator reads, decides and writes inside its gate
    /// (`PlaybackCoordinator.stopListening`). Nothing is read here. `readerPlace` is a stored
    /// position (decision 121), as the place handed to `saveReadingPosition` is; the
    /// coordinator finds its sentence with the chapter it holds.
    public func stopListening(bookID: String, readerPlace: TextPosition?, from place: ListeningStopPlace) async {
        await readingPositions.flushed()
        await coordinator.stopListening(bookID: bookID, readerPlace: readerPlace, from: place)
    }

    /// Keeps the reader's position with its chapter's text hash. `position` is a stored
    /// position (decision 121): the reader converts the place it shows with the map of the
    /// chapter it displays before it calls. Returns at once: the write
    /// runs after, and positions handed in faster than they are written replace each other
    /// (`ReadingPositionWriter`), so it can be called at every scroll.
    public func saveReadingPosition(_ position: TextPosition, bookID: String) async {
        readingPositions.submit(position, bookID: bookID)
    }

    /// Every book's reading and listening positions by book id, for the library's progress:
    /// now and after every change of a position (the listening one changes at every sentence
    /// while playing), both kinds from one read (decision 68). As stored, not resolved;
    /// `readingPosition` resolves. Stored positions (decision 121), which is what the
    /// outline's chapter lengths measure: progress by them does not move with the rules.
    public func positions() -> AsyncStream<[String: BookPositions]> {
        let rows = positionRows.subscribe()
        return CombinedStream.make(
            PositionsFold(),
            sources: [
                { update in
                    for await rows in rows {
                        update {
                            $0.reading = rows.reading
                            $0.listening = rows.listening
                        }
                    }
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
