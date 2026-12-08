import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// An EPUB 2 book with a nested NCX and awkward entry names.
enum EPUB2Fixture {
    /// 150 characters of '*' and ':' (plus prefix and extension), like the names some producers generate.
    static let longName = "_" + String(repeating: "*:::**:*:*", count: 15) + ".xhtml"
    static let starName = "_*:*::**.xhtml"
    static let encodedName = "_**:x y.xhtml"
    static let imageName = "_*:c*.jpg"

    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4])
    static let webp = Data("RIFF".utf8) + Data([4, 0, 0, 0]) + Data("WEBPVP8 ".utf8)

    static let opf = """
        <?xml version="1.0" encoding="utf-8"?>
        <package version="2.0" unique-identifier="book-id" xmlns="http://www.idpf.org/2007/opf">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
            <dc:identifier opf:scheme="ISBN">9780000000000</dc:identifier>
            <dc:language>zh-CN</dc:language>
            <dc:title>  测试之书\n  </dc:title>
            <dc:contributor opf:role="cre">Some Tool</dc:contributor>
            <dc:creator opf:role="ill">画师</dc:creator>
            <dc:creator opf:role="aut">作者甲</dc:creator>
            <dc:identifier opf:scheme="UUID" id="book-id">urn:uuid:1234</dc:identifier>
            <meta name="cover" content="cover-img"/>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="notes" href="Text/notes.xhtml" media-type="application/xhtml+xml"/>
            <item id="vol1" href="Text/vol%201.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch1" href="Text/\(starName)" media-type="application/xhtml+xml"/>
            <item id="ch2" href="Text/_%2A%2A%3Ax%20y.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch3" href="./Text/../Text/\(longName)" media-type="application/xhtml+xml"/>
            <item id="extra" href="Text/extra.xhtml" media-type="application/xhtml+xml"/>
            <item id="bare" href="Text/bare.xhtml" media-type="application/xhtml+xml"/>
            <item id="gone" href="Text/gone.xhtml" media-type="application/xhtml+xml"/>
            <item id="cover-img" href="Images/\(imageName)" media-type="image/jpeg"/>
            <item id="pic" href="Images/pic.webp" media-type="image/webp"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="cover" linear="no"/>
            <itemref idref="notes"/>
            <itemref idref="vol1"/>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
            <itemref idref="ch3"/>
            <itemref idref="gone"/>
            <itemref idref="extra"/>
            <itemref idref="bare"/>
          </spine>
          <guide>
            <reference type="cover" title="封面" href="Text/cover.xhtml"/>
          </guide>
        </package>
        """

    static let ncx = """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN" "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">
        <ncx version="2005-1" xmlns="http://www.daisy.org/z3986/2005/ncx/">
          <head><meta name="dtb:depth" content="3"/></head>
          <docTitle><text>测试之书</text></docTitle>
          <navMap>
            <navPoint id="n1" playOrder="1"><navLabel><text>封面</text></navLabel><content src="Text/cover.xhtml"/></navPoint>
            <navPoint id="n2" playOrder="2"><navLabel><text>制作说明</text></navLabel><content src="Text/notes.xhtml"/></navPoint>
            <navPoint id="n3" playOrder="3">
              <navLabel><text>第一卷 《开端》</text></navLabel><content src="Text/vol%201.xhtml"/>
              <navPoint id="n4" playOrder="4">
                <navLabel><text>第1章
                    起点</text></navLabel><content src="Text/\(starName)"/>
                <navPoint id="n5" playOrder="5"><navLabel><text>第一节</text></navLabel><content src="Text/\(starName)#s1"/></navPoint>
                <navPoint id="n6" playOrder="6"><navLabel><text>第二节</text></navLabel><content src="Text/\(starName)#s2"/></navPoint>
                <navPoint id="n7" playOrder="7"><navLabel><text>不存在的锚点</text></navLabel><content src="Text/\(starName)#nowhere"/></navPoint>
              </navPoint>
              <navPoint id="n8" playOrder="8"><navLabel><text>第2章 途中</text></navLabel><content src="Text/_%2A%2A%3Ax%20y.xhtml#%E4%B8%AD"/></navPoint>
              <navPoint id="n9" playOrder="9"><navLabel><text>第3章 终点</text></navLabel><content src="Text/\(longName)"/></navPoint>
            </navPoint>
            <navPoint id="n10" playOrder="10"><navLabel><text>外部</text></navLabel><content src="http://example.com/a.xhtml"/></navPoint>
          </navMap>
        </ncx>
        """

    static func builder() -> EPUBBuilder {
        var builder = EPUBBuilder()
        builder.add("OEBPS/content.opf", opf)
        builder.add("OEBPS/toc.ncx", ncx)
        builder.add("OEBPS/Text/cover.xhtml", xhtml(title: "Cover", body: """
            <div><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
              <image xlink:href="../Images/\(imageName)"/></svg></div>
            """))
        builder.add("OEBPS/Text/notes.xhtml", xhtml(body: "<h2>制作说明</h2><p>本书由测试工具制作，仅供测试。</p>"))
        builder.add("OEBPS/Text/vol 1.xhtml", xhtml(body: "<h1>第一卷</h1><p><img src='../Images/pic.webp' alt='卷首图'/></p>"))
        builder.add("OEBPS/Text/\(starName)", xhtml(body: """
            <h2>第1章 起点</h2>
            <p>开头的一段。</p>
            <h3 id="s1">第一节</h3><p>第一节的内容。</p>
            <p>过渡。<a id="s2"/>第二节从这里开始。</p>
            """))
        builder.add("OEBPS/Text/\(encodedName)", xhtml(body: "<p>前半。</p><p id='中'>后半。</p>"))
        builder.add("OEBPS/Text/\(longName)", xhtml(body: "<p>长名字的一章。</p><p><img src='../Images/_%2A%3Ac%2A.jpg'/></p>"))
        builder.add("OEBPS/Text/extra.xhtml", xhtml(title: "Ignored Title", body: "<p>开场白。</p><h2>番外 <em>雨夜</em></h2><p>正文。</p>"))
        builder.add("OEBPS/Text/bare.xhtml", xhtml(title: "Doc Title", body: "<p>没有标题元素的一页，只有这一段普通的文字。</p>"))
        builder.add("OEBPS/Images/\(imageName)", data: jpeg)
        builder.add("OEBPS/Images/pic.webp", data: webp)
        return builder
    }
}

