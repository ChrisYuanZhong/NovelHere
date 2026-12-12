import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import Storage

@Suite struct AudioPieceIndexTests {
    /// A database with the two books the pieces of these tests belong to.
    private func makeIndex() throws -> (database: StorageDatabase, index: AudioPieceRepository) {
        let (database, _) = try makeDatabase()
        for id in ["book-1", "book-2"] {
            let sample = Sample.book(id: id)
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        return (database, database.audioPieces)
    }

    @Test(arguments: PieceState.allCases)
    func aRecordOfEveryStateRoundTrips(_ state: PieceState) throws {
        let (_, index) = try makeIndex()
        let record = Sample.piece(
            state: state, voice: Sample.otherVoice, isPinned: true, lastPlayed: Sample.now.addingTimeInterval(0.1))
        try index.insert(record)
        #expect(try index.record(id: record.id) == record)
        #expect(try index.record(id: UUID()) == nil)
    }

    @Test func insertStoresPinnedAndLastPlayedAsGiven() throws {
        let (_, index) = try makeIndex()
        let played = Sample.now.addingTimeInterval(-3_600)
        let record = Sample.piece(state: .complete, isPinned: true, lastPlayed: played)
        try index.insert(record)
        let stored = try #require(try index.record(id: record.id))
        #expect(stored.piece.isPinned)
        #expect(stored.piece.lastPlayed == played)
    }

    @Test func insertingAnIdTwiceThrowsAndLeavesTheRowAlone() throws {
        let (_, index) = try makeIndex()
        let id = UUID()
        let first = Sample.piece(id: id, state: .complete)
        try index.insert(first)
        #expect(throws: StorageError.duplicate) {
            try index.insert(Sample.piece(id: id, bookID: "book-2", start: 100))
        }
        #expect(try index.record(id: id) == first)
        #expect(try index.summaries(bookID: nil).count == 1)
    }

