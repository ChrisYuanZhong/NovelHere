import CoreModel
import Foundation
import Testing
@testable import MOBIImport

@Suite struct KF8BookTests {
    private func checkStandardBook(_ book: MOBIBook) throws {
        #expect(book.isKF8)
        #expect(book.chapterCount == 4)
        let chapters = try allChapters(book)
        let cover = chapters[0]
        #expect(cover.text == "\u{FFFC}")
        #expect(cover.isFrontMatter)
        #expect(cover.attachments.map(\.resourceName) == [book.metadata.coverResource])

        #expect(chapters[1].title == "Contents")
        #expect(chapters[1].text == "Contents\nChapter One\nChapter Two\nPart B")
        #expect(chapters[1].isFrontMatter)   // the guide's contents page, and short

        // Every part put back together from its skeleton and many small fragments.
        let one = chapters[2]
        #expect(one.title == "Chapter One")
        #expect(one.text == "Chapter One\nThe first chapter has bold and emphasis.\n\u{FFFC}\n\(MOBI6BookTests.longText)")
        #expect(!one.isFrontMatter)
        #expect(one.styleRuns.contains { $0.kind == .heading(level: 1) && $0.range == 0..<11 })
        let coverRecord = try #require(imageRecord(book.metadata.coverResource))
        #expect(one.attachments.map(\.resourceName) == ["image:\(coverRecord + 1)"])

        let two = chapters[3]
        #expect(two.text == "Chapter Two\nSecond chapter, first part.\nPart B starts here.")

        let toc = book.toc
        #expect(toc.map(\.title) == ["Contents", "Chapter One", "Chapter Two", "Part B"])
        #expect(toc.map(\.chapterIndex) == [1, 2, 3, 3])
        #expect(toc.map(\.level) == [0, 0, 0, 1])
        #expect(toc[0].utf16Offset == 0 && toc[1].utf16Offset == 0 && toc[2].utf16Offset == 0)
        #expect(toc[3].utf16Offset == utf16Offset(of: "Part B starts", in: two.text))
    }

    @Test func readsTheKF8Book() throws {
        let book = try openBook(Fixtures.kf8)
        try checkStandardBook(book)
        #expect(book.metadata.title == "KF8 Fixture")
        #expect(book.metadata.author == "KF8 Author")
        #expect(book.metadata.language == "zh-CN")
        #expect(book.metadata.identifier == "B000FIXTURE")
    }

    @Test(arguments: [1, 7, 48, 100_000])
    func anyFragmentSizeReassemblesTheSameBook(fragmentSize: Int) throws {
        try checkStandardBook(try openBook(KF8Fixture.section(fragmentSize: fragmentSize).data()))
    }

    @Test func uncompressedAndHuffCDICTextReadToo() throws {
        let none = KF8Fixture.section(options: TextRecordOptions(compression: .none, extraDataFlags: 0x1))
        try checkStandardBook(try openBook(none.data()))
        let huff = KF8Fixture.section(options: TextRecordOptions(compression: .huffCDIC, extraDataFlags: 0x3))
        try checkStandardBook(try openBook(huff.data()))
    }

    @Test func withoutAnNCXTheGuidesContentsPageGivesTheTableOfContents() throws {
        let book = try openBook(KF8Fixture.section(withNCX: false).data())
        let toc = book.toc
        #expect(toc.map(\.title) == ["Chapter One", "Chapter Two", "Part B"])
        #expect(toc.map(\.chapterIndex) == [2, 3, 3])
        let two = try book.chapter(at: 3)
        #expect(toc[2].utf16Offset == utf16Offset(of: "Part B starts", in: two.text))
    }

    @Test func withNeitherTheHeadingsGiveIt() throws {
        let book = try openBook(KF8Fixture.section(withNCX: false, withGuide: false).data())
        #expect(book.toc.map(\.title) == ["Contents", "Chapter One", "Chapter Two"])
        #expect(book.toc.map(\.level) == [0, 0, 1])
        #expect(try !book.chapter(at: 1).isFrontMatter)   // no guide says what it is
    }

    @Test func stylesheetsAndImagesAreResources() throws {
        let book = try openBook(Fixtures.kf8)
        #expect(try book.resource(named: "flow:1") == Data(KF8Fixture.css.utf8))
        #expect(throws: BookImportError.self) { try book.resource(named: "flow:0") }
        #expect(throws: BookImportError.self) { try book.resource(named: "flow:2") }
        let coverRecord = try #require(imageRecord(book.metadata.coverResource))
        #expect([UInt8](try book.resource(named: "image:\(coverRecord)")) == MOBI6Fixture.images[0])
        #expect([UInt8](try book.resource(named: "image:\(coverRecord + 1)")) == MOBI6Fixture.images[1])
        // The FDST after the images is no image.
        #expect(throws: BookImportError.self) { try book.resource(named: "image:\(coverRecord + 2)") }
    }

