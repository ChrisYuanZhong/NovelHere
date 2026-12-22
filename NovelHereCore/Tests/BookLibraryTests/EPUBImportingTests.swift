import CoreModel
import EPUBImport
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import BookLibrary

@Suite struct EPUBImportingTests {
    @Test func importsTheBookWithItsNestedTOCAndChapters() async throws {
        let fixture = try LibraryFixture()
        let url = try SampleEPUB.builder(chapterCount: 3).write(to: fixture.directory.input.appendingPathComponent("a.epub"))
        let book = try await fixture.importNew(url)

        #expect(book.format == .epub)
        #expect(book.sourceFileName == "source.epub")
        #expect(book.sourceEncoding == nil)
        #expect(book.metadata.title == SampleEPUB.title)
        #expect(book.metadata.author == "林间客")
        #expect(book.chapterCount == 6)

        let reference = try EPUBBook(url: url)
        #expect(book.toc == reference.toc)
        #expect(book.toc.map(\.level) == [0, 0, 0, 1, 1, 1])
        #expect(book.toc.map(\.chapterIndex) == [0, 1, 2, 3, 4, 5])

        // Every chapter as the reader gets it is what EPUBImport made of it.
        for index in 0..<reference.chapterCount {
            #expect(try await fixture.library.displayChapter(bookID: book.id, index: index) == reference.chapter(at: index))
        }
        let outline = try await fixture.library.outline(bookID: book.id)
        #expect(outline == BookOutline(book, chapters: try fixture.database.books.chapterSummaries(bookID: book.id)))
    }

    @Test func frontMatterKeepsItsFlag() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        let outline = try await fixture.library.outline(bookID: book.id)
        #expect(outline.chapters.map(\.isFrontMatter) == [true, true, false, false, false, false])
        #expect(outline.firstChapterToListen(skippingFrontMatter: true) == SampleEPUB.partIndex)
        let served = try await fixture.library.chapter(bookID: book.id, index: SampleEPUB.coverIndex)
        #expect(served.isFrontMatter)
    }

    @Test func theCoverIsStoredByItsType() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        let cover = try #require(fixture.library.coverImageURL(bookID: book.id))
        #expect(cover.lastPathComponent == "cover.png")
        #expect(try Data(contentsOf: cover) == SampleEPUB.coverPNG)
        #expect(fixture.library.coverImageURL(bookID: "no-such-book") == nil)
        // An id that is no directory name does not reach outside the library.
        try SampleEPUB.coverPNG.write(to: fixture.directory.url.appendingPathComponent("cover.png"))
        #expect(fixture.library.coverImageURL(bookID: "..") == nil)
    }

    @Test func aCoverOfNoKnownTypeIsNotStored() async throws {
        let fixture = try LibraryFixture()
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
        let url = try SampleEPUB.builder(cover: svg).write(to: fixture.directory.input.appendingPathComponent("a.epub"))
        let book = try await fixture.importNew(url)
        #expect(fixture.library.coverImageURL(bookID: book.id) == nil)
    }

    @Test(arguments: [
        (Data([0xFF, 0xD8, 0xFF, 0xDB, 0, 0]), "jpg"),
        (Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]), "png"),
        (Data("GIF89a....".utf8), "gif"),
        (Data("GIF87a....".utf8), "gif"),
        (Data("RIFF".utf8) + Data([1, 0, 0, 0]) + Data("WEBPVP8 ".utf8), "webp"),
    ])
    func coverTypesAreToldByTheirBytes(_ bytes: Data, _ fileExtension: String) {
        #expect(CoverImageType.fileExtension(of: bytes) == fileExtension)
    }

    @Test func otherBytesAreNoCover() {
        #expect(CoverImageType.fileExtension(of: Data()) == nil)
        #expect(CoverImageType.fileExtension(of: Data("RIFF\u{1}\0\0\0WAVE".utf8)) == nil)
        #expect(CoverImageType.fileExtension(of: Data("<svg/>".utf8)) == nil)
    }

    @Test func resourcesAreReadFromTheStoredSource() async throws {
        let fixture = try LibraryFixture()
        let url = try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub"))
        let book = try await fixture.importNew(url)
        // The imported file may go: the library reads its own copy.
        try FileManager.default.removeItem(at: url)

        let chapter = try await fixture.library.displayChapter(bookID: book.id, index: SampleEPUB.firstChapterIndex)
        let attachment = try #require(chapter.attachments.first)
        #expect(attachment.resourceName == SampleEPUB.pictureName)
        #expect(try await fixture.library.resource(bookID: book.id, named: attachment.resourceName) == SampleEPUB.pictureJPEG)
        await #expect(throws: BookTextError.resourceNotFound) {
            try await fixture.library.resource(bookID: book.id, named: "OEBPS/Images/none.png")
        }
        await #expect(throws: BookTextError.unknownBook) {
            try await fixture.library.resource(bookID: "no-such-book", named: attachment.resourceName)
        }
    }

    @Test func aStoredSourceThatCannotBeOpenedHasNoResources() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try SampleEPUB.builder().write(to: fixture.directory.input.appendingPathComponent("a.epub")))
        try FileManager.default.removeItem(at: fixture.directory(of: book.id).appendingPathComponent("source.epub"))
        await #expect(throws: BookTextError.textUnavailable) {
            try await fixture.library.resource(bookID: book.id, named: SampleEPUB.pictureName)
        }
    }

    @Test func aTXTBookHasNoResources() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt"))
        await #expect(throws: BookTextError.resourceNotFound) {
            try await fixture.library.resource(bookID: book.id, named: "cover.jpg")
        }
    }

    @Test func aFewEPUBsStayOpen() async throws {
        let fixture = try LibraryFixture()
        var ids: [String] = []
        for number in 0...BookLibrary.openedSourceLimit {
            var builder = SampleEPUB.builder(chapterCount: 1)
            // Different bytes, or the second would be a duplicate.
            builder.add("OEBPS/extra-\(number).txt", "\(number)")
            let url = try builder.write(to: fixture.directory.input.appendingPathComponent("\(number).epub"))
            ids.append(try await fixture.importNew(url).id)
        }
        for id in ids {
            _ = try await fixture.library.resource(bookID: id, named: SampleEPUB.pictureName)
        }
        let opened = await fixture.library.openedSources
        #expect(opened.keys == Set(ids.suffix(BookLibrary.openedSourceLimit)))
    }
}
