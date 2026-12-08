import CoreModel
import Foundation
import Testing
import TXTImport
@testable import RichTextImport

@Suite struct HTMLBookTests {
    private func open(_ html: String, named name: String = "book.html") throws -> HTMLBook {
        let directory = try TemporaryDirectory()
        return try HTMLBook(url: directory.write(html, named: name))
    }

    private func page(title: String? = "A Book", head: String = "", lang: String = "en", body: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="\(lang)">
        <head><meta charset="utf-8">\(title.map { "<title>\($0)</title>" } ?? "")\(head)</head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    private func chapters(_ titles: [String], level: Int, paragraphs: Int = 2) -> String {
        titles.enumerated().map { index, title in
            "<h\(level) id=\"c\(index + 1)\">\(title)</h\(level)>\n"
                + (1...paragraphs).map { "<p>Paragraph \($0) of \(title), with <em>some</em> <b>words</b>.</p>" }.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    // MARK: Chapters

    @Test func splitsAtTheTopMostLevelThatRepeats() throws {
        let body = "<h1>The Long Road</h1>\n<p>By Jane Doe.</p>\n" + chapters(["Departure", "The River", "Home"], level: 2)
        let book = try open(page(title: nil, body: body))
        #expect(book.chapterCount == 4)
        #expect(book.toc.map(\.title) == ["", "Departure", "The River", "Home"])
        let front = try book.chapter(at: 0)
        #expect(front.text == "The Long Road\nBy Jane Doe.")
        #expect(front.isFrontMatter)
        let river = try book.chapter(at: 2)
        #expect(river.title == "The River")
        #expect(river.text.hasPrefix("The River\nParagraph 1 of The River"))
        // Runs re-based onto the chapter.
        #expect(river.texts(of: .heading(level: 2)) == ["The River"])
        #expect(river.texts(of: .emphasis) == ["some", "some"])
        #expect(river.texts(of: .strong) == ["words", "words"])
        // Anchors go with their text.
        #expect(book.anchors["c2"] == TextPosition(chapterIndex: 2, utf16Offset: 0))
        #expect(book.metadata.title == "The Long Road")
        try checkInvariants(book)
    }

    @Test func subheadingsGetEntriesInsideTheirChapters() throws {
        let body = """
            <h1>Part One</h1><p>Opening.</p><h2>Morning</h2><p>Text.</p><h2>Evening</h2><p>Text.</p>
            <h1>Part Two</h1><p>Opening.</p><h2>Night</h2><p>Text.</p>
            """
        let book = try open(page(body: body))
        #expect(book.chapterCount == 2)
        #expect(book.toc.map(\.title) == ["Part One", "Morning", "Evening", "Part Two", "Night"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 0, 1])
        let part = try book.chapter(at: 0)
        let morning = try #require(book.toc.first { $0.title == "Morning" })
        #expect(morning.chapterIndex == 0)
        #expect(part.text.utf16Range(of: "Morning")?.lowerBound == morning.utf16Offset)
    }

    @Test func aLoneHeadingAfterTheChaptersStartsOneToo() throws {
        let body = chapters(["One", "Two"], level: 2) + "<h1>Appendix</h1><p>Notes.</p>"
        let book = try open(page(body: body))
        #expect(book.toc.map(\.title) == ["One", "Two", "Appendix"])
    }

    @Test func aChapterNumberAndNameAsTwoHeadingsStartOneChapter() throws {
        let body = (1...3).map { "<h2 id=\"c\($0)\">Chapter \($0)</h2><h2>Title \($0)</h2><p>Text \($0).</p>" }.joined()
            + "<h2>The End</h2>"
        let book = try open(page(body: body))
        #expect(book.toc.map(\.title) == ["Chapter 1 Title 1", "Chapter 2 Title 2", "Chapter 3 Title 3", "The End"])
        #expect(book.toc.map(\.chapterIndex) == [0, 1, 2, 3])
        #expect(try book.chapter(at: 1).text == "Chapter 2\nTitle 2\nText 2.")
        #expect(book.anchors["c2"] == TextPosition(chapterIndex: 1, utf16Offset: 0))
        // A heading set on two lines is titled by both.
        let twoLines = try open(page(body: "<h2>Chapter 1<br/>Departure</h2><p>Text.</p><h2>Chapter 2<br/>Home</h2><p>Text.</p>"))
        #expect(twoLines.toc.map(\.title) == ["Chapter 1 Departure", "Chapter 2 Home"])
        try checkInvariants(book)
    }

    @Test func chapterHeadingsDoNotNameTheBook() throws {
        let book = try open(page(title: nil, body: chapters(["Chapter 1", "Chapter 2"], level: 1)), named: "my-novel.html")
        #expect(book.metadata.title == "my-novel")
    }

    @Test func withoutHeadingsTheChapterRulesDecide() throws {
        let body = """
            <p>目录</p><p>第一章 风起</p><p>第二章 远行</p><p>第三章 归来</p>
            <p>第一章 风起</p><p>夜色深沉。</p>
            <p>第二章 远行</p><p>第二天清晨。</p>
            <p>第三章 归来</p><p>他回来了。</p>
            """
        let book = try open(page(lang: "zh-CN", body: body))
        #expect(book.toc.map(\.title) == ["", "第一章 风起", "第二章 远行", "第三章 归来"])
        let contents = try book.chapter(at: 0)
        #expect(contents.isFrontMatter)
        #expect(contents.text == "目录\n第一章 风起\n第二章 远行\n第三章 归来")
        let first = try book.chapter(at: 1)
        #expect(first.text == "第一章 风起\n夜色深沉。")
        #expect(first.texts(of: .heading(level: 1)) == ["第一章 风起"])
        #expect(book.metadata.language == "zh-CN")
    }

    /// The first volume heading right after a contents list opens its volume, not the list.
    @Test func theFirstVolumeAfterAContentsListKeepsItsEntry() throws {
        let body = """
            <p>目录</p><p>第一章 起</p><p>第二章 承</p><p>第三章 转</p>
            <p>第一卷 风起</p><p>第一章 起</p><p>正文一。</p><p>第二章 承</p><p>正文二。</p>
            <p>第二卷 云涌</p><p>第三章 转</p><p>正文三。</p>
            """
        let book = try open(page(lang: "zh-CN", body: body))
        #expect(book.toc.map(\.title) == ["", "第一卷 风起", "第一章 起", "第二章 承", "第二卷 云涌", "第三章 转"])
        #expect(book.toc.map(\.level) == [0, 0, 1, 1, 0, 1])
        #expect(try book.chapter(at: 0).text == "目录\n第一章 起\n第二章 承\n第三章 转")
    }

    @Test func withoutHeadingsOrRulesItIsOneChapterOrParts() throws {
        let short = try open(page(body: "<p>Just a note.</p><p>Nothing more.</p>"))
        #expect(short.chapterCount == 1)
        #expect(short.toc == [TOCEntry(title: "", chapterIndex: 0)])
        #expect(try short.chapter(at: 0).isFrontMatter == false)

        let paragraphs = Sample.paragraphs(totalLength: 26_000, seed: 3).map { "<p>\($0)</p>" }.joined()
        let long = try open(page(body: paragraphs))
        #expect(long.chapterCount > 3)
        #expect(try long.allChapters().allSatisfy { $0.text.utf16.count <= 6_400 })
        try checkInvariants(long)
    }

    // MARK: Images

    @Test func dataURIImagesBecomeResources() throws {
        let uri = Sample.pngDataURI
        let body = """
            <h2>One</h2><p>Before <img src="\(uri)" alt="A dot"/> after.</p><img src="images/missing.png" alt="gone"/>
            <h2>Two</h2><p><img src="\(uri)"/></p><p><img src="data:image/png;base64,!!!!"/><img src="data:text/plain,hello"/></p>
            """
        let book = try open(page(body: body))
        let one = try book.chapter(at: 0)
        #expect(one.text == "One\nBefore \u{FFFC} after.")
        #expect(one.attachments == [ChapterContent.Attachment(utf16Offset: 11, resourceName: "image-1.png", altText: "A dot")])
        let two = try book.chapter(at: 1)
        #expect(two.attachments.map(\.resourceName) == ["image-1.png"])
        #expect(try book.resource(named: "image-1.png") == Sample.png)
        #expect(throws: BookImportError.resourceNotFound("images/missing.png")) { try book.resource(named: "images/missing.png") }
        try checkInvariants(book)
    }

    @Test func aPictureHeadingIsNamedByTheTextAfterIt() throws {
        let body = """
            <h2><img src="\(Sample.pngDataURI)"/></h2><p>The first chapter opens here.</p>
            <h2><img src="\(Sample.pngDataURI)"/></h2><p>The second chapter opens here.</p>
            """
        let book = try open(page(body: body))
        #expect(book.toc.map(\.title) == ["The first chapter opens here.", "The second chapter opens here."])
        #expect(TXTBook.continuations(chapterCount: book.chapterCount, toc: book.toc) == [false, false])
    }

    // MARK: Metadata

    @Test func metadata() throws {
        let book = try open(page(
            title: "The &amp; Title", head: #"<meta name="author" content="Jane &amp; John"/>"#, lang: "fr",
            body: "<h1>Heading</h1><p>Text.</p>"))
        #expect(book.metadata.title == "The & Title")
        #expect(book.metadata.author == "Jane & John")
        #expect(book.metadata.language == "fr")

        let xhtml = """
            <?xml version="1.0" encoding="utf-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="de"><head><title></title></head>
            <body><h1>Erstes Kapitel</h1><p>Text.</p></body></html>
            """
        let second = try open(xhtml, named: "kapitel.xhtml")
        #expect(second.metadata.title == "Erstes Kapitel")
        #expect(second.metadata.language == "de")

        let third = try open(page(title: nil, body: "<p>Text only.</p>"), named: "Notes.htm")
        #expect(third.metadata.title == "Notes")
        #expect(third.metadata.author == nil)
    }

    @Test func legacyChineseEncodingByMetaCharset() throws {
        let html = """
            <html><head><meta http-equiv="Content-Type" content="text/html; charset=gbk"><title>山海行</title>
            <meta name="author" content="青衫客"></head><body><h2>第一章</h2><p>夜色深沉。</p><h2>第二章</h2><p>远行。</p></body></html>
            """
        let directory = try TemporaryDirectory()
        let data = try #require(html.data(using: TXTEncoding.gb18030))
        let book = try HTMLBook(url: directory.write(data, named: "gbk.html"))
        #expect(book.metadata.title == "山海行")
        #expect(book.metadata.author == "青衫客")
        #expect(try book.fullText() == "第一章\n夜色深沉。\n第二章\n远行。")
    }

    @Test func legacyEncodingsReadTheTitleAsTheText() throws {
        // Shift_JIS named only by the XML declaration.
        let japanese = #"<?xml version="1.0" encoding="Shift_JIS"?><html xmlns="http://www.w3.org/1999/xhtml"><head>"#
            + #"<title>吾輩は猫である</title><meta name="author" content="夏目漱石"/></head><body><p>吾輩は猫である。名前はまだ無い。</p></body></html>"#
        // Big5 declared nowhere.
        let chinese = #"<html><head><title>山海行之許功蓋</title><meta name="author" content="青衫客"></head><body>"#
            + #"<h2>第一章 許功蓋</h2><p>夜色深沉，少年站在山頂之上。</p><h2>第二章 遠行</h2><p>第二天清晨，他背起行囊。</p></body></html>"#
        let directory = try TemporaryDirectory()
        let shiftJIS = try HTMLBook(url: directory.write(try #require(japanese.data(using: .shiftJIS)), named: "neko.xhtml"))
        #expect(try shiftJIS.fullText() == "吾輩は猫である。名前はまだ無い。")
        #expect(shiftJIS.metadata.title == "吾輩は猫である")
        #expect(shiftJIS.metadata.author == "夏目漱石")
        let big5 = try HTMLBook(url: directory.write(try #require(chinese.data(using: TextEncodings.big5)), named: "big5.html"))
        #expect(big5.toc.map(\.title) == ["第一章 許功蓋", "第二章 遠行"])
        #expect(big5.metadata.title == "山海行之許功蓋")
        #expect(big5.metadata.author == "青衫客")
    }

    /// UTF-8 with one damaged byte in the head stays UTF-8 for the title as for the text
    /// (the converter's repair), not GB18030.
    @Test func aDamagedUTF8ByteDoesNotGarbleTheTitle() throws {
        let html = #"<html><head><meta charset="utf-8"><title>山海行</title><meta name="author" content="青衫客">"#
            + "<meta name=\"x\" content=\"\u{1}\"></head><body><h2>第一章</h2><p>夜色深沉。</p><h2>第二章</h2><p>远行。</p></body></html>"
        var data = Data(html.utf8)
        let mark = try #require(data.firstIndex(of: 0x01))
        data[mark] = 0xFF
        let directory = try TemporaryDirectory()
        let book = try HTMLBook(url: directory.write(data, named: "damaged.html"))
        #expect(book.metadata.title == "山海行")
        #expect(book.metadata.author == "青衫客")
        #expect(try book.fullText() == "第一章\n夜色深沉。\n第二章\n远行。")
    }

    @Test func styleElementsAndScriptsAreNoText() throws {
        let book = try open(page(
            head: "<style>p { color: #333; font-size: 1.1em } .red { color: red }</style><script>var x = 1;</script>",
            body: #"<p>Plain <span class="red">red</span> text.</p>"#))
        #expect(try book.fullText() == "Plain red text.")
        try checkInvariants(book)
    }

    /// The book's own bold and italic come through the EPUB converter, and leave the
    /// paragraphs that the chapter rules make headings.
    @Test func theBooksBoldAndItalic() throws {
        let css = "<style>.title { font-weight: bold; font-style: italic } .b { font-weight: 700 } .i { font-style: oblique }</style>"
        let body = """
            <p class="title">第一章 风起</p><p>夜色深沉，<span class="b">灯火</span>未熄，<span class="i">风声</span>渐起。</p>
            <p class="title">第二章 远行</p><p>第二天清晨，他<b>出发</b>了，没有回头。</p>
            """
        let book = try open(page(head: css, lang: "zh-CN", body: body))
        #expect(book.toc.map(\.title) == ["第一章 风起", "第二章 远行"])
        let first = try book.chapter(at: 0)
        #expect(first.texts(of: .heading(level: 1)) == ["第一章 风起"])
        #expect(first.texts(of: .bold) == ["灯火"])
        #expect(first.texts(of: .italic) == ["风声"])
        let second = try book.chapter(at: 1)
        #expect(second.texts(of: .strong) == ["出发"])
        #expect(!second.styleRuns.contains { $0.kind == .bold || $0.kind == .italic })
        try checkInvariants(book)
    }

    @Test func refusals() throws {
        #expect(throws: BookImportError.noText) { try open(page(body: "<p>   </p>")) }
        #expect(throws: BookImportError.unreadable) {
            try HTMLBook(url: FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID()).html"))
        }
        let book = try open(page(body: "<p>Text.</p>"))
        #expect(throws: BookImportError.chapterOutOfRange(-1)) { try book.chapter(at: -1) }
    }

    // MARK: Sniffing

    @Test(arguments: [
        "<!DOCTYPE html><html><body>x</body></html>",
        "<!doctype HTML>\n<title>x</title>",
        "  \n<!-- saved page -->\n<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.1//EN\" \"http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd\">",
        "<html>\n<head><title>x</title></head>",
        "<HTML lang=en dir='ltr' xmlns=\"http://www.w3.org/1999/xhtml\">\n  <body>",
        "<html>",
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><head>",
        "<?xml version=\"1.0\"?><?xml-stylesheet href=\"a.css\"?><!-- c --><!DOCTYPE html><html>",
    ])
    func recognizesHTML(_ head: String) {
        #expect(HTMLBook.matches(head: Data(head.utf8)))
    }

    @Test(arguments: [
        "<html is mentioned in the first line of this text file",
        "<html> is the root element of every page, as chapter 1 explains.",
        "<html lang=en> and other tags",
        "HTML is a markup language. <html>",
        "<!DOCTYPE svg><svg/>",
        "<!DOCTYPE htmlx>",
        "<!-- a comment that never ends <html>",
        "<?xml version=\"1.0\"?><package xmlns=\"http://www.idpf.org/2007/opf\">",
        "<htmlfoo>",
        "<head><title>x</title></head>",
        "",
        "{\\rtf1 <html>}",
    ])
    func refusesWhatIsNotHTML(_ head: String) {
        #expect(!HTMLBook.matches(head: Data(head.utf8)))
    }

    @Test func recognizesHTMLAfterAByteOrderMark() throws {
        let html = "<!DOCTYPE html><html><body>x</body></html>"
        #expect(HTMLBook.matches(head: Data([0xEF, 0xBB, 0xBF]) + Data(html.utf8)))
        let utf16 = try #require(html.data(using: .utf16LittleEndian))
        #expect(HTMLBook.matches(head: Data([0xFF, 0xFE]) + utf16))
        let utf16BE = try #require(html.data(using: .utf16BigEndian))
        #expect(HTMLBook.matches(head: Data([0xFE, 0xFF]) + utf16BE))
    }
}