@Suite struct EPUB2Tests {
    let book: EPUBBook

    init() throws {
        book = try EPUB2Fixture.builder().open()
    }

    @Test func metadata() {
        #expect(book.metadata == BookMetadata(
            title: "测试之书",
            author: "作者甲",
            language: "zh-CN",
            identifier: "urn:uuid:1234",
            coverResource: "OEBPS/Images/\(EPUB2Fixture.imageName)"
        ))
        #expect(!book.isFixedLayout)
    }

    @Test func spineKeepsOrderAndDropsMissingFiles() throws {
        // "gone" is in the manifest and spine but not in the archive.
        #expect(book.chapterCount == 8)
        #expect(try (0..<8).map { try book.chapter(at: $0).title } == [
            "封面", "制作说明", "第一卷 《开端》", "第1章 起点", "第2章 途中", "第3章 终点", "番外 雨夜", "Doc Title",
        ])
    }

    @Test func nestedNCXGivesLevelsAndAnchorOffsets() throws {
        let chapter1 = try book.chapter(at: 3).text
        let section1 = try #require(chapter1.utf16Range(of: "第一节")).lowerBound
        let section2 = try #require(chapter1.utf16Range(of: "第二节从这里开始")).lowerBound
        let middle = try #require(try book.chapter(at: 4).text.utf16Range(of: "后半")).lowerBound
        #expect(section1 > 0 && section2 > section1 && middle > 0)

        #expect(book.toc == [
            TOCEntry(title: "封面", level: 0, chapterIndex: 0),
            TOCEntry(title: "制作说明", level: 0, chapterIndex: 1),
            TOCEntry(title: "第一卷 《开端》", level: 0, chapterIndex: 2),
            TOCEntry(title: "第1章 起点", level: 1, chapterIndex: 3),
            TOCEntry(title: "第一节", level: 2, chapterIndex: 3, utf16Offset: section1),
            TOCEntry(title: "第二节", level: 2, chapterIndex: 3, utf16Offset: section2),
            TOCEntry(title: "不存在的锚点", level: 2, chapterIndex: 3, utf16Offset: 0),
            TOCEntry(title: "第2章 途中", level: 1, chapterIndex: 4, utf16Offset: middle),
            TOCEntry(title: "第3章 终点", level: 1, chapterIndex: 5),
        ])
        // Cached result is identical.
        #expect(book.toc == book.toc)
    }

    @Test func oddEntryNamesAndPercentEncodedHrefsResolve() throws {
        #expect(EPUB2Fixture.longName.count > 150)
        #expect(try book.chapter(at: 2).text == "第一卷\n\u{FFFC}")
        #expect(try book.chapter(at: 3).text.hasPrefix("第1章 起点\n开头的一段。"))
        #expect(try book.chapter(at: 4).text == "前半。\n后半。")
        #expect(try book.chapter(at: 5).text == "长名字的一章。\n\u{FFFC}")
    }

    @Test func imagesResolveToEntryNamesAndRawBytes() throws {
        let volume = try book.chapter(at: 2)
        #expect(volume.attachments == [.init(utf16Offset: 4, resourceName: "OEBPS/Images/pic.webp", altText: "卷首图")])
        #expect(try book.resource(named: "OEBPS/Images/pic.webp") == EPUB2Fixture.webp)

        // Percent-encoded src pointing at a name with '*' and ':'.
        let last = try book.chapter(at: 5)
        #expect(last.attachments.map(\.resourceName) == ["OEBPS/Images/\(EPUB2Fixture.imageName)"])
        #expect(try book.resource(named: last.attachments[0].resourceName) == EPUB2Fixture.jpeg)
        #expect(try book.resource(named: try #require(book.metadata.coverResource)) == EPUB2Fixture.jpeg)
    }

    @Test func frontMatterFlags() throws {
        // Cover: linear="no", named by the guide, image only. Notes: keyword title, short, near the start.
        #expect(try (0..<8).map { try book.chapter(at: $0).isFrontMatter } == [true, true, false, false, false, false, false, false])
        let cover = try book.chapter(at: 0)
        #expect(cover.text == "\u{FFFC}")
        #expect(cover.attachments.map(\.resourceName) == [book.metadata.coverResource])
    }

    @Test func headingRunsInARealChapter() throws {
        let chapter = try book.chapter(at: 6)
        #expect(chapter.text == "开场白。\n番外 雨夜\n正文。")
        #expect(chapter.styleRuns == [
            .init(range: 5..<10, kind: .heading(level: 2)),
            .init(range: 8..<10, kind: .emphasis),
        ])
    }

    @Test func errorsForBadIndicesAndNames() {
        #expect(throws: BookImportError.chapterOutOfRange(8)) { try book.chapter(at: 8) }
        #expect(throws: BookImportError.chapterOutOfRange(-1)) { try book.chapter(at: -1) }
        #expect(throws: BookImportError.resourceNotFound("OEBPS/Images/none.png")) {
            try book.resource(named: "OEBPS/Images/none.png")
        }
    }

    @Test func chaptersCanBeParsedConcurrently() async throws {
        let book = book
        let expected = try (0..<book.chapterCount).map { try book.chapter(at: $0) }
        try await withThrowingTaskGroup(of: (Int, ChapterContent).self) { group in
            for round in 0..<64 {
                let index = round % book.chapterCount
                group.addTask { (index, try book.chapter(at: index)) }
            }
            for try await (index, chapter) in group {
                #expect(chapter == expected[index])
            }
        }
    }
}

