import CoreModel
import EPUBImport
import Foundation
import Testing
@testable import MOBIImport

@Suite struct MOBI6BookTests {
    static let longText = TextNormalizer.normalizeLine(MOBI6Fixture.longParagraph)

    /// What every variant of the MOBI 6 fixture reads as.
    private func checkStandardBook(_ book: MOBIBook) throws {
        #expect(!book.isKF8)
        let chapters = try allChapters(book)
        #expect(chapters.count == 4)
        let cover = try #require(chapters.first)
        #expect(cover.text == "\u{FFFC}")
        #expect(cover.isFrontMatter)
        #expect(cover.attachments.map(\.resourceName) == [book.metadata.coverResource])
        #expect(cover.attachments.first?.altText == "Cover")

        #expect(chapters[1].title == "Contents")
        #expect(chapters[1].text == "Contents\nChapter One\nChapter Two\nPart B")
        #expect(chapters[1].isFrontMatter)   // the guide's contents page, and short

        let one = chapters[2]
        #expect(one.title == "Chapter One")
        #expect(one.text == "Chapter One\nThe first chapter has bold and italic words, & an ümlaut.\n\u{FFFC}\n\(Self.longText)")
        #expect(!one.isFrontMatter)
        #expect(one.styleRuns.contains { $0.kind == .heading(level: 1) && $0.range == 0..<11 })
        let bold = try #require(utf16Offset(of: "bold", in: one.text))
        #expect(one.styleRuns.contains { $0.kind == .strong && $0.range == bold..<(bold + 4) })
        let italic = try #require(utf16Offset(of: "italic", in: one.text))
        #expect(one.styleRuns.contains { $0.kind == .emphasis && $0.range == italic..<(italic + 6) })
        // The second image record.
        let coverRecord = try #require(imageRecord(book.metadata.coverResource))
        #expect(one.attachments.map(\.resourceName) == ["image:\(coverRecord + 1)"])

        // The empty stretch between two page breaks joined the chapter after it.
        let two = chapters[3]
        #expect(two.title == "Chapter Two")
        #expect(two.text == "Chapter Two\nSecond chapter, first part.\nPart B starts here.")

        let toc = book.toc
        #expect(toc.map(\.title) == ["Contents", "Chapter One", "Chapter Two", "Part B"])
        #expect(toc.map(\.chapterIndex) == [1, 2, 3, 3])
        #expect(toc.map(\.level) == [0, 0, 0, 1])
        #expect(toc[0].utf16Offset == 0 && toc[1].utf16Offset == 0 && toc[2].utf16Offset == 0)
        #expect(toc[3].utf16Offset == utf16Offset(of: "Part B starts", in: two.text))
    }

    @Test func readsThePalmDOCBook() throws {
        let book = try openBook(Fixtures.mobi6)
        try checkStandardBook(book)
        #expect(book.metadata.title == "Fixture Title")
        #expect(book.metadata.author == "First Author, Second Author")
        #expect(book.metadata.language == "zh-CN")   // from the header's locale (0x804)
        #expect(book.metadata.identifier == "978-0-00-000000-0")
    }

    @Test func readsUncompressedAndHuffCDICBooks() throws {
        try checkStandardBook(try openBook(Fixtures.mobi6Uncompressed))
        try checkStandardBook(try openBook(Fixtures.mobi6Huff))
    }

    @Test(arguments: [0, 0x1, 0x2, 0x7])
    func stripsEveryKindOfTrailingEntry(flags: Int) throws {
        let data = MOBI6Fixture.section(options: TextRecordOptions(compression: .palmDOC, extraDataFlags: flags)).data()
        try checkStandardBook(try openBook(data))
    }

