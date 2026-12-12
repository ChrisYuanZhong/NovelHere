import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import BookLibrary

@Suite struct DeletionTests {
    func importBook(_ fixture: LibraryFixture) async throws -> BookRecord {
        try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
    }

    @Test func audioGoesFirstThenTheRowsThenTheDirectory() async throws {
        let fixture = try LibraryFixture()
        let book = try await importBook(fixture)
        let directory = fixture.directory(of: book.id)
        let rows = fixture.database.books
        let steps = Locked<[String]>([])
        fixture.audio.onRemove { id in
            let hasRow = (try? rows.book(id: id)) != nil
            steps.set(steps.value + ["audio, row: \(hasRow), directory: \(LibraryFiles.isDirectory(directory))"])
        }
        fixture.catalog.onDelete { _ in
            steps.set(steps.value + ["rows, directory: \(LibraryFiles.isDirectory(directory))"])
        }
        _ = try await fixture.library.chapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
        let changes = await fixture.library.changes()

        try await fixture.library.deleteBook(id: book.id)

        #expect(steps.value == ["audio, row: true, directory: true", "rows, directory: true"])
        #expect(fixture.audio.calls == [book.id])
        #expect(try rows.book(id: book.id) == nil)
        #expect(try rows.chapters(bookID: book.id).isEmpty)
        #expect(!LibraryFiles.isDirectory(directory))
        #expect(await firstChange(of: changes) == .bookRemoved(bookID: book.id))
        // Nothing of it is served from the caches.
        await #expect(throws: BookTextError.unknownBook) {
            try await fixture.library.chapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
        }
        #expect(await fixture.library.mappedTexts.count == 0)
    }

    @Test func whenTheAudioCannotBeRemovedNothingIs() async throws {
        let fixture = try LibraryFixture()
        let book = try await importBook(fixture)
        fixture.audio.setFailing(true)
        await #expect(throws: BookDeletionFailure.audio) { try await fixture.library.deleteBook(id: book.id) }
        #expect(try fixture.database.books.book(id: book.id) == book)
        #expect(LibraryFiles.isDirectory(fixture.directory(of: book.id)))
        _ = try await fixture.library.chapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
    }

    @Test func whenTheRowsCannotBeDeletedTheDirectoryStays() async throws {
        let fixture = try LibraryFixture()
        let book = try await importBook(fixture)
        fixture.catalog.setFailing([.delete])
        await #expect(throws: BookDeletionFailure.catalog) { try await fixture.library.deleteBook(id: book.id) }
        #expect(fixture.audio.calls == [book.id])
        #expect(try fixture.database.books.book(id: book.id) == book)
        #expect(LibraryFiles.isDirectory(fixture.directory(of: book.id)))
    }

    @Test func deletingAnUnknownBookIsNoError() async throws {
        let fixture = try LibraryFixture()
        let book = try await importBook(fixture)
        try await fixture.library.deleteBook(id: UUID().uuidString)
        #expect(fixture.bookDirectories == [book.id])
    }

    @Test func anIDThatIsNoDirectoryNameRemovesNothing() async throws {
        let fixture = try LibraryFixture()
        let book = try await importBook(fixture)
        for id in ["..", ".", "", "../Input", "a/b"] {
            try await fixture.library.deleteBook(id: id)
        }
        #expect(FileManager.default.fileExists(atPath: fixture.directory.input.path))
        #expect(fixture.bookDirectories == [book.id])
    }
}