/// An EPUB 3 book: nav document with nested lists, landmarks, cover-image property.
enum EPUB3Fixture {
    static func opf(extraMetadata: String = "") -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <package version="3.0" unique-identifier="pub-id" xmlns="http://www.idpf.org/2007/opf" prefix="rendition: http://www.idpf.org/vocab/rendition/#">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="pub-id">urn:isbn:9781111111111</dc:identifier>
            <dc:title>The Test Book</dc:title>
            <dc:creator id="c1">Ann Author</dc:creator>
            <dc:creator id="c2">Bob Writer</dc:creator>
            <dc:language>en-GB</dc:language>
            <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
            \(extraMetadata)
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="title" href="title.xhtml" media-type="application/xhtml+xml"/>
            <item id="copy" href="copyright.xhtml" media-type="application/xhtml+xml"/>
            <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
            <item id="app" href="text/appendix.xhtml" media-type="application/xhtml+xml"/>
            <item id="img" href="img/cover image.png" media-type="image/png" properties="cover-image"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="cover"/>
            <itemref idref="title"/>
            <itemref idref="copy"/>
            <itemref idref="c1"/>
            <itemref idref="c2"/>
            <itemref idref="app"/>
          </spine>
        </package>
        """
    }

    static let nav = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>Contents</title></head>
        <body>
          <nav epub:type="landmarks" hidden="">
            <ol>
              <li><a epub:type="cover" href="cover.xhtml">Cover</a></li>
              <li><a epub:type="bodymatter" href="text/ch1.xhtml">Start</a></li>
            </ol>
          </nav>
          <nav epub:type="toc" id="toc">
            <h1>Contents</h1>
            <ol>
              <li><a href="title.xhtml">Title Page</a></li>
              <li><a href="text/ch1.xhtml"><span>Part</span> I</a>
                <ol>
                  <li><a href="text/ch1.xhtml#one">Chapter 1</a>
                    <ol><li><a href="text/ch1.xhtml#one-b">A  deeper
                        section</a></li></ol>
                  </li>
                  <li><a href="text/ch2.xhtml">Chapter 2</a></li>
                </ol>
              </li>
              <li><span>Back Matter</span>
                <ol><li><a href="text/appendix.xhtml">Appendix</a></li></ol>
              </li>
              <li><span>Dangling label</span></li>
            </ol>
          </nav>
        </body>
        </html>
        """

