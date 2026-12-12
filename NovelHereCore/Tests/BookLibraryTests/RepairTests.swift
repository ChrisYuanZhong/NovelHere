import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TXTImport
@testable import BookLibrary

@Suite struct OrphanCleanupTests {
    @Test func directoriesWithoutRowsAndStagedImportsGo() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        let files = FileManager.default
        // A delete that stopped after the rows, and an import killed while converting.
        let orphan = fixture.root.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: orphan.appendingPathComponent("text.utf8"))
        let staged = fixture.root.appendingPathComponent("importing/\(UUID().uuidString)")
        try files.createDirectory(at: staged, withIntermediateDirectories: true)
        // A file of someone else's at the root is not a book directory.
        try Data().write(to: fixture.root.appendingPathComponent(".DS_Store"))

        let removed = await fixture.relaunched().removeOrphanedDirectories()

        #expect(removed == 2)
        #expect(fixture.bookDirectories == [".DS_Store", book.id])
        #expect(!files.fileExists(atPath: fixture.root.appendingPathComponent("importing").path))
        _ = try await fixture.relaunched().chapter(bookID: book.id, index: 1)
        #expect(await fixture.relaunched().removeOrphanedDirectories() == 0)
    }

    @Test func nothingGoesWhenTheCatalogCannotBeRead() async throws {
        let fixture = try LibraryFixture()
        let orphan = fixture.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        fixture.catalog.setFailing([.read])
        #expect(await fixture.library.removeOrphanedDirectories() == 0)
        #expect(LibraryFiles.isDirectory(orphan))
    }
}

/// A re-import killed between its steps (`commitReplacement`), recreated by hand: the next
/// launch leaves the rows with the files they describe.
@Suite struct InterruptedReimportTests {
    struct Setup {
        let fixture: LibraryFixture
        /// The book being re-imported, as its rows say before the replacement.
        let book: BookRecord
        let oldChapter: String
        /// What the re-import would have put in place: another book's files and rows.
        let newDirectory: URL
        let newBook: BookRecord
        let newChapters: [ChapterRecord]
        let newChapter: String

        var current: URL { fixture.directory(of: book.id) }
        var setAside: URL { fixture.root.appendingPathComponent("importing/\(book.id).previous") }

        static func make() async throws -> Setup {
            let fixture = try LibraryFixture()
            let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "a.txt"))
            let other = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplifiedUpdated, .utf8), named: "b.txt"))
            // The other book's files become the staged directory, its rows the "new" rows.
            let newDirectory = fixture.root.appendingPathComponent("importing/\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: newDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: fixture.directory(of: other.id), to: newDirectory)
            var newBook = other
            newBook.id = book.id
            let newChapters = try fixture.database.books.chapters(bookID: other.id).map { chapter in
                var chapter = chapter
                chapter.bookID = book.id
                return chapter
            }
            try fixture.database.books.deleteBook(id: other.id)
            return Setup(
                fixture: fixture, book: book,
                oldChapter: try await fixture.library.displayChapter(bookID: book.id, index: 1).text,
                newDirectory: newDirectory, newBook: newBook, newChapters: newChapters,
                newChapter: try SampleTextChapter.third)
        }

        func setOldDirectoryAside() throws {
            try FileManager.default.moveItem(at: current, to: setAside)
        }

        func moveNewDirectoryIn() throws {
            try FileManager.default.moveItem(at: newDirectory, to: current)
        }

        func replaceRows() throws {
            try fixture.database.books.replaceContents(of: newBook, chapters: newChapters)
        }

        /// Relaunches and repairs; returns the library.
        func relaunch() async -> BookLibrary {
            let library = fixture.relaunched()
            await library.removeOrphanedDirectories()
            #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("importing").path))
            #expect(fixture.bookDirectories == [book.id])
            return library
        }
    }

    @Test func killedAfterSettingTheOldDirectoryAside() async throws {
        let setup = try await Setup.make()
        try setup.setOldDirectoryAside()
        let library = await setup.relaunch()
        #expect(try await library.displayChapter(bookID: setup.book.id, index: 1).text == setup.oldChapter)
    }

    @Test func killedAfterMovingTheNewDirectoryIn() async throws {
        let setup = try await Setup.make()
        try setup.setOldDirectoryAside()
        try setup.moveNewDirectoryIn()
        let library = await setup.relaunch()
        #expect(try await library.displayChapter(bookID: setup.book.id, index: 1).text == setup.oldChapter)
        #expect(try await library.outline(bookID: setup.book.id).chapters.count == 3)
    }

    @Test func killedAfterReplacingTheRows() async throws {
        let setup = try await Setup.make()
        try setup.setOldDirectoryAside()
        try setup.moveNewDirectoryIn()
        try setup.replaceRows()
        let library = await setup.relaunch()
        #expect(try await library.displayChapter(bookID: setup.book.id, index: 3).text == setup.newChapter)
    }

    /// When the book's rows cannot be read the set-aside directory, perhaps the only copy of
    /// the files they describe, is kept; the next launch puts it back.
    @Test func aSetAsideDirectoryIsKeptWhenItsRowsCannotBeRead() async throws {
        let setup = try await Setup.make()
        try setup.setOldDirectoryAside()
        try setup.moveNewDirectoryIn()
        let catalog = setup.fixture.catalog
        catalog.onChapters { _ in catalog.setFailing([.read]) }
        await setup.fixture.relaunched().removeOrphanedDirectories()
        #expect(LibraryFiles.isDirectory(setup.setAside))
        catalog.onChapters(nil)
        catalog.setFailing([])
        let library = await setup.relaunch()
        #expect(try await library.displayChapter(bookID: setup.book.id, index: 1).text == setup.oldChapter)
    }

    @Test func aDirectoryHoldsItsRowsOnlyWithEveryChaptersBytes() async throws {
        let setup = try await Setup.make()
        let chapters = try setup.fixture.database.books.chapters(bookID: setup.book.id)
        #expect(BookLibrary.directory(setup.current, holds: setup.book, chapters: chapters))
        #expect(!BookLibrary.directory(setup.newDirectory, holds: setup.book, chapters: chapters))
        #expect(BookLibrary.directory(setup.newDirectory, holds: setup.newBook, chapters: setup.newChapters))
        // Without its source file, or with a longer text file, it does not.
        var renamed = setup.book
        renamed.sourceFileName = "source.epub"
        #expect(!BookLibrary.directory(setup.current, holds: renamed, chapters: chapters))
        #expect(!BookLibrary.directory(setup.current, holds: setup.book, chapters: Array(chapters.dropLast())))
    }
}

/// The third chapter of `SampleText.simplifiedUpdated` as TXTImport makes it.
enum SampleTextChapter {
    static var third: String {
        get throws {
            let directory = try TemporaryDirectory()
            let url = try directory.write(try SampleText.data(SampleText.simplifiedUpdated, .utf8), named: "t.txt")
            return try TXTBook(url: url).chapter(at: 3).text
        }
    }
}
