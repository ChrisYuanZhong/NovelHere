import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
@testable import Listening

/// The restyle of books imported before the book's own formatting was kept (decision 70), as
/// the app starts it after the launch.
@MainActor @Suite(.serialized) struct RestyleServicesTests {
    /// Started when the app asks and not by the launch, once per launch: an old book is
    /// brought to the current version, nothing else of it changes.
    @Test func theAppStartsItOnceAndAnOldBookTakesTheVersion() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        #expect(book.styleVersion == BookLibrary.currentStyleVersion)
        let chapters = try rig.database.books.chapters(bookID: book.id)
        var old = book
        old.styleVersion = 0
        try rig.database.books.replaceContents(of: old, chapters: chapters)
        #expect(rig.services.restyle == nil)

        rig.services.restyleBooksInBackground()
        let task = try #require(rig.services.restyle)
        rig.services.restyleBooksInBackground()
        #expect(rig.services.restyle == task)
        let summary = await task.value

        #expect(summary.books == 1 && summary.failedBooks == 0)
        #expect(try rig.database.books.book(id: book.id) == book)
        #expect(try rig.database.books.chapters(bookID: book.id) == chapters)
    }

    /// A book whose source is gone keeps its rows, with a line in the diagnostics log; it
    /// takes the current version, so the next launch does not log it again.
    @Test func aFailureGoesToTheDiagnosticsLog() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let text = "第一章\n山路很窄。"
        let content = ChapterContent(title: "第一章", text: text)
        let orphan = BookRecord(
            id: UUID().uuidString, metadata: BookMetadata(title: "山路"), format: .epub, sourceFileName: "source.epub",
            toc: [], chapterCount: 1, importedAt: rig.dates.now())
        try rig.database.books.insert(
            orphan, chapters: [ChapterRecord(bookID: orphan.id, index: 0, content: content, byteOffset: 0)])

        rig.services.restyleBooksInBackground()
        let task = try #require(rig.services.restyle)
        let summary = await task.value

        #expect(summary.failedBooks == 1)
        var restyled = orphan
        restyled.styleVersion = BookLibrary.currentStyleVersion
        #expect(try rig.database.books.book(id: orphan.id) == restyled)
        rig.database.diagnostics.flush()
        let entries = try await rig.database.diagnostics.page(limit: 100, kind: .storage)
        #expect(entries.map(\.event).contains(.storage(StorageDiagnostic(.readFailed, code: Int(ENOENT)))))
    }

    /// Asked while the app is in the background, it waits for the foreground; once a run
    /// has reached every book, going to the background and back starts no other.
    @Test func itWaitsForTheForegroundAndRunsOnce() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        try Self.makeOld(book, rig.database)
        await rig.services.handle(.enteredBackground)

        rig.services.restyleBooksInBackground()
        #expect(rig.services.restyle == nil)
        #expect(rig.services.restyleState == .waiting)
        #expect(try rig.database.books.book(id: book.id)?.styleVersion == 0)

        await rig.services.handle(.enteredForeground)
        let task = try #require(rig.services.restyle)
        let summary = await task.value
        #expect(summary.books == 1 && !summary.wasCanceled)
        #expect(try rig.database.books.book(id: book.id) == book)
        #expect(rig.services.restyleState == .finished)

        await rig.services.handle(.enteredBackground)
        await rig.services.handle(.enteredForeground)
        #expect(rig.services.restyle == task)
        #expect(rig.services.restyleState == .finished)
    }

    /// Entering the background stops a run between two chapters, the books whole; the
    /// foreground starts another for what is left.
    @Test func theBackgroundStopsARunAndTheForegroundGoesOn() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let chapters = try Self.makeOld(book, rig.database)

        rig.services.restyleBooksInBackground()
        let stopped = try #require(rig.services.restyle)
        await rig.services.handle(.enteredBackground)
        #expect(stopped.isCancelled)
        #expect(rig.services.restyleState == .waiting)
        let first = await stopped.value
        #expect(first.wasCanceled && first.books == 0)
        #expect(try rig.database.books.book(id: book.id)?.styleVersion == 0)
        #expect(rig.services.restyleState == .waiting)

        await rig.services.handle(.enteredForeground)
        let resumed = try #require(rig.services.restyle)
        #expect(resumed != stopped)
        let summary = await resumed.value
        #expect(summary.books == 1 && !summary.wasCanceled)
        #expect(try rig.database.books.book(id: book.id) == book)
        #expect(try rig.database.books.chapters(bookID: book.id) == chapters)
    }

    /// Writes a book's rows back as a build before decision 70 left them (version 0).
    @discardableResult
    static func makeOld(_ book: BookRecord, _ database: StorageDatabase) throws -> [ChapterRecord] {
        let chapters = try database.books.chapters(bookID: book.id)
        var old = book
        old.styleVersion = 0
        try database.books.replaceContents(of: old, chapters: chapters)
        return chapters
    }

    /// The books read or listened to most recently go first.
    @Test func booksOpenedMostRecentlyComeFirst() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let first = try await rig.importBook(TestContent.paragraphs[3])
        // A book never opened is not among them.
        _ = try await rig.importBook(TestContent.paragraphs[4])
        let third = try await rig.importBook(TestContent.paragraphs[5])
        let positions = rig.database.positions
        try await positions.save(TextPosition(chapterIndex: 0), kind: .listening, bookID: first.id, chapterTextHash: "h")
        rig.dates.advance(by: 1)
        try await positions.save(TextPosition(chapterIndex: 0), kind: .reading, bookID: third.id, chapterTextHash: "h")
        rig.dates.advance(by: 1)
        try await positions.save(TextPosition(chapterIndex: 0), kind: .reading, bookID: first.id, chapterTextHash: "h")

        #expect(await NovelHereServices.recentlyOpenedBookIDs(positions) == [first.id, third.id])
    }
}