    @Test func imagesAndTheCoverAreTheirRecords() throws {
        let book = try openBook(Fixtures.mobi6)
        let cover = try book.resource(named: try #require(book.metadata.coverResource))
        #expect([UInt8](cover) == MOBI6Fixture.images[0])
        let coverRecord = try #require(imageRecord(book.metadata.coverResource))
        #expect([UInt8](try book.resource(named: "image:\(coverRecord + 1)")) == MOBI6Fixture.images[1])
        // The record after the images is no image, and text records are not handed out.
        #expect(throws: BookImportError.resourceNotFound("image:\(coverRecord + 2)")) {
            try book.resource(named: "image:\(coverRecord + 2)")
        }
        #expect(throws: BookImportError.self) { try book.resource(named: "image:1") }
        #expect(throws: BookImportError.self) { try book.resource(named: "flow:1") }
        #expect(throws: BookImportError.self) { try book.resource(named: "cover.jpg") }
        #expect(throws: BookImportError.chapterOutOfRange(4)) { try book.chapter(at: 4) }
        #expect(throws: BookImportError.chapterOutOfRange(-1)) { try book.chapter(at: -1) }
    }

    @Test func withoutAnNCXTheContentsPageGivesTheTableOfContents() throws {
        let book = try openBook(MOBI6Fixture.section(withNCX: false).data())
        let toc = book.toc
        #expect(toc.map(\.title) == ["Chapter One", "Chapter Two", "Part B"])
        #expect(toc.map(\.chapterIndex) == [2, 3, 3])
        #expect(toc.allSatisfy { $0.level == 0 })
        let two = try book.chapter(at: 3)
        #expect(toc[2].utf16Offset == utf16Offset(of: "Part B starts", in: two.text))
    }

