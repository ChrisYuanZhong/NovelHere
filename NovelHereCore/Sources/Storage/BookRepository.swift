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
                        sourceFileName, sourceEncoding, toc, chapterCount, importedAt, styleVersion)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    book.id, book.metadata.title, book.metadata.author, book.metadata.language,
                    book.metadata.identifier, book.metadata.coverResource, book.format.rawValue,
                    book.sourceFileName, book.sourceEncoding, toc, book.chapterCount, book.importedAt.stored,
                    book.styleVersion,
                ])
            try Self.insert(chapters, db)
        }
    }

    /// Throws `StorageError.notFound` when the book has no row, `.invalidChapters` when
    /// the chapters do not fit the book or `moves` sends two chapters to one index or one
    /// outside the new chapters. The book row is changed in place, so everything that
    /// references it stays; the position, bookmark and audio-piece rows of each moved
    /// chapter get its new index, and so do the start, end and cursor of its downloads and
    /// the places their voices took over (`moveRows`). A download whose start chapter's
    /// text changed starts at that chapter's top (design-3 §4.1).
    public func replaceContents(
        of book: BookRecord, chapters: [ChapterRecord], movingChapters moves: [Int: Int] = [:]
    ) throws(StorageError) {
        try Self.validate(chapters, of: book)
        try Self.validate(moves, into: chapters.count)
        let toc = try StoredJSON.text(book.toc)
        try core.write { db in
            try db.execute(
                sql: """
                    UPDATE book SET title = ?, author = ?, language = ?, identifier = ?, coverResource = ?,
                        format = ?, sourceFileName = ?, sourceEncoding = ?, toc = ?, chapterCount = ?, importedAt = ?,
                        styleVersion = ?
                    WHERE id = ?
                    """,
                arguments: [
                    book.metadata.title, book.metadata.author, book.metadata.language,
                    book.metadata.identifier, book.metadata.coverResource, book.format.rawValue,
                    book.sourceFileName, book.sourceEncoding, toc, book.chapterCount, book.importedAt.stored,
                    book.styleVersion, book.id,
                ])
            guard db.changesCount == 1 else { throw StorageError.notFound }
            try db.execute(sql: "DELETE FROM chapter WHERE bookID = ?", arguments: [book.id])
            try Self.insert(chapters, db)
            try Self.moveRows(ofBook: book.id, moves, db)
            try Self.restartChangedDownloadStarts(ofBook: book.id, db)
        }
    }

    /// The style runs the library recomputed for a book's chapters (decision 70), with the
    /// book's new `styleVersion`, in one transaction guarded by the old version: a re-import
    /// or another restyle committed meanwhile wins and nothing is written (nil). A chapter's
    /// runs are written only while its row holds the text hash they were made for. No other
    /// column and no other table is touched, so positions, bookmarks, audio and downloads
    /// stay as they are. Throws `.invalidChapters` when a chapter is named twice.
    public func restyle(
        bookID: String, from expectedVersion: Int, to version: Int, chapters: [ChapterRestyle]
    ) throws(StorageError) -> Int? {
        guard Set(chapters.map(\.index)).count == chapters.count else { throw .invalidChapters }
        var rows: [(index: Int, textHash: String, runs: String)] = []
        rows.reserveCapacity(chapters.count)
        for chapter in chapters {
            rows.append((chapter.index, chapter.textHash, try StoredJSON.text(chapter.styleRuns)))
        }
        return try core.write { db -> Int? in
            try db.execute(
                sql: "UPDATE book SET styleVersion = ? WHERE id = ? AND styleVersion = ?",
                arguments: [version, bookID, expectedVersion])
            guard db.changesCount == 1 else { return nil }
            let statement = try db.makeStatement(
                sql: "UPDATE chapter SET styleRuns = ? WHERE bookID = ? AND chapterIndex = ? AND textHash = ?")
            var restyled = 0
            for row in rows {
                try statement.execute(arguments: [row.runs, bookID, row.index, row.textHash])
                restyled += db.changesCount
            }
            return restyled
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

    public func bookIDs() throws(StorageError) -> Set<String> {
        try core.read { try String.fetchSet($0, sql: "SELECT id FROM book") }
    }

    public func bookIDs(styledBefore version: Int) throws(StorageError) -> [String] {
        try core.read { db in
            try String.fetchAll(
                db, sql: "SELECT id FROM book WHERE styleVersion < ? ORDER BY importedAt DESC, rowid DESC",
                arguments: [version])
        }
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

    public func chapterSummaries(bookID: String) throws(StorageError) -> [ChapterSummary] {
        try core.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT chapterIndex, title, utf16Length, textHash, isFrontMatter FROM chapter
                    WHERE bookID = ? ORDER BY chapterIndex
                    """,
                arguments: [bookID]
            ).map { row in
                ChapterSummary(
                    index: row["chapterIndex"], title: row["title"], utf16Length: row["utf16Length"],
                    textHash: row["textHash"], isFrontMatter: row["isFrontMatter"])
            }
        }
    }

    /// One chapter's `ChapterRecord.textHash`, which every position is stored with; nil when
    /// the book or the chapter is gone.
    public func chapterTextHash(bookID: String, index: Int) throws(StorageError) -> String? {
        try core.read { db in
            try String.fetchOne(
                db, sql: "SELECT textHash FROM chapter WHERE bookID = ? AND chapterIndex = ?", arguments: [bookID, index])
        }
    }

    /// Removes the book row; its chapters, positions, bookmarks, audio-piece rows, downloads
    /// (with their voices) and per-book replacement rules go with it (ON DELETE CASCADE), in
    /// the same transaction. No file is touched.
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

    /// Every book's `importedAt` by book id: now and after every import, re-import and
    /// delete. Reads no other column, so a restyle yields nothing.
    public func observeImportDates() -> AsyncStream<[String: Date]> {
        core.observe { db in
            var dates: [String: Date] = [:]
            let rows = try Row.fetchCursor(db, sql: "SELECT id, importedAt FROM book")
            while let row = try rows.next() {
                dates[row["id"]] = Date(stored: row["importedAt"])
            }
            return dates
        }
    }

    /// One book's chapters in index order: now and after every change (a re-import).
    /// Empty when the book does not exist.
    public func observeChapters(bookID: String) -> AsyncStream<[ChapterRecord]> {
        core.observe { try Self.fetchChapters($0, bookID: bookID) }
    }

    /// One book's chapter text hashes in index order (`ChapterRecord.textHash`), now and
    /// after every change (a re-import): what bookmarks are found again by, without
    /// reading every chapter's style runs. Empty when the book does not exist.
    public func observeChapterHashes(bookID: String) -> AsyncStream<[String]> {
        core.observe { db in
            try String.fetchAll(
                db, sql: "SELECT textHash FROM chapter WHERE bookID = ? ORDER BY chapterIndex", arguments: [bookID])
        }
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

    /// Each new index at most once, inside the new chapters.
    private static func validate(_ moves: [Int: Int], into chapterCount: Int) throws(StorageError) {
        guard Set(moves.values).count == moves.count,
              moves.allSatisfy({ $0.key >= 0 && (0..<chapterCount).contains($0.value) }) else {
            throw .invalidChapters
        }
    }

    /// The tables whose rows point into a chapter by index.
    private static let rowsByChapter = ["position", "bookmark", "audioPiece"]

    /// Gives the rows of every moved chapter its new index. In two steps, through `-1 - new`,
    /// so that no row passes through an index another moved chapter still holds (a
    /// bookmark is unique per book, chapter and offset). A bookmark of a chapter that is
    /// gone, at the very place a moved one lands on, gives way to it.
    private static func moveRows(ofBook bookID: String, _ moves: [Int: Int], _ db: Database) throws {
        let moved = moves.filter { $0.key != $0.value }
        guard !moved.isEmpty else { return }
        for table in rowsByChapter {
            let statement = try db.makeStatement(
                sql: "UPDATE \(table) SET chapterIndex = ? WHERE bookID = ? AND chapterIndex = ?")
            for (old, new) in moved {
                try statement.execute(arguments: [-1 - new, bookID, old])
            }
            let conflict = table == "bookmark" ? "OR REPLACE " : ""
            try db.execute(
                sql: "UPDATE \(conflict)\(table) SET chapterIndex = -1 - chapterIndex WHERE bookID = ? AND chapterIndex < 0",
                arguments: [bookID])
        }
        // A download's places (design-3 §4.1), each column by itself; a voice's row names
        // its download, not the book.
        let downloadsOfBook = "SELECT id FROM download WHERE bookID = ?"
        for (table, column, owner) in [
            ("download", "startChapter", "bookID = ?"), ("download", "endChapter", "bookID = ?"),
            ("download", "cursorChapter", "bookID = ?"),
            ("downloadVoice", "fromChapter", "downloadID IN (\(downloadsOfBook))"),
        ] {
            let statement = try db.makeStatement(sql: "UPDATE \(table) SET \(column) = ? WHERE \(owner) AND \(column) = ?")
            for (old, new) in moved {
                try statement.execute(arguments: [-1 - new, bookID, old])
            }
            try db.execute(
                sql: "UPDATE \(table) SET \(column) = -1 - \(column) WHERE \(owner) AND \(column) < 0", arguments: [bookID])
        }
    }

    /// A download's start whose chapter text changed (its `startTextHash` is not the
    /// chapter's hash now) goes to the top of that chapter, with the new hash: the offset
    /// pointed into text that is gone.
    private static func restartChangedDownloadStarts(ofBook bookID: String, _ db: Database) throws {
        try db.execute(
            sql: """
                UPDATE download SET startOffset = 0, startTextHash = chapter.textHash
                FROM chapter
                WHERE download.bookID = ? AND chapter.bookID = download.bookID
                    AND chapter.chapterIndex = download.startChapter
                    AND download.startTextHash IS NOT NULL AND download.startTextHash <> chapter.textHash
                """,
            arguments: [bookID])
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
            chapterCount: row["chapterCount"], importedAt: Date(stored: row["importedAt"]),
            styleVersion: row["styleVersion"])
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
