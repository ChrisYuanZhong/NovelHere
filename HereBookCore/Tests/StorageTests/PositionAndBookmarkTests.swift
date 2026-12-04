import CoreModel
import Foundation
import ListeningContracts
import Testing
@testable import Storage

@Suite struct PositionAndBookmarkTests {
    private func makeLibrary() throws -> (database: StorageDatabase, dates: ManualDateSource) {
        let (database, dates) = try makeDatabase()
        for id in ["book-1", "book-2", "book-3"] {
            let sample = Sample.book(id: id)
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        return (database, dates)
    }

    @Test func readingAndListeningPositionsAreKeptApart() async throws {
        let (database, dates) = try makeLibrary()
        let reading = try await database.positions.save(
            TextPosition(chapterIndex: 2, utf16Offset: 16), kind: .reading, bookID: "book-1", chapterTextHash: "hash-2")
        dates.advance(by: 30)
        let listening = try await database.positions.save(
            TextPosition(chapterIndex: 0, utf16Offset: 4), kind: .listening, bookID: "book-1", chapterTextHash: "hash-0")

        #expect(reading == SavedPosition(
            bookID: "book-1", kind: .reading, position: TextPosition(chapterIndex: 2, utf16Offset: 16),
            chapterTextHash: "hash-2", updatedAt: Sample.now))
        #expect(listening.updatedAt == Sample.now.addingTimeInterval(30))
        #expect(try await database.positions.position(bookID: "book-1", kind: .reading) == reading)
        #expect(try await database.positions.position(bookID: "book-1", kind: .listening) == listening)
        #expect(try await database.positions.positions(bookID: "book-1")
            == BookPositions(reading: reading, listening: listening))
        #expect(try await database.positions.position(bookID: "book-2", kind: .reading) == nil)
        #expect(try await database.positions.positions(bookID: "book-2") == BookPositions())
    }

    // MARK: - Stop (decision 68)

    private func savePair(_ database: StorageDatabase, dates: ManualDateSource) async throws -> SavedPosition {
        let reading = try await database.positions.save(
            TextPosition(chapterIndex: 2, utf16Offset: 16), kind: .reading, bookID: "book-1", chapterTextHash: "hash-2")
        dates.advance(by: 10)
        try await database.positions.save(
            TextPosition(chapterIndex: 0, utf16Offset: 4), kind: .listening, bookID: "book-1", chapterTextHash: "hash-0")
        dates.advance(by: 10)
        return reading
    }

    @Test func clearingTheListeningPositionKeepsTheReadingOne() async throws {
        let (database, dates) = try makeLibrary()
        let reading = try await savePair(database, dates: dates)
        try await database.positions.save(
            TextPosition(chapterIndex: 1), kind: .listening, bookID: "book-2", chapterTextHash: "h")
        try await database.positions.clearListening(bookID: "book-1", reading: nil)
        #expect(try await database.positions.positions(bookID: "book-1") == BookPositions(reading: reading))
        // Another book's row stays.
        #expect(try await database.positions.position(bookID: "book-2", kind: .listening) != nil)
    }

    @Test func clearingSetsTheReadingPositionInTheSameWrite() async throws {
        let (database, dates) = try makeLibrary()
        let reading = try await savePair(database, dates: dates)
        let observed = Observed(database.positions.observeAll(limit: 10))
        #expect(await observed.settles { $0.listening.count == 1 })
        let before = observed.all.count
        let place = TextPosition(chapterIndex: 3, utf16Offset: 40)
        try await database.positions.clearListening(
            bookID: "book-1",
            reading: ConditionalReadingWrite(position: place, chapterTextHash: "hash-3", ifUnchangedSince: reading.updatedAt))
        #expect(await observed.settles { $0.listening.isEmpty })
        // One value after the initial one, with both changes in it.
        let after = Array(observed.all.dropFirst(before))
        #expect(after.count == 1)
        let written = try #require(after.last?.reading.first)
        #expect(written.position == place)
        #expect(written.chapterTextHash == "hash-3")
        #expect(written.updatedAt == Sample.now.addingTimeInterval(20))
    }

    @Test func aReadingSaveNewerThanStopWins() async throws {
        let place = TextPosition(chapterIndex: 3, utf16Offset: 40)
        // `ifUnchangedSince` older than the row: the row was saved after Stop read it.
        do {
            let (database, dates) = try makeLibrary()
            let reading = try await savePair(database, dates: dates)
            try await database.positions.clearListening(
                bookID: "book-1",
                reading: ConditionalReadingWrite(
                    position: place, chapterTextHash: "h", ifUnchangedSince: reading.updatedAt.addingTimeInterval(-1)))
            #expect(try await database.positions.position(bookID: "book-1", kind: .reading) == reading)
            #expect(try await database.positions.position(bookID: "book-1", kind: .listening) == nil)
        }
        // Equal: written.
        do {
            let (database, dates) = try makeLibrary()
            let reading = try await savePair(database, dates: dates)
            try await database.positions.clearListening(
                bookID: "book-1",
                reading: ConditionalReadingWrite(position: place, chapterTextHash: "h", ifUnchangedSince: reading.updatedAt))
            #expect(try await database.positions.position(bookID: "book-1", kind: .reading)?.position == place)
        }
        // Nil with a row: untouched.
        do {
            let (database, dates) = try makeLibrary()
            let reading = try await savePair(database, dates: dates)
            try await database.positions.clearListening(
                bookID: "book-1", reading: ConditionalReadingWrite(position: place, chapterTextHash: "h", ifUnchangedSince: nil))
            #expect(try await database.positions.position(bookID: "book-1", kind: .reading) == reading)
        }
        // Nil without one: inserted.
        do {
            let (database, _) = try makeLibrary()
            try await database.positions.clearListening(
                bookID: "book-1", reading: ConditionalReadingWrite(position: place, chapterTextHash: "h", ifUnchangedSince: nil))
            #expect(try await database.positions.position(bookID: "book-1", kind: .reading)?.position == place)
        }
    }

    @Test func clearingWhatIsNotThereIsNoError() async throws {
        let (database, _) = try makeLibrary()
        try await database.positions.clearListening(bookID: "book-1", reading: nil)
        try await database.positions.clearListening(bookID: "no-such-book", reading: nil)
        #expect(try database.rowCount("position") == 0)
    }

    @Test func observeAllGivesBothKindsInOneValue() async throws {
        let (database, dates) = try makeLibrary()
        let reading = try await savePair(database, dates: dates)
        let listening = try #require(try await database.positions.position(bookID: "book-1", kind: .listening))
        let observed = Observed(database.positions.observeAll(limit: 10))
        #expect(await observed.settles { $0 == PositionRows(reading: [reading], listening: [listening]) })
        // Newest first within each kind.
        dates.advance(by: 5)
        let newer = try await database.positions.save(
            TextPosition(chapterIndex: 1), kind: .reading, bookID: "book-2", chapterTextHash: "h")
        #expect(await observed.settles { $0.reading == [newer, reading] && $0.listening == [listening] })
    }

    @Test func savingAgainMovesThePositionAndItsHash() async throws {
        let (database, dates) = try makeLibrary()
        try await database.positions.save(
            TextPosition(chapterIndex: 0), kind: .listening, bookID: "book-1", chapterTextHash: "old")
        dates.advance(by: 5)
        let moved = try await database.positions.save(
            TextPosition(chapterIndex: 1, utf16Offset: 16), kind: .listening, bookID: "book-1", chapterTextHash: "new")
        #expect(try await database.positions.position(bookID: "book-1", kind: .listening) == moved)
        #expect(moved.chapterTextHash == "new")
        #expect(moved.updatedAt == Sample.now.addingTimeInterval(5))
        #expect(try database.rowCount("position") == 1)
    }

    @Test func aPositionInABookWithoutARowIsRefused() async throws {
        let (database, _) = try makeLibrary()
        await #expect(throws: StorageError.unknownBook) {
            try await database.positions.save(
                TextPosition(chapterIndex: 0), kind: .reading, bookID: "no-such-book", chapterTextHash: "h")
        }
    }

    // MARK: - The active listening progress (decision 91)

    @Test func theActiveListeningProgressIsOneBookOrNone() async throws {
        let (database, _) = try makeLibrary()
        #expect(try await database.positions.activeListeningBookID() == nil)
        try await database.positions.setActiveListening(bookID: "book-1")
        #expect(try await database.positions.activeListeningBookID() == "book-1")
        try await database.positions.setActiveListening(bookID: "book-2")
        #expect(try await database.positions.activeListeningBookID() == "book-2")
        #expect(try database.rowCount("activeListening") == 1)
        try await database.positions.setActiveListening(bookID: nil)
        #expect(try await database.positions.activeListeningBookID() == nil)
        // None to clear is not an error.
        try await database.positions.setActiveListening(bookID: nil)
    }

    @Test func theActiveListeningProgressGoesWithItsBook() async throws {
        let (database, _) = try makeLibrary()
        try await database.positions.setActiveListening(bookID: "book-1")
        try database.books.deleteBook(id: "book-2")
        #expect(try await database.positions.activeListeningBookID() == "book-1")
        try database.books.deleteBook(id: "book-1")
        #expect(try await database.positions.activeListeningBookID() == nil)
    }

    @Test func anActiveListeningProgressOfABookWithoutARowIsRefused() async throws {
        let (database, _) = try makeLibrary()
        await #expect(throws: StorageError.unknownBook) {
            try await database.positions.setActiveListening(bookID: "no-such-book")
        }
    }

    @Test func recentPositionsAreOfOneKindNewestFirst() async throws {
        let (database, dates) = try makeLibrary()
        for id in ["book-2", "book-1", "book-3"] {
            try await database.positions.save(
                TextPosition(chapterIndex: 1), kind: .listening, bookID: id, chapterTextHash: "h")
            dates.advance(by: 10)
        }
        try await database.positions.save(
            TextPosition(chapterIndex: 2), kind: .reading, bookID: "book-2", chapterTextHash: "h")
        #expect(try await database.positions.recent(.listening, limit: 10).map(\.bookID) == ["book-3", "book-1", "book-2"])
        #expect(try await database.positions.recent(.listening, limit: 2).map(\.bookID) == ["book-3", "book-1"])
        #expect(try await database.positions.recent(.reading, limit: 10).map(\.bookID) == ["book-2"])
    }

    @Test func bookmarksRoundTripInReadingOrder() async throws {
        let (database, _) = try makeLibrary()
        let late = Bookmark(
            bookID: "book-1", position: TextPosition(chapterIndex: 2, utf16Offset: 4), chapterTextHash: "h2",
            note: "回头再听", createdAt: Sample.now)
        let early = Bookmark(
            bookID: "book-1", position: TextPosition(chapterIndex: 0, utf16Offset: 16), chapterTextHash: "h0",
            createdAt: Sample.now.addingTimeInterval(50))
        let elsewhere = Bookmark(
            bookID: "book-2", position: TextPosition(chapterIndex: 0, utf16Offset: 16), chapterTextHash: "h0",
            createdAt: Sample.now)
        for bookmark in [late, early, elsewhere] {
            try await database.bookmarks.save(bookmark)
        }
        #expect(try await database.bookmarks.bookmarks(bookID: "book-1") == [early, late])
        #expect(try await database.bookmarks.bookmarks(bookID: "book-2") == [elsewhere])

        // Saving the same id again replaces it.
        var edited = late
        edited.note = nil
        edited.position = TextPosition(chapterIndex: 1, utf16Offset: 4)
        try await database.bookmarks.save(edited)
        #expect(try await database.bookmarks.bookmarks(bookID: "book-1") == [early, edited])

        try await database.bookmarks.remove(id: early.id)
        try await database.bookmarks.remove(id: UUID())
        #expect(try await database.bookmarks.bookmarks(bookID: "book-1") == [edited])
    }

    @Test func aBookHasOneBookmarkAtAPlace() async throws {
        let (database, _) = try makeLibrary()
        let place = TextPosition(chapterIndex: 1, utf16Offset: 4)
        let first = Bookmark(bookID: "book-1", position: place, chapterTextHash: "h", createdAt: Sample.now)
        try await database.bookmarks.save(first)
        await #expect(throws: StorageError.duplicate) {
            try await database.bookmarks.save(
                Bookmark(bookID: "book-1", position: place, chapterTextHash: "h", createdAt: Sample.now))
        }
        await #expect(throws: StorageError.unknownBook) {
            try await database.bookmarks.save(
                Bookmark(bookID: "no-such-book", position: place, chapterTextHash: "h", createdAt: Sample.now))
        }
        #expect(try await database.bookmarks.bookmarks(bookID: "book-1") == [first])
    }
}
