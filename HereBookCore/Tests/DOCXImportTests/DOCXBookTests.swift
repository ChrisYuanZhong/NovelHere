import CoreModel
import EPUBImport
import Foundation
import Testing
@testable import DOCXImport

@Suite struct DOCXBookTests {
    @Test func metadataComesFromTheCoreProperties() throws {
        let book = try SampleDocument.builder.open()
        #expect(book.metadata.title == "The Harbor Road")
        #expect(book.metadata.author == "Anna Rowe")
        #expect(book.metadata.language == "en-US")
        #expect(book.metadata.coverResource == nil)
    }

    @Test func titleFallsBackToTheTitleParagraphThenTheFileName() throws {
        var builder = DOCXBuilder(body: para("Harbor Lights", style: "Title") + para("Text."))
        builder.styles = SampleDocument.styles
        #expect(try builder.open().metadata.title == "Harbor Lights")
        let plain = DOCXBuilder(body: para("Text."))
        let url = DOCXFixture.temporaryURL("Plain Notes.docx")
        try plain.archiveData().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try DOCXBook(url: url).metadata.title.hasSuffix("Plain Notes"))
    }

    @Test func headingsStartChaptersAndLowerOnesAreEntries() throws {
        let book = try SampleDocument.builder.open()
        #expect(book.chapterCount == 3)
        let front = try book.chapter(at: 0)
        #expect(front.paragraphs == ["The Harbor Road", "A novel."])
        #expect(front.isFrontMatter)
        #expect(front.texts(of: .heading(level: 1)) == ["The Harbor Road"])

        let one = try book.chapter(at: 1)
        #expect(one.title == "Chapter One")
        #expect(!one.isFrontMatter)
        #expect(one.texts(of: .heading(level: 1)) == ["Chapter One"])
        #expect(one.texts(of: .heading(level: 2)) == ["Morning"])
        #expect(one.texts(of: .heading(level: 3)) == ["Noon"])
        let morning = try #require(one.text.utf16Range(of: "Morning")).lowerBound
        let noon = try #require(one.text.utf16Range(of: "Noon")).lowerBound
        #expect(book.toc == [
            TOCEntry(title: "The Harbor Road", level: 0, chapterIndex: 0),
            TOCEntry(title: "Chapter One", level: 0, chapterIndex: 1),
            TOCEntry(title: "Morning", level: 1, chapterIndex: 1, utf16Offset: morning),
            TOCEntry(title: "Noon", level: 2, chapterIndex: 1, utf16Offset: noon),
            TOCEntry(title: "Chapter Two", level: 0, chapterIndex: 2),
        ])
        #expect(throws: BookImportError.chapterOutOfRange(3)) { try book.chapter(at: 3) }
    }

    @Test func bodyTextKeepsWhatWordShows() throws {
        let one = try SampleDocument.builder.open().chapter(at: 1)
        #expect(one.paragraphs == [
            "Chapter One",
            "The boat came in at dawn.",
            "She carried a heavy case, slowly, carefully up the old steps[1].",
            "Big words and small print and same H2O, 1st line plain red black auto",
            "Flush paragraph.",
            "Visible text.",
            "Kept added",
            "Page 7 of the log.",
            "Before after", "Next line", "Next page",
            "link text tagged controlled simple",
            "Morning", "Gulls circled the masts.", "Noon", "The sun rose high.",
            "A quoted line.", "Bordered words.", "Shaded words.", "Framed words.",
            "Name", "Age",
            "Picture: \u{FFFC} and \u{FFFC}",
            "Anchor", "Boxed text.",
            "———", "[1] A note about the steps.",
        ])
    }

    @Test func runFormattingDifferingFromTheBodyBecomesRuns() throws {
        let one = try SampleDocument.builder.open().chapter(at: 1)
        #expect(one.texts(of: .strong) == ["heavy", "carefully"])
        #expect(one.texts(of: .emphasis) == ["slowly", "carefully", "A quoted line.", "steps"])
        #expect(one.texts(of: .color(ReaderColor(hex: 0xC00000))) == ["carefully"])
        #expect(one.texts(of: .color(ReaderColor(hex: 0xFF0000))) == ["red"])
        #expect(one.styleRuns.filter { if case .color = $0.kind { true } else { false } }.count == 2)
        #expect(one.texts(of: .strikethrough) == ["old"])
        #expect(one.texts(of: .underline) == ["line"])
        #expect(one.texts(of: .subscript) == ["2"])
        #expect(one.texts(of: .superscript) == ["[1]", "st", "[1]"])
        #expect(one.texts(of: .textScale(1.5)) == ["words"])
        #expect(one.texts(of: .textScale(0.75)) == ["print"])
        #expect(one.texts(of: .textScale(0.85)) == ["———\n[1] A note about the steps."])
        let scales = one.styleRuns.compactMap { if case .textScale(let scale) = $0.kind { scale } else { nil } }
        #expect(scales.sorted() == [0.75, 0.85, 1.5])
    }

    @Test func paragraphFormattingBecomesParagraphRuns() throws {
        let book = try SampleDocument.builder.open()
        #expect(try book.chapter(at: 0).texts(of: .alignment(.center)) == ["A novel."])
        let one = try book.chapter(at: 1)
        #expect(one.texts(of: .alignment(.center)) == ["A quoted line."])
        // The lines after a line break start flush, as Word sets them.
        #expect(one.texts(of: .noIndent) == ["Flush paragraph.", "Next line\nNext page", "———\n[1] A note about the steps."])
        #expect(one.texts(of: .block(.quote, accent: nil)) == ["A quoted line."])
        #expect(one.texts(of: .block(.quote, accent: ReaderColor(hex: 0x4472C4))) == ["Bordered words."])
        #expect(one.texts(of: .block(.box, accent: nil)) == ["Shaded words."])
        #expect(one.texts(of: .block(.box, accent: ReaderColor(hex: 0x00B050))) == ["Framed words."])
        // Headings are set in the reader's own style: their bold, size and color make no runs.
        let heading = try #require(one.text.utf16Range(of: "Chapter One"))
        #expect(one.styleRuns.filter { $0.range.overlaps(heading) }.map(\.kind) == [.heading(level: 1)])
    }

    @Test func picturesAreAttachmentsNamedByTheirEntry() throws {
        let book = try SampleDocument.builder.open()
        let one = try book.chapter(at: 1)
        #expect(one.attachments.map(\.resourceName) == ["word/media/image1.png", "word/media/image2.png"])
        #expect(one.attachments.map(\.altText) == ["The harbor", nil])
        let units = Array(one.text.utf16)
        for attachment in one.attachments { #expect(units[attachment.utf16Offset] == 0xFFFC) }
        #expect(try book.resource(named: "word/media/image1.png") == DOCXFixture.picturePNG)
        #expect(throws: BookImportError.resourceNotFound("word/media/missing.png")) {
            try book.resource(named: "word/media/missing.png")
        }
    }

    @Test func listsGetBulletsAndNumbersAndEndnotesFollowTheChapter() throws {
        let two = try SampleDocument.builder.open().chapter(at: 2)
        #expect(two.paragraphs == [
            "Chapter Two", "• Apples", "1. First", "a) Detail", "2. Second", "The end[2].", "———", "[2] An endnote.",
        ])
        #expect(two.texts(of: .superscript) == ["[2]", "[2]"])
    }

    @Test func deletedParagraphMarksJoinParagraphsAsWordShowsThem() throws {
        // Tracked changes not yet accepted: a paragraph whose mark is deleted runs on into the
        // next one, and a list item deleted whole takes no number.
        let deletedMark = "<w:rPr><w:del w:id=\"9\" w:author=\"Editor\" w:date=\"2026-01-01T00:00:00Z\"/></w:rPr>"
        let item = "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"2\"/></w:numPr>"
        var builder = DOCXBuilder(body: [
            para("Apple", properties: item),
            p("<w:del w:id=\"1\" w:author=\"Editor\"><w:r><w:delText>Banana</w:delText></w:r></w:del>", properties: item + deletedMark),
            para("Cherry", properties: item),
            p(r("First half "), properties: deletedMark), para("second half."),
            para("Stays apart."),
            p(r("Before the table."), properties: deletedMark),
            "<w:tbl><w:tr><w:tc>\(para("Cell."))</w:tc></w:tr></w:tbl>",
            p(r("Last line.") + "<w:r><w:br/></w:r>" + r("Tail"), properties: deletedMark),
        ].joined())
        builder.numbering = SampleDocument.numbering
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.paragraphs == [
            "1. Apple", "2. Cherry", "First half second half.", "Stays apart.", "Before the table.", "Cell.", "Last line.", "Tail",
        ])
    }

    @Test func mainPartIsFoundThroughTheRelationships() throws {
        var builder = DOCXBuilder(body: para("Elsewhere."))
        builder.mainPart = "content/main.xml"
        builder.mainContentType = "application/vnd.ms-word.document.macroEnabled.main+xml"
        let data = try builder.archiveData()
        let url = DOCXFixture.temporaryURL()
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(DOCXBook.matches(archive: try EPUBArchive(url: url)))
        #expect(try DOCXBook(url: url).chapter(at: 0).text == "Elsewhere.")
    }

    @Test func otherPackagesAreNotWordDocuments() throws {
        let spreadsheetTypes = """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
            <Override PartName="/xl/workbook.xml" \
            ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/></Types>
            """
        let rootRelationships = DOCXBuilder.relationshipsXML([
            "<Relationship Id=\"rId1\" Type=\"\(DOCXBuilder.relationshipType)officeDocument\" Target=\"xl/workbook.xml\"/>"
        ])
        let cases: [[(name: String, data: Data)]] = [
            [("[Content_Types].xml", Data(spreadsheetTypes.utf8)), ("_rels/.rels", Data(rootRelationships.utf8)),
             ("xl/workbook.xml", Data("<workbook/>".utf8))],
            [("mimetype", Data("application/epub+zip".utf8)), ("META-INF/container.xml", Data("<container/>".utf8))],
            [("word/document.xml", Data("<w:document/>".utf8))],
            [("[Content_Types].xml", Data("not xml at all".utf8)), ("word/other.xml", Data("<x/>".utf8))],
        ]
        for entries in cases {
            let url = DOCXFixture.temporaryURL()
            try zip(entries).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(!DOCXBook.matches(archive: try EPUBArchive(url: url)))
            #expect(throws: BookImportError.unsupportedFormat) { try DOCXBook(url: url) }
        }
    }

    @Test func documentWithoutTextIsMalformed() throws {
        #expect(throws: BookImportError.malformed("no text")) {
            try DOCXBuilder(body: p("") + p(r("  "))).open()
        }
        var noBody = DOCXBuilder(body: "")
        noBody.extraEntries = []
        let entries = noBody.entries.map { entry in
            entry.name == "word/document.xml"
                ? (name: entry.name, data: Data("<w:document \(DOCXBuilder.namespaces)/>".utf8)) : entry
        }
        #expect(throws: BookImportError.malformed("no body")) { try DOCXFixture.open(try zip(entries)) }
    }

    @Test func notFoundOrUnreadableFiles() {
        #expect(throws: BookImportError.unreadable) { try DOCXBook(url: DOCXFixture.temporaryURL()) }
        #expect(throws: BookImportError.unsupportedFormat) { try DOCXFixture.open(Data("plain text".utf8)) }
    }
}
