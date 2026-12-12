import CoreModel
import Foundation
import ListeningContracts
import Storage
import Synchronization
import Testing
@testable import Listening

/// The library's Recently Read order (PLAN 10): each book's latest activity, its import or
/// the last save of its reading or listening position, published only when the shelf's
/// order changes.
@Suite struct LatestActivityFoldTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    static func book(_ id: String, importedAt seconds: TimeInterval) -> BookRecord {
        BookRecord(
            id: id, metadata: BookMetadata(title: id), format: .txt, sourceFileName: "source.txt", toc: [],
            chapterCount: 1, importedAt: at(seconds))
    }

    static func position(_ id: String, _ kind: PositionKind, at seconds: TimeInterval) -> SavedPosition {
        SavedPosition(bookID: id, kind: kind, position: TextPosition(chapterIndex: 0), chapterTextHash: "h", updatedAt: at(seconds))
    }

    static let books = [book("a", importedAt: 0), book("b", importedAt: 10), book("c", importedAt: 20)]

    @Test func aBookNeverOpenedDatesFromItsImport() {
        let dates = LatestActivityFold.latest(books: Self.books, reading: [], listening: [])
        #expect(dates == ["a": Self.at(0), "b": Self.at(10), "c": Self.at(20)])
        #expect(LatestActivityFold.order(dates) == ["c", "b", "a"])
    }

    @Test func theLatestOfImportReadingAndListeningWins() {
        let dates = LatestActivityFold.latest(
            books: Self.books,
            reading: [Self.position("a", .reading, at: 30), Self.position("b", .reading, at: 40)],
            listening: [Self.position("a", .listening, at: 35), Self.position("b", .listening, at: 5)])
        #expect(dates == ["a": Self.at(35), "b": Self.at(40), "c": Self.at(20)])
        #expect(LatestActivityFold.order(dates) == ["b", "a", "c"])
    }

    /// A position whose book is not on the shelf (deleted meanwhile) is left out.
    @Test func positionsOfBooksNotOnTheShelfAreLeftOut() {
        let dates = LatestActivityFold.latest(
            books: [Self.books[0]], reading: [Self.position("gone", .reading, at: 50)],
            listening: [Self.position("gone", .listening, at: 60)])
        #expect(dates == ["a": Self.at(0)])
    }

    @Test func equalDatesAreOrderedByID() {
        let dates = ["b": Self.at(5), "a": Self.at(5), "c": Self.at(9), "d": Self.at(1)]
        #expect(LatestActivityFold.order(dates) == ["c", "a", "b", "d"])
    }

    @Test func nothingIsShownUntilEverySourceHasDelivered() {
        var fold = LatestActivityFold()
        fold.books = Self.books
        fold.refresh()
        fold.reading = []
        fold.refresh()
        #expect(fold.shown == nil)
        fold.listening = []
        fold.refresh()
        #expect(fold.shown == ["a": Self.at(0), "b": Self.at(10), "c": Self.at(20)])
    }

    /// The listening position of the book first already is saved at every sentence, the
    /// reading position at every page: what is shown stays as long as the order does.
    @Test func whatIsShownStaysWhileTheOrderDoes() {
        var fold = LatestActivityFold()
        fold.books = Self.books
        fold.reading = []
        fold.listening = []
        fold.refresh()
        let shown = fold.shown
        for second in stride(from: 30.0, to: 90, by: 3) {
            fold.listening = [Self.position("c", .listening, at: second)]
            fold.refresh()
            #expect(fold.shown == shown)
        }
        // Another book read, but still behind the others.
        fold.reading = [Self.position("a", .reading, at: 5)]
        fold.refresh()
        #expect(fold.shown == shown)
    }

    @Test func anotherBookComingFirstIsShown() throws {
        var fold = LatestActivityFold()
        fold.books = Self.books
        fold.reading = []
        fold.listening = [Self.position("c", .listening, at: 50)]
        fold.refresh()
        fold.reading = [Self.position("a", .reading, at: 60)]
        fold.refresh()
        let shown = try #require(fold.shown)
        #expect(shown == ["a": Self.at(60), "b": Self.at(10), "c": Self.at(50)])
        #expect(LatestActivityFold.order(shown) == ["a", "c", "b"])
    }

    @Test func aBookAddedOrRemovedIsShown() throws {
        var fold = LatestActivityFold()
        fold.books = Self.books
        fold.reading = [Self.position("c", .reading, at: 40)]
        fold.listening = []
        fold.refresh()
        fold.reading = [Self.position("c", .reading, at: 45)]
        fold.refresh()
        #expect(fold.shown?["c"] == Self.at(40))
        // Added last in the order: the dates are fresh.
        fold.books = Self.books + [Self.book("0", importedAt: -5)]
        fold.refresh()
        #expect(fold.shown == ["0": Self.at(-5), "a": Self.at(0), "b": Self.at(10), "c": Self.at(45)])
        fold.books = Array(Self.books.dropFirst())
        fold.refresh()
        #expect(fold.shown == ["b": Self.at(10), "c": Self.at(45)])
    }
}

