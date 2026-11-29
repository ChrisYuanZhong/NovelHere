import CoreModel
import Foundation
import GRDB
import ListeningContracts

/// The `book` and `chapter` tables: `BookCatalog` for `BookLibrary`, and the library as
/// the UI observes it.
public struct BookRepository: BookCatalog {
    let core: DatabaseCore

    // MARK: - BookCatalog

    /// Throws `StorageError.duplicate` when the id is taken, `.invalidChapters` when the
    /// chapters do not fit the book.
    public func insert(_ book: BookRecord, chapters: [ChapterRecord]) throws(StorageError) {
        try Self.validate(chapters, of: book)
        let toc = try StoredJSON.text(book.toc)
        try core.write { db in
            try db.execute(
                sql: """
                    INSERT INTO book (id, title, author, language, identifier, coverResource, format,
                        sourceFileName, sourceEncoding, toc, chapterCount, importedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    book.id, book.metadata.title, book.metadata.author, book.metadata.language,
                    book.metadata.identifier, book.metadata.coverResource, book.format.rawValue,
                    book.sourceFileName, book.sourceEncoding, toc, book.chapterCount, book.importedAt.stored,
                ])
            try Self.insert(chapters, db)
        }
    }

    /// Throws `StorageError.notFound` when the book has no row, `.invalidChapters` when
    /// the chapters do not fit the book. The book row is changed in place, so everything
    /// that references it stays.
    public func replaceContents(of book: BookRecord, chapters: [ChapterRecord]) throws(StorageError) {
        try Self.validate(chapters, of: book)
        let toc = try StoredJSON.text(book.toc)
        try core.write { db in
            try db.execute(
                sql: """
                    UPDATE book SET title = ?, author = ?, language = ?, identifier = ?, coverResource = ?,
                        format = ?, sourceFileName = ?, sourceEncoding = ?, toc = ?, chapterCount = ?, importedAt = ?
                    WHERE id = ?
                    """,
                arguments: [
                    book.metadata.title, book.metadata.author, book.metadata.language,
                    book.metadata.identifier, book.metadata.coverResource, book.format.rawValue,
                    book.sourceFileName, book.sourceEncoding, toc, book.chapterCount, book.importedAt.stored,
                    book.id,
                ])
            guard db.changesCount == 1 else { throw StorageError.notFound }
            try db.execute(sql: "DELETE FROM chapter WHERE bookID = ?", arguments: [book.id])
            try Self.insert(chapters, db)
        }
    }

    public func book(id: String) throws(StorageError) -> BookRecord? {
        try core.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM book WHERE id = ?", arguments: [id]).map(Self.book)
        }
    }

    public func books() throws(StorageError) -> [BookRecord] {
        try core.read(Self.fetchBooks)
    }

    public func chapter(bookID: String, index: Int) throws(StorageError) -> ChapterRecord? {
        try core.read { db in
            try Row.fetchOne(
                db, sql: "SELECT * FROM chapter WHERE bookID = ? AND chapterIndex = ?", arguments: [bookID, index]
            ).map(Self.chapter)
        }
    }

    public func chapters(bookID: String) throws(StorageError) -> [ChapterRecord] {
        try core.read { try Self.fetchChapters($0, bookID: bookID) }
    }

    /// Removes the book row; its chapters, positions, bookmarks, audio-piece rows, buffering
    /// jobs and per-book replacement rules go with it (ON DELETE CASCADE), in the same
    /// transaction. No file is touched.
    public func deleteBook(id: String) throws(StorageError) {
        try core.write { db in
            try db.execute(sql: "DELETE FROM book WHERE id = ?", arguments: [id])
        }
    }

    // MARK: - Observation

    /// The library, most recently imported first: now and after every change to it.
    public func observeBooks() -> AsyncStream<[BookRecord]> {
        core.observe(Self.fetchBooks)
    }

    /// One book's chapters in index order: now and after every change (a re-import).
    /// Empty when the book does not exist.
    public func observeChapters(bookID: String) -> AsyncStream<[ChapterRecord]> {
        core.observe { try Self.fetchChapters($0, bookID: bookID) }
    }

    // MARK: - Rows

    /// The invariant of `BookCatalog`: the book's own chapters, numbered 0..<chapterCount,
    /// their byte ranges back to back from 0.
    private static func validate(_ chapters: [ChapterRecord], of book: BookRecord) throws(StorageError) {
        guard chapters.count == book.chapterCount else { throw .invalidChapters }
        var nextByte = 0
        for (index, chapter) in chapters.enumerated() {
            guard chapter.bookID == book.id, chapter.index == index,
                  chapter.textByteRange.lowerBound == nextByte else { throw .invalidChapters }
            nextByte = chapter.textByteRange.upperBound
        }
    }

    private static func insert(_ chapters: [ChapterRecord], _ db: Database) throws {
        let statement = try db.makeStatement(
            sql: """
                INSERT INTO chapter (bookID, chapterIndex, title, textByteStart, textByteEnd, utf16Length,
                    textHash, isFrontMatter, styleRuns, attachments)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
        for chapter in chapters {
            try statement.execute(arguments: [
                chapter.bookID, chapter.index, chapter.title, chapter.textByteRange.lowerBound,
                chapter.textByteRange.upperBound, chapter.utf16Length, chapter.textHash, chapter.isFrontMatter,
                try StoredJSON.text(chapter.styleRuns), try StoredJSON.text(chapter.attachments),
            ])
        }
    }

    private static func fetchBooks(_ db: Database) throws -> [BookRecord] {
        try Row.fetchAll(db, sql: "SELECT * FROM book ORDER BY importedAt DESC, rowid DESC").map(book)
    }

    private static func fetchChapters(_ db: Database, bookID: String) throws -> [ChapterRecord] {
        try Row.fetchAll(
            db, sql: "SELECT * FROM chapter WHERE bookID = ? ORDER BY chapterIndex", arguments: [bookID]
        ).map(chapter)
    }

    private static func book(_ row: Row) throws -> BookRecord {
        guard let format = BookFormat(rawValue: row["format"]) else { throw StorageError.corruptRow }
        return BookRecord(
            id: row["id"],
            metadata: BookMetadata(
                title: row["title"], author: row["author"], language: row["language"],
                identifier: row["identifier"], coverResource: row["coverResource"]),
            format: format, sourceFileName: row["sourceFileName"], sourceEncoding: row["sourceEncoding"],
            toc: try StoredJSON.value([TOCEntry].self, from: row["toc"]),
            chapterCount: row["chapterCount"], importedAt: Date(stored: row["importedAt"]))
    }

    private static func chapter(_ row: Row) throws -> ChapterRecord {
        let start: Int = row["textByteStart"]
        let end: Int = row["textByteEnd"]
        guard start <= end else { throw StorageError.corruptRow }
        return ChapterRecord(
            bookID: row["bookID"], index: row["chapterIndex"], title: row["title"],
            textByteRange: start..<end, utf16Length: row["utf16Length"], textHash: row["textHash"],
            isFrontMatter: row["isFrontMatter"],
            styleRuns: try StoredJSON.value([ChapterContent.StyleRun].self, from: row["styleRuns"]),
            attachments: try StoredJSON.value([ChapterContent.Attachment].self, from: row["attachments"]))
    }
}
