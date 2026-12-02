import CoreModel
import Foundation
import ListeningContracts
import Storage
import Synchronization
import ListeningCoordinator
import Testing
@testable import Listening

/// The reader's position (PLAN 4.1: stored with its chapter's text hash and found again by
/// it; 6.11: apart from the listening position) and the positions the library shows.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ReadingPositionTests {
    @Test func aSavedPositionIsReadBackWithItsChaptersHash() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        #expect(try await rig.services.readingPosition(bookID: book.id) == nil)

        let place = TextPosition(chapterIndex: 2, utf16Offset: 10)
        await rig.services.saveReadingPosition(place, bookID: book.id)
        #expect(try await rig.services.readingPosition(bookID: book.id) == place)
        let row = try #require(try await rig.database.positions.position(bookID: book.id, kind: .reading))
        #expect(row.chapterTextHash == (try rig.database.books.chapter(bookID: book.id, index: 2))?.textHash)
        #expect(try await rig.database.positions.position(bookID: book.id, kind: .listening) == nil)
    }

    /// A position whose index no longer holds its text (a re-import added a chapter in
    /// front) is found in the one chapter that has the text, at the same offset.
    @Test func aPositionIsFoundByItsChaptersText() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let hash = try #require(try rig.database.books.chapter(bookID: book.id, index: 2)?.textHash)
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 0, utf16Offset: 7), kind: .reading, bookID: book.id, chapterTextHash: hash)
        #expect(try await rig.services.readingPosition(bookID: book.id) == TextPosition(chapterIndex: 2, utf16Offset: 7))
    }

    /// Its chapter's text changed and no chapter has the old text: the start of that chapter.
    /// Its chapter is gone too: no position.
    @Test func aPositionWhoseTextIsGoneStartsItsChapterOrNothing() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 1, utf16Offset: 30), kind: .reading, bookID: book.id, chapterTextHash: "edited")
        #expect(try await rig.services.readingPosition(bookID: book.id) == TextPosition(chapterIndex: 1))
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 40, utf16Offset: 30), kind: .reading, bookID: book.id, chapterTextHash: "edited")
        #expect(try await rig.services.readingPosition(bookID: book.id) == nil)
    }

    /// requests-5 decision 40: the reader marks where listening stopped in a book not open for
    /// listening, found again by its chapter's text, and opens at the later of the two saves.
    @Test func theListeningPositionAndBothSavesAreRead() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        #expect(try await rig.services.listeningPosition(bookID: book.id) == nil)
        #expect(try await rig.services.savedPositions(bookID: book.id) == BookPositions())

        let hash = try #require(try rig.database.books.chapter(bookID: book.id, index: 2)?.textHash)
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 0, utf16Offset: 9), kind: .listening, bookID: book.id, chapterTextHash: hash)
        #expect(try await rig.services.listeningPosition(bookID: book.id) == TextPosition(chapterIndex: 2, utf16Offset: 9))

        await rig.services.saveReadingPosition(TextPosition(chapterIndex: 1, utf16Offset: 4), bookID: book.id)
        let saved = try await rig.services.savedPositions(bookID: book.id)
        #expect(saved.reading?.position == TextPosition(chapterIndex: 1, utf16Offset: 4))
        #expect(saved.listening?.position == TextPosition(chapterIndex: 0, utf16Offset: 9))
        #expect(try #require(saved.reading?.updatedAt) >= (try #require(saved.listening?.updatedAt)))
    }

    /// Decision 68: the app's Stop deletes the listening row and writes the reader's place as
    /// the reading row, in one transaction, after the reader's pending saves.
    @Test func stopListeningWritesTheReadingPlaceAndClearsTheListeningRow() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .chapter(1))
        await rig.services.coordinator.positionsWritten()
        #expect(try await rig.database.positions.position(bookID: book.id, kind: .listening) != nil)
        // A save handed in just before lands first; Stop's place, stamped later, wins.
        await rig.services.saveReadingPosition(TextPosition(chapterIndex: 0, utf16Offset: 1), bookID: book.id)
        rig.dates.advance(by: 5)
        let place = TextPosition(chapterIndex: 2, utf16Offset: 12)
        await rig.services.stopListening(bookID: book.id, readerPlace: place, from: .reader)
        await rig.services.coordinator.positionsWritten()
        #expect(try await rig.database.positions.position(bookID: book.id, kind: .listening) == nil)
        let reading = try #require(try await rig.database.positions.position(bookID: book.id, kind: .reading))
        #expect(reading.position == place)
        #expect(reading.chapterTextHash == (try rig.database.books.chapter(bookID: book.id, index: 2))?.textHash)
        #expect(!rig.snapshot.hasListeningPosition)
        #expect(rig.snapshot.chapterIndex == 2)
        #expect(try await rig.services.listeningPosition(bookID: book.id) == nil)
        #expect(try await rig.services.savedPositions(bookID: book.id).listening == nil)
    }

    /// C15: a clear still pending, or one that failed to write, is not read back.
    @Test func listeningPositionSeesAPendingOrFailedClear() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let other = try await rig.importBook(TestContent.book + "\n尾声\n")
        let hash = try #require(try rig.database.books.chapter(bookID: other.id, index: 1)?.textHash)
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 1, utf16Offset: 3), kind: .listening, bookID: other.id, chapterTextHash: hash)
        try await rig.services.coordinator.open(bookID: book.id, at: .chapter(1))
        #expect(try await rig.services.listeningPosition(bookID: other.id) != nil)
        // The clear of the book not open: the facade waits for the writer, then reads none.
        await rig.services.stopListening(bookID: other.id, readerPlace: nil, from: .reader)
        #expect(try await rig.services.listeningPosition(bookID: other.id) == nil)
        #expect(try await rig.services.savedPositions(bookID: other.id).listening == nil)
        // A row written behind the writer's back (as a failed delete would leave it) is still
        // not read back in this process.
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 1, utf16Offset: 3), kind: .listening, bookID: other.id, chapterTextHash: hash)
        #expect(rig.services.coordinator.isListeningCleared(bookID: other.id))
        #expect(try await rig.services.listeningPosition(bookID: other.id) == nil)
        #expect(try await rig.services.savedPositions(bookID: other.id).listening == nil)
    }

    /// Positions handed in while a write runs replace each other: the latest one is written
    /// next, the ones in between never.
    @Test func positionsHandedInDuringAWriteAreCoalesced() async throws {
        let store = GatedReadingStore()
        let writer = ReadingPositionWriter(store: store, diagnostics: InMemoryDiagnostics())
        let first = TextPosition(chapterIndex: 0, utf16Offset: 1)
        writer.submit(first, bookID: "book")
        await store.waitForWrites(started: 1)
        for offset in 2...50 { writer.submit(TextPosition(chapterIndex: 0, utf16Offset: offset), bookID: "book") }
        store.open()
        await writer.flushed()
        #expect(store.written == [first, TextPosition(chapterIndex: 0, utf16Offset: 50)])
    }

    @Test func aWriteThatFailsIsRecorded() async throws {
        let diagnostics = InMemoryDiagnostics()
        let writer = ReadingPositionWriter(store: FailingReadingStore(), diagnostics: diagnostics)
        writer.submit(TextPosition(chapterIndex: 0), bookID: "book")
        await writer.flushed()
        #expect(diagnostics.events == [.storage(StorageDiagnostic(.writeFailed))])
    }

    /// A position of a book deleted before the write is dropped, not an error.
    @Test func aPositionOfADeletedBookIsDropped() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        try await rig.services.deleteBook(id: book.id)
        let store = StorageReadingPositions(books: rig.database.books, positions: rig.database.positions)
        try await store.save(TextPosition(chapterIndex: 1), bookID: book.id)
        #expect(try await rig.database.positions.position(bookID: book.id, kind: .reading) == nil)
    }

    /// The library's view: both positions of every book, and every change.
    @Test func positionsListsBothKindsByBook() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        var positions = rig.services.positions().makeAsyncIterator()
        #expect(await positions.next(isolation: #isolation) == [:])

        await rig.services.saveReadingPosition(TextPosition(chapterIndex: 3, utf16Offset: 4), bookID: book.id)
        let reading = await positions.next(isolation: #isolation)?[book.id]
        #expect(reading?.reading?.position == TextPosition(chapterIndex: 3, utf16Offset: 4))
        #expect(reading?.listening == nil)
        let hash = try #require(try rig.database.books.chapter(bookID: book.id, index: 1)?.textHash)
        try await rig.database.positions.save(
            TextPosition(chapterIndex: 1), kind: .listening, bookID: book.id, chapterTextHash: hash)
        let both = await positions.next(isolation: #isolation)?[book.id]
        #expect(both?.reading?.position == TextPosition(chapterIndex: 3, utf16Offset: 4))
        #expect(both?.listening?.position == TextPosition(chapterIndex: 1))
    }
}

/// Holds every write until `open`, and records what was written.
private final class GatedReadingStore: ReadingPositionStore {
    private let state = Mutex((isClosed: true, started: 0, written: [TextPosition]()))

    func save(_ position: TextPosition, bookID: String) async throws(StorageError) {
        state.withLock { $0.started += 1 }
        while state.withLock({ $0.isClosed }) {
            try? await Task.sleep(for: .milliseconds(1))
        }
        state.withLock { $0.written.append(position) }
    }

    func open() {
        state.withLock { $0.isClosed = false }
    }

    func waitForWrites(started count: Int) async {
        while state.withLock({ $0.started < count }) {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    var written: [TextPosition] { state.withLock { $0.written } }
}

private struct FailingReadingStore: ReadingPositionStore {
    func save(_ position: TextPosition, bookID: String) async throws(StorageError) {
        throw .database(code: 10)
    }
}