/// `NovelHereServices.latestActivity()` over the real database.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct LatestActivityStreamTests {
    /// Everything a stream yields, as it comes.
    final class Recorder: Sendable {
        private let values = Mutex<[[String: Date]]>([])

        func append(_ value: [String: Date]) {
            values.withLock { $0.append(value) }
        }

        /// Waits until `count` values came, and returns them all.
        func values(count: Int) async -> [[String: Date]] {
            while values.withLock({ $0.count < count }) {
                try? await Task.sleep(for: .milliseconds(1))
            }
            return values.withLock { $0 }
        }
    }

    /// Two books; reading the older one moves it first; listening to the other moves that
    /// one back; listening on and reading on in it yield nothing; deleting the first and
    /// importing a third yield.
    @Test func theStreamYieldsWhenTheOrderChanges() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let older = try await rig.importBook()
        rig.dates.advance(by: 10)
        let newer = try await rig.importBook(TestContent.book + "\n尾声\n")
        let recorder = Recorder()
        let activity = rig.services.latestActivity()
        let recording = Task {
            for await value in activity { recorder.append(value) }
        }
        defer { recording.cancel() }
        #expect(await recorder.values(count: 1) == [[older.id: older.importedAt, newer.id: newer.importedAt]])

        func save(_ kind: PositionKind, of book: BookRecord) async throws -> Date {
            rig.dates.advance(by: 10)
            let hash = try #require(try rig.database.books.chapter(bookID: book.id, index: 1)?.textHash)
            return try await rig.database.positions.save(
                TextPosition(chapterIndex: 1, utf16Offset: 3), kind: kind, bookID: book.id, chapterTextHash: hash
            ).updatedAt
        }
        let read = try await save(.reading, of: older)
        #expect(await recorder.values(count: 2).last == [older.id: read, newer.id: newer.importedAt])
        let listened = try await save(.listening, of: newer)
        #expect(await recorder.values(count: 3).last == [older.id: read, newer.id: listened])

        var saves = [listened]
        for kind in [PositionKind.listening, .listening, .reading, .listening] {
            saves.append(try await save(kind, of: newer))
        }
        try await rig.services.deleteBook(id: older.id)
        await rig.settle()
        // Not a value per save: the next one is the shelf without the deleted book. Its date
        // is one of the book's saves, not always the last: the books and the positions are
        // two observations, and the deletion can arrive before the last saves do. The order
        // then stands, so the date is kept (`latestActivity()`; the fold's own tests check
        // that a changed order takes the dates its rows give).
        let values = await recorder.values(count: 4)
        #expect(Array(values.prefix(3)) == [
            [older.id: older.importedAt, newer.id: newer.importedAt], [older.id: read, newer.id: newer.importedAt],
            [older.id: read, newer.id: listened],
        ])
        #expect(values.count == 4)
        let shelf = try #require(values.last)
        #expect(Array(shelf.keys) == [newer.id])
        #expect(saves.contains(try #require(shelf[newer.id])))

        rig.dates.advance(by: 10)
        let third = try await rig.importBook(TestContent.paragraphs[3])
        let added = try #require(await recorder.values(count: 5).last)
        #expect(LatestActivityFold.order(added) == [third.id, newer.id])
        #expect(added[third.id] == third.importedAt)
        #expect(saves.contains(try #require(added[newer.id])))
    }

    /// A book the player opened only to resume (as the reader does when no book is open)
    /// and never played is not dated by another book opened for listening: the book read
    /// since stays ahead of it.
    @Test func openingAnotherBookToListenLeavesAnUnplayedBooksDate() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let first = try await rig.importBook()
        rig.dates.advance(by: 10)
        let second = try await rig.importBook(TestContent.book + "\n尾声\n")
        rig.dates.advance(by: 10)
        let third = try await rig.importBook(TestContent.paragraphs[3])
        try await rig.services.coordinator.open(bookID: first.id, at: .resume)
        rig.dates.advance(by: 10)
        let hash = try #require(try rig.database.books.chapter(bookID: second.id, index: 1)?.textHash)
        let read = try await rig.database.positions.save(
            TextPosition(chapterIndex: 1, utf16Offset: 3), kind: .reading, bookID: second.id, chapterTextHash: hash)
        rig.dates.advance(by: 10)
        try await rig.services.coordinator.open(bookID: third.id, at: .resume)
        await rig.settle()
        #expect(try await rig.database.positions.position(bookID: first.id, kind: .listening) == nil)

        let recorder = Recorder()
        let activity = rig.services.latestActivity()
        let recording = Task {
            for await value in activity { recorder.append(value) }
        }
        defer { recording.cancel() }
        let dates = try #require(await recorder.values(count: 1).last)
        #expect(LatestActivityFold.order(dates) == [second.id, third.id, first.id])
        #expect(dates[second.id] == read.updatedAt)
    }

    /// C4: Stop's delete and reading write are one transaction, read by one observation:
    /// from Stop until idle, every yield of `latestActivity()` keeps the book first and every
    /// yield of `positions()` shows both changes or neither.
    @Test func everyYieldAfterAStopKeepsTheBookFirst() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let other = try await rig.importBook(TestContent.book + "\n尾声\n")
        rig.dates.advance(by: 10)
        let book = try await rig.importBook()
        rig.dates.advance(by: 10)
        try await rig.services.coordinator.open(bookID: book.id, at: .chapter(1))
        await rig.services.coordinator.positionsWritten()
        let listened = try #require(try await rig.database.positions.position(bookID: book.id, kind: .listening))

        let activity = Recorder()
        let positions = Mutex<[[String: BookPositions]]>([])
        let activityStream = rig.services.latestActivity()
        let positionStream = rig.services.positions()
        let recording = [
            Task { for await value in activityStream { activity.append(value) } },
            Task { for await value in positionStream { positions.withLock { $0.append(value) } } },
        ]
        defer { for task in recording { task.cancel() } }
        let first = try #require(await activity.values(count: 1).last)
        #expect(LatestActivityFold.order(first).first == book.id)
        while positions.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(1)) }
        let positionsBefore = positions.withLock { $0.count }

        rig.dates.advance(by: 10)
        let place = TextPosition(chapterIndex: 2, utf16Offset: 4)
        await rig.services.stopListening(bookID: book.id, readerPlace: place, from: .miniPlayer)
        await rig.services.coordinator.positionsWritten()
        await rig.settle()
        try await Task.sleep(for: .milliseconds(200))

        for value in await activity.values(count: 1) {
            #expect(LatestActivityFold.order(value).first == book.id)
            #expect(value[other.id] != nil)
        }
        let after = positions.withLock { Array($0.dropFirst(positionsBefore)) }
        #expect(!after.isEmpty)
        for value in after {
            let mine = value[book.id]
            // Both or neither: never the listening row gone with the old reading row.
            #expect((mine?.listening == nil) == (mine?.reading?.position == place))
        }
        let last = try #require(after.last?[book.id])
        #expect(last.listening == nil)
        #expect(last.reading?.position == place)
        #expect(try #require(last.reading?.updatedAt) > listened.updatedAt)
    }
}
