import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// What the converter gave before it read the book's styles (6870fe5, run on these documents
/// on 2026-12-02), for documents whose style sheets try to change it: the text, attachments
/// and anchors, and the heading, emphasis and strong runs. Books on the shelf get new style
/// runs without being imported again, so none of these may move (decision 70); and with Book
/// Formatting off the reader draws exactly these. Needs no local book.
enum ConverterGolden {
    /// Well-formed XHTML: every element the converter treats in its own way, under a sheet
    /// that resets, removes and adds weights and italics.
    static let styledXHTML = xhtml(
        head: """
            <style>
            html, body, div, span, p, em, strong, b, i, sub, sup, cite, dfn, var, th, h1, h2 {
              margin: 0; padding: 0; font: inherit; vertical-align: baseline }
            body { font-weight: 300; color: #333 } em, i { font-style: normal } .i { font-style: italic }
            .b { font-weight: bold } h2 { font-style: italic } th { font-weight: normal }
            ul { padding-left: 2em } p:first-child { color: red }
            </style>
            <script>var x = "not text";</script>
            """,
        body: """
            <h1 id="top">  Chapter&#160;<em>One</em>  </h1>
            <p>\u{3000}\u{3000}First <em>very <strong>bold</strong> idea</em>.<a id="x"/> Second
               line.</p>
            <p>— <cite>Hamlet</cite>, <dfn>term</dfn> and <var>x</var>; <span class="i">slanted</span> <span class="b">heavy</span>.</p>
            <p><i>a<i>b</i>c</i> <b> </b><strong></strong>d <b>light <i>both</i></b></p>
            <address>An address</address>
            <table><tr><th>Year</th><td align="center">1999</td></tr></table>
            <ul><li>one</li><li id="li2">two <em>2</em></li></ul>
            <p>x<sup>2</sup> H<sub>2</sub>O <u>u</u> <s>s</s> <small>small</small> <big>big</big></p>
            <pre>  keep
              these lines</pre>
            <p><img src="pic.png" alt=" A  picture "/></p>
            <p>inline <img src="b.png"/> image <a name="n1" href="#top">1</a></p>
            <p>漢<ruby>字<rt>じ</rt><rp>)</rp></ruby>です 😀 <em>𝒜</em></p>
            <blockquote><p>quoted <em>in</em></p></blockquote>
            <h2 title="Second"><b>Bold</b> heading <i>tail</i></h2>
            <div><span style="font-style: italic; font-weight: bold">styled</span> <em style="font-style: normal">plain em</em></div>
            <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"><image xlink:href="cover.jpg"/></svg>
            """)

    /// Not XML (no body for the XML parser to find): read by the HTML parser.
    static let styledHTML = """
        <style>em { font-style: normal } b { font-weight: normal } p { color: #00f } .x { font-weight: bold }</style>
        <p id=first>Unclosed <b>bold <i>both</b> after</i> end
        <p>Next<br>line &nbsp; <em>e</em> <strong>s</strong> <img src=pic.png alt=pic> <span class=x>x</span>
        """

    static let documents = [styledXHTML, styledHTML]
}

@Suite struct ConverterGoldenTests {
    typealias Run = ChapterContent.StyleRun

    /// As `convert` gives a document; with a stylesheet source that has none, as EPUB books
    /// link theirs.
    private func both(_ document: String) throws -> [ConvertedDocument] {
        let data = Data(document.utf8)
        let linking = StylesheetSource(linked: { _ in nil }, imported: { _, _ in nil })
        return [
            try convert(document),
            try #require(ContentConverter.convert(data, resolveResource: { "res:" + $0 }, stylesheets: linking)),
        ]
    }

    @Test func xhtmlIsConvertedAsBefore() throws {
        for document in try both(ConverterGolden.styledXHTML) {
            #expect(document.text == "Chapter One\nFirst very bold idea. Second line.\n— Hamlet, term and x; slanted heavy.\n"
                + "abc d light both\nAn address\nYear\n1999\none\ntwo 2\nx2 H2O u s small big\nkeep\nthese lines\n"
                + "\u{FFFC}\ninline \u{FFFC} image 1\n漢字です 😀 𝒜\nquoted in\nBold heading tail\nstyled plain em\n\u{FFFC}")
            #expect(document.attachments == [
                .init(utf16Offset: 170, resourceName: "res:pic.png", altText: "A picture"),
                .init(utf16Offset: 179, resourceName: "res:b.png", altText: nil),
                .init(utf16Offset: 244, resourceName: "res:cover.jpg", altText: nil),
            ])
            #expect(document.anchors == ["li2": 126, "n1": 187, "top": 0, "x": 34])
            #expect(document.structureRuns == [
                Run(range: 0..<11, kind: .heading(level: 1)),
                Run(range: 8..<11, kind: .emphasis),
                Run(range: 18..<32, kind: .emphasis),
                Run(range: 23..<27, kind: .strong),
                Run(range: 84..<87, kind: .emphasis),
                Run(range: 90..<100, kind: .strong),
                Run(range: 96..<100, kind: .emphasis),
                Run(range: 130..<131, kind: .emphasis),
                Run(range: 197..<199, kind: .emphasis),
                Run(range: 207..<209, kind: .emphasis),
                Run(range: 210..<227, kind: .heading(level: 2)),
                Run(range: 210..<214, kind: .strong),
                Run(range: 223..<227, kind: .emphasis),
                Run(range: 235..<243, kind: .emphasis),
            ])
            #expect(document.headingTitle == "Chapter One")
        }
    }

    @Test func htmlIsConvertedAsBefore() throws {
        for document in try both(ConverterGolden.styledHTML) {
            #expect(document.text == "Unclosed bold both after end\nNext\nline e s \u{FFFC} x")
            #expect(document.attachments == [.init(utf16Offset: 43, resourceName: "res:pic.png", altText: "pic")])
            #expect(document.anchors == ["first": 0])
            #expect(document.structureRuns == [
                Run(range: 9..<18, kind: .strong),
                Run(range: 14..<18, kind: .emphasis),
                Run(range: 39..<40, kind: .emphasis),
                Run(range: 41..<42, kind: .strong),
            ])
        }
    }
}
