import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TXTImport
@testable import BookLibrary

@Suite struct ReimportTests {
    @Test func anUpdatedFileReplacesTheBookUnderTheSameID() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "山路.txt"))
        let library = fixture.library
        let before = try await library.chapter(bookID: book.id, index: 1)
        let changes = await library.changes()
        fixture.dates.advance(by: 3_600)

        let updatedBytes = try SampleText.data(SampleText.simplifiedUpdated, SampleText.gb18030)
        let log = ProgressLog()
        let replaced = try await library.reimport(
            bookID: book.id, from: try fixture.write(updatedBytes, named: "山路 新版.txt"), progress: log.handler)

        #expect(replaced.id == book.id)
        #expect(replaced.chapterCount == 4)
        #expect(replaced.sourceEncoding == "gb18030")
        #expect(replaced.metadata.title == "山路")
        #expect(replaced.importedAt == LibraryFixture.start.addingTimeInterval(3_600))
        #expect(try fixture.database.books.books() == [replaced])
        #expect(await firstChange(of: changes) == .bookReplaced(bookID: book.id))
        #expect(log.all.first == ImportProgress(stage: .reading))
        #expect(log.all.last == ImportProgress(stage: .finished, convertedChapters: 4, chapterCount: 4))

        // The new files are in place, the old ones are gone, and nothing old is served.
        #expect(fixture.bookDirectories == [book.id])
        #expect(fixture.stagedEntries.isEmpty)
        #expect(try Data(contentsOf: fixture.directory(of: book.id).appendingPathComponent("source.txt")) == updatedBytes)
        let third = try await library.chapter(bookID: book.id, index: 3)
        #expect(third.title == "第三章 远行")
        let chapter = try await library.chapter(bookID: book.id, index: 1)
        #expect(chapter.sentences == before.sentences)
        #expect(await library.preparedChapters.keys.count == 2)
    }

    @Test func theStoredSourceIsDecodedAsBeforeUnlessAnotherEncodingIsPicked() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try SampleText.data(SampleText.traditional, SampleText.plainBig5), named: "山路.txt")
        // The user picked the wrong encoding at import.
        let book = try await fixture.importNew(url, options: BookImportOptions(txtEncoding: SampleText.gb18030))
        func wholeText() async throws -> String {
            let outline = try await fixture.library.outline(bookID: book.id)
            var text = ""
            for chapter in outline.chapters {
                text += try await fixture.library.displayChapter(bookID: book.id, index: chapter.index).text
            }
            return text
        }
        let garbled = try await wholeText()
        #expect(!garbled.contains("母親"))
        try FileManager.default.removeItem(at: url)

        // Again from the stored source: the same decoding, the same title.
        let again = try await fixture.library.reimport(bookID: book.id)
        #expect(again.sourceEncoding == "gb18030")
        #expect(again.metadata.title == "山路")
        #expect(try await wholeText() == garbled)

        // With the right encoding, later (Details' Text Encoding row): the book keeps its
        // import date, and so its place on the shelf.
        fixture.dates.advance(by: 3_600)
        let fixed = try await fixture.library.reimport(bookID: book.id, options: BookImportOptions(txtEncoding: SampleText.big5))
        #expect(fixed.importedAt == book.importedAt)
        #expect(try fixture.database.books.book(id: book.id)?.importedAt == book.importedAt)
        #expect(fixed.sourceEncoding == "big5-hkscs")
        #expect(fixed.metadata.title == "山路")
        #expect(fixed.chapterCount == 3)
        #expect(try await wholeText().contains("母親"))
        #expect(fixture.stagedEntries.isEmpty)
    }

    @Test func aTitleGivenForTheReimportReplacesTheBooks() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        let replaced = try await fixture.library.reimport(bookID: book.id, options: BookImportOptions(title: "新书名"))
        #expect(replaced.metadata.title == "新书名")
        #expect(replaced.metadata.author == book.metadata.author)
        #expect(fixture.library.coverImageURL(bookID: book.id)?.lastPathComponent == "cover.png")
    }

    @Test func aFailedReplacementKeepsTheOldBook() async throws {
        let fixture = try LibraryFixture()
        let originalBytes = try SampleText.data(SampleText.simplified, .utf8)
        let book = try await fixture.importNew(try fixture.write(originalBytes, named: "b.txt"))
        let before = try await fixture.library.chapter(bookID: book.id, index: 1)
        fixture.catalog.setFailing([.replace])

        let updated = try fixture.write(try SampleText.data(SampleText.simplifiedUpdated, .utf8), named: "c.txt")
        await #expect(throws: BookImportFailure.storage) {
            try await fixture.library.reimport(bookID: book.id, from: updated)
        }
        #expect(try fixture.database.books.book(id: book.id) == book)
        #expect(try Data(contentsOf: fixture.directory(of: book.id).appendingPathComponent("source.txt")) == originalBytes)
        #expect(fixture.stagedEntries.isEmpty)
        let after = try await fixture.relaunched().chapter(bookID: book.id, index: 1)
        #expect(after.sentences == before.sentences)
    }

    @Test func aFailedConversionKeepsTheOldBook() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        var drm = SampleEPUB.builder()
        drm.add("META-INF/encryption.xml", SampleEPUB.encryptionXML)
        let url = try drm.write(to: fixture.directory.input.appendingPathComponent("drm.epub"))
        await #expect(throws: BookImportFailure.drmProtected) {
            try await fixture.library.reimport(bookID: book.id, from: url)
        }
        #expect(try fixture.database.books.books() == [book])
        #expect(fixture.stagedEntries.isEmpty)
        _ = try await fixture.library.chapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
    }

    @Test func aBookDirectoryThatCannotBeMovedKeepsTheOldBook() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixture.root.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.root.path) }
        await #expect(throws: BookImportFailure.fileSystem(code: Int(EACCES))) {
            try await fixture.library.reimport(bookID: book.id)
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.root.path)
        #expect(fixture.stagedEntries.isEmpty)
        #expect(try fixture.database.books.books() == [book])
        _ = try await fixture.relaunched().chapter(bookID: book.id, index: 1)
    }

    @Test func aBookThatIsNotThereCannotBeReimported() async throws {
        let fixture = try LibraryFixture()
        await #expect(throws: BookImportFailure.unknownBook) {
            try await fixture.library.reimport(bookID: UUID().uuidString)
        }
        try fixture.expectEmpty()
    }

    @Test func aCanceledReimportKeepsTheOldBook() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        let library = fixture.library
        let result = await Task {
            try await library.reimport(bookID: book.id) { report in
                if report.stage == .writing { cancelCurrentTask() }
            }
        }.result
        #expect((result.failure as? BookImportFailure) == .canceled)
        #expect(try fixture.database.books.books() == [book])
        #expect(fixture.stagedEntries.isEmpty)
        _ = try await fixture.library.chapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
    }
}
