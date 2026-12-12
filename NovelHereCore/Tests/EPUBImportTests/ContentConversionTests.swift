import Foundation
import Testing
import CoreModel
@testable import EPUBImport

@Suite struct ContentConversionTests {
    /// Self-closing tags, &nbsp;, nested inline styles, an image, ruby and a footnote reference.
    static let sample = xhtml(
        head: "<style>p { color: red }</style><script>var x = \"not text\";</script>",
        body: """
              <h1>  Chapter&nbsp;One  </h1>
              <p>\u{3000}\u{3000}First <em>very <strong>bold</strong> idea</em>.<a id="x"/> Second
                 line.</p>
              <p>Break<br/>here</p>
              <p><img src="../Images/pic%20one.png" alt=" A  picture "/></p>
              <p>漢<ruby>字<rt>じ</rt><rp>)</rp></ruby>です<sup><a href="#fn1" epub:type="noteref">[1]</a></sup>。</p>
            """
    ).replacingOccurrences(of: "<title></title>", with: "<title/>")

    @Test func blocksBecomeNormalizedParagraphs() throws {
        let document = try convert(Self.sample)
        #expect(document.text == "Chapter One\nFirst very bold idea. Second line.\nBreak\nhere\n\u{FFFC}\n漢字です[1]。")
        #expect(TextNormalizer.isNormalized(document.text))
    }

    @Test func selfClosingTitleDoesNotSwallowTheBody() throws {
        // An HTML parser treats <title/> as an open tag and loses the whole body.
        let document = try convert(Self.sample)
        #expect(document.documentTitle == nil)
        #expect(document.text.hasPrefix("Chapter One"))
        #expect(!document.text.contains("not text"))
        #expect(!document.text.contains("color"))
    }

