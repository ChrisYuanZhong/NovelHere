import CoreModel
import Foundation
import GRDB
import ListeningContracts
import Testing
@testable import Storage

/// `book.styleVersion` (step v6) and `BookRepository.restyle` (decision 70): a book's style
/// runs recomputed without its text, positions, bookmarks or audio changing.
@Suite struct BookStyleVersionTests {
    /// A database as a build before v6 left it, with a book and its chapter, then opened:
    /// the book reads version 0, everything else as it was.
    @Test func aBookStoredBeforeStepV6ReadsVersionZero() throws {
        let directory = try TemporaryDirectory()
        let sample = Sample.book(chapterCount: 1)
        let chapter = sample.chapters[0]
        try FileManager.default.createDirectory(
            at: directory.databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let queue = try DatabaseQueue(path: directory.databaseURL.path)
            try Schema.migrator.migrate(queue, upTo: "v5")
            try queue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO book (id, title, author, language, identifier, format, sourceFileName, toc,
                            chapterCount, importedAt)
                        VALUES (?, ?, ?, ?, ?, 'epub', 'source.epub', ?, 1, ?)
                        """,
                    arguments: [
                        sample.book.id, sample.book.metadata.title, sample.book.metadata.author,
                        sample.book.metadata.language, sample.book.metadata.identifier,
                        try StoredJSON.text(sample.book.toc), sample.book.importedAt.stored,
                    ])
                try db.execute(
                    sql: """
                        INSERT INTO chapter (bookID, chapterIndex, title, textByteStart, textByteEnd, utf16Length,
                            textHash, isFrontMatter, styleRuns, attachments)
                        VALUES (?, 0, ?, ?, ?, ?, ?, 1, ?, ?)
                        """,
                    arguments: [
                        sample.book.id, chapter.title, chapter.textByteRange.lowerBound, chapter.textByteRange.upperBound,
                        chapter.utf16Length, chapter.textHash, try StoredJSON.text(chapter.styleRuns),
                        try StoredJSON.text(chapter.attachments),
                    ])
            }
        }
        let database = try directory.open()
        let book = try #require(try database.books.book(id: sample.book.id))
        #expect(book.styleVersion == 0)
        #expect(book == sample.book)
        #expect(try database.books.chapters(bookID: sample.book.id) == [chapter])
    }

    @Test func theVersionIsWrittenByInsertAndByReplaceContents() throws {
        let (database, _) = try makeDatabase()
        var sample = Sample.book()
        sample.book.styleVersion = 1
        try database.books.insert(sample.book, chapters: sample.chapters)
        #expect(try database.books.book(id: sample.book.id)?.styleVersion == 1)
        #expect(try database.books.books().map(\.styleVersion) == [1])

        sample.book.styleVersion = 7
        try database.books.replaceContents(of: sample.book, chapters: sample.chapters)
        #expect(try database.books.book(id: sample.book.id) == sample.book)

        // A record made without one is version 0.
        let unversioned = Sample.book(id: "book-2")
        try database.books.insert(unversioned.book, chapters: unversioned.chapters)
        #expect(try database.books.book(id: "book-2")?.styleVersion == 0)
    }

    /// Only the runs of chapters that still hold the hash they were made for, and the
    /// version, change: no other column of the chapters or the book, and none of the rows
    /// that point into the book.
    @Test func aRestyleReplacesTheRunsOfChaptersWithTheirHashAndNothingElse() async throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        let position = try await database.positions.save(
            TextPosition(chapterIndex: 1, utf16Offset: 5), kind: .reading, bookID: sample.book.id,
            chapterTextHash: sample.chapters[1].textHash)
        let bookmark = Bookmark(
            bookID: sample.book.id, position: TextPosition(chapterIndex: 2, utf16Offset: 4),
            chapterTextHash: sample.chapters[2].textHash, note: "灯", createdAt: Sample.now)
        try await database.bookmarks.save(bookmark)
        let piece = Sample.piece(bookID: sample.book.id, chapter: 1, state: .complete)
        try database.audioPieces.insert(piece)

        let colored = [
            ChapterContent.StyleRun(range: 0..<3, kind: .heading(level: 2)),
            ChapterContent.StyleRun(range: 4..<7, kind: .color(ReaderColor(red: 0.6, green: 0.1, blue: 0.1))),
            ChapterContent.StyleRun(range: 8..<15, kind: .alignment(.center)),
        ]
        let restyled = try database.books.restyle(
            bookID: sample.book.id, from: 0, to: 1,
            chapters: [
                ChapterRestyle(index: 0, textHash: sample.chapters[0].textHash, styleRuns: colored),
                // Made for text this chapter does not hold.
                ChapterRestyle(index: 1, textHash: "another text", styleRuns: colored),
                ChapterRestyle(index: 2, textHash: sample.chapters[2].textHash, styleRuns: []),
            ])

        #expect(restyled == 2)
        var expectedBook = sample.book
        expectedBook.styleVersion = 1
        #expect(try database.books.book(id: sample.book.id) == expectedBook)
        var expectedChapters = sample.chapters
        expectedChapters[0].styleRuns = colored
        expectedChapters[2].styleRuns = []
        #expect(try database.books.chapters(bookID: sample.book.id) == expectedChapters)
        #expect(try await database.positions.position(bookID: sample.book.id, kind: .reading) == position)
        #expect(try await database.bookmarks.bookmarks(bookID: sample.book.id) == [bookmark])
        #expect(try database.audioPieces.record(id: piece.id) == piece)
    }

    /// A re-import or another restyle that came in between wins: nothing is written.
    @Test func aRestyleOfAnotherVersionOrOfNoBookWritesNothing() throws {
        let (database, _) = try makeDatabase()
        var sample = Sample.book()
        sample.book.styleVersion = 1
        try database.books.insert(sample.book, chapters: sample.chapters)
        let change = [ChapterRestyle(index: 0, textHash: sample.chapters[0].textHash, styleRuns: [])]

        #expect(try database.books.restyle(bookID: sample.book.id, from: 0, to: 1, chapters: change) == nil)
        #expect(try database.books.restyle(bookID: "gone", from: 0, to: 1, chapters: change) == nil)
        #expect(try database.books.book(id: sample.book.id) == sample.book)
        #expect(try database.books.chapters(bookID: sample.book.id) == sample.chapters)

        // The version alone, with no chapter.
        #expect(try database.books.restyle(bookID: sample.book.id, from: 1, to: 2, chapters: []) == 0)
        #expect(try database.books.book(id: sample.book.id)?.styleVersion == 2)
        #expect(try database.books.chapters(bookID: sample.book.id) == sample.chapters)
    }

    @Test func aChapterNamedTwiceIsRefused() throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        let change = ChapterRestyle(index: 1, textHash: sample.chapters[1].textHash, styleRuns: [])
        #expect(throws: StorageError.invalidChapters) {
            try database.books.restyle(bookID: sample.book.id, from: 0, to: 1, chapters: [change, change])
        }
        #expect(try database.books.book(id: sample.book.id)?.styleVersion == 0)
    }

    /// One transaction: a chapter that cannot be written leaves the version and every other
    /// chapter as they were.
    @Test func aRestyleThatFailsPartWayChangesNothing() throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        try database.execute(
            """
            CREATE TRIGGER refuse_last_chapter BEFORE UPDATE OF styleRuns ON chapter WHEN NEW.chapterIndex = 2
            BEGIN SELECT RAISE(ABORT, 'refused'); END
            """)
        let changes = sample.chapters.map { ChapterRestyle(index: $0.index, textHash: $0.textHash, styleRuns: []) }

        #expect(throws: StorageError.self) {
            try database.books.restyle(bookID: sample.book.id, from: 0, to: 1, chapters: changes)
        }
        #expect(try database.books.book(id: sample.book.id) == sample.book)
        #expect(try database.books.chapters(bookID: sample.book.id) == sample.chapters)
    }
}
