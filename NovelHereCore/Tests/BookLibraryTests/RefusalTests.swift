import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import BookLibrary

/// Files the library does not import, and imports that stop: each leaves the library as it
/// was, with no row, no book directory and nothing staged.
@Suite struct RefusalTests {
    func expectRefusal(
        _ failure: BookImportFailure, importing data: Data, named name: String = "book",
        options: BookImportOptions = BookImportOptions(), sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(data, named: name)
        await #expect(throws: failure, sourceLocation: sourceLocation) {
            try await fixture.library.importBook(from: url, options: options)
        }
        try fixture.expectEmpty(sourceLocation: sourceLocation)
    }

    @Test func drmIsRefused() async throws {
        var builder = SampleEPUB.builder()
        builder.add("META-INF/encryption.xml", SampleEPUB.encryptionXML)
        try await expectRefusal(.drmProtected, importing: try builder.archiveData(), named: "drm.epub")

        var rights = SampleEPUB.builder()
        rights.add("META-INF/rights.xml", "<rights/>")
        try await expectRefusal(.drmProtected, importing: try rights.archiveData(), named: "rights.epub")
    }

    @Test func brokenEPUBsAreCorrupt() async throws {
        // The container names a package document that is not there.
        var noPackage = SampleEPUB.builder()
        noPackage.add("META-INF/container.xml", EPUBArchiveBuilder.containerXML.replacingOccurrences(of: "content.opf", with: "gone.opf"))
        try await expectRefusal(.corrupt, importing: try noPackage.archiveData(), named: "a.epub")

        // One chapter's bytes are damaged: the import fails at that chapter.
        let damaged = try damagingEntry(named: "OEBPS/Text/c2.xhtml", in: try SampleEPUB.builder().archiveData())
        try await expectRefusal(.corrupt, importing: damaged, named: "b.epub")
    }

    /// A file named `.epub` whose content is no EPUB is damaged: never read as TXT (a failed
    /// download's HTML page, random bytes that would bring up the encoding question), and
    /// never refused as a format NovelHere does not open.
    @Test func aFileNamedEPUBThatIsNoEPUBIsCorrupt() async throws {
        let html = Data("<!DOCTYPE html>\n<html><head><title>404 Not Found</title></head><body>Not Found</body></html>\n".utf8)
        try await expectRefusal(.corrupt, importing: html, named: "download.epub")
        // Bytes no encoding can be told for: not the encoding question.
        var generator = SeededBytes(seed: 7)
        try await expectRefusal(.corrupt, importing: generator.bytes(4096), named: "broken.EPUB")
        // A ZIP header and nothing after it: an archive cut short.
        try await expectRefusal(.corrupt, importing: SourceInspection.zipMagic + Data(repeating: 0, count: 200), named: "truncated.epub")
        // A ZIP without an EPUB container.
        var zip = EPUBArchiveBuilder(withContainer: false)
        zip.add("word/document.xml", "<document/>")
        try await expectRefusal(.corrupt, importing: try zip.archiveData(), named: "a.epub")

        // Under another name the same files are what their content says: named as a Word
        // document, a damaged one (no content types).
        try await expectRefusal(.corrupt, importing: try zip.archiveData(), named: "a.docx")
        let fixture = try LibraryFixture()
        // An HTML page is HTML by its content, whatever the name.
        let book = try await fixture.importNew(try fixture.write(html, named: "download.txt"))
        #expect(book.format == .html)
    }

    @Test func otherFormatsAreUnsupported() async throws {
        // A ZIP that holds no book.
        var zip = EPUBArchiveBuilder(withContainer: false)
        zip.add("word/document.xml", "<document/>")
        try await expectRefusal(.unsupportedFormat, importing: try zip.archiveData(), named: "a.zip")
    }

    /// PDF and MOBI are told by their content, whatever the name says, and a broken one is
    /// damaged.
    @Test func brokenPDFAndMOBIFilesAreCorrupt() async throws {
        try await expectRefusal(.corrupt, importing: Data("%PDF-1.7\n%âãÏÓ\n".utf8), named: "a.txt")
        // A PalmDB whose type and creator are BOOKMOBI, and nothing of a book after them.
        let mobi = Data(repeating: 0x41, count: 60) + Data("BOOKMOBI".utf8) + Data(repeating: 0, count: 100)
        try await expectRefusal(.corrupt, importing: mobi, named: "a.azw3")
    }

    @Test func aMissingFileIsUnreadable() async throws {
        let fixture = try LibraryFixture()
        await #expect(throws: BookImportFailure.unreadable) {
            try await fixture.library.importBook(from: fixture.directory.input.appendingPathComponent("none.txt"))
        }
        try fixture.expectEmpty()
    }

    @Test func aFileOverTheLimitIsTooLarge() async throws {
        let data = try SampleText.data(SampleText.simplified, .utf8)
        let limit = Int64(data.count - 1)
        try await expectRefusal(.tooLarge(limitBytes: limit), importing: data, options: BookImportOptions(maxSourceBytes: limit))

        // At the limit it is imported.
        let fixture = try LibraryFixture()
        _ = try await fixture.importNew(
            try fixture.write(data, named: "b.txt"), options: BookImportOptions(maxSourceBytes: Int64(data.count)))
    }

    @Test func aTXTHasALimitOfItsOwn() async throws {
        let text = try SampleText.data(SampleText.simplified, .utf8)
        let limit = Int64(text.count - 1)
        try await expectRefusal(.tooLarge(limitBytes: limit), importing: text, options: BookImportOptions(maxTXTBytes: limit))
        // The smaller limit is the one reported.
        try await expectRefusal(
            .tooLarge(limitBytes: limit), importing: text,
            options: BookImportOptions(maxSourceBytes: limit + 1, maxTXTBytes: limit))

        // An EPUB over the TXT limit is imported.
        let epub = try SampleEPUB.builder().archiveData()
        let fixture = try LibraryFixture()
        _ = try await fixture.importNew(
            try fixture.write(epub, named: "a.epub"), options: BookImportOptions(maxTXTBytes: Int64(epub.count - 1)))
    }

    /// The default limits: 64 MB for a TXT (its import holds the whole text in memory),
    /// 256 MB for any file. Sparse files: only their size is set.
    @Test func theDefaultLimitsAre64MBForATXTAnd256MBForAnyFile() async throws {
        let fixture = try LibraryFixture()
        func sparseFile(named name: String, starting head: Data, size: Int64) throws -> URL {
            let url = try fixture.write(head, named: name)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(size))
            try handle.close()
            return url
        }
        let txt = try sparseFile(named: "large.txt", starting: Data("第一章 山路\n".utf8), size: (64 << 20) + 1)
        await #expect(throws: BookImportFailure.tooLarge(limitBytes: 64 << 20)) {
            try await fixture.library.importBook(from: txt)
        }
        let anyFile = try sparseFile(named: "huge.epub", starting: SourceInspection.zipMagic, size: (256 << 20) + 1)
        await #expect(throws: BookImportFailure.tooLarge(limitBytes: 256 << 20)) {
            try await fixture.library.importBook(from: anyFile)
        }
        // An EPUB over the TXT limit passes the size check (and is a damaged one).
        let epub = try sparseFile(named: "large.epub", starting: SourceInspection.zipMagic, size: (64 << 20) + 1)
        await #expect(throws: BookImportFailure.corrupt) {
            try await fixture.library.importBook(from: epub)
        }
        try fixture.expectEmpty()
    }

    @Test func theSizeIsCheckedBeforeTheFileIsRead() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "locked.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        await #expect(throws: BookImportFailure.tooLarge(limitBytes: 10)) {
            try await fixture.library.importBook(from: url, options: BookImportOptions(maxSourceBytes: 10))
        }
        await #expect(throws: BookImportFailure.unreadable) {
            try await fixture.library.importBook(from: url)
        }
        try fixture.expectEmpty()
    }

    @Test func aBookWithoutTextIsRefused() async throws {
        try await expectRefusal(.noText, importing: Data(" \n\n\u{3000}\r\n".utf8), named: "blank.txt")
        try await expectRefusal(.noText, importing: Data(), named: "empty.txt")

        var blank = SampleEPUB.builder(chapterCount: 1)
        for page in ["cover", "copyright", "part", "c1"] {
            blank.add("OEBPS/Text/\(page).xhtml", xhtml(""))
        }
        try await expectRefusal(.noText, importing: try blank.archiveData(), named: "blank.epub")
    }

    @Test func bytesThatAreNoTextHaveNoEncoding() async throws {
        let controls = Data((0..<2_000).map { UInt8(1 + $0 % 8) })
        try await expectRefusal(.encodingUndetermined, importing: controls, named: "binary.txt")
    }

    @Test func aCanceledImportLeavesNothing() async throws {
        let fixture = try LibraryFixture()
        let url = try SampleEPUB.builder(chapterCount: 4).write(to: fixture.directory.input.appendingPathComponent("a.epub"))
        let log = ProgressLog()
        let result = await importInOwnTask(fixture.library, from: url) { report in
            log.handler(report)
            if report.stage == .converting, report.convertedChapters == 2 { cancelCurrentTask() }
        }
        #expect(result.failure == .canceled)
        // It stopped between chapters 2 and 3.
        #expect(log.all.last == ImportProgress(stage: .converting, convertedChapters: 2, chapterCount: 7))
        try fixture.expectEmpty()
    }

    @Test func anImportCanceledWhileReadingStopsBeforeConverting() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt")
        let log = ProgressLog()
        let result = await importInOwnTask(fixture.library, from: url) { report in
            log.handler(report)
            if report.stage == .reading { cancelCurrentTask() }
        }
        #expect(result.failure == .canceled)
        #expect(log.all == [ImportProgress(stage: .reading)])
        try fixture.expectEmpty()
    }

    @Test func hashingStopsWhenTheTaskIsCanceled() async throws {
        let directory = try TemporaryDirectory()
        let url = try directory.write(Data(repeating: 7, count: 3 * SourceInspection.hashChunkBytes), named: "big")
        let result = await Task { () -> Result<String, BookImportFailure> in
            cancelCurrentTask()
            return Result { () throws(BookImportFailure) in try SourceInspection.sha256Hex(of: url) }
        }.value
        #expect(result.failure == .canceled)
        let whole = try Data(contentsOf: url)
        #expect(try SourceInspection.sha256Hex(of: url) == StableHash.sha256Hex(whole))
    }

    @Test func aFailedInsertRemovesTheDirectory() async throws {
        let fixture = try LibraryFixture()
        fixture.catalog.setFailing([.insert])
        let url = try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt")
        await #expect(throws: BookImportFailure.storage) {
            try await fixture.library.importBook(from: url)
        }
        try fixture.expectEmpty()
    }

    /// A file the writer cannot create fails with the code `open(2)` gave.
    @Test func aFileThatCannotBeCreatedFailsWithItsCode() throws {
        let fixture = try LibraryFixture()
        let missing = fixture.root.appendingPathComponent("no such directory/text.utf8")
        #expect(throws: BookImportFailure.fileSystem(code: Int(ENOENT))) { try SyncedFileWriter(creating: missing) }
        let existing = try fixture.write(Data("x".utf8), named: "existing")
        #expect(throws: BookImportFailure.fileSystem(code: Int(EEXIST))) { try SyncedFileWriter(creating: existing) }
    }

    @Test func aDirectoryThatCannotBeWrittenFailsWithItsCode() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt")
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixture.root.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.root.path) }
        // No staging directory can be made.
        await #expect(throws: BookImportFailure.fileSystem(code: Int(EACCES))) {
            try await fixture.library.importBook(from: url)
        }
        // The staging directory can be written, but the book cannot be moved out of it.
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.root.path)
        try files.createDirectory(at: fixture.root.appendingPathComponent("importing"), withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixture.root.path)
        await #expect(throws: BookImportFailure.fileSystem(code: Int(EACCES))) {
            try await fixture.library.importBook(from: url)
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.root.path)
        try fixture.expectEmpty()
    }

    @Test func anUnreadableCatalogStopsTheImport() async throws {
        let fixture = try LibraryFixture()
        fixture.catalog.setFailing([.read])
        let url = try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b.txt")
        await #expect(throws: BookImportFailure.storage) {
            try await fixture.library.importBook(from: url)
        }
        fixture.catalog.setFailing([])
        try fixture.expectEmpty()
    }
}