    @Test func styleRunOffsetsAreCorrectAfterNormalization() throws {
        let document = try convert(Self.sample)
        let text = document.text
        // The paragraphs are red (the <style> element), so the heading is the exception: it
        // keeps its black. The footnote marker is in <sup>.
        #expect(document.styleRuns == [
            .init(range: try #require(text.utf16Range(of: "Chapter One")), kind: .heading(level: 1)),
            .init(range: try #require(text.utf16Range(of: "Chapter One")), kind: .color(ReaderColor(hex: 0x000000))),
            .init(range: try #require(text.utf16Range(of: "very bold idea")), kind: .emphasis),
            .init(range: try #require(text.utf16Range(of: "bold")), kind: .strong),
            .init(range: try #require(text.utf16Range(of: "[1]")), kind: .superscript),
        ])
    }

    @Test func runsSurviveCompositionAndSurrogatePairs() throws {
        // "e" + combining acute composes to one unit; the emoji takes two.
        let document = try convert(xhtml(body: "<p>\n  cafe\u{301}   😀 <b>x</b>y <i>  z </i></p><h3>\t𝒜 end\n</h3>"))
        #expect(document.text == "caf\u{E9} 😀 xy z\n𝒜 end")
        #expect(document.text.unicodeScalars.contains("\u{E9}"))
        #expect(document.styleRuns == [
            .init(range: 8..<9, kind: .strong),
            .init(range: 11..<12, kind: .emphasis),
            .init(range: 13..<19, kind: .heading(level: 3)),
        ])
        for run in document.styleRuns {
            #expect(document.text.substring(utf16Range: run.range) != nil)
        }
    }

    @Test func nestedRunsOfTheSameKindAreMergedAndEmptyOnesDropped() throws {
        let document = try convert(xhtml(body: "<p><b>a<b>b</b>c</b> <em> </em><strong></strong>d</p>"))
        #expect(document.text == "abc d")
        #expect(document.styleRuns == [.init(range: 0..<3, kind: .strong)])
    }

    @Test func imageBecomesAPlaceholderWithResolvedNameAndAltText() throws {
        let document = try convert(Self.sample)
        let offset = try #require(document.text.utf16Range(of: "\u{FFFC}")).lowerBound
        #expect(document.attachments == [
            .init(utf16Offset: offset, resourceName: "res:../Images/pic%20one.png", altText: "A picture"),
        ])
        // Block-level image: a paragraph of its own.
        #expect(document.text.components(separatedBy: "\n").contains("\u{FFFC}"))
    }

    @Test func inlineImageStaysInItsParagraphAndUnresolvableImagesAreDropped() throws {
        let data = Data(xhtml(body: "<p>a<img src='ok.png'/>b<img src='http://example.com/x.png' alt='gone'/>c</p>").utf8)
        let document = try #require(ContentConverter.convert(data) { $0 == "ok.png" ? "OEBPS/ok.png" : nil })
        #expect(document.text == "a\u{FFFC}bc")
        #expect(document.attachments == [.init(utf16Offset: 1, resourceName: "OEBPS/ok.png", altText: nil)])
    }

    @Test func svgWrappedImageIsABlockAttachment() throws {
        let document = try convert(xhtml(body: """
            <h2 style="display:none" title="封面"></h2>
            <div>before<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 10 10">
              <title>ignored</title><text>ignored too</text>
              <image width="10" height="10" xlink:href="../Images/cover.jpg"/>
            </svg>after</div>
            """))
        #expect(document.text == "before\n\u{FFFC}\nafter")
        #expect(document.attachments == [.init(utf16Offset: 7, resourceName: "res:../Images/cover.jpg", altText: nil)])
        // An empty heading falls back to its title attribute.
        #expect(document.headingTitle == "封面")
        #expect(document.styleRuns.isEmpty)
    }

    /// A vector-only SVG in running text (a symbol, a formula) leaves its paragraph whole.
    @Test func anSVGWithoutABitmapDoesNotSplitItsParagraph() throws {
        let document = try convert(xhtml(body: """
            <p>where <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><path d="M0 0L10 10"/></svg> is the mass</p>
            """))
        #expect(document.text == "where is the mass")
    }

    @Test func sourcePlaceholderCharactersCannotFakeAnAttachment() throws {
        let document = try convert(xhtml(body: "<p>a\u{FFFC}b<img src='i.png'/></p>"))
        #expect(document.text == "ab\u{FFFC}")
        #expect(document.attachments.map(\.utf16Offset) == [2])
    }

    @Test func rubyKeepsBaseTextOnly() throws {
        let document = try convert(xhtml(body: "<p><ruby>東<rp>(</rp><rt>とう</rt><rp>)</rp>京<rt>きょう</rt></ruby>へ</p>"))
        #expect(document.text == "東京へ")
    }

    @Test func footnoteReferencesAndLinksKeepTheirText() throws {
        let document = try convert(Self.sample)
        #expect(document.text.utf16Range(of: "[1]") != nil)

        let variants = try convert(xhtml(body: """
            <p>One<a href="#n1"><sup>1</sup></a> two<a class="duokan-footnote" href="#n2">②</a>
               three<a role="doc-noteref" href="#n3">3</a> E=mc<sup>2</sup> and a <a href="x.xhtml">plain link</a>.</p>
            """))
        #expect(variants.text == "One1 two② three3 E=mc2 and a plain link.")
    }

    @Test func anchorsMapToTheNextCharacterOfNormalizedText() throws {
        let document = try convert(Self.sample)
        #expect(document.anchors == ["x": try #require(document.text.utf16Range(of: "Second")).lowerBound])

        let more = try convert(xhtml(body: """
            <div id="top"><p id="p1">  alpha </p>
            <p>beta <span id="mid"/>gamma<a name="old"></a></p><p id="last">delta</p><div id="end"/></div>
            """))
        #expect(more.text == "alpha\nbeta gamma\ndelta")
        #expect(more.anchors == ["top": 0, "p1": 0, "mid": 11, "old": 17, "last": 17, "end": 22])
    }

    @Test func brStartsANewParagraphAndBlocksNeverLeaveEmptyOnes() throws {
        let document = try convert(xhtml(body: """
            <div><div><p>a</p></div><br/><br/><blockquote>b<br/>c</blockquote>
            <ul><li>d</li><li><p>e</p></li></ul><section><h2>f</h2>g</section>h<hr/>i
            <table><tr><td>j</td><td>k</td></tr></table><pre>l
            m</pre></div>
            """))
        #expect(document.text == "a\nb\nc\nd\ne\nf\ng\nh\n⸻\ni\nj\nk\nl\nm")
    }

    /// Items of an ordered list start with their numbers, as Markdown's do: from the list's
    /// `start`, an item's `value`, counting down in a `reversed` list; unordered lists and
    /// the lists of a `<nav>` (contents) have none. The number goes before the item's first
    /// text, also when that is in a paragraph of its own.
    @Test func orderedListItemsAreNumbered() throws {
        let document = try convert(xhtml(body: """
            <ol><li>one</li><li><p>two</p></li><li>  <em>three</em></li></ol>
            <ol start="4"><li>four</li><li value="9">nine</li><li>ten</li></ol>
            <ol reversed="reversed"><li>c</li><li>b</li><li>a</li></ol>
            <ul><li>dot</li><li><ol><li>inner</li></ol></li></ul>
            <nav><ol><li><a href="#x">Chapter</a></li></ol></nav>
            """))
        #expect(document.text == """
            1. one
            2. two
            3. three
            4. four
            9. nine
            10. ten
            3. c
            2. b
            1. a
            dot
            1. inner
            Chapter
            """)
        let emphasis = try #require(document.styleRuns.first { $0.kind == .emphasis })
        #expect(document.text.substring(utf16Range: emphasis.range) == "three")
    }

    /// `type` gives letters or Roman numerals; an item that writes its own number is not
    /// numbered twice; an item that starts with a nested list keeps its number.
    @Test func orderedListItemsFollowTheTypeAndTheTextsOwnNumbers() throws {
        let document = try convert(xhtml(body: """
            <ol type="a"><li>apple</li><li value="27">aa</li></ol>
            <ol type="I" start="3"><li>three</li><li>four</li></ol>
            <ol type="i"><li>one</li></ol>
            <ol style="list-style: none"><li>1. first</li><li> <span>2、second</span></li><li>3.5 liters</li></ol>
            <ol><li><ol><li>inner</li><li>next</li></ol>tail</li><li>outer</li></ol>
            <ol><li><ol><li>1. written</li></ol></li></ol>
            """))
        #expect(document.text == """
            a. apple
            aa. aa
            III. three
            IV. four
            i. one
            1. first
            2、second
            3. 3.5 liters
            1. 1. inner
            2. next
            tail
            2. outer
            1. 1. written
            """)
        #expect(ContentConverter.label(of: 0, type: "a") == "0")
        #expect(ContentConverter.label(of: 4_000, type: "I") == "4000")
        #expect(ContentConverter.label(of: 52, type: "A") == "AZ")
        #expect(ContentConverter.label(of: 1_994, type: "I") == "MCMXCIV")
    }

    /// A thematic break is a paragraph of a centered "⸻", unindented, as in Markdown.
    @Test func thematicBreaksAreCenteredMarks() throws {
        let document = try convert(xhtml(body: "<p>Before.</p><hr/><p>After.</p>"))
        #expect(document.text == "Before.\n⸻\nAfter.")
        let mark = 8..<9
        #expect(document.styleRuns.contains(ChapterContent.StyleRun(range: mark, kind: .alignment(.center))))
        #expect(document.styleRuns.contains(ChapterContent.StyleRun(range: mark, kind: .noIndent)))
        #expect(document.styleRuns.filter { $0.range == mark }.count == 2)
    }

    @Test func sourceLineBreaksInsideAParagraphAreSpaces() throws {
        let document = try convert(xhtml(body: "<p>one\ntwo\r\nthree\n\n   four</p>"))
        #expect(document.text == "one two three four")
    }

    @Test func titlesComeFromTheFirstHeadingAndTheTitleElement() throws {
        let document = try convert(xhtml(title: " The\n Title ", body: "<p>intro</p><h2><span>Part</span> <em>Two</em></h2><h1>Later</h1>"))
        #expect(document.documentTitle == "The Title")
        #expect(document.headingTitle == "Part Two")

        let bare = try convert(xhtml(body: "<p>no heading</p>"))
        #expect(bare.documentTitle == nil)
        #expect(bare.headingTitle == nil)
    }

    @Test func leadingEpubTypesAreCollected() throws {
        let document = try convert(xhtml(body: "<section epub:type='titlepage frontmatter'><p>x</p></section><section epub:type='chapter'/>")
            .replacingOccurrences(of: "<body>", with: "<body epub:type=\"Cover\">"))
        #expect(document.leadingTypes == ["cover", "titlepage", "frontmatter"])
    }

    // MARK: Entities and parser safety

    @Test func htmlEntitiesAreDefinedWithoutLoadingADTD() throws {
        let document = try convert(xhtml(body: "<p title='a&nbsp;b'>a&nbsp;&nbsp;b &mdash; &hellip;&ldquo;q&rdquo; &copy; &eacute; &amp; &lt;tag&gt; &#x4E2D;&#25991; &bogus; AT&T</p>"))
        #expect(document.text == "a b — …“q” © é & <tag> 中文 AT&T")
    }

    @Test func entityTableIsTheHTML4Set() {
        #expect(HTMLEntities.codePoints.count == 248)
        #expect(HTMLEntities.codePoints["nbsp"] == 0xA0)
        #expect(HTMLEntities.codePoints["iquest"] == 0xBF)
        #expect(HTMLEntities.codePoints["Agrave"] == 0xC0)
        #expect(HTMLEntities.codePoints["times"] == 0xD7)
        #expect(HTMLEntities.codePoints["divide"] == 0xF7)
        #expect(HTMLEntities.codePoints["yuml"] == 0xFF)
        #expect(HTMLEntities.codePoints["Yuml"] == 0x178)
        #expect(HTMLEntities.codePoints["hellip"] == 0x2026)
        #expect(HTMLEntities.codePoints["euro"] == 0x20AC)
        #expect(HTMLEntities.codePoints["amp"] == nil)
        #expect(HTMLEntities.codePoints["lt"] == nil)
    }

    @Test func referenceSanitizingLeavesOtherBytesAlone() {
        func rewrite(_ text: String) -> String {
            String(decoding: HTMLEntities.sanitizingReferences(in: Data(text.utf8)), as: UTF8.self)
        }
        #expect(rewrite("a&nbsp;b&amp;c&lt;&custom;&eacute;&#233;&#xE9;") == "a&#160;b&amp;c&lt;&custom;&#233;&#233;&#xE9;")
        // Stray ampersands are escaped instead of derailing the XML parser.
        #expect(rewrite("AT&T & co &nbsp &; &#; &#x; &#12 &1a; &&nbsp;") == "AT&amp;T &amp; co &amp;nbsp &amp;; &amp;#; &amp;#x; &amp;#12 &amp;1a; &amp;&#160;")
        #expect(rewrite("tail &") == "tail &amp;")
        #expect(rewrite("&nbsp;") == "&#160;")
        #expect(rewrite("no references, 中文") == "no references, 中文")
        #expect(rewrite("a&nbsp;<![CDATA[b&nbsp;&c]]>&nbsp;<![CDATA[&") == "a&#160;<![CDATA[b&nbsp;&c]]>&#160;<![CDATA[&")
        // UTF-16 input is not touched.
        let utf16 = Data([0xFF, 0xFE]) + "a&nbsp;b".data(using: .utf16LittleEndian)!
        #expect(HTMLEntities.sanitizingReferences(in: utf16) == utf16)
    }

    @Test func cdataSectionsAreText() throws {
        let document = try convert(xhtml(body: "<p>x <![CDATA[a &nbsp; <b> & c]]> y</p>"))
        #expect(document.text == "x a &nbsp; <b> & c y")
    }

    /// The local-file entity is the real check here. A closed port cannot show whether a fetch
    /// was attempted: `ExternalAccessTests` counts connections on a listening socket for that.
    @Test func externalEntitiesAndDTDsAreNeverLoaded() throws {
        let secret = FileManager.default.temporaryDirectory.appendingPathComponent("nh-xxe-\(UUID().uuidString).txt")
        try Data("TOP-SECRET".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }

        // The DTD and the parameter entity are unreachable; the general entity points at a local file.
        let document = try convert("""
            <?xml version="1.0"?>
            <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://127.0.0.1:9/never.dtd" [
              <!ENTITY ext SYSTEM "\(secret.absoluteString)">
              <!ENTITY % remote SYSTEM "http://127.0.0.1:9/never.ent">
              %remote;
            ]>
            <html xmlns="http://www.w3.org/1999/xhtml"><body><p>before &ext; after</p></body></html>
            """)
        #expect(document.text == "before after")
    }

    @Test func entityBombsAreNotExpanded() throws {
        let document = try convert("""
            <?xml version="1.0"?>
            <!DOCTYPE html [
              <!ENTITY a "aaaaaaaaaa">
              <!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">
              <!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;">
              <!ENTITY d "&c;&c;&c;&c;&c;&c;&c;&c;&c;&c;">
            ]>
            <html xmlns="http://www.w3.org/1999/xhtml"><body><p>before &d;&d;&d; after</p></body></html>
            """)
        // Custom entities are never substituted, so the text cannot grow.
        #expect(!document.text.contains("aaaaaaaaaa"))
        #expect(document.text.contains("before"))
        #expect(document.text.utf16.count < 300)
    }

    // MARK: HTML fallback

    @Test func fallsBackToTheHTMLParserWhenXMLHasNoBody() throws {
        // As XML this is a lone <p> root with trailing junk: no body.
        let document = try convert("<p>One</p><p>Two <b>bold</b><br>Three</p>")
        #expect(document.text == "One\nTwo bold\nThree")
        #expect(document.styleRuns == [.init(range: 8..<12, kind: .strong)])
    }

    @Test func tagSoupStillYieldsAllText() throws {
        let document = try convert("""
            <!DOCTYPE html>
            <html><head><meta charset=utf-8><title>Soup</title></head>
            <body class=main><h1>标题</h1><p>第一段<p>第二段<br>第三段&nbsp;完</body></html>
            """)
        #expect(document.text == "标题\n第一段\n第二段\n第三段 完")
        #expect(document.styleRuns == [.init(range: 0..<2, kind: .heading(level: 1))])
    }

    @Test func malformedXHTMLKeepsTheXMLTreeWhenItLosesNothing() throws {
        // Mismatched tags make it ill-formed, but recovery keeps all text; the HTML parser
        // would lose the body to the self-closing <title/>.
        let source = xhtml(body: "<p>a <b>bold</p><p>after</p>").replacingOccurrences(of: "<title></title>", with: "<title/>")
        #expect(LXDocument.parseXML(Data(source.utf8))?.isWellFormed == false)
        let document = try convert(source)
        #expect(document.text == "a bold\nafter")
        #expect(document.styleRuns.contains { $0.kind == .strong && $0.range.lowerBound == 2 })
    }

    @Test func truncatedDocumentKeepsWhatIsThere() throws {
        let full = xhtml(body: "<h1>Title</h1><p>one</p><p>two words</p>")
        let cut = String(full[..<full.range(of: " words")!.lowerBound])
        let document = try convert(cut)
        #expect(document.text == "Title\none\ntwo")
        #expect(document.styleRuns == [.init(range: 0..<5, kind: .heading(level: 1))])
    }

    @Test func wellFormedDocumentsAreReportedAsSuch() {
        #expect(LXDocument.parseXML(Data(Self.sample.utf8))?.isWellFormed == true)
        #expect(LXDocument.parseXML(Data("<a><b></a>".utf8))?.isWellFormed == false)
        #expect(LXDocument.parseXML(Data())  == nil)
    }

    @Test func uppercaseTagsAreUnderstood() throws {
        let document = try convert("<HTML><HEAD><TITLE>T</TITLE></HEAD><BODY><H2>Head</H2><P>Body <I>text</I></P></BODY></HTML>")
        #expect(document.text == "Head\nBody text")
        #expect(document.documentTitle == "T")
        #expect(document.styleRuns == [.init(range: 0..<4, kind: .heading(level: 2)), .init(range: 10..<14, kind: .emphasis)])
    }

    @Test func emptyAndGarbageInputDoNotCrash() {
        #expect(ContentConverter.convert(Data()) { $0 } == nil)
        let garbage = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ 7) })
        let document = ContentConverter.convert(garbage) { $0 }
        #expect(document == nil || TextNormalizer.isNormalized(document!.text))
    }

    @Test func deeplyNestedMarkupIsHandled() throws {
        let depth = 2000
        let nested = String(repeating: "<div>", count: depth) + "deep" + String(repeating: "</div>", count: depth)
        let document = ContentConverter.convert(Data(xhtml(body: "<p>start</p>" + nested).utf8)) { $0 }
        // libxml2 gives up on excessive depth; whatever comes back must be sane.
        #expect(document == nil || document!.text.hasPrefix("start"))
    }
}