    /// Present for EPUB 2 readers; must lose against the nav document.
    static let ncx = """
        <?xml version="1.0"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>
          <navPoint id="a"><navLabel><text>NCX ONLY</text></navLabel><content src="text/ch1.xhtml"/></navPoint>
        </navMap></ncx>
        """

    static func builder(opf: String = opf(), nav: String? = nav) -> EPUBBuilder {
        var builder = EPUBBuilder()
        builder.add("OEBPS/content.opf", opf)
        if let nav { builder.add("OEBPS/nav.xhtml", nav) }
        builder.add("OEBPS/toc.ncx", ncx)
        builder.add("OEBPS/cover.xhtml", xhtml(body: "<p><img src='img/cover%20image.png' alt='Cover'/></p>"))
        builder.add("OEBPS/title.xhtml", xhtml(body: "<section epub:type='titlepage'><h1>The Test Book</h1><p>Ann Author</p></section>"))
        builder.add("OEBPS/copyright.xhtml", xhtml(title: "Copyright", body: "<p>Copyright © 2026 Ann Author. All rights reserved.</p>"))
        builder.add("OEBPS/text/ch1.xhtml", xhtml(body: """
            <h1>Part I</h1>
            <h2 id="one">Chapter 1</h2><p>It began on a Tuesday.</p>
            <p id="one-b">Later that week it continued.</p>
            """))
        builder.add("OEBPS/text/ch2.xhtml", xhtml(body: "<h2>Chapter 2</h2><p>It went on.</p>"))
        builder.add("OEBPS/text/appendix.xhtml", xhtml(body: "<h2>Appendix</h2><p>Tables.</p>"))
        builder.add("OEBPS/img/cover image.png", data: Data([0x89, 0x50, 0x4E, 0x47]))
        return builder
    }
}