    /// The stylesheet flow's weights and slants are the book's own bold and italic (decision
    /// 70), through the converter EPUB chapters go through; none in a heading, and `<b>` and
    /// `<em>` stay the elements' strong and emphasis.
    @Test func theStylesheetsBoldAndItalicAreTheBooks() throws {
        let css = KF8Fixture.css + """
             .calibre4 { font-weight: bold } .calibre5 { font-style: italic }
            .calibre6 { font-weight: bold; font-style: italic }
            """
        var parts = KF8Fixture.parts
        parts[3] = """
            <h2 class="calibre6">{{two}}Chapter Two</h2><p>Second chapter, <span class="calibre4">first</span> part.</p>\
            <p>{{twoB}}Part B <span class="calibre5">starts</span> here.</p>
            """
        let book = try openBook(KF8Fixture.section(parts: parts, css: css).data())
        let two = try book.chapter(at: 3)
        #expect(two.text == "Chapter Two\nSecond chapter, first part.\nPart B starts here.")
        #expect(two.texts(of: .bold) == ["first"])
        #expect(two.texts(of: .italic) == ["starts"])
        #expect(!two.hasBoldOrItalicInAHeading)
        let one = try book.chapter(at: 2)
        #expect(one.texts(of: .strong) == ["bold"])
        #expect(one.texts(of: .emphasis) == ["emphasis"])
        #expect(!one.styleRuns.contains { $0.kind == .bold || $0.kind == .italic })
    }

    @Test func aWrongFragmentNumberThatLeavesThePartIsOverruledByThePosition() throws {
        let layout = KF8Fixture.layout(parts: KF8Fixture.parts, fragmentSize: 48)
        let kf8Layout = try Self.readLayout(of: Fixtures.kf8)
        let two = try #require(layout.places["two"])
        // Chapter Two's entry names fragment 1 (in the contents part), as some books do for
        // entries that open a part; its position (tag 1) is right.
        let wrong = NCXEntry(title: "Two", level: 0, position: two, fragment: .init(number: 1, offset: 0))
        #expect(KF8Chapters.position(of: wrong, in: kf8Layout) == two)
        // A fragment in the same part is more precise than the position, and kept.
        let place = layout.fragment(at: two + 5)
        let precise = NCXEntry(title: "Two", level: 0, position: two, fragment: .init(number: place.number, offset: place.offset))
        #expect(KF8Chapters.position(of: precise, in: kf8Layout) == two + 5)
        // Either alone.
        #expect(KF8Chapters.position(of: NCXEntry(title: "", level: 0, position: two), in: kf8Layout) == two)
        let fragmentOnly = NCXEntry(title: "", level: 0, fragment: .init(number: place.number, offset: place.offset))
        #expect(KF8Chapters.position(of: fragmentOnly, in: kf8Layout) == two + 5)
    }

    static func readLayout(of data: Data) throws -> KF8Layout {
        let database = try PalmDatabase(data: data)
        let header = try MOBIHeader(record: try #require(database.record(0)))
        return try KF8Layout(
            skeletons: try MOBIIndex(database: database, firstRecord: try #require(header.skeletonIndex), encoding: .utf8),
            fragments: try MOBIIndex(database: database, firstRecord: try #require(header.fragmentIndex), encoding: .utf8),
            flowLength: header.textLength)
    }
}

@Suite struct MOBICombinedFileTests {
    @Test func readsTheKF8HalfWithTheSharedImages() throws {
        let book = try openBook(Fixtures.combined)
        #expect(book.isKF8)
        #expect(book.chapterCount == 4)
        let chapters = try allChapters(book)
        #expect(chapters[2].title == "Chapter One")
        // The images are the MOBI 6 half's records, which kindle:embed counts from.
        let cover = try book.resource(named: try #require(book.metadata.coverResource))
        #expect([UInt8](cover) == MOBI6Fixture.images[0])
        #expect(chapters[0].attachments.map(\.resourceName) == [book.metadata.coverResource])
        let coverRecord = try #require(imageRecord(book.metadata.coverResource))
        #expect(chapters[2].attachments.map(\.resourceName) == ["image:\(coverRecord + 1)"])
        // The KF8 header's own metadata, the MOBI 6 one's for what it lacks.
        #expect(book.metadata.author == "KF8 Author")
        #expect(book.toc.count == 4)
    }

    @Test func findsTheKF8HalfByItsBoundaryRecordAlone() throws {
        let data = SectionWriter.combined(mobi6: MOBI6Fixture.section(), kf8: Fixtures.kf8Half(), declaresBoundary: false)
        #expect(try openBook(data).isKF8)
    }

    @Test func theMOBI6HalfReadsToo() throws {
        let book = try openBook(Fixtures.combined, preferKF8: false)
        #expect(!book.isKF8)
        #expect(book.chapterCount == 4)
        #expect(try book.chapter(at: 2).title == "Chapter One")
        #expect(book.metadata.title == "Fixture Title")
    }

    @Test func aDamagedKF8HalfLeavesTheMOBI6Book() throws {
        var kf8 = Fixtures.kf8Half()
        // A skeleton index that is no index.
        kf8.indexes = kf8.indexes.map { index in
            guard index.kind == .skeleton else { return index }
            var writer = index.writer
            writer.tags = []
            return (index.kind, writer)
        }
        let book = try openBook(SectionWriter.combined(mobi6: MOBI6Fixture.section(), kf8: kf8))
        #expect(!book.isKF8)
        #expect(book.chapterCount == 4)
    }
}