@Suite struct DuplicateAndProgressTests {
    @Test func theSameFileAgainIsTheBookAlreadyThere() async throws {
        let fixture = try LibraryFixture()
        let data = try SampleEPUB.builder().archiveData()
        let first = try await fixture.importNew(try fixture.write(data, named: "a.epub"))
        fixture.dates.advance(by: 60)

        let log = ProgressLog()
        let again = try await fixture.library.importBook(
            from: try fixture.write(data, named: "copy with another name.epub"), progress: log.handler)
        #expect(again == .duplicate(of: first))
        #expect(log.all == [ImportProgress(stage: .reading), ImportProgress(stage: .finished)])
        #expect(try fixture.database.books.books() == [first])
        #expect(fixture.bookDirectories == [first.id])
        #expect(fixture.stagedEntries.isEmpty)

        // Other bytes are another book.
        var other = SampleEPUB.builder()
        other.add("OEBPS/extra.txt", "x")
        _ = try await fixture.importNew(try fixture.write(try other.archiveData(), named: "b.epub"))
        #expect(try fixture.database.books.books().count == 2)
    }

    /// The sources' hashes are read once and then kept in step: a re-imported book's new
    /// source is its own and the old one free again, a deleted book's is free, and a new
    /// launch reads them again from the books' files.
    @Test func theDuplicateCheckFollowsReimportsAndDeletes() async throws {
        let fixture = try LibraryFixture()
        let original = try SampleEPUB.builder().archiveData()
        var edited = SampleEPUB.builder()
        edited.add("OEBPS/extra.txt", "x")
        let editedData = try edited.archiveData()
        let book = try await fixture.importNew(try fixture.write(original, named: "a.epub"))
        let replaced = try await fixture.library.reimport(bookID: book.id, from: try fixture.write(editedData, named: "b.epub"))
        #expect(try await fixture.library.importBook(from: try fixture.write(editedData, named: "c.epub")) == .duplicate(of: replaced))
        #expect(try await fixture.relaunched().importBook(from: fixture.write(editedData, named: "d.epub")) == .duplicate(of: replaced))
        let again = try await fixture.importNew(try fixture.write(original, named: "e.epub"))
        #expect(again.id != book.id)

        try await fixture.library.deleteBook(id: book.id)
        let afterDelete = try await fixture.importNew(try fixture.write(editedData, named: "f.epub"))
        #expect(afterDelete.id != book.id)
    }