@Suite struct EPUB3Tests {
    @Test func metadataJoinsAuthorsAndFindsTheCoverImageProperty() throws {
        let book = try EPUB3Fixture.builder().open()
        #expect(book.metadata == BookMetadata(
            title: "The Test Book",
            author: "Ann Author, Bob Writer",
            language: "en-GB",
            identifier: "urn:isbn:9781111111111",
            coverResource: "OEBPS/img/cover image.png"
        ))
        #expect(try book.resource(named: "OEBPS/img/cover image.png") == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    /// EPUB 3 states a creator's role in a meta that refines it: an illustrator or a
    /// translator is not an author.
    @Test func refinedCreatorRolesKeepOthersOutOfTheAuthors() throws {
        let opf = EPUB3Fixture.opf(extraMetadata: """
            <dc:creator id="c3">Ivy Illustrator</dc:creator>
            <meta refines="#c3" property="role" scheme="marc:relators">ill</meta>
            <dc:creator id="c4">Tom Translator</dc:creator>
            <meta refines="#c4" property="role" scheme="marc:relators">trl</meta>
            <meta refines="#c2" property="role" scheme="marc:relators">aut</meta>
            """)
        let book = try EPUB3Fixture.builder(opf: opf).open()
        #expect(book.metadata.author == "Ann Author, Bob Writer")
    }

    @Test func navDocumentGivesTheNestedTOC() throws {
        let book = try EPUB3Fixture.builder().open()
        let chapter1 = try book.chapter(at: 3).text
        let one = try #require(chapter1.utf16Range(of: "Chapter 1")).lowerBound
        let oneB = try #require(chapter1.utf16Range(of: "Later that week")).lowerBound
        #expect(book.toc == [
            TOCEntry(title: "Title Page", level: 0, chapterIndex: 1),
            TOCEntry(title: "Part I", level: 0, chapterIndex: 3),
            TOCEntry(title: "Chapter 1", level: 1, chapterIndex: 3, utf16Offset: one),
            TOCEntry(title: "A deeper section", level: 2, chapterIndex: 3, utf16Offset: oneB),
            TOCEntry(title: "Chapter 2", level: 1, chapterIndex: 4),
            // A label without a link takes the position of its first child.
            TOCEntry(title: "Back Matter", level: 0, chapterIndex: 5),
            TOCEntry(title: "Appendix", level: 1, chapterIndex: 5),
            // "Dangling label" has nothing after it and is dropped.
        ])
    }

    @Test func chapterTitlesPreferTOCThenHeadingThenTitleElement() throws {
        let book = try EPUB3Fixture.builder().open()
        #expect(try (0..<6).map { try book.chapter(at: $0).title } == [
            "", "Title Page", "Copyright", "Part I", "Chapter 2", "Appendix",
        ])
    }

    @Test func frontMatterFromLandmarksEpubTypeAndKeywords() throws {
        let book = try EPUB3Fixture.builder().open()
        // cover: landmark; title page: epub:type in the document; copyright: <title> keyword + short text.
        #expect(try (0..<6).map { try book.chapter(at: $0).isFrontMatter } == [true, true, true, false, false, false])
    }

    /// A span before the link (a number set apart) or around it does not take its target.
    @Test func aSpanBeforeOrAroundTheLinkDoesNotHideIt() throws {
        let nav = xhtml(body: """
            <nav epub:type='toc'><ol>
              <li><span class='num'>1</span> <a href='text/ch1.xhtml'>Chapter One</a></li>
              <li><span><a href='text/ch2.xhtml'>Chapter Two</a></span></li>
            </ol></nav>
            """)
        let book = try EPUB3Fixture.builder(nav: nav).open()
        #expect(book.toc == [
            TOCEntry(title: "Chapter One", level: 0, chapterIndex: 3),
            TOCEntry(title: "Chapter Two", level: 0, chapterIndex: 4),
        ])
    }

    @Test func fallsBackToNCXWhenThereIsNoUsableNav() throws {
        let noNav = try EPUB3Fixture.builder(nav: nil).open()
        #expect(noNav.toc == [TOCEntry(title: "NCX ONLY", level: 0, chapterIndex: 3)])

        let emptyNav = try EPUB3Fixture.builder(nav: xhtml(body: "<nav epub:type='toc'><ol></ol></nav>")).open()
        #expect(emptyNav.toc == [TOCEntry(title: "NCX ONLY", level: 0, chapterIndex: 3)])
    }

    @Test func navDocumentListedInTheSpineIsFrontMatter() throws {
        let opf = EPUB3Fixture.opf().replacingOccurrences(of: "<itemref idref=\"c1\"/>", with: "<itemref idref=\"nav\"/><itemref idref=\"c1\"/>")
        let book = try EPUB3Fixture.builder(opf: opf).open()
        #expect(book.chapterCount == 7)
        let contents = try book.chapter(at: 3)
        #expect(contents.isFrontMatter)
        #expect(contents.text.contains("Chapter 2"))
        #expect(try !book.chapter(at: 4).isFrontMatter)
        #expect(book.toc.first { $0.title == "Chapter 2" }?.chapterIndex == 5)
    }

    /// A navigation document that also carries the book's text is not front matter.
    @Test func aNavigationDocumentHoldingTheTextIsNotFrontMatter() throws {
        let opf = EPUB3Fixture.opf().replacingOccurrences(of: "<itemref idref=\"c1\"/>", with: "<itemref idref=\"nav\"/><itemref idref=\"c1\"/>")
        let story = String(repeating: "<p>The story goes on and on through the night.</p>", count: 60)
        let nav = xhtml(body: "<nav epub:type='toc'><ol><li><a href='text/ch1.xhtml'>Part I</a></li></ol></nav>" + story)
        let book = try EPUB3Fixture.builder(opf: opf, nav: nav).open()
        #expect(try !book.chapter(at: 3).isFrontMatter)
    }

    @Test func fixedLayoutBooksOpenWithAFlag() throws {
        let opf = EPUB3Fixture.opf(extraMetadata: "<meta property=\"rendition:layout\">pre-paginated</meta>")
        let book = try EPUB3Fixture.builder(opf: opf).open()
        #expect(book.isFixedLayout)
        #expect(book.chapterCount == 6)
        #expect(try book.chapter(at: 4).text == "Chapter 2\nIt went on.")

        let reflowable = EPUB3Fixture.opf(extraMetadata: "<meta property=\"rendition:layout\">reflowable</meta>")
        #expect(try !EPUB3Fixture.builder(opf: reflowable).open().isFixedLayout)
    }

    @Test func footnoteMarkersStayInTheText() throws {
        var builder = EPUB3Fixture.builder()
        builder.add("OEBPS/text/ch2.xhtml", xhtml(body: """
            <p>A claim<a epub:type="noteref" href="#n1">1</a> and another<sup><a href="#n2">[2]</a></sup>.</p>
            <aside epub:type="footnote" id="n1"><p>The first note.</p></aside>
            """))
        let book = try builder.open()
        #expect(try book.chapter(at: 4).text == "A claim1 and another[2].\nThe first note.")
    }

    /// An import converts every chapter and then asks for the contents, whose anchored
    /// entries were found on the way; a book asked for its contents first converts the
    /// anchored chapters for them. Either way the offsets are the same.
    @Test func theContentsAreTheSameBeforeAndAfterTheChaptersAreConverted() throws {
        let first = try EPUB3Fixture.builder().open()
        let contentsFirst = first.toc
        let after = try EPUB3Fixture.builder().open()
        for index in 0..<after.chapterCount { _ = try after.chapter(at: index) }
        #expect(after.toc == contentsFirst)
        #expect(contentsFirst.contains { $0.utf16Offset > 0 })
    }

    /// Two items of a kind in the manifest (two navigation documents, two cover images):
    /// the first in the document, on every import. The manifest is read by id into a
    /// dictionary, whose order differs from process to process and from one set of ids to
    /// another, so each round names the items afresh.
    @Test func theFirstOfTwoManifestItemsOfAKindIsTaken() throws {
        for round in 0..<8 {
            let ids = (0..<3).map { "item-\(round)-\($0)" }
            let opf = EPUB3Fixture.opf()
                .replacingOccurrences(
                    of: #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
                    with: ids.enumerated().map { index, id in
                        #"<item id="\#(id)" href="nav\#(index).xhtml" media-type="application/xhtml+xml" properties="nav"/>"#
                    }.joined())
                .replacingOccurrences(
                    of: #"<item id="img" href="img/cover image.png" media-type="image/png" properties="cover-image"/>"#,
                    with: ids.enumerated().map { index, id in
                        #"<item id="\#(id)-img" href="img/cover\#(index).png" media-type="image/png" properties="cover-image"/>"#
                    }.joined())
            var builder = EPUB3Fixture.builder(opf: opf, nav: nil)
            for index in ids.indices {
                builder.add("OEBPS/nav\(index).xhtml", xhtml(body: """
                    <nav epub:type="toc"><ol><li><a href="text/ch2.xhtml">Contents \(index)</a></li></ol></nav>
                    """))
                builder.add("OEBPS/img/cover\(index).png", data: Data([0x89, 0x50, 0x4E, 0x47, UInt8(index)]))
            }
            let book = try builder.open()
            #expect(book.toc.map(\.title) == ["Contents 0"], "round \(round)")
            #expect(book.metadata.coverResource == "OEBPS/img/cover0.png", "round \(round)")
        }
    }
}