    @Test func aPieceOfABookWithoutARowIsRefused() throws {
        let (_, index) = try makeIndex()
        #expect(throws: StorageError.unknownBook) {
            try index.insert(Sample.piece(bookID: "no-such-book"))
        }
        #expect(try index.summaries(bookID: nil).isEmpty)
    }

    @Test func updateReplacesEverythingExceptPinnedLastPlayedBookAndChapter() throws {
        let (_, index) = try makeIndex()
        let planned = Sample.piece()
        try index.insert(planned)
        // Played and pinned while the response was still arriving.
        let played = Sample.now.addingTimeInterval(5)
        try index.setPinned(true, ids: [planned.id])
        try index.markPlayed(ids: [planned.id], at: played)

        // The sink completes the record it built before that, and here everything else
        // changes too, for the test's sake: one sentence of it, moved elsewhere.
        var completed = planned.completed(
            timing: PieceTiming(duration: 2.16, speechStart: 0.14, speechEnd: 1.9, speechLevelDBFS: -20),
            byteCount: 12_960)
        completed.piece.utf16Range = 0..<11
        completed.piece.sentences = [planned.piece.sentences[0]]
        completed.piece.sentenceOffsets = [StoredPiece.SentenceOffset(time: 0, confidence: 1)]
        completed.piece.bookID = "book-2"
        completed.piece.chapterIndex = 2
        completed.piece.fingerprint = Sample.otherVoice
        completed.piece.createdAt = Sample.now.addingTimeInterval(1)
        completed.fileName = "elsewhere.mp3"
        #expect(!completed.piece.isPinned)
        #expect(completed.piece.lastPlayed == nil)
        try index.update(completed)

        var expected = completed
        expected.piece.isPinned = true
        expected.piece.lastPlayed = played
        expected.piece.bookID = planned.piece.bookID
        expected.piece.chapterIndex = planned.piece.chapterIndex
        #expect(try index.record(id: planned.id) == expected)

        // The other way round: a record that claims both leaves an unpinned, unplayed row so.
        let other = Sample.piece(start: 50)
        try index.insert(other)
        var claiming = other.completed(timing: Sample.timing, byteCount: 100)
        claiming.piece.isPinned = true
        claiming.piece.lastPlayed = played
        try index.update(claiming)
        let stored = try #require(try index.record(id: other.id))
        #expect(!stored.piece.isPinned)
        #expect(stored.piece.lastPlayed == nil)
        #expect(stored.state == .complete)
    }

    @Test func updatingARowThatIsNotThereThrowsAndAddsNothing() throws {
        let (_, index) = try makeIndex()
        #expect(throws: StorageError.notFound) {
            try index.update(Sample.piece(state: .complete))
        }
        #expect(try index.summaries(bookID: nil).isEmpty)
    }

    @Test func aChaptersRecordsAreEveryVoiceAndEveryStateInOrder() throws {
        let (_, index) = try makeIndex()
        let later = Sample.piece(start: 40, state: .complete)
        let unusable = Sample.piece(start: 0, state: .unusable, voice: Sample.otherVoice)
        let partial = Sample.piece(start: 0, state: .partial, createdAt: Sample.now.addingTimeInterval(-10))
        let sameStartNewer = Sample.piece(start: 0, state: .complete, createdAt: Sample.now.addingTimeInterval(10))
        let otherChapter = Sample.piece(chapter: 1, state: .complete)
        let otherBook = Sample.piece(bookID: "book-2", state: .complete)
        for record in [later, unusable, partial, sameStartNewer, otherChapter, otherBook] {
            try index.insert(record)
        }
        // By start of the range, then by creation.
        #expect(try index.records(bookID: "book-1", chapterIndex: 0) == [partial, unusable, sameStartNewer, later])
        #expect(try index.records(bookID: "book-1", chapterIndex: 2).isEmpty)
    }

    @Test func summariesAreOneBookOrTheLibraryInOrder() throws {
        let (_, index) = try makeIndex()
        let records = [
            Sample.piece(bookID: "book-2", chapter: 0, start: 0, state: .complete),
            Sample.piece(bookID: "book-1", chapter: 1, start: 30, state: .unusable),
            Sample.piece(bookID: "book-1", chapter: 1, start: 0, state: .partial, isPinned: true),
            Sample.piece(bookID: "book-1", chapter: 0, start: 60, state: .complete, lastPlayed: Sample.now),
        ]
        for record in records {
            try index.insert(record)
        }
        #expect(try index.summaries(bookID: "book-1") == [records[3], records[2], records[1]].map(\.summary))
        #expect(try index.summaries(bookID: nil) == [records[3], records[2], records[1], records[0]].map(\.summary))
        #expect(try index.summaries(bookID: "book-3").isEmpty)
    }

    @Test func aChaptersSummariesAreEveryVoiceAndEveryStateInOrder() throws {
        let (_, index) = try makeIndex()
        let later = Sample.piece(start: 40, state: .complete)
        let unusable = Sample.piece(start: 0, state: .unusable, voice: Sample.otherVoice)
        let partial = Sample.piece(start: 0, state: .partial, createdAt: Sample.now.addingTimeInterval(-10))
        let otherChapter = Sample.piece(chapter: 1, state: .complete)
        let otherBook = Sample.piece(bookID: "book-2", state: .complete)
        for record in [later, unusable, partial, otherChapter, otherBook] {
            try index.insert(record)
        }
        #expect(try index.summaries(bookID: "book-1", chapterIndex: 0) == [partial, unusable, later].map(\.summary))
        #expect(try index.summaries(bookID: "book-1", chapterIndex: 2).isEmpty)
    }

    @Test func summariesByIdIgnoreIdsWithoutARowAndKeepTheOrder() throws {
        let (_, index) = try makeIndex()
        let first = Sample.piece(start: 0, state: .complete)
        let second = Sample.piece(chapter: 1, state: .partial)
        let third = Sample.piece(bookID: "book-2", state: .unusable)
        for record in [third, second, first] {
            try index.insert(record)
        }
        let found = try index.summaries(ids: [third.id, UUID(), first.id, second.id, first.id])
        #expect(found == [first, second, third].map(\.summary))
        #expect(try index.summaries(ids: []).isEmpty)
    }

    /// More ids than one statement takes: still one ordered answer.
    @Test func summariesOfManyIdsAreOneOrderedAnswer() throws {
        let (_, index) = try makeIndex()
        let records = (0..<1_203).map { Sample.piece(chapter: $0 % 7, start: $0 * 30, state: .complete) }
        for record in records.shuffled() {
            try index.insert(record)
        }
        let found = try index.summaries(ids: records.map(\.id).shuffled() + [UUID()])
        #expect(found == (try index.summaries(bookID: nil)))
        #expect(found.count == records.count)
    }

    @Test func summariesDoNotReadSentencesOrOffsets() throws {
        let (database, index) = try makeIndex()
        let record = Sample.piece(state: .complete)
        try index.insert(record)
        // Unreadable sentence columns: a summary must not care, a full record must.
        try database.execute("UPDATE audioPiece SET sentences = 'not json', sentenceOffsets = '[[\"x\"]]'")
        #expect(try index.summaries(bookID: nil) == [record.summary])
        #expect(try index.summaries(bookID: "book-1") == [record.summary])
        #expect(try index.summaries(bookID: "book-1", chapterIndex: 0) == [record.summary])
        #expect(try index.summaries(bookID: "book-1", fingerprints: [record.piece.fingerprint]) == [record.summary])
        #expect(try index.summaries(ids: [record.id]) == [record.summary])
        #expect(throws: StorageError.corruptRow) { try index.record(id: record.id) }
        #expect(throws: StorageError.corruptRow) { try index.records(bookID: "book-1", chapterIndex: 0) }
    }

    @Test func removePinAndMarkPlayedIgnoreIdsWithoutARow() throws {
        let (_, index) = try makeIndex()
        let kept = Sample.piece(state: .complete)
        let removed = Sample.piece(start: 30, state: .complete)
        try index.insert(kept)
        try index.insert(removed)

        try index.setPinned(true, ids: [UUID(), kept.id])
        try index.markPlayed(ids: [kept.id, UUID()], at: Sample.now)
        try index.remove(ids: [removed.id, UUID()])
        try index.remove(ids: [])

        let summaries = try index.summaries(bookID: nil)
        #expect(summaries.map(\.id) == [kept.id])
        #expect(summaries[0].isPinned)
        #expect(summaries[0].lastPlayed == Sample.now)

        try index.setPinned(false, ids: [kept.id])
        #expect(try index.record(id: kept.id)?.piece.isPinned == false)
    }

    /// The format of the two sentence columns is the module's own and is frozen.
    @Test func theStoredShapeOfSentencesAndOffsetsIsFrozen() throws {
        let (database, index) = try makeIndex()
        let record = Sample.piece(state: .complete)
        try index.insert(record)
        let first = record.piece.sentences[0].hash.hex
        let second = record.piece.sentences[1].hash.hex
        #expect(try database.strings("SELECT sentences FROM audioPiece")
            == [#"[[0,11,"\#(first)"],[12,24,"\#(second)"]]"#])
        #expect(try database.strings("SELECT sentenceOffsets FROM audioPiece") == ["[[0,1],[2.1375,0.25]]"])
        #expect(try database.strings("SELECT state || ' ' || voiceName FROM audioPiece") == ["complete zh-CN-XiaoxiaoNeural"])

        try index.insert(Sample.piece(start: 30, state: .unusable))
        #expect(try database.strings("SELECT sentenceOffsets FROM audioPiece WHERE state = 'unusable'") == [nil])
    }

    // MARK: - A transaction happens completely or not at all

    @Test func aFailedInsertLeavesNoRow() throws {
        let (database, index) = try makeIndex()
        // The statement fails after SQLite has written the row inside the transaction.
        try database.execute(
            """
            CREATE TRIGGER failAfterInsert AFTER INSERT ON audioPiece WHEN NEW.fileName = 'fails.mp3'
            BEGIN SELECT RAISE(ABORT, 'test'); END
            """)
        var record = Sample.piece()
        record.fileName = "fails.mp3"
        #expect(throws: (any Error).self) { try index.insert(record) }
        #expect(try index.record(id: record.id) == nil)
        #expect(try database.rowCount("audioPiece") == 0)
    }

    @Test func aChangeOfSeveralRowsThatFailsOnOneChangesNone() throws {
        let (database, index) = try makeIndex()
        let first = Sample.piece(state: .complete)
        var second = Sample.piece(start: 30, state: .complete)
        second.fileName = "fails.mp3"
        try index.insert(first)
        try index.insert(second)
        try database.execute(
            """
            CREATE TRIGGER failOnUpdate BEFORE UPDATE ON audioPiece WHEN OLD.fileName = 'fails.mp3'
            BEGIN SELECT RAISE(ABORT, 'test'); END;
            CREATE TRIGGER failOnDelete BEFORE DELETE ON audioPiece WHEN OLD.fileName = 'fails.mp3'
            BEGIN SELECT RAISE(ABORT, 'test'); END
            """)

        #expect(throws: (any Error).self) { try index.setPinned(true, ids: [first.id, second.id]) }
        #expect(throws: (any Error).self) { try index.markPlayed(ids: [first.id, second.id], at: Sample.now) }
        #expect(throws: (any Error).self) { try index.remove(ids: [first.id, second.id]) }

        // The first row was changed inside each transaction, and every one was rolled back.
        #expect(try index.record(id: first.id) == first)
        #expect(try index.record(id: second.id) == second)
    }

    #if os(macOS)
    /// The process dies in the middle of an index transaction: its statements ran, their
    /// pages are in the log file, the commit never came. The next launch finds the index
    /// as it was before that transaction and can write to it.
    @Test func aTransactionOfAKilledProcessLeavesNoRow() throws {
        let directory = try TemporaryDirectory()
        let sample = Sample.book()
        let record = Sample.piece(state: .complete)
        do {
            let database = try directory.open()
            try database.books.insert(sample.book, chapters: sample.chapters)
            try database.audioPieces.insert(record)
            database.diagnostics.flush()
        }
        let logBefore = directory.logSize

        let dying = try DyingWriter(
            directory,
            statements: """
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)
                INSERT INTO audioPiece (id, bookID, chapterIndex, rangeStart, rangeEnd, voiceFamily, voiceName,
                    voiceFormat, duration, byteCount, isPinned, createdAt, fileName, state, sentences)
                SELECT printf('%08d-2222-3333-4444-555555555555', i), 'book-1', 0, i, i + 5, 'azure', 'v', 'mp3',
                    0, 0, 0, 0, 'x.mp3', 'partial', hex(randomblob(500)) FROM n;
                UPDATE audioPiece SET state = 'unusable', byteCount = 1, isPinned = 1;
                DELETE FROM chapter;
                """)
        // The uncommitted pages really are in the file the next launch reads.
        #expect(directory.logSize > logBefore + 1_000_000)
        dying.kill()

        let database = try directory.open()
        #expect(try database.audioPieces.summaries(bookID: nil) == [record.summary])
        #expect(try database.audioPieces.record(id: record.id) == record)
        #expect(try database.books.chapters(bookID: "book-1") == sample.chapters)

        try database.audioPieces.setPinned(true, ids: [record.id])
        #expect(try database.audioPieces.summaries(bookID: nil).map(\.isPinned) == [true])
    }
    #endif
}