    @Test func progressIsReportedInOrderEndingWithFinished() async throws {
        let fixture = try LibraryFixture()
        let url = try SampleEPUB.builder(chapterCount: 1).write(to: fixture.directory.input.appendingPathComponent("a.epub"))
        let log = ProgressLog()
        _ = try await fixture.library.importBook(from: url, progress: log.handler)
        #expect(log.all == [
            ImportProgress(stage: .reading),
            ImportProgress(stage: .converting, convertedChapters: 0, chapterCount: 4),
            ImportProgress(stage: .converting, convertedChapters: 1, chapterCount: 4),
            ImportProgress(stage: .converting, convertedChapters: 2, chapterCount: 4),
            ImportProgress(stage: .converting, convertedChapters: 3, chapterCount: 4),
            ImportProgress(stage: .converting, convertedChapters: 4, chapterCount: 4),
            ImportProgress(stage: .writing, convertedChapters: 4, chapterCount: 4),
            ImportProgress(stage: .finished, convertedChapters: 4, chapterCount: 4),
        ])
    }

    /// An EPUB named .txt, or named nothing, is an EPUB; a text named .epub is not taken for
    /// a TXT (`aFileNamedEPUBThatIsNoEPUBIsCorrupt`).
    @Test func theFormatIsToldByTheContent() async throws {
        let fixture = try LibraryFixture()
        let epub = try await fixture.importNew(try fixture.write(try SampleEPUB.builder().archiveData(), named: "a.txt"))
        var other = SampleEPUB.builder()
        other.add("OEBPS/extra.txt", "x")
        let unnamed = try await fixture.importNew(try fixture.write(try other.archiveData(), named: "book"))
        let txt = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "b"))
        #expect(epub.format == .epub)
        #expect(unnamed.format == .epub)
        #expect(txt.format == .txt)
    }
}

/// Reproducible bytes that are no text in any encoding: a linear congruential generator.
struct SeededBytes {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func bytes(_ count: Int) -> Data {
        Data((0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 56)
        })
    }
}
