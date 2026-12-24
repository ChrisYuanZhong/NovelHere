import CoreGraphics
import CoreModel
import CoreText
import Foundation
import ListeningContracts
import ListeningShared
import MOBIImport
import Testing
@testable import BookLibrary

/// Decision 72's formats through the whole library, past what `FormatImportingTests` shows:
/// MOBI and AZW3 books end to end, every format imported again and restyled from its kept
/// source, pictures of MOBI and Word books served from it, and the refusals, limits and
/// cancellation of the formats' integration. Every text here is our own.
@Suite struct FormatLibraryTests {
    static let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

    /// `Fixtures/sample.mobi` (MOBI 6) or `Fixtures/sample.azw3` (KF8): see the README there.
    static func fixtureBook(_ name: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent(name))
    }

    static func runs(of book: BookRecord, in library: BookLibrary) async throws -> [ChapterContent.StyleRun] {
        var runs: [ChapterContent.StyleRun] = []
        for index in 0..<book.chapterCount {
            runs += try await library.displayChapter(bookID: book.id, index: index).styleRuns
        }
        return runs
    }

    /// Every attachment of the book, served by the library, against what the source itself
    /// gives for it; how many there were.
    static func expectPicturesServed(
        of book: BookRecord, in library: BookLibrary, from source: any BookSource,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Int {
        var served = 0
        for index in 0..<book.chapterCount {
            for attachment in try await library.displayChapter(bookID: book.id, index: index).attachments {
                let bytes = try await library.resource(bookID: book.id, named: attachment.resourceName)
                #expect(bytes == (try source.resource(named: attachment.resourceName)), sourceLocation: sourceLocation)
                #expect(!bytes.isEmpty, sourceLocation: sourceLocation)
                served += 1
            }
        }
        return served
    }

    // MARK: - MOBI and AZW3 end to end

    @Test func aMOBI6BookIsImportedWithItsCoverPicturesAndFormatting() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try Self.fixtureBook("sample.mobi"), named: "sample.mobi")
        let book = try await fixture.importNew(url)
        #expect(book.format == .mobi)
        #expect(book.sourceFileName == "source.mobi")
        #expect(book.metadata.title == "Fixture Title")
        #expect(book.chapterCount == 4)
        #expect(fixture.library.coverImageURL(bookID: book.id) != nil)
        let runs = try await Self.runs(of: book, in: fixture.library)
        #expect(runs.contains { $0.kind == .strong })
        #expect(runs.contains { $0.kind == .emphasis })

        // The library reads its own copy.
        let source = try MOBIBook(url: url)
        try FileManager.default.removeItem(at: url)
        #expect(try await Self.expectPicturesServed(of: book, in: fixture.library, from: source) >= 2)
        #expect(await fixture.library.openedSources.keys == [book.id])
    }

    @Test func anAZW3BookIsImportedWithItsStylesheetAndPictures() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try Self.fixtureBook("sample.azw3"), named: "sample.azw3")
        let book = try await fixture.importNew(url)
        #expect(book.format == .azw3)
        #expect(book.sourceFileName == "source.azw3")
        #expect(book.chapterCount == 4)
        #expect(fixture.library.coverImageURL(bookID: book.id) != nil)
        // The stylesheet's heading color (kindle:flow) is a run.
        let runs = try await Self.runs(of: book, in: fixture.library)
        #expect(runs.contains { if case .color = $0.kind { true } else { false } })
        #expect(runs.contains { $0.kind == .strong })
        #expect(try await Self.expectPicturesServed(of: book, in: fixture.library, from: try MOBIBook(url: url)) >= 2)
    }

    /// MOBI and AZW3 are told apart by the content, not the name: a KF8 book named `.mobi`
    /// is an AZW3 book, stored as one.
    @Test func mobiAndAZW3AreToldApartByTheirContent() async throws {
        let cases: [(file: String, name: String, format: BookFormat)] = [
            ("sample.azw3", "kf8.mobi", .azw3), ("sample.mobi", "mobi6.azw3", .mobi), ("sample.azw3", "no extension", .azw3),
        ]
        for item in cases {
            let fixture = try LibraryFixture()
            let book = try await fixture.importNew(try fixture.write(try Self.fixtureBook(item.file), named: item.name))
            #expect(book.format == item.format, "\(item.name)")
            #expect(book.sourceFileName == "source.\(item.format.rawValue)", "\(item.name)")
            #expect(
                FileManager.default.fileExists(atPath: fixture.directory(of: book.id).appendingPathComponent(book.sourceFileName).path),
                "\(item.name)")
        }
    }

    /// A MOBI book that takes an AZW3 file (an updated edition) is an AZW3 book from then
    /// on, under its own title, with the new file kept and the old one gone.
    @Test func aMOBIBookThatTakesAnAZW3FileBecomesAnAZW3Book() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try Self.fixtureBook("sample.mobi"), named: "sample.mobi"))
        let azw3 = try fixture.write(try Self.fixtureBook("sample.azw3"), named: "sample.azw3")
        let replaced = try await fixture.library.reimport(bookID: book.id, from: azw3)
        #expect(replaced.id == book.id)
        #expect(replaced.format == .azw3)
        #expect(replaced.sourceFileName == "source.azw3")
        #expect(replaced.metadata.title == book.metadata.title)
        #expect(try fixture.database.books.book(id: book.id) == replaced)
        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.directory(of: book.id).path)
        #expect(files.contains("source.azw3") && !files.contains("source.mobi"))
        #expect(try await Self.expectPicturesServed(of: replaced, in: fixture.library, from: try MOBIBook(url: azw3)) >= 2)
    }

    // MARK: - Every format again from its kept source

    struct Sample {
        var name: String
        var data: Data
        var format: BookFormat
        /// The import makes runs beyond headings (not this PDF's: one font throughout).
        var hasFormatting = true
    }

    static func samples() throws -> [Sample] {
        var zipped = EPUBArchiveBuilder(withContainer: false)
        zipped.add("hills.fb2", styledFB2)
        return [
            Sample(name: "sample.mobi", data: try fixtureBook("sample.mobi"), format: .mobi),
            Sample(name: "sample.azw3", data: try fixtureBook("sample.azw3"), format: .azw3),
            Sample(name: "hills.fb2", data: Data(styledFB2.utf8), format: .fb2),
            Sample(name: "hills.fb2.zip", data: try zipped.archiveData(), format: .fb2),
            Sample(name: "memo.docx", data: try wordDocument(withPicture: FormatImportingTests.png), format: .docx),
            Sample(name: "notes.rtf", data: Data(rtf.utf8), format: .rtf),
            Sample(name: "page.html", data: Data(styledHTML.utf8), format: .html),
            Sample(name: "fragment.htm", data: Data("<p>Just a <b>fragment</b> of a page.</p>".utf8), format: .html),
            Sample(name: "book.md", data: Data(markdownWithTypedChapters.utf8), format: .markdown),
            Sample(
                name: "hill.pdf",
                data: try SimplePDF.text(pages: [
                    ["The road up the hill was narrow, and the grass grew tall on", "both sides of it as far as he could see."],
                    ["He stopped and looked back at the village below."],
                ]),
                format: .pdf, hasFormatting: false),
        ]
    }

    static let styledFB2 = """
        <?xml version="1.0" encoding="utf-8"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
        <description><title-info><book-title>Hills</book-title><lang>en</lang></title-info></description>
        <body><section><title><p>Chapter One</p></title><p>The road was <emphasis>narrow</emphasis>.</p></section>
        <section><title><p>Chapter Two</p></title><p>The night was <strong>long</strong>.</p></section></body>
        </FictionBook>
        """

    static let rtf = #"{\rtf1\ansi\deff0{\fonttbl{\f0 Times;}}{\colortbl;\red200\green0\blue0;}\f0\fs24 Plain words and \cf1 red words\cf0 .\par Another paragraph.\par}"#

    static let styledHTML = """
        <!DOCTYPE html>
        <html><head><title>A Page</title><style>.r { color: #c00000 }</style></head>
        <body><h1>One</h1><p>Hello <span class="r">red</span> world.</p><h1>Two</h1><p>More <i>words</i>.</p></body></html>
        """

    /// No Markdown headings: TXT's chapter rules find the chapters, so the restyle must cut
    /// the text with the rules the import used.
    static let markdownWithTypedChapters = """
        第一章 山路

        山路很窄，*两旁长满了野草*。他背着竹篓，一步一步往上走。

        第二章 夜路

        天色渐渐暗下来，村口的**灯**一盏一盏亮了。
        """

    /// The stored source (`source.<format>`, the name the import gave it) is the same book
    /// again: the same format and the same chapters, whatever the file was named.
    @Test func everyFormatIsImportedAgainFromItsKeptSource() async throws {
        for sample in try Self.samples() {
            let fixture = try LibraryFixture()
            let book = try await fixture.importNew(try fixture.write(sample.data, named: sample.name))
            #expect(book.format == sample.format, "\(sample.name)")
            let chapters = try fixture.database.books.chapters(bookID: book.id)
            let again = try await fixture.library.reimport(bookID: book.id)
            #expect(again.format == sample.format, "\(sample.name)")
            #expect(again.metadata == book.metadata, "\(sample.name)")
            #expect(again.toc == book.toc, "\(sample.name)")
            #expect(try fixture.database.books.chapters(bookID: book.id) == chapters, "\(sample.name)")
        }
    }

    /// Decision 70 for the new formats: a book whose rows lost their runs gets them back
    /// from its kept source, chapter by chapter, with nothing kept back and nothing logged.
    @Test func everyFormatIsRestyledFromItsKeptSource() async throws {
        for sample in try Self.samples() {
            let fixture = try LibraryFixture()
            let book = try await fixture.importNew(try fixture.write(sample.data, named: sample.name))
            let imported = try fixture.database.books.chapters(bookID: book.id)
            if sample.format == .markdown { #expect(book.chapterCount == 2) }
            if sample.hasFormatting {
                #expect(imported.contains { $0.styleRuns.contains { if case .heading = $0.kind { false } else { true } } }, "\(sample.name)")
            }
            _ = try StyledEPUB.makeOld(fixture, book)

            let diagnostics = InMemoryDiagnostics()
            let summary = await fixture.library.restyleBooks(diagnostics: diagnostics)

            #expect(summary.books == 1 && summary.failedBooks == 0 && summary.keptChapters == 0, "\(sample.name): \(summary)")
            #expect(diagnostics.events.isEmpty, "\(sample.name)")
            #expect(try fixture.database.books.book(id: book.id) == book, "\(sample.name)")
            #expect(try fixture.database.books.chapters(bookID: book.id) == imported, "\(sample.name)")
        }
    }

    // MARK: - Pictures

    /// A Word document's pictures come from its kept source, by their entry names.
    @Test func wordPicturesAreServedFromTheKeptSource() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try Self.wordDocument(withPicture: FormatImportingTests.png), named: "memo.docx")
        let book = try await fixture.importNew(url)
        try FileManager.default.removeItem(at: url)
        let chapter = try await fixture.library.displayChapter(bookID: book.id, index: 0)
        let picture = try #require(chapter.attachments.first)
        #expect(picture.resourceName == "word/media/image1.png")
        #expect(try await fixture.library.resource(bookID: book.id, named: picture.resourceName) == FormatImportingTests.png)
        await #expect(throws: BookTextError.resourceNotFound) {
            try await fixture.library.resource(bookID: book.id, named: "word/media/none.png")
        }
    }

    /// A source opened while another book changes (restyled, re-imported, deleted) is kept:
    /// only a change to the book itself makes its opening stale.
    @Test func aSourceOpenedWhileAnotherBookChangesIsKept() async throws {
        let fixture = try LibraryFixture()
        let page = try await fixture.importNew(try fixture.write(Data(Self.longHTMLWithAPicture.utf8), named: "long.html"))
        let other = try await fixture.importNew(
            try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "other.txt"))
        let picture = try #require(try await fixture.library.displayChapter(bookID: page.id, index: 0).attachments.first)

        // A new launch, with nothing open.
        let library = fixture.relaunched()
        let request = Task { try await library.resource(bookID: page.id, named: picture.resourceName) }
        await Self.waitWhileNotOpening(page.id, in: library)
        await library.dropCaches(ofBook: other.id)
        #expect(try await request.value == FormatImportingTests.png)
        #expect(await library.openedSources.keys.contains(page.id))

        // A change to the book itself while it opens: what was opened is not kept.
        let fresh = fixture.relaunched()
        let second = Task { try await fresh.resource(bookID: page.id, named: picture.resourceName) }
        await Self.waitWhileNotOpening(page.id, in: fresh)
        await fresh.dropCaches(ofBook: page.id)
        #expect(try await second.value == FormatImportingTests.png)
        #expect(await !fresh.openedSources.keys.contains(page.id))
    }

    /// Returns once the library is opening the book's source, or has opened it.
    static func waitWhileNotOpening(_ bookID: String, in library: BookLibrary) async {
        while await library.openingSources[bookID] == nil, await !library.openedSources.keys.contains(bookID) {
            await Task.yield()
        }
    }

    /// An HTML page long enough that opening it takes a while (it is converted whole), with
    /// a `data:` picture.
    static let longHTMLWithAPicture: String = {
        let paragraphs = (1...6_000).map { "<p>第\($0)段：山路很窄，<em>两旁长满了野草</em>。他背着竹篓，一步一步往上走。</p>" }
        return """
            <!DOCTYPE html>
            <html><head><title>Long</title></head><body>
            <p><img src="data:image/png;base64,\(FormatImportingTests.png.base64EncodedString())" alt="A picture"></p>
            \(paragraphs.joined(separator: "\n"))
            </body></html>
            """
    }()

    // MARK: - Refusals and limits

    /// PLAN 4.8, 4.9: a PDF or Word document that needs a password is locked, not DRM (the
    /// wording EPUB and MOBI books keep, PLAN 4.3).
    /// A Markdown file in an encoding nothing tells takes the one the user picked, as a TXT
    /// file does; the book keeps it, so the stored source is decoded alike again.
    @Test func aMarkdownFileTakesThePickedEncoding() async throws {
        let fixture = try LibraryFixture()
        let markdown = "# Книга\n\n## Глава 1\n\nПривет, мир.\n\n## Глава 2\n\nДо свидания.\n"
        let url = try fixture.write(try #require(markdown.data(using: .windowsCP1251)), named: "b.md")
        let book = try await fixture.importNew(url, options: BookImportOptions(txtEncoding: .windowsCP1251))
        #expect(book.format == .markdown)
        #expect(book.sourceEncoding == "windows-1251")
        var text: [String] = []
        for index in 0..<book.chapterCount {
            text.append(try await fixture.library.displayChapter(bookID: book.id, index: index).text)
        }
        #expect(text.joined(separator: "\n").contains("Привет, мир."))
        let again = try await fixture.library.reimport(bookID: book.id)
        #expect(again.sourceEncoding == "windows-1251")
        #expect(again.toc == book.toc)
    }

    @Test func encryptedPDFsAndWordDocumentsNeedAPassword() async throws {
        let fixture = try LibraryFixture()
        let pdf = try fixture.write(try Self.passwordPDF(), named: "locked.pdf")
        await #expect(throws: BookImportFailure.passwordProtected) { try await fixture.library.importBook(from: pdf) }
        let word = try fixture.write(
            Self.compoundFile(names: ["Root Entry", "EncryptionInfo", "EncryptedPackage"]), named: "locked.docx")
        await #expect(throws: BookImportFailure.passwordProtected) { try await fixture.library.importBook(from: word) }
        // An old binary .doc is still a format NovelHere does not open.
        let doc = try fixture.write(Self.compoundFile(names: ["Root Entry", "WordDocument", "1Table"]), named: "old.doc")
        await #expect(throws: BookImportFailure.unsupportedFormat) { try await fixture.library.importBook(from: doc) }
        try fixture.expectEmpty()
    }

    /// A PDF under a security handler other than the standard password one is DRM, with
    /// PLAN 4.3's wording: PDFKit reads it as if it were not encrypted, and its pages, which
    /// it cannot decode, would make it a scan. Here the system's own encrypted PDF names
    /// Adobe's policy server as its handler (the same length, so the file stays whole).
    @Test func aPDFUnderAnotherSecurityHandlerIsDRM() async throws {
        let fixture = try LibraryFixture()
        var data = try Self.passwordPDF()
        let standard = try #require(data.range(of: Data("/Filter /Standard /V 4".utf8)))
        data.replaceSubrange(standard, with: Data("/Filter/Adobe.APS /V 4".utf8))
        let url = try fixture.write(data, named: "lent.pdf")
        await #expect(throws: BookImportFailure.drmProtected) { try await fixture.library.importBook(from: url) }
        try fixture.expectEmpty()
    }

    /// PLAN 4.9: an old binary Word file is unsupported whatever its name says, not damaged;
    /// what is no Word file at all, named as one, is damaged.
    @Test func anOldWordFileIsUnsupportedWhateverItsName() async throws {
        let fixture = try LibraryFixture()
        let doc = Self.compoundFile(names: ["Root Entry", "WordDocument", "1Table"])
        for name in ["old.docx", "old.dotx", "old.doc", "old"] {
            let url = try fixture.write(doc, named: name)
            await #expect(throws: BookImportFailure.unsupportedFormat, "\(name)") {
                try await fixture.library.importBook(from: url)
            }
        }
        let junk = try fixture.write(Data("<html><body>Not found</body></html>".utf8), named: "junk.docx")
        await #expect(throws: BookImportFailure.corrupt) { try await fixture.library.importBook(from: junk) }
        try fixture.expectEmpty()
    }

    /// Kindle heads count as binary by any control character, not only a NUL among the
    /// first 16 bytes: a Topaz head need not have one, and nor need the bytes after KFX's
    /// DRM wrapper.
    @Test func kindleHeadsWithoutANulAreRefused() async throws {
        let fixture = try LibraryFixture()
        let topaz = Data("TPZ0".utf8) + Data([0x05, 0x63, 0x08]) + Data("metadata".utf8) + Data([0x01, 0x02, 0x7F, 0x13])
            + Data(repeating: 0x41, count: 200)
        let wrapped = Data([0xEA]) + Data("DRMION".utf8) + Data([0xEE, 0xE0, 0x01, 0x02, 0xEA]) + Data(repeating: 0x42, count: 200)
        for (data, name) in [(topaz, "book"), (wrapped, "book.bin"), (topaz, "book.tpz")] {
            let url = try fixture.write(data, named: name)
            await #expect(throws: BookImportFailure.unsupportedFormat, "\(name)") { try await fixture.library.importBook(from: url) }
        }
        try fixture.expectEmpty()
        // Text that starts so is text: tabs and line ends are no binary bytes.
        let text = try await fixture.importNew(
            try fixture.write(Data("CONTENTS\t\r\n第一章 山路\n山路很窄。\n".utf8), named: "contents"))
        #expect(text.format == .txt)
    }

    /// Every extension of the system's HTML types is HTML by its name.
    @Test func everyHTMLExtensionNamesHTML() async throws {
        for name in ["a.shtml", "b.shtm", "c.xht", "d.xhtm", "e.HTM"] {
            let fixture = try LibraryFixture()
            let book = try await fixture.importNew(try fixture.write(Data("<p>A <b>fragment</b>.</p>".utf8), named: name))
            #expect(book.format == .html, "\(name)")
        }
    }

    /// An FB2 document over what the importer reads is too large, not damaged. A sparse file:
    /// only its size is set.
    @Test func anFB2OverItsDocumentLimitIsTooLarge() async throws {
        let fixture = try LibraryFixture()
        let head = Data(#"<?xml version="1.0" encoding="utf-8"?><FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">"#.utf8)
        let url = try fixture.write(head, named: "huge.fb2")
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(BookImportOptions().maxBytes(for: .fb2)) + 1)
        try handle.close()
        #expect(BookImportOptions().maxBytes(for: .fb2) == 128 << 20)
        await #expect(throws: BookImportFailure.tooLarge(limitBytes: 128 << 20)) {
            try await fixture.library.importBook(from: url)
        }
        try fixture.expectEmpty()
    }

    /// A long FB2 book of text alone, under the 128 MB its file may have, has more markup than
    /// the 32 MB the importer parses: too large, not damaged. (Made up of one repeated
    /// paragraph.)
    @Test func aLongFB2OfTextAloneIsTooLarge() async throws {
        let fixture = try LibraryFixture()
        let paragraph = Data("<p>The road ran on over the hills, and the walkers kept to it until the light went.</p>\n".utf8)
        var document = Data(#"<?xml version="1.0" encoding="utf-8"?>"#.utf8)
        document += Data(#"<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0"><body><section>"#.utf8)
        let count = (32 << 20) / paragraph.count + 1
        document.reserveCapacity(document.count + count * paragraph.count + 64)
        for _ in 0..<count { document += paragraph }
        document += Data("</section></body></FictionBook>".utf8)
        #expect(document.count > 32 << 20 && Int64(document.count) < BookImportOptions().maxBytes(for: .fb2))
        let url = try fixture.write(document, named: "long.fb2")
        await #expect(throws: BookImportFailure.tooLarge(limitBytes: 32 << 20)) {
            try await fixture.library.importBook(from: url)
        }
        try fixture.expectEmpty()
    }

    // MARK: - Cancellation

    /// A PDF's pass over its pages stops when the task is canceled: the opening is canceled,
    /// not taken for a PDF with text on every page.
    @Test func aPDFWhosePagePassIsCanceledIsCanceled() async throws {
        let directory = try TemporaryDirectory()
        let url = try directory.write(try SimplePDF.pictures(pageCount: 3), named: "scan.pdf")
        let canceled = await Task { () -> Result<OpenedSource, BookImportFailure> in
            cancelCurrentTask()
            return Result { () throws(BookImportFailure) in
                try OpenedSource.open(url, as: .pdf, title: nil, txtEncoding: nil, chapterRules: [])
            }
        }.value
        #expect(canceled.failure == .canceled)
        // Not canceled, the same file is what it is: a scan.
        #expect(throws: BookImportFailure.scannedPDF(pages: IndexSet(integersIn: 0..<3))) {
            try OpenedSource.open(url, as: .pdf, title: nil, txtEncoding: nil, chapterRules: [])
        }
    }

    /// A restyle canceled in a PDF's page pass is canceled: nothing logged, the book left
    /// for the next launch.
    @Test func aRestyleCanceledInAPDFsPagePassIsCanceled() async throws {
        let fixture = try LibraryFixture()
        let pdf = try SimplePDF.text(pages: [["The road up the hill was narrow."], ["He stopped and looked back."]])
        let book = try await fixture.importNew(try fixture.write(pdf, named: "hill.pdf"))
        let old = try StyledEPUB.makeOld(fixture, book)
        let library = fixture.library
        let outcome = await Task { () -> BookLibrary.BookRestyle in
            cancelCurrentTask()
            return await library.restyle(bookID: old.book.id)
        }.value
        #expect(outcome == .canceled)
        #expect(try fixture.database.books.book(id: book.id) == old.book)
        #expect(try fixture.database.books.chapters(bookID: book.id) == old.chapters)
    }

    // MARK: - Writing the files

    /// A Word document with one picture, as `FormatImportingTests.docx` writes them.
    static func wordDocument(withPicture picture: Data) throws -> Data {
        var zip = EPUBArchiveBuilder(withContainer: false)
        zip.add("[Content_Types].xml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Default Extension="xml" ContentType="application/xml"/>
            <Default Extension="png" ContentType="image/png"/>
            <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
            </Types>
            """)
        zip.add("_rels/.rels", """
            <?xml version="1.0" encoding="UTF-8"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
            </Relationships>
            """)
        zip.add("word/_rels/document.xml.rels", """
            <?xml version="1.0" encoding="UTF-8"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rIdPicture" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"/>
            </Relationships>
            """)
        zip.add("word/document.xml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
            xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
            xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
            xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>
            <w:p><w:r><w:t>Plain words and </w:t></w:r><w:r><w:rPr><w:color w:val="C00000"/></w:rPr><w:t>red words</w:t></w:r><w:r><w:t>.</w:t></w:r></w:p>
            <w:p><w:r><w:drawing><wp:inline><wp:extent cx="1" cy="1"/><wp:docPr id="1" name="Picture 1" descr="A hill"/>
            <a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="rIdPicture"/></pic:blipFill></pic:pic></a:graphicData></a:graphic>
            </wp:inline></w:drawing></w:r></w:p>
            <w:p><w:r><w:t>Another paragraph.</w:t></w:r></w:p>
            </w:body></w:document>
            """)
        zip.add("word/media/image1.png", data: picture)
        return try zip.archiveData()
    }

    /// A one-page PDF that needs a password to open (the system writes it encrypted).
    static func passwordPDF() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 420, height: 600)
        let info = [kCGPDFContextUserPassword: "user", kCGPDFContextOwnerPassword: "owner"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, info)
        else { throw SimplePDF.CannotCreate() }
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Times-Roman" as CFString, 11, nil)
        let line = NSAttributedString(string: "A page behind a password.", attributes: [.init(kCTFontAttributeName as String): font])
        context.textPosition = CGPoint(x: 40, y: 540)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// A version 3 OLE compound file ([MS-CFB]) of 512-byte sectors: the header, the FAT in
    /// sector 0, and one directory sector naming up to four `names`. "EncryptedPackage" among
    /// them is what Office leaves for a document encrypted with a password ([MS-OFFCRYPTO]).
    static func compoundFile(names: [String]) -> Data {
        func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
        func le32(_ value: UInt32) -> Data { Data((0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) }) }
        let free: UInt32 = 0xFFFF_FFFF
        let endOfChain: UInt32 = 0xFFFF_FFFE
        let fatSector: UInt32 = 0xFFFF_FFFD
        var data = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(count: 16)
        data += le16(0x3E) + le16(3) + le16(0xFFFE) + le16(9) + le16(6) + Data(count: 6)
        data += le32(0) + le32(1) + le32(1)  // directory sectors, FAT sectors, first directory sector
        data += le32(0) + le32(4096) + le32(endOfChain) + le32(0) + le32(endOfChain) + le32(0)
        data += le32(0)  // DIFAT[0]: the FAT is sector 0
        for _ in 1..<109 { data += le32(free) }
        data += le32(fatSector) + le32(endOfChain)  // the FAT itself, then the directory's one sector
        for _ in 2..<128 { data += le32(free) }
        for index in 0..<4 {
            var entry = Data(count: 128)
            if index < names.count {
                let units = Array(names[index].utf16.prefix(31))
                for (position, unit) in units.enumerated() {
                    entry[2 * position] = UInt8(unit & 0xFF)
                    entry[2 * position + 1] = UInt8(unit >> 8)
                }
                let length = UInt16((units.count + 1) * 2)
                entry[64] = UInt8(length & 0xFF)
                entry[65] = UInt8(length >> 8)
                entry[66] = index == 0 ? 5 : 2
            }
            data += entry
        }
        return data
    }
}

