import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import Storage

@Suite struct BookCatalogTests {
    @Test func aBookAndItsChaptersRoundTrip() throws {
        let (database, _) = try makeDatabase()
        var sample = Sample.book()
        sample.book.format = .txt
        sample.book.sourceEncoding = "gb18030"
        sample.book.metadata.coverResource = "images/cover.jpg"
        try database.books.insert(sample.book, chapters: sample.chapters)

        #expect(try database.books.book(id: "book-1") == sample.book)
        #expect(try database.books.chapters(bookID: "book-1") == sample.chapters)
        #expect(try database.books.chapter(bookID: "book-1", index: 1) == sample.chapters[1])
        #expect(try database.books.chapter(bookID: "book-1", index: 3) == nil)
        #expect(try database.books.book(id: "other") == nil)
        #expect(try database.books.chapters(bookID: "other").isEmpty)
    }

    /// The reads that leave out the JSON columns say what the whole rows say, and do not
    /// touch those columns: they answer when the JSON cannot be read.
    @Test func theLightReadsAgreeWithTheRowsAndSkipTheirJSON() throws {
        let (database, _) = try makeDatabase()
        for (id, age, version) in [("old", -200.0, 0), ("new", 0.0, 0), ("middle", -100.0, 1)] {
            var sample = Sample.book(id: id, importedAt: Sample.now.addingTimeInterval(age))
            sample.book.styleVersion = version
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        let chapters = try database.books.chapters(bookID: "new")
        try database.core.write { db in
            try db.execute(sql: "UPDATE chapter SET styleRuns = '?', attachments = '?'; UPDATE book SET toc = '?'")
        }
        #expect(throws: StorageError.corruptRow) { try database.books.chapters(bookID: "new") }

        #expect(try database.books.chapterSummaries(bookID: "new") == chapters.map {
            ChapterSummary(
                index: $0.index, title: $0.title, utf16Length: $0.utf16Length, textHash: $0.textHash,
                isFrontMatter: $0.isFrontMatter)
        })
        #expect(try database.books.chapterSummaries(bookID: "other").isEmpty)
        #expect(try database.books.chapterTextHash(bookID: "new", index: 1) == chapters[1].textHash)
        #expect(try database.books.chapterTextHash(bookID: "new", index: 3) == nil)
        #expect(try database.books.bookIDs() == ["old", "new", "middle"])
        #expect(try database.books.bookIDs(styledBefore: 1) == ["new", "old"])
        #expect(try database.books.bookIDs(styledBefore: 0).isEmpty)
    }

    @Test func aStoredChapterStillFindsItsTextInTheTextFile() throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        var file = Data()
        for index in 0..<3 {
            file.append(Data("第\(index + 1)章\n雨停了，山路上没有人。\n他把灯点亮，又走了一段。".utf8))
        }
        let stored = try #require(try database.books.chapter(bookID: "book-1", index: 2))
        #expect(stored.content(inTextFile: file)?.title == "第3章")
    }

    @Test func booksAreListedNewestImportFirst() throws {
        let (database, _) = try makeDatabase()
        for (id, age) in [("old", -200.0), ("new", 0.0), ("middle", -100.0)] {
            let sample = Sample.book(id: id, chapterCount: 1, importedAt: Sample.now.addingTimeInterval(age))
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        #expect(try database.books.books().map(\.id) == ["new", "middle", "old"])
    }

    @Test func aSecondBookWithTheSameIdIsRefusedWhole() throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        let again = Sample.book(chapterCount: 5)
        #expect(throws: StorageError.duplicate) {
            try database.books.insert(again.book, chapters: again.chapters)
        }
        #expect(try database.books.book(id: "book-1") == sample.book)
        #expect(try database.books.chapters(bookID: "book-1").count == 3)
    }

    /// Each of the ways a chapter list can fail to describe the book's text file.
    @Test(arguments: ["count", "owner", "numbering", "gap", "start"])
    func chaptersThatDoNotFitTheBookAreRefused(_ defect: String) throws {
        let (database, _) = try makeDatabase()
        var sample = Sample.book()
        switch defect {
        case "count": sample.chapters.removeLast()
        case "owner": sample.chapters[1].bookID = "someone-else"
        case "numbering": sample.chapters[2].index = 3
        case "gap":
            let range = sample.chapters[2].textByteRange
            sample.chapters[2].textByteRange = range.lowerBound + 1..<range.upperBound + 1
        default:
            for index in sample.chapters.indices {
                let range = sample.chapters[index].textByteRange
                sample.chapters[index].textByteRange = range.lowerBound + 10..<range.upperBound + 10
            }
        }
        #expect(throws: StorageError.invalidChapters) {
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        #expect(try database.books.books().isEmpty)
        #expect(try database.rowCount("chapter") == 0)

        // The same rule guards a re-import, and the book stays as it was.
        let good = Sample.book()
        try database.books.insert(good.book, chapters: good.chapters)
        #expect(throws: StorageError.invalidChapters) {
            try database.books.replaceContents(of: sample.book, chapters: sample.chapters)
        }
        #expect(try database.books.chapters(bookID: "book-1") == good.chapters)
    }

    @Test func replacingABooksContentsKeepsItsPositionsBookmarksAndAudio() async throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        try await database.positions.save(
            TextPosition(chapterIndex: 2, utf16Offset: 7), kind: .listening, bookID: "book-1",
            chapterTextHash: sample.chapters[2].textHash)
        let bookmark = Bookmark(
            bookID: "book-1", position: TextPosition(chapterIndex: 1, utf16Offset: 4),
            chapterTextHash: sample.chapters[1].textHash, createdAt: Sample.now)
        try await database.bookmarks.save(bookmark)
        let piece = Sample.piece(chapter: 2, state: .complete)
        try database.audioPieces.insert(piece)

        var updated = Sample.book(chapterCount: 2, importedAt: Sample.now.addingTimeInterval(60))
        updated.book.metadata.title = "山路（修订）"
        updated.chapters[1].title = "尾声"
        try database.books.replaceContents(of: updated.book, chapters: updated.chapters)

        #expect(try database.books.book(id: "book-1") == updated.book)
        #expect(try database.books.chapters(bookID: "book-1") == updated.chapters)
        #expect(try await database.positions.position(bookID: "book-1", kind: .listening)?.position
            == TextPosition(chapterIndex: 2, utf16Offset: 7))
        #expect(try await database.bookmarks.bookmarks(bookID: "book-1") == [bookmark])
        #expect(try database.audioPieces.record(id: piece.id) == piece)
    }

    /// The rows of chapters that moved follow them; those of a chapter that is gone stay.
    /// The two chapters swap indices, which a one-step update would pass through.
    @Test func replacingABooksContentsMovesTheRowsOfMovedChapters() async throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        try await database.positions.save(
            TextPosition(chapterIndex: 0, utf16Offset: 7), kind: .listening, bookID: "book-1",
            chapterTextHash: sample.chapters[0].textHash)
        let marks = [
            Bookmark(bookID: "book-1", position: TextPosition(chapterIndex: 0, utf16Offset: 4),
                     chapterTextHash: sample.chapters[0].textHash, createdAt: Sample.now),
            Bookmark(bookID: "book-1", position: TextPosition(chapterIndex: 1, utf16Offset: 4),
                     chapterTextHash: sample.chapters[1].textHash, createdAt: Sample.now),
            // In the chapter that goes, at the place chapter 0's bookmark lands on.
            Bookmark(bookID: "book-1", position: TextPosition(chapterIndex: 2, utf16Offset: 4),
                     chapterTextHash: sample.chapters[2].textHash, createdAt: Sample.now),
        ]
        for mark in marks { try await database.bookmarks.save(mark) }
        let pieces = [Sample.piece(chapter: 0, state: .complete), Sample.piece(chapter: 1, state: .complete)]
        for piece in pieces { try database.audioPieces.insert(piece) }

        try database.books.replaceContents(of: sample.book, chapters: sample.chapters, movingChapters: [0: 2, 1: 0])

        #expect(try await database.positions.position(bookID: "book-1", kind: .listening)?.position
            == TextPosition(chapterIndex: 2, utf16Offset: 7))
        let kept = try await database.bookmarks.bookmarks(bookID: "book-1")
        #expect(Set(kept.map(\.id)) == [marks[0].id, marks[1].id])
        #expect(kept.first { $0.id == marks[0].id }?.position.chapterIndex == 2)
        #expect(kept.first { $0.id == marks[1].id }?.position.chapterIndex == 0)
        #expect(try database.audioPieces.record(id: pieces[0].id)?.piece.chapterIndex == 2)
        #expect(try database.audioPieces.record(id: pieces[1].id)?.piece.chapterIndex == 0)
    }

    /// A response that arrives while a re-import moves its chapter: the sink completes the
    /// record it opened under the old chapter index, and the row stays where the move put it.
    @Test func aPieceCompletedAfterItsChapterMovedStaysMoved() throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        let arriving = Sample.piece(chapter: 0, state: .partial)
        try database.audioPieces.insert(arriving)

        try database.books.replaceContents(of: sample.book, chapters: sample.chapters, movingChapters: [0: 2, 2: 0])
        try database.audioPieces.update(arriving.completed(timing: Sample.timing, byteCount: 100))

        let stored = try #require(try database.audioPieces.record(id: arriving.id))
        #expect(stored.piece.chapterIndex == 2)
        #expect(stored.state == .complete)
    }

    @Test(arguments: [[0: 1, 1: 1], [0: 3], [-1: 0]])
    func movesThatDoNotFitTheNewChaptersAreRefused(_ moves: [Int: Int]) throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        var updated = Sample.book(importedAt: Sample.now.addingTimeInterval(60))
        updated.book.metadata.title = "山路（修订）"
        #expect(throws: StorageError.invalidChapters) {
            try database.books.replaceContents(of: updated.book, chapters: updated.chapters, movingChapters: moves)
        }
        #expect(try database.books.book(id: "book-1") == sample.book)
    }

    @Test func replacingABookThatDoesNotExistThrows() throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        #expect(throws: StorageError.notFound) {
            try database.books.replaceContents(of: sample.book, chapters: sample.chapters)
        }
        #expect(try database.rowCount("chapter") == 0)
    }

    @Test func deletingABookRemovesItsRowsInEveryTableAndNothingElse() async throws {
        let (database, _) = try makeDatabase()
        for id in ["book-1", "book-2"] {
            let sample = Sample.book(id: id)
            try database.books.insert(sample.book, chapters: sample.chapters)
            for kind in PositionKind.allCases {
                try await database.positions.save(
                    TextPosition(chapterIndex: 1), kind: kind, bookID: id, chapterTextHash: sample.chapters[1].textHash)
            }
            try await database.bookmarks.save(Bookmark(
                bookID: id, position: TextPosition(chapterIndex: 0, utf16Offset: 4),
                chapterTextHash: sample.chapters[0].textHash, createdAt: Sample.now))
            for state in PieceState.allCases {
                try database.audioPieces.insert(Sample.piece(bookID: id, state: state))
            }
            _ = try await database.downloads.create(
                download: DownloadRepositoryTests.download(bookID: id), startingVoice: DownloadRepositoryTests.voice())
            try await database.replacementRules.save(ReplacementRule(pattern: "行", replacement: "háng", bookID: id))
        }
        try await database.replacementRules.save(ReplacementRule(pattern: "重", replacement: "chóng"))

        try database.books.deleteBook(id: "book-1")

        #expect(try database.books.books().map(\.id) == ["book-2"])
        #expect(try database.books.chapters(bookID: "book-1").isEmpty)
        #expect(try await database.positions.positions(bookID: "book-1") == BookPositions())
        #expect(try await database.bookmarks.bookmarks(bookID: "book-1").isEmpty)
        #expect(try database.audioPieces.summaries(bookID: "book-1").isEmpty)
        #expect(try await database.downloads.downloads(bookID: "book-1").isEmpty)
        #expect(try await database.replacementRules.all().map(\.bookID) == ["book-2", nil])

        // The other book is whole.
        #expect(try database.rowCount("chapter") == 3)
        #expect(try database.rowCount("position") == 2)
        #expect(try database.rowCount("bookmark") == 1)
        #expect(try database.audioPieces.summaries(bookID: nil).map(\.state).sorted { $0.rawValue < $1.rawValue }
            == [.complete, .partial, .unusable])
        #expect(try await database.downloads.all().count == 1)
        #expect(try database.rowCount("downloadVoice") == 1)

        // Deleting it again, or a book that never existed, is not an error.
        try database.books.deleteBook(id: "book-1")
        try database.books.deleteBook(id: "never")
    }

    /// The JSON columns are read by every later version of the app: their shape is frozen.
    /// If this fails because a model type changed its coding, old databases no longer open.
    @Test func theStoredShapeOfStructuredColumnsIsFrozen() throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book(chapterCount: 1)
        try database.books.insert(sample.book, chapters: sample.chapters)
        #expect(try database.strings("SELECT toc FROM book")
            == [#"[{"chapterIndex":0,"level":0,"title":"第1章","utf16Offset":0}]"#])
        #expect(try database.strings("SELECT styleRuns FROM chapter")
            == [#"[{"kind":{"heading":{"level":2}},"range":[0,3]}]"#])
        #expect(try database.strings("SELECT attachments FROM chapter")
            == [#"[{"altText":"cover","resourceName":"images/cover.jpg","utf16Offset":4}]"#])

        // And a row in that shape, written by hand, reads back.
        try database.execute(
            """
            UPDATE chapter SET styleRuns = '[{"kind":{"emphasis":{}},"range":[1,2]},{"kind":{"strong":{}},"range":[2,5]}]',
                attachments = '[{"resourceName":"a.webp","utf16Offset":9}]'
            """)
        let chapter = try #require(try database.books.chapter(bookID: "book-1", index: 0))
        #expect(chapter.styleRuns == [
            ChapterContent.StyleRun(range: 1..<2, kind: .emphasis), ChapterContent.StyleRun(range: 2..<5, kind: .strong),
        ])
        #expect(chapter.attachments == [ChapterContent.Attachment(utf16Offset: 9, resourceName: "a.webp")])
    }
}