@Suite struct EPUBContainerTests {
    static func encryption(_ algorithms: [String]) -> String {
        let entries = algorithms.enumerated().map { index, algorithm in
            """
            <enc:EncryptedData>
              <enc:EncryptionMethod Algorithm="\(algorithm)"/>
              <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/font\(index).otf"/></enc:CipherData>
            </enc:EncryptedData>
            """
        }.joined(separator: "\n")
        return """
            <?xml version="1.0"?>
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
            \(entries)
            </encryption>
            """
    }

    @Test func fontObfuscationIsNotDRM() throws {
        var builder = EPUB3Fixture.builder()
        builder.add("META-INF/encryption.xml", Self.encryption([
            "http://www.idpf.org/2008/embedding",
            "http://ns.adobe.com/pdf/enc#RC",
        ]))
        let book = try builder.open()
        #expect(book.chapterCount == 6)
        #expect(try book.chapter(at: 4).text == "Chapter 2\nIt went on.")
    }

    @Test(arguments: [
        ["http://www.w3.org/2001/04/xmlenc#aes128-cbc"],
        ["http://www.idpf.org/2008/embedding", "http://www.w3.org/2001/04/xmlenc#aes256-cbc"],
        [""],
    ])
    func realEncryptionIsDRM(algorithms: [String]) throws {
        var builder = EPUB3Fixture.builder()
        builder.add("META-INF/encryption.xml", Self.encryption(algorithms))
        #expect(throws: BookImportError.drmProtected) { try builder.open() }
    }

    @Test func rightsFileIsDRM() throws {
        var builder = EPUB3Fixture.builder()
        builder.add("META-INF/rights.xml", "<rights/>")
        #expect(throws: BookImportError.drmProtected) { try builder.open() }
    }

    @Test func emptyEncryptionFileIsHarmless() throws {
        var builder = EPUB3Fixture.builder()
        builder.add("META-INF/encryption.xml", Self.encryption([]))
        #expect(try builder.open().chapterCount == 6)
    }

