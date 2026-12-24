import CoreGraphics
import CoreModel
import CoreText
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import BookLibrary

/// The formats of decision 72 through the library: told by their content (the name decides
/// only for Markdown and for HTML the strict sniff does not take), opened by their importer,
/// stored, and their pictures served from the kept source.
@Suite struct FormatImportingTests {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("picture body".utf8)

    func imported(_ data: Data, named name: String) async throws -> (LibraryFixture, BookRecord) {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(data, named: name))
        return (fixture, book)
    }

    func text(of book: BookRecord, in fixture: LibraryFixture) async throws -> String {
        var text = ""
        for index in 0..<book.chapterCount {
            text += try await fixture.library.displayChapter(bookID: book.id, index: index).text + "\n"
        }
        return text
    }

    @Test func rtf() async throws {
        let rtf = #"{\rtf1\ansi\deff0{\fonttbl{\f0 Times;}}{\colortbl;\red200\green0\blue0;}\f0\fs24 Plain words and \cf1 red words\cf0 .\par Another paragraph.\par}"#
        let (fixture, book) = try await imported(Data(rtf.utf8), named: "notes.rtf")
        #expect(book.format == .rtf)
        #expect(try await text(of: book, in: fixture).contains("Plain words and red words."))
        let chapter = try await fixture.library.displayChapter(bookID: book.id, index: 0)
        #expect(chapter.styleRuns.contains { if case .color = $0.kind { true } else { false } })
    }

    @Test func htmlWithAPicture() async throws {
        let html = """
            <!DOCTYPE html>
            <html><head><title>A Page</title><style>.r { color: #c00000 }</style></head>
            <body><h1>One</h1><p>Hello <span class="r">red</span> world.</p>
            <p><img src="data:image/png;base64,\(Self.png.base64EncodedString())" alt="A picture"></p>
            </body></html>
            """
        let (fixture, book) = try await imported(Data(html.utf8), named: "page.html")
        #expect(book.format == .html)
        let chapter = try await fixture.library.displayChapter(bookID: book.id, index: 0)
        #expect(chapter.text.contains("Hello red world."))
        #expect(chapter.styleRuns.contains { if case .color = $0.kind { true } else { false } })
        let picture = try #require(chapter.attachments.first)
        #expect(try await fixture.library.resource(bookID: book.id, named: picture.resourceName) == Self.png)
    }

    /// HTML that the strict sniff does not take (no doctype, no `<html>`) is HTML by its name.
    @Test func anHTMLFragmentIsHTMLByItsName() async throws {
        let (_, book) = try await imported(Data("<p>Just a <b>fragment</b>.</p>".utf8), named: "fragment.htm")
        #expect(book.format == .html)
        // Under a text name the same bytes are text.
        let (_, text) = try await imported(Data("<p>Just a <b>fragment</b>.</p>".utf8), named: "fragment.txt")
        #expect(text.format == .txt)
    }

    @Test func markdownByItsName() async throws {
        let markdown = "# One\n\nSome *words*.\n\n# Two\n\nMore words.\n"
        let (fixture, book) = try await imported(Data(markdown.utf8), named: "book.md")
        #expect(book.format == .markdown)
        #expect(book.chapterCount == 2)
        #expect(try await text(of: book, in: fixture).contains("More words."))
    }

    static func fb2(withCover: Bool) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
        <description><title-info><author><first-name>Ann</first-name><last-name>Writer</last-name></author>
        <book-title>Hills</book-title><lang>en</lang>\(withCover ? ##"<coverpage><image l:href="#cover.png"/></coverpage>"## : "")</title-info></description>
        <body><section><title><p>Chapter One</p></title><p>The road was narrow.</p></section>
        <section><title><p>Chapter Two</p></title><p>The night was long.</p></section></body>
        \(withCover ? #"<binary id="cover.png" content-type="image/png">\#(png.base64EncodedString())</binary>"# : "")
        </FictionBook>
        """
    }

    @Test func fb2AndZippedFB2() async throws {
        let (fixture, book) = try await imported(Data(Self.fb2(withCover: true).utf8), named: "hills.fb2")
        #expect(book.format == .fb2)
        #expect(book.metadata.title == "Hills")
        #expect(try await text(of: book, in: fixture).contains("The night was long."))
        #expect(fixture.library.coverImageURL(bookID: book.id) != nil)
        #expect(try await fixture.library.resource(bookID: book.id, named: "cover.png") == Self.png)

        var zip = EPUBArchiveBuilder(withContainer: false)
        zip.add("hills.fb2", Self.fb2(withCover: false))
        let (_, zipped) = try await imported(try zip.archiveData(), named: "hills.fb2.zip")
        #expect(zipped.format == .fb2)
        #expect(zipped.chapterCount >= 2)
    }

    static func docx(_ body: String) throws -> Data {
        var zip = EPUBArchiveBuilder(withContainer: false)
        zip.add("[Content_Types].xml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Default Extension="xml" ContentType="application/xml"/>
            <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
            </Types>
            """)
        zip.add("_rels/.rels", """
            <?xml version="1.0" encoding="UTF-8"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
            </Relationships>
            """)
        zip.add("word/document.xml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body)</w:body></w:document>
            """)
        // The builder's first entry is an EPUB's mimetype; a Word document has none, and the
        // library must not take it for an EPUB either way.
        return try zip.archiveData()
    }

    @Test func docx() async throws {
        let body = """
            <w:p><w:r><w:t>Plain words and </w:t></w:r><w:r><w:rPr><w:color w:val="C00000"/></w:rPr><w:t>red words</w:t></w:r><w:r><w:t>.</w:t></w:r></w:p>
            <w:p><w:r><w:t>Another paragraph.</w:t></w:r></w:p>
            """
        let (fixture, book) = try await imported(try Self.docx(body), named: "memo.docx")
        #expect(book.format == .docx)
        let chapter = try await fixture.library.displayChapter(bookID: book.id, index: 0)
        #expect(chapter.text.contains("Plain words and red words."))
        #expect(chapter.styleRuns.contains { if case .color = $0.kind { true } else { false } })
    }

    @Test func pdfAsReflowedText() async throws {
        let pdf = try SimplePDF.text(pages: [
            ["The road up the hill was narrow, and the grass grew tall on", "both sides of it as far as he could see."],
            ["He stopped and looked back at the village below."],
        ])
        let (fixture, book) = try await imported(pdf, named: "hill.pdf")
        #expect(book.format == .pdf)
        let text = try await text(of: book, in: fixture)
        #expect(text.contains("grew tall on both sides"))
        // No pictures to serve: the cover is stored at import.
        await #expect(throws: BookTextError.resourceNotFound) {
            try await fixture.library.resource(bookID: book.id, named: "cover.png")
        }
    }

    /// Decision 71: a PDF of pictures of pages is refused with its own reason.
    @Test func aScannedPDFIsRefused() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(try SimplePDF.pictures(pageCount: 3), named: "scan.pdf")
        await #expect(throws: BookImportFailure.scannedPDF(pages: IndexSet(integersIn: 0..<3))) {
            try await fixture.library.importBook(from: url)
        }
        try fixture.expectEmpty()
    }

    // MARK: Telling formats apart

    @Test func aTextThatStartsLikeAKindleSignatureIsText() async throws {
        for start in ["CONTENTS\n", "TPZ notes\n"] {
            let (_, book) = try await imported(Data((start + "第一章 山路\n山路很窄。\n").utf8), named: "book.txt")
            #expect(book.format == .txt)
        }
        // A text that mentions a PDF header further in is text.
        let (_, book) = try await imported(Data("Notes on the %PDF-1.7 header.\n第一章\n正文。\n".utf8), named: "notes.txt")
        #expect(book.format == .txt)
    }

    @Test func refusedKindleAndPalmFiles() async throws {
        let fixture = try LibraryFixture()
        func refused(_ data: Data, named name: String, as failure: BookImportFailure) async throws {
            let url = try fixture.write(data, named: name)
            await #expect(throws: failure) { try await fixture.library.importBook(from: url) }
        }
        // Topaz and KFX: binary heads.
        try await refused(Data("TPZ0".utf8) + Data(repeating: 0, count: 200), named: "a.azw", as: .unsupportedFormat)
        try await refused(Data("CONT".utf8) + Data([2, 0, 0x12, 0, 0, 0]) + Data(repeating: 0, count: 200), named: "b.kfx", as: .unsupportedFormat)
        // PalmDOC (PDB/PRC), declined in decision 72.
        let palmDOC = Data(repeating: 0x41, count: 60) + Data("TEXtREAd".utf8) + Data(repeating: 0, count: 100)
        try await refused(palmDOC, named: "c.pdb", as: .unsupportedFormat)
        // An old binary Word document (an OLE compound file).
        let compound = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(repeating: 0, count: 600)
        try await refused(compound, named: "d.doc", as: .unsupportedFormat)
        try fixture.expectEmpty()
    }

    /// A file named as a binary format whose content is not of it is damaged, as a file
    /// named `.epub` is.
    @Test func aFileNamedAsABinaryFormatThatIsNotIsCorrupt() async throws {
        let html = Data("<!DOCTYPE html>\n<html><head><title>404 Not Found</title></head><body>Not Found</body></html>\n".utf8)
        let fixture = try LibraryFixture()
        for name in ["a.pdf", "b.mobi", "c.azw3", "d.docx", "e.fb2", "f.rtf"] {
            let url = try fixture.write(html, named: name)
            await #expect(throws: BookImportFailure.corrupt) { try await fixture.library.importBook(from: url) }
        }
        try fixture.expectEmpty()
    }
}

/// Writes small PDFs: lines of text set with CoreText, or pages that are only a picture.
enum SimplePDF {
    struct CannotCreate: Error {}

    static func document(pageCount: Int, draw: (CGContext, Int) -> Void) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 420, height: 600)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw CannotCreate() }
        for page in 0..<pageCount {
            context.beginPDFPage(nil)
            draw(context, page)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static func text(pages: [[String]]) throws -> Data {
        let font = CTFontCreateWithName("Times-Roman" as CFString, 11, nil)
        return try document(pageCount: pages.count) { context, page in
            for (number, line) in pages[page].enumerated() {
                let string = NSAttributedString(string: line, attributes: [.init(kCTFontAttributeName as String): font])
                context.textPosition = CGPoint(x: 40, y: 540 - CGFloat(number) * 14)
                CTLineDraw(CTLineCreateWithAttributedString(string), context)
            }
        }
    }

    static func pictures(pageCount: Int) throws -> Data {
        guard let bitmap = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CannotCreate() }
        bitmap.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        bitmap.fill(CGRect(x: 8, y: 8, width: 48, height: 48))
        guard let image = bitmap.makeImage() else { throw CannotCreate() }
        return try document(pageCount: pageCount) { context, _ in
            context.draw(image, in: CGRect(x: 20, y: 20, width: 380, height: 560))
        }
    }
}