    /// A guide target on the page break that opens the contents page still finds its links.
    @Test func aContentsTargetOnItsPageBreakStillGivesTheContents() throws {
        let template = MOBI6Fixture.template.replacingOccurrences(
            of: #"Cover"></p><mbp:pagebreak/>{{toc}}"#, with: #"Cover"></p>{{toc}}<mbp:pagebreak/>"#)
        #expect(template != MOBI6Fixture.template)
        let book = try openBook(MOBI6Fixture.section(template: template, withNCX: false).data())
        #expect(book.toc.map(\.title) == ["Chapter One", "Chapter Two", "Part B"])
        #expect(book.toc.map(\.chapterIndex) == [2, 3, 3])
    }

    @Test func withNeitherTheHeadingsGiveIt() throws {
        let template = MOBI6Fixture.template.replacingOccurrences(of: #"<reference type="toc""#, with: #"<reference type="text""#)
        let book = try openBook(MOBI6Fixture.section(template: template, withNCX: false).data())
        // The import converts every chapter first; then the headings are already known.
        _ = try allChapters(book)
        let toc = book.toc
        #expect(toc.map(\.title) == ["Contents", "Chapter One", "Chapter Two"])
        #expect(toc.map(\.level) == [0, 0, 1])
        #expect(toc.map(\.chapterIndex) == [1, 2, 3])
        // And without converting first.
        let fresh = try openBook(MOBI6Fixture.section(template: template, withNCX: false).data())
        #expect(fresh.toc == toc)
    }

    @Test func aBookWithoutPageBreaksIsCutWhereItsContentsPoint() throws {
        let template = MOBI6Fixture.template
            .replacingOccurrences(of: "<mbp:pagebreak/>", with: "")
            .replacingOccurrences(of: "<MBP:PAGEBREAK />", with: "")
            .replacingOccurrences(of: "<mbp:pagebreak></mbp:pagebreak>", with: "")
        let book = try openBook(MOBI6Fixture.section(template: template).data())
        let chapters = try allChapters(book)
        // Before the contents, at it, at chapter one, at chapter two, at part B.
        #expect(chapters.count == 5)
        #expect(chapters[0].text == "\u{FFFC}")
        #expect(chapters[1].text.hasPrefix("Contents"))
        #expect(chapters[2].text.hasPrefix("Chapter One"))
        #expect(chapters[4].text == "Part B starts here.")
        #expect(book.toc.map(\.chapterIndex) == [1, 2, 3, 4])
    }

    /// Front matter is decided by EPUB's rule: a short page near the start whose heading
    /// says it is a copyright page or maker's notes is skipped like the guide's pages.
    @Test func copyrightAndMakersNotesPagesAreFrontMatterAsInEPUB() throws {
        let template = MOBI6Fixture.template.replacingOccurrences(
            of: #"Cover"></p><mbp:pagebreak/>"#,
            with: #"Cover"></p><mbp:pagebreak/><h1>版权信息</h1><p>本书版权归作者所有。</p><mbp:pagebreak/><h1>制作说明</h1><p>本书由爱好者制作。</p><mbp:pagebreak/>"#)
        let book = try openBook(MOBI6Fixture.section(template: template, withNCX: false).data())
        let chapters = try allChapters(book)
        #expect(chapters.map(\.title).prefix(3) == ["", "版权信息", "制作说明"])
        #expect(chapters[1].isFrontMatter)
        #expect(chapters[2].isFrontMatter)
        #expect(chapters.first { $0.title == "Chapter One" }?.isFrontMatter == false)
    }

    /// Without page breaks the contents page ends at the first link far from the one before
    /// it: a note's link back into the text after it is no contents entry and cuts no chapter.
    @Test func withoutPageBreaksTheContentsEndAtALinkFarFromTheOneBefore() throws {
        let template = MOBI6Fixture.template
            .replacingOccurrences(of: "<mbp:pagebreak/>", with: "")
            .replacingOccurrences(of: "<MBP:PAGEBREAK />", with: "")
            .replacingOccurrences(of: "<mbp:pagebreak></mbp:pagebreak>", with: "")
            .replacingOccurrences(of: "<p>\(MOBI6Fixture.longParagraph)</p>", with: "<p>\(MOBI6Fixture.longParagraph)</p><p>{{back}}Back here.</p>")
            .replacingOccurrences(
                of: "<p>Second chapter, first part.</p>", with: "<p>Second chapter, first part.<a filepos=[[back]]>[1]</a></p>")
        let book = try openBook(MOBI6Fixture.section(template: template, withNCX: false).data())
        let chapters = try allChapters(book)
        #expect(book.toc.map(\.title) == ["Chapter One", "Chapter Two", "Part B"])
        // Cut at chapter one, chapter two and part B only.
        #expect(chapters.count == 4)
        #expect(chapters[1].text.hasPrefix("Chapter One"))
        #expect(chapters[1].text.hasSuffix("Back here."))
        #expect(book.toc.map(\.chapterIndex) == [1, 2, 3])
    }

    /// MOBI 6 text, read with the HTML parser, gets the book's own bold and italic from its
    /// `style` attributes and a browser's italic `cite` as KF8 and EPUB do; none in a heading.
    @Test func styleAttributesGiveTheBooksBoldAndItalic() throws {
        let template = """
            <html><head></head><body><h2 style="font-style: italic">Verse <span style="font-weight: bold">One</span></h2>\
            <p>A line <span style="font-weight: bold">set heavy</span> by the book, and <b>bold</b> by its element.</p>\
            <p>Plain prose follows, regular and upright, long enough to be most of what the chapter holds.</p>\
            <p>From <cite>A Named Work</cite>, <span style="font-style: oblique">leaning</span> at the end.</p>\
            <mbp:pagebreak/>{{two}}<h1>Second</h1><p>Fin.</p></body></html>
            """
        let toc = [FixtureTOCEntry(title: "Second", place: "two")]
        let book = try openBook(MOBI6Fixture.section(template: template, toc: toc).data())
        let one = try book.chapter(at: 0)
        #expect(one.text.hasPrefix("Verse One\nA line set heavy by the book, and bold by its element.\n"))
        #expect(one.texts(of: .bold) == ["set heavy"])
        #expect(one.texts(of: .italic) == ["A Named Work", "leaning"])
        #expect(one.texts(of: .strong) == ["bold"])
        #expect(!one.hasBoldOrItalicInAHeading)
    }

    @Test func readsWindows1252Text() throws {
        let template = """
            <html><head></head><body><h1>Caf\u{E9}</h1><p>\u{201C}Quoted\u{201D} \u{2014} na\u{EF}ve \u{20AC}5 \u{2026}</p>\
            <mbp:pagebreak/>{{two}}<h1>Second</h1><p>Fin.</p></body></html>
            """
        let toc = [FixtureTOCEntry(title: "Second", place: "two")]
        let data = MOBI6Fixture.section(template: template, toc: toc, encoding: 1252, encode: windows1252).data()
        let book = try openBook(data)
        let chapters = try allChapters(book)
        #expect(chapters.map(\.text) == ["Caf\u{E9}\n\u{201C}Quoted\u{201D} \u{2014} na\u{EF}ve \u{20AC}5 \u{2026}", "Second\nFin."])
        #expect(book.toc == [TOCEntry(title: "Second", level: 0, chapterIndex: 1, utf16Offset: 0)])
    }

    /// In Windows-1252, curly quotes and dashes are bytes 0x80...0xBF, the bytes UTF-8 uses
    /// to continue a character: an anchor in front of one stays there, out of the tag before.
    @Test(arguments: ["<mbp:pagebreak/>", ""])
    func windows1252AnchorsStayOutOfTags(pageBreak: String) throws {
        let template = """
            <html><head></head><body><h1>Caf\u{E9}</h1><p>First.</p>\(pageBreak)\
            <p>{{two}}\u{201C}Second\u{201D}</p><p>{{three}}\u{2014}Third.</p></body></html>
            """
        let toc = [FixtureTOCEntry(title: "Second", place: "two"), FixtureTOCEntry(title: "Third", place: "three")]
        let book = try openBook(MOBI6Fixture.section(template: template, toc: toc, encoding: 1252, encode: windows1252).data())
        let chapters = try allChapters(book)
        if pageBreak.isEmpty {
            // Cut where the table of contents points.
            #expect(chapters.map(\.text) == ["Caf\u{E9}\nFirst.", "\u{201C}Second\u{201D}", "\u{2014}Third."])
            #expect(book.toc.map(\.chapterIndex) == [1, 2])
            #expect(book.toc.map(\.utf16Offset) == [0, 0])
        } else {
            #expect(chapters.map(\.text) == ["Caf\u{E9}\nFirst.", "\u{201C}Second\u{201D}\n\u{2014}Third."])
            #expect(book.toc.map(\.chapterIndex) == [1, 1])
            #expect(book.toc.map(\.utf16Offset) == [0, utf16Offset(of: "\u{2014}Third", in: chapters[1].text)])
        }
    }

    /// MOBI 6 text is HTML, never XHTML: `filepos` links and presentational attributes are
    /// written unquoted. Read as XML, `<a filepos=0000000123>1</a>` is the text
    /// "0000000123>1" and what follows it is lost, which wins over the HTML reading where
    /// the first such tag is near the end of a chapter.
    @Test func unquotedAttributeValuesAreNotText() throws {
        let template = """
            <html><head></head><body>{{one}}<h1>One</h1><p>\(MOBI6Fixture.longParagraph)</p>\
            <p>The end of the chapter.<sup><a filepos=[[note]]>1</a></sup></p><p>{{note}}1. A note.</p><mbp:pagebreak/>\
            {{two}}<h1>Two</h1><p>\(MOBI6Fixture.longParagraph)</p>\
            <p align=center><font size=+1><a  filepos=[[one]] >Previous</a></font> | \
            <a filepos=[[two]]>Next</a></p></body></html>
            """
        let toc = [FixtureTOCEntry(title: "One", place: "one"), FixtureTOCEntry(title: "Two", place: "two")]
        let book = try openBook(MOBI6Fixture.section(template: template, toc: toc).data())
        let chapters = try allChapters(book)
        #expect(chapters.map(\.text) == [
            "One\n\(Self.longText)\nThe end of the chapter.1\n1. A note.",
            "Two\n\(Self.longText)\nPrevious | Next",
        ])
        #expect(chapters.map(\.title) == ["One", "Two"])
        #expect(book.toc.map(\.chapterIndex) == [0, 1])
    }

    /// As in an EPUB book, a chapter document of more than `EPUBArchive.maxDocumentSize`
    /// bytes is refused before it is parsed (parsing takes many times its size), and an
    /// image of more than `EPUBArchive.maxResourceSize` is not handed out.
    @Test func chaptersAndImagesHaveTheEPUBLimits() throws {
        // No page break and no table of contents: the whole text is one chapter.
        let size = EPUBArchive.maxDocumentSize + 1024
        let text = "<html><head></head><body><p>" + String(repeating: "a", count: size) + "</p></body></html>"
        var section = MOBI6Fixture.section(
            template: text, toc: [], withNCX: false,
            options: TextRecordOptions(compression: .none, recordSize: TextRecords.maxRecordOutput, extraDataFlags: 0))
        section.resources = []
        let book = try openBook(section.data())
        #expect(book.chapterCount == 1)
        #expect(throws: BookImportError.tooLong) { try book.chapter(at: 0) }
        #expect(book.toc.isEmpty)

        // The last record runs to the end of the file: make it an image larger than that.
        var data = Fixtures.mobi6
        let database = try PalmDatabase(data: data)
        let last = database.recordCount - 1
        let start = try #require(database.recordRange(last)).lowerBound
        data.replaceSubrange(start..<(start + 3), with: [0xFF, 0xD8, 0xFF])
        data.append(Data(count: EPUBArchive.maxResourceSize))
        let large = try openBook(data)
        #expect(throws: BookImportError.malformed("image record \(last) of \(EPUBArchive.maxResourceSize + 4) bytes")) {
            try large.resource(named: "image:\(last)")
        }
        #expect(throws: Never.self) { try large.resource(named: try #require(large.metadata.coverResource)) }
    }