    @Test func missingFileIsUnreadable() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hb-no-such-\(UUID().uuidString).epub")
        #expect(throws: BookImportError.unreadable) { try EPUBBook(url: url) }
    }

    @Test func nonZIPFileIsUnsupported() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hb-not-zip-\(UUID().uuidString).epub")
        try Data("This is plain text, not a ZIP archive.".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: BookImportError.unsupportedFormat) { try EPUBBook(url: url) }
    }

    @Test func zipWithoutContainerIsUnsupported() throws {
        var builder = EPUBBuilder(withContainer: false)
        builder.add("hello.txt", "hi")
        #expect(throws: BookImportError.unsupportedFormat) { try builder.open() }
    }

    @Test func brokenPackagesAreMalformed() throws {
        // container.xml names a package that is not in the archive.
        #expect(isMalformed(#expect(throws: BookImportError.self) { try EPUBBuilder().open() }))

        var notOPF = EPUBBuilder()
        notOPF.add("OEBPS/content.opf", "<html><body/></html>")
        #expect(isMalformed(#expect(throws: BookImportError.self) { try notOPF.open() }))

        var emptySpine = EPUBBuilder()
        emptySpine.add("OEBPS/content.opf", "<package xmlns='http://www.idpf.org/2007/opf'><metadata/><manifest/><spine/></package>")
        #expect(isMalformed(#expect(throws: BookImportError.self) { try emptySpine.open() }))

        var brokenEncryption = EPUB3Fixture.builder()
        brokenEncryption.add("META-INF/encryption.xml", "")
        #expect(isMalformed(#expect(throws: BookImportError.self) { try brokenEncryption.open() }))
    }

    @Test func titleFallsBackToTheFileNameAndTOCMayBeEmpty() throws {
        var builder = EPUBBuilder()
        builder.add("OEBPS/content.opf", """
            <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
              <manifest><item id="a" href="a.html" media-type="application/xhtml+xml"/>
                        <item id="p" href="p.png" media-type="image/png"/></manifest>
              <spine><itemref idref="a"/><itemref idref="p"/></spine>
            </package>
            """)
        builder.add("OEBPS/a.html", "<html><body><p>Just text, with enough words not to look like a notice.</p></body></html>")
        builder.add("OEBPS/p.png", data: Data([1, 2, 3]))
        let url = try builder.write()
        defer { try? FileManager.default.removeItem(at: url) }

        let book = try EPUBBook(url: url)
        #expect(book.metadata == BookMetadata(title: url.deletingPathExtension().lastPathComponent))
        #expect(book.toc.isEmpty)
        #expect(try book.chapter(at: 0).title == "")
        // An image listed directly in the spine is a page with that image.
        let page = try book.chapter(at: 1)
        #expect(page.text == "\u{FFFC}")
        #expect(page.attachments == [.init(utf16Offset: 0, resourceName: "OEBPS/p.png")])
    }

    private func isMalformed(_ error: BookImportError?) -> Bool {
        if case .malformed = error { return true }
        return false
    }
}

@Suite struct ArchivePathTests {
    @Test func joinCollapsesDotSegments() {
        #expect(EPUBArchive.join("a.xhtml", relativeTo: "OEBPS/content.opf") == "OEBPS/a.xhtml")
        #expect(EPUBArchive.join("../Images/a.png", relativeTo: "OEBPS/Text/ch.xhtml") == "OEBPS/Images/a.png")
        #expect(EPUBArchive.join("./x/./y/../z.css", relativeTo: "content.opf") == "x/z.css")
        #expect(EPUBArchive.join("../../../up.png", relativeTo: "a/b.xhtml") == "up.png")
        #expect(EPUBArchive.join("/abs/file.xhtml", relativeTo: "OEBPS/Text/ch.xhtml") == "abs/file.xhtml")
        #expect(EPUBArchive.join("a.xhtml", relativeTo: "") == "a.xhtml")
    }

    @Test func resolveHandlesFragmentsEncodingAndLookalikeSchemes() throws {
        var builder = EPUBBuilder(withContainer: false)
        for name in ["OEBPS/Text/a b.xhtml", "OEBPS/Text/x:y?.xhtml", "OEBPS/Text/100%.xhtml", "OEBPS/Images/Pic.PNG", "OEBPS/Text/caf\u{E9}.xhtml"] {
            builder.add(name, "x")
        }
        let url = try builder.write()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try EPUBArchive(url: url)
        let base = "OEBPS/Text/a b.xhtml"
        func resolve(_ href: String) -> EPUBArchive.Target? { archive.resolve(href: href, relativeTo: base) }

        #expect(resolve("a%20b.xhtml#frag%20ment") == .init(entryName: base, fragment: "frag ment"))
        #expect(resolve("#top") == .init(entryName: base, fragment: "top"))
        #expect(resolve("a b.xhtml#") == .init(entryName: base, fragment: nil))
        // A ':' or '?' in an entry name is not a scheme or a query.
        #expect(resolve("x:y?.xhtml") == .init(entryName: "OEBPS/Text/x:y?.xhtml", fragment: nil))
        #expect(resolve("x%3Ay%3F.xhtml") == .init(entryName: "OEBPS/Text/x:y?.xhtml", fragment: nil))
        // A literal '%' that is not an escape.
        #expect(resolve("100%.xhtml") == .init(entryName: "OEBPS/Text/100%.xhtml", fragment: nil))
        #expect(resolve("a%20b.xhtml?v=2") == .init(entryName: base, fragment: nil))
        // Case and normalization-form differences are tolerated.
        #expect(resolve("../images/pic.png")?.entryName == "OEBPS/Images/Pic.PNG")
        #expect(resolve("cafe\u{301}.xhtml")?.entryName == "OEBPS/Text/caf\u{E9}.xhtml")
        #expect(resolve("http://example.com/a.xhtml") == nil)
        #expect(resolve("missing.xhtml") == nil)
        #expect(resolve("") == nil)
        #expect(resolve("  ") == nil)
    }
}

