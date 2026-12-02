import CoreGraphics
import CoreModel
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import PDFImport

@Suite struct PDFBookTests {
    static func simpleBook(title: String? = nil, author: String? = nil) throws -> Data {
        let writer = try PDFWriter(title: title, author: author)
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set(SampleText.english.prefix(2).map { .paragraph($0) })
        return writer.finish()
    }

    static func written(_ data: Data, options: [PDFDocumentWriteOption: Any]) throws -> Data {
        let document = try #require(PDFDocument(data: data))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hb-pdf-written-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(document.write(to: url, withOptions: options))
        return try Data(contentsOf: url)
    }

    // MARK: Refusals

    /// The standard security handler with a password to open: locked, not DRM (PLAN 4.8).
    @Test func aPasswordToOpenIsLocked() throws {
        let data = try Self.written(Self.simpleBook(), options: [.userPasswordOption: "secret", .ownerPasswordOption: "owner"])
        #expect(throws: BookImportError.passwordProtected) {
            try PDFFixtures.withBook(data) { _ in }
        }
    }

    /// Any other security handler is a DRM scheme (Adobe's ADEPT, FileOpen, a certificate).
    /// PDFKit reads such a file as if it were not encrypted, so the file's own encryption
    /// dictionary decides, wherever it is.
    @Test func anotherSecurityHandlerIsDRM() throws {
        for handler in ["EBX_HANDLER", "FOPN_foweb", "Adobe.PubSec"] {
            #expect(throws: BookImportError.drmProtected, "\(handler)") {
                try PDFFixtures.withBook(PDFFixtures.encrypted(handler: handler)) { _ in }
            }
        }
        #expect(throws: BookImportError.drmProtected) {
            try PDFFixtures.withBook(PDFFixtures.encrypted(handler: "EBX_HANDLER", direct: true)) { _ in }
        }
    }

    @Test func theSecurityHandlerIsTheEncryptionDictionarysOwnFilter() throws {
        let locked = try Self.written(Self.simpleBook(), options: [.userPasswordOption: "secret", .ownerPasswordOption: "owner"])
        #expect(PDFFileFacts.securityHandler(locked) == PDFFileFacts.standardSecurityHandler)
        #expect(PDFFileFacts.securityHandler(try Self.simpleBook()) == nil)
        #expect(PDFFileFacts.securityHandler(PDFFixtures.encrypted(handler: "EBX_HANDLER")) == "EBX_HANDLER")
        #expect(PDFFileFacts.securityHandler(PDFFixtures.encrypted(handler: "EBX_HANDLER", direct: true)) == "EBX_HANDLER")
        // A nested dictionary's key, and "/Filter" in a string, an array or a comment, are
        // not the dictionary's own; a name's #xx escapes are decoded.
        let tricky = """
            /CF << /StdCF << /Filter /Inner >> >> /Note (a >> b \\) /Filter /InString (c)) \
            /Recipients [ /Filter <3E3E> ] % /Filter /InComment

            """
        #expect(PDFFileFacts.securityHandler(PDFFixtures.encrypted(handler: "FOPN#5Ffoweb", extra: tricky)) == "FOPN_foweb")
        // `/Encrypt` pointing at a stream is no encryption dictionary.
        var stream = PDFFixtures.encrypted(handler: "EBX_HANDLER")
        let reference = try #require(stream.range(of: Data("/Encrypt 5 0 R".utf8)))
        stream.replaceSubrange(reference, with: Data("/Encrypt 4 0 R".utf8))
        #expect(PDFFileFacts.securityHandler(stream) == nil)
    }

    @Test func theEncryptionDictionaryIsItsObjectsLastDefinition() {
        func handler(_ text: String) -> String? { PDFFileFacts.securityHandler(Data(text.utf8)) }
        let trailer = "trailer << /Root 1 0 R /Encrypt 5 0 R >>"
        // "15 0 obj" is not object 5.
        #expect(handler("%PDF-1.4\n15 0 obj << /Filter /Wrong >> endobj\n\(trailer)") == nil)
        #expect(handler("%PDF-1.4\n5 0 obj << /Filter /Right >> endobj\n15 0 obj << /Filter /Wrong >> endobj\n\(trailer)")
            == "Right")
        // An incremental update's definition wins over the first.
        #expect(handler("""
            %PDF-1.4
            5 0 obj << /Filter /Standard >> endobj
            5 0 obj
            <</Filter/EBX_HANDLER>>
            endobj
            \(trailer)
            """) == "EBX_HANDLER")
        // A key of the dictionary itself is no `/Encrypt`.
        #expect(handler("%PDF-1.4\ntrailer << /EncryptMetadata false >>") == nil)
        #expect(handler("%PDF-1.4\ntrailer << /Encrypt 5 0 R >>") == nil)
    }

    /// A file that names `/Encrypt` over and over looks the dictionary up once per end of
    /// the file, not once per mention (each look-up reads the whole file).
    @Test(.timeLimit(.minutes(1))) func repeatedEncryptionMentionsAreLookedUpOnce() {
        var data = Data("%PDF-1.4\n".utf8) + Data(repeating: 0x20, count: 4 << 20)
        let mention = Data("/Encrypt 7 0 R\n".utf8)
        for _ in 0..<(PDFFileFacts.encryptionScanBytes / mention.count) { data += mention }
        #expect(PDFFileFacts.securityHandler(data) == nil)
    }

    /// An owner password that forbids copying and changes does not stop reading.
    @Test func ownerRestrictionsDoNotStopReading() throws {
        let data = try Self.written(Self.simpleBook(), options: [
            .ownerPasswordOption: "owner", .accessPermissionsOption: PDFAccessPermissions.allowsLowQualityPrinting.rawValue,
        ])
        let document = try #require(PDFDocument(data: data))
        #expect(document.isEncrypted && !document.allowsCopying)
        try PDFFixtures.withBook(data) { book in
            let text = try book.chapter(at: 0).text
            #expect(text == SampleText.english.prefix(2).joined(separator: "\n"))
        }
    }

    @Test func otherFilesAreRefused() throws {
        #expect(throws: BookImportError.unsupportedFormat) {
            try PDFFixtures.withFile(Data("Just some text, not a PDF at all.".utf8)) { _ = try PDFBook(url: $0) }
        }
        #expect(throws: BookImportError.unsupportedFormat) {
            try PDFFixtures.withFile(Data()) { _ = try PDFBook(url: $0) }
        }
        #expect(throws: BookImportError.malformed("unparseable PDF")) {
            try PDFFixtures.withFile(Data("%PDF-1.7\nthis is no PDF body at all\n%%EOF".utf8)) { _ = try PDFBook(url: $0) }
        }
        #expect(throws: BookImportError.unreadable) {
            _ = try PDFBook(url: FileManager.default.temporaryDirectory.appendingPathComponent("hb-missing-\(UUID().uuidString).pdf"))
        }
    }

    @Test func theHeaderMayFollowAFewBytes() throws {
        #expect(PDFBook.looksLikePDF(Data("%PDF-1.4\n".utf8)))
        #expect(PDFBook.looksLikePDF(Data([0xEF, 0xBB, 0xBF]) + Data("junk %PDF-1.7".utf8)))
        #expect(!PDFBook.looksLikePDF(Data(repeating: 0x20, count: 1_024) + Data("%PDF-1.7".utf8)))
        #expect(!PDFBook.looksLikePDF(Data("%PDF".utf8)))
        let data = Data("garbage!".utf8) + (try Self.simpleBook())
        try PDFFixtures.withBook(data) { book in
            let text = try book.chapter(at: 0).text
            #expect(text.hasPrefix("The lighthouse keeper"))
        }
    }

    // MARK: Metadata and cover

    @Test func metadataComesFromTheDocumentOrTheFileName() throws {
        try PDFFixtures.withBook(Self.simpleBook(title: "  The   Keeper's Ledger ", author: "Ann Example")) { book in
            #expect(book.metadata.title == "The Keeper's Ledger")
            #expect(book.metadata.author == "Ann Example")
            #expect(book.metadata.language == nil)
            #expect(book.metadata.coverResource == PDFBook.coverResourceName)
            #expect(book.pageCount == 1)
        }
        try PDFFixtures.withFile(Self.simpleBook(title: "Microsoft Word - draft3.docx")) { url in
            let book = try PDFBook(url: url)
            #expect(book.metadata.title == url.deletingPathExtension().lastPathComponent)
            #expect(book.metadata.author == nil)
        }
        #expect(PDFFileFacts.title("Untitled-1") == nil)
        #expect(PDFFileFacts.title("Microsoft Word - The Harbor") == "The Harbor")
        #expect(PDFFileFacts.author(["Ann", "Bo"]) == "Ann, Bo")
    }

    @Test func theCoverIsTheFirstPageAsAPNG() throws {
        let writer = try PDFWriter(width: 400, height: 600)
        writer.beginPage()
        writer.drawPicture(in: CGRect(x: 0, y: 0, width: 400, height: 600))
        writer.drawCentered("THE LIGHTHOUSE", y: 300, font: "Times-Bold", size: 30)
        try PDFFixtures.withBook(writer.finish()) { book in
            let png = try book.resource(named: PDFBook.coverResourceName)
            #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
            let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.height == PDFBook.coverMaxPixels)
            #expect(abs(image.width - PDFBook.coverMaxPixels * 2 / 3) <= 1)
            #expect(throws: BookImportError.resourceNotFound("other.png")) { try book.resource(named: "other.png") }
        }
    }

    // MARK: Pages without text

    /// A page holding only a picture is skipped; the share of such pages is reported.
    @Test func picturePagesAreSkipped() throws {
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.footer = { _ in nil }
        typesetter.set([.paragraph(SampleText.english[0])])
        writer.beginPage()
        writer.drawPicture(in: CGRect(x: 50, y: 100, width: 320, height: 400))
        writer.beginPage()
        writer.draw("The second page of text.", x: 50, y: 540)
        try PDFFixtures.withBook(writer.finish()) { book in
            #expect(book.pageCount == 3)
            #expect(abs(book.textlessPageRatio - 1.0 / 3) < 0.001)
            let text = try book.chapter(at: 0).text
            #expect(text == SampleText.english[0] + "\nThe second page of text.")
        }
    }

    /// A scanned book has no text: one empty chapter, and every page textless.
    @Test func aBookOfPicturesHasOneEmptyChapter() throws {
        let writer = try PDFWriter()
        for _ in 0..<3 {
            writer.beginPage()
            writer.drawPicture(in: CGRect(x: 30, y: 30, width: 360, height: 540))
        }
        let data = try PDFFixtures.addingOutline(to: writer.finish()) { document in
            PDFFixtures.outline([PDFFixtures.bookmark("Scan", page: document.page(at: 1), top: nil)])
        }
        try PDFFixtures.withBook(data) { book in
            #expect(book.chapterCount == 1)
            #expect(book.textlessPageRatio == 1)
            let chapter = try book.chapter(at: 0)
            #expect(chapter.text.isEmpty && chapter.styleRuns.isEmpty)
            #expect(book.toc.isEmpty)
            #expect(throws: BookImportError.chapterOutOfRange(1)) { try book.chapter(at: 1) }
            #expect(try book.resource(named: PDFBook.coverResourceName).count > 0)
        }
    }

    // MARK: Limits

    /// Pages holding more text than a book does are refused before the pass holds it all,
    /// and stay refused.
    @Test func moreTextThanABookHoldsIsRefused() throws {
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.set(Array(repeating: SampleText.english, count: 3).flatMap { $0 }.map { .paragraph($0) })
        let data = writer.finish()
        let refused = BookImportError.malformed("more text than a book holds")
        try PDFFixtures.withFile(data) { url in
            let book = try PDFBook(url: url, limits: PDFBook.Limits(characters: 2_000))
            #expect(book.chapterCount == 1)
            #expect(throws: refused) { try book.chapter(at: 0) }
            #expect(throws: refused) { try book.chapter(at: 0) }
            #expect(book.toc.isEmpty)
            let lines = try PDFBook(url: url, limits: PDFBook.Limits(lines: 30))
            #expect(throws: refused) { try lines.chapter(at: 0) }
            let whole = try PDFBook(url: url)
            #expect(try whole.chapter(at: 0).text.hasPrefix(SampleText.english[0]))
        }
    }

    /// Pages past `maxPages` are not read: the book says so, and they do not count as pages
    /// without text.
    @Test func pagesPastTheLimitAreLeftOut() throws {
        let writer = try PDFWriter()
        var typesetter = BookTypesetter(writer: writer)
        typesetter.header = { _ in nil }
        typesetter.set(SampleText.english.prefix(4).enumerated().flatMap { index, paragraph -> [BookTypesetter.Block] in
            (index > 0 ? [.pageBreak] : []) + [.paragraph(paragraph)]
        })
        try PDFFixtures.withFile(writer.finish()) { url in
            let book = try PDFBook(url: url, limits: PDFBook.Limits(pages: 2))
            #expect(book.isTruncated)
            #expect(book.textlessPageRatio == 0)
            let text = try book.chapter(at: 0).text
            #expect(text == SampleText.english.prefix(2).joined(separator: "\n"))
            #expect(try !PDFBook(url: url).isTruncated)
        }
    }

    /// A canceled pass keeps nothing: the next call reads the pages again.
    @Test func aCanceledPassStartsAgain() async throws {
        try await PDFFixtures.withFile(Self.simpleBook()) { url in
            let book = try PDFBook(url: url)
            let canceled = await Task { () -> Result<ChapterContent, any Error> in
                withUnsafeCurrentTask { $0?.cancel() }
                return Result { try book.chapter(at: 0) }
            }.value
            #expect(throws: CancellationError.self) { try canceled.get() }
            #expect(try book.chapter(at: 0).text == SampleText.english.prefix(2).joined(separator: "\n"))
        }
    }

    /// The book can be asked for its chapters from several threads at once; the pages are
    /// read once.
    @Test func chaptersFromManyThreads() async throws {
        let data = try ChapterTests.outlinedBook().data
        try await PDFFixtures.withFile(data) { url in
            let book = try PDFBook(url: url)
            let texts = await withTaskGroup(of: String.self) { group in
                for _ in 0..<8 {
                    group.addTask { (try? book.chapter(at: 2).text) ?? "" }
                }
                return await group.reduce(into: [String]()) { $0.append($1) }
            }
            #expect(Set(texts).count == 1 && texts[0].hasPrefix("The First Night"))
        }
    }
}

extension PDFFixtures {
    static func withFile<T>(_ data: Data, _ body: (URL) async throws -> T) async throws -> T {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hb-pdf-test-\(UUID().uuidString).pdf")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await body(url)
    }
}