    @Test func titleFallsBackToTheFullNameThenTheDatabaseName() throws {
        var section = MOBI6Fixture.section()
        section.header.exth.removeAll { $0.type == EXTHRecords.updatedTitle }
        #expect(try openBook(section.data()).metadata.title == "Fixture Full Name")
        section.header.fullName = ""
        #expect(try openBook(section.data(name: "Palm_Name")).metadata.title == "Palm Name")
        #expect(try openBook(section.data(name: "")).metadata.title == "Fallback")
    }

    @Test func theLanguageTagFollowsTheLocale() {
        #expect(MOBIMetadata.languageTag(locale: 0x0804) == "zh-CN")
        #expect(MOBIMetadata.languageTag(locale: 0x0404) == "zh-TW")
        #expect(MOBIMetadata.languageTag(locale: 0x0004) == "zh")
        #expect(MOBIMetadata.languageTag(locale: 0x0409) == "en")
        #expect(MOBIMetadata.languageTag(locale: 0x0011) == "ja")
        #expect(MOBIMetadata.languageTag(locale: 0) == nil)
    }

    @Test func chaptersConvertInParallel() async throws {
        let book = try openBook(Fixtures.mobi6)
        let expected = try allChapters(book).map(\.text)
        let fresh = try openBook(Fixtures.mobi6)
        let texts = try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for index in 0..<4 {
                group.addTask { (index, try fresh.chapter(at: index).text) }
            }
            var texts = [String](repeating: "", count: 4)
            for try await (index, text) in group { texts[index] = text }
            return texts
        }
        #expect(texts == expected)
    }
}