@Suite struct FrontMatterHeuristicTests {
    func input(
        index: Int = 20, count: Int = 100, linear: Bool = true, types: Set<String> = [],
        titles: [String] = [], text: String = String(repeating: "正文。", count: 1000), cover: Bool = false
    ) -> FrontMatterHeuristic.Input {
        .init(spineIndex: index, spineCount: count, isLinear: linear, declaredTypes: types, titles: titles, text: text, showsCoverImage: cover)
    }

    @Test func declaredTypesCountOnlyForShortDocuments() {
        #expect(FrontMatterHeuristic.isFrontMatter(input(types: ["copyright-page"], text: "短短的版权声明")))
        #expect(FrontMatterHeuristic.isFrontMatter(input(types: ["toc", "cover"], text: "\u{FFFC}")))
        // A guide entry pointing into a single-file book must not hide the book.
        #expect(!FrontMatterHeuristic.isFrontMatter(input(types: ["cover"])))
        #expect(!FrontMatterHeuristic.isFrontMatter(input(types: ["text", "bodymatter", "chapter"], text: "短")))
        #expect(FrontMatterHeuristic.isFrontMatter(input(types: ["toc"], text: "目录 第一章 第二章")))
        #expect(!FrontMatterHeuristic.isFrontMatter(input(types: ["toc"])))
        // Just under and just over the limit; whitespace and placeholders do not count.
        let limit = FrontMatterHeuristic.declaredLimit
        #expect(FrontMatterHeuristic.isFrontMatter(input(types: ["cover"], text: String(repeating: "字 \u{FFFC}\n", count: limit))))
        #expect(!FrontMatterHeuristic.isFrontMatter(input(types: ["cover"], text: String(repeating: "字", count: limit + 1))))
    }

    @Test func navigationDocumentInTheSpineIsFrontMatterWhateverItsLength() {
        #expect(FrontMatterHeuristic.isFrontMatter(input(types: [FrontMatterHeuristic.navigationDocumentType])))
    }

    @Test func textlessPages() {
        #expect(FrontMatterHeuristic.isFrontMatter(input(index: 0, text: "\u{FFFC}")))
        #expect(FrontMatterHeuristic.isFrontMatter(input(index: 0, text: "")))
        #expect(FrontMatterHeuristic.isFrontMatter(input(linear: false, text: "\u{FFFC}")))
        #expect(FrontMatterHeuristic.isFrontMatter(input(text: "\u{FFFC}", cover: true)))
        // An illustration page in the middle of the book is not front matter.
        #expect(!FrontMatterHeuristic.isFrontMatter(input(text: "\u{FFFC}")))
        // linear="no" alone (e.g. a notes page with text) is not enough.
        #expect(!FrontMatterHeuristic.isFrontMatter(input(linear: false, text: "注释一：某处的说明文字。")))
    }

    @Test func keywordsNeedPositionAndShortText() {
        let short = "本书仅供试读，请于二十四小时内删除。"
        for title in ["封面", "版权信息", "版權頁", "制作说明", "制作信息", "扉页", "Copyright", "COVER", "Title Page", "Copyright Page"] {
            #expect(FrontMatterHeuristic.isFrontMatter(input(index: 1, titles: ["x", title], text: short)), "\(title)")
            #expect(FrontMatterHeuristic.isFrontMatter(input(index: 98, titles: [title], text: short)), "\(title) at the end")
            #expect(!FrontMatterHeuristic.isFrontMatter(input(index: 20, titles: [title], text: short)), "\(title) mid-book")
            #expect(!FrontMatterHeuristic.isFrontMatter(input(index: 1, titles: [title])), "\(title) with a long text")
        }
        for title in ["第1章 开场", "Discovery", "Undercover", "The Covert Title", "Recovering"] {
            #expect(!FrontMatterHeuristic.isFrontMatter(input(index: 1, titles: [title], text: short)), "\(title)")
        }
    }

    @Test func veryShortNoticesAreRecognizedByTheirText() {
        #expect(FrontMatterHeuristic.isFrontMatter(input(index: 2, text: "Copyright © 2020 Someone. All rights reserved.")))
        #expect(FrontMatterHeuristic.isFrontMatter(input(index: 2, text: "版权所有 翻印必究")))
        #expect(!FrontMatterHeuristic.isFrontMatter(input(index: 2, text: "他把那本书的版权卖了。" + String(repeating: "故事继续。", count: 100))))
        #expect(!FrontMatterHeuristic.isFrontMatter(input(index: 2, text: "一个很短的序。")))
    }
}