/// The owner's MOBI and AZW3 books (skipped when none is on this machine) through the
/// library: imported, restyled from the kept source to the same runs, and their pictures
/// served. The books and their locations are never part of the repository; no text of
/// them appears here.
@Suite(.serialized) struct RealMOBIBookLibraryTests {
    /// The key "testMOBIBooks" of the paths file `NOVELHERE_PATHS_FILE` names, else of the
    /// gitignored `TestFixtures/paths.local.json` at the repository root; readable files only.
    static let paths: [String] = {
        let environment = ProcessInfo.processInfo.environment
        // <repository>/NovelHereCore/Tests/<target>/<this file>
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = environment["NOVELHERE_PATHS_FILE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? repository.appendingPathComponent("TestFixtures/paths.local.json")
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let values = object["testMOBIBooks"] as? [String]
        else { return [] }
        return values
            .map { NSString(string: $0).expandingTildeInPath }
            .filter { FileManager.default.isReadableFile(atPath: $0) }
    }()

    @Test(.enabled(if: !paths.isEmpty))
    func theOwnersBooksAreImportedRestyledAndServed() async throws {
        for (number, path) in Self.paths.enumerated() {
            let fixture = try LibraryFixture()
            let started = Date()
            let book = try await fixture.importNew(URL(fileURLWithPath: path))
            let imported = try fixture.database.books.chapters(bookID: book.id)
            #expect(book.format == .mobi || book.format == .azw3, "book \(number)")
            _ = try StyledEPUB.makeOld(fixture, book)
            let summary = await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics())
            #expect(summary.books == 1 && summary.failedBooks == 0 && summary.keptChapters == 0, "book \(number): \(summary)")
            #expect(try fixture.database.books.chapters(bookID: book.id) == imported, "book \(number)")
            var served = 0
            for chapter in imported where served < 8 {
                for attachment in try await fixture.library.displayChapter(bookID: book.id, index: chapter.index).attachments.prefix(2) {
                    #expect(!(try await fixture.library.resource(bookID: book.id, named: attachment.resourceName)).isEmpty, "book \(number)")
                    served += 1
                }
            }
            print("Book \(number) (\(book.format.rawValue)): \(book.chapterCount) chapters, \(served) pictures served, "
                + String(format: "%.1f s", Date().timeIntervalSince(started)))
        }
    }
}
