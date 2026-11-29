import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import Testing
@testable import Storage

@Suite struct ConcurrencyTests {
    /// WAL with a pool of readers: a write in progress, here on another connection, does
    /// not make a reader wait, and the reader sees none of it until it is committed.
    @Test func aReaderIsNotHeldUpByAWriteInProgress() throws {
        let directory = try TemporaryDirectory()
        let database = try directory.open()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        let stored = Sample.piece(state: .complete)
        try database.audioPieces.insert(stored)

        let writer = try RawConnection(directory.databaseURL)
        try writer.execute("BEGIN IMMEDIATE")
        try writer.execute("UPDATE audioPiece SET isPinned = 1, state = 'unusable'")
        try writer.execute("DELETE FROM chapter")

        // The write lock is held and the changes are made, not committed.
        #expect(try database.audioPieces.summaries(bookID: nil) == [stored.summary])
        #expect(try database.audioPieces.record(id: stored.id) == stored)
        #expect(try database.books.chapters(bookID: "book-1") == sample.chapters)

        try writer.execute("COMMIT")
        #expect(try database.audioPieces.summaries(bookID: nil).map(\.state) == [.unusable])
        #expect(try database.books.chapters(bookID: "book-1").isEmpty)
    }

    /// The reason for the pool: while the module's own writer is inside a transaction,
    /// the synchronous contracts and the asynchronous repositories still read, and what
    /// they read is the state before that transaction. On one connection these reads
    /// would wait for the writer.
    @Test func readsReturnWhileTheDatabasesOwnWriterIsInATransaction() async throws {
        let directory = try TemporaryDirectory()
        let database = try directory.open()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        let stored = Sample.piece(state: .complete)
        try database.audioPieces.insert(stored)
        let position = try await database.positions.save(
            TextPosition(chapterIndex: 1, utf16Offset: 4), kind: .listening, bookID: "book-1", chapterTextHash: "h")

        let write = HeldWrite(
            database,
            executing: """
                UPDATE audioPiece SET isPinned = 1, state = 'unusable';
                UPDATE position SET utf16Offset = 99;
                DELETE FROM chapter
                """)
        let done = Flag()
        let reads = Task.detached {
            let summaries = try database.audioPieces.summaries(bookID: nil)
            let chapters = try database.books.chapters(bookID: "book-1")
            let positions = try await database.positions.positions(bookID: "book-1")
            let stillHeld = write.isHolding
            done.set()
            return (summaries, chapters, positions, stillHeld)
        }
        // A reader that waits for the writer never gets here: fail instead of hanging.
        let returned = await eventually { done.isSet }
        #expect(returned)
        write.release()

        let (summaries, chapters, positions, stillHeld) = try await reads.value
        if returned {
            #expect(stillHeld)
            #expect(summaries == [stored.summary])
            #expect(chapters == sample.chapters)
            #expect(positions == BookPositions(listening: position))
        }
        // And once the transaction is over, its changes are read.
        #expect(try database.audioPieces.summaries(bookID: nil).map(\.state) == [.unusable])
        #expect(try database.books.chapters(bookID: "book-1").isEmpty)
        #expect(try await database.positions.positions(bookID: "book-1").listening?.position.utf16Offset == 99)
    }

    /// Opening writes to the file, and so does every repository. A lock held for a moment
    /// by another connection is waited for, not reported as an error.
    @Test func aLockHeldBrieflyByAnotherConnectionIsWaitedFor() throws {
        let directory = try TemporaryDirectory()
        let sample = Sample.book()
        do {
            let database = try directory.open()
            database.diagnostics.flush()
        }
        let url = directory.databaseURL
        let locked = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        Thread {
            let other = try? RawConnection(url)
            try? other?.execute("BEGIN IMMEDIATE")
            locked.signal()
            Thread.sleep(forTimeInterval: 0.15)
            try? other?.execute("COMMIT")
            released.signal()
        }.start()
        locked.wait()
        let database = try directory.open()
        try database.books.insert(sample.book, chapters: sample.chapters)
        released.wait()
        #expect(try database.books.books() == [sample.book])
    }

    /// Readers on other threads while the index is being written: every read succeeds and
    /// none sees half of a transaction.
    @Test func readersSeeWholeTransactionsWhileTheIndexIsWritten() async throws {
        let directory = try TemporaryDirectory()
        let database = try directory.open()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        let pair = [Sample.piece(start: 0, state: .complete), Sample.piece(start: 30, state: .complete)]
        for record in pair {
            try database.audioPieces.insert(record)
        }
        let index = database.audioPieces
        let ids = pair.map(\.id)
        let writing = Flag()

        let result = try await withThrowingTaskGroup(of: Int.self) { group in
            group.addTask {
                // Each call changes both rows in one transaction.
                for round in 0..<200 {
                    try index.setPinned(round.isMultiple(of: 2), ids: ids)
                    try index.markPlayed(ids: ids, at: Sample.now.addingTimeInterval(Double(round)))
                }
                writing.set()
                return 0
            }
            for _ in 0..<3 {
                group.addTask {
                    var torn = 0
                    var reads = 0
                    while !writing.isSet || reads < 20 {
                        let summaries = try index.summaries(bookID: "book-1")
                        if summaries.count != 2 || summaries[0].isPinned != summaries[1].isPinned
                            || summaries[0].lastPlayed != summaries[1].lastPlayed {
                            torn += 1
                        }
                        reads += 1
                    }
                    return torn
                }
            }
            return try await group.reduce(0, +)
        }
        #expect(result == 0)
        #expect(try index.summaries(bookID: "book-1").map(\.lastPlayed) == [
            Sample.now.addingTimeInterval(199), Sample.now.addingTimeInterval(199),
        ])
    }

    @Test func aCallFromACancelledTaskEndsAsCancelled() async throws {
        let (database, _) = try makeDatabase()
        let go = Flag()
        let task = Task { () -> StorageError? in
            _ = await eventually { go.isSet }
            do {
                try await database.settings.set(2.0, for: ListeningSettings.playbackRate)
                return nil
            } catch {
                return error as? StorageError
            }
        }
        task.cancel()
        go.set()
        #expect(await task.value == .cancelled)
        #expect(try await database.settings.value(for: ListeningSettings.playbackRate) == 1.0)
    }

    /// The asynchronous repositories from many tasks at once: nothing is lost.
    @Test func writesFromManyTasksAllLand() async throws {
        let (database, _) = try makeDatabase()
        for index in 0..<20 {
            let sample = Sample.book(id: "book-\(index)", chapterCount: 1)
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    try await database.positions.save(
                        .init(chapterIndex: 0, utf16Offset: index), kind: .listening, bookID: "book-\(index)",
                        chapterTextHash: "h")
                    try await database.settings.set(index, for: SettingKey("test.\(index)", default: -1))
                    database.diagnostics.record(.playback(PlaybackDiagnostic(.seeked, value: Double(index))))
                }
            }
            try await group.waitForAll()
        }
        #expect(try await database.positions.recent(.listening, limit: 100).count == 20)
        #expect(try database.rowCount("settings") == 20)
        // The 20 events and the line of the migration.
        #expect(try await database.diagnostics.count() == 21)
    }
}
