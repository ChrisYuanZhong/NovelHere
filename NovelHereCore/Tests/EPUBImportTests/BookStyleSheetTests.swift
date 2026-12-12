import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// Style sheets as books link them: through the archive, with imports, parsed once, and
/// through `HTMLConverter` for the other formats.
@Suite struct BookStyleSheetTests {
    static func opf(chapters: Int) -> String {
        let items = (1...chapters).map { "<item id='c\($0)' href='Text/c\($0).xhtml' media-type='application/xhtml+xml'/>" }
        let refs = (1...chapters).map { "<itemref idref='c\($0)'/>" }
        return """
            <?xml version="1.0" encoding="utf-8"?>
            <package version="2.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="id">styled</dc:identifier><dc:title>Styled</dc:title><dc:language>en</dc:language>
              </metadata>
              <manifest>\(items.joined())<item id="css" href="Styles/main.css" media-type="text/css"/></manifest>
              <spine>\(refs.joined())</spine>
            </package>
            """
    }

    static let body = BookStyleTests.body

    /// A book whose chapters link Styles/main.css, which imports Styles/parts/colors.css.
    static func book(chapters: [String], main: String, colors: String = ".red { color: #ff0000 }") -> EPUBBuilder {
        var builder = EPUBBuilder()
        builder.add("OEBPS/content.opf", opf(chapters: chapters.count))
        builder.add("OEBPS/Styles/main.css", main)
        builder.add("OEBPS/Styles/parts/colors.css", colors)
        for (index, body) in chapters.enumerated() {
            builder.add("OEBPS/Text/c\(index + 1).xhtml", xhtml(
                head: "<link rel='stylesheet' type='text/css' href='../Styles/main.css'/>", body: body))
        }
        return builder
    }

    @Test func linkedSheetsAndTheirImportsStyleTheChapters() throws {
        let builder = Self.book(
            chapters: [Self.body + "<p class='red'>red</p><p class='blue'>blue</p>"],
            main: "@import url(parts/colors.css); .blue { color: #0000ff }")
        let chapter = try builder.withBook { try $0.convert(at: 0) }
        #expect(chapter.kinds(at: "red") == [color(0xFF0000)])
        #expect(chapter.kinds(at: "blue") == [color(0x0000FF)])
    }

    @Test func aSheetsOwnRulesComeAfterItsImports() throws {
        let builder = Self.book(
            chapters: [Self.body + "<p class='red'>red</p>"],
            main: "@import 'parts/colors.css'; .red { color: #00ff00 }")
        let chapter = try builder.withBook { try $0.convert(at: 0) }
        #expect(chapter.kinds(at: "red") == [color(0x00FF00)])
    }

    @Test func alternateAndMissingSheetsAreLeftOut() throws {
        var builder = Self.book(chapters: [Self.body], main: ".a { color: #ff0000 }")
        builder.add("OEBPS/Text/c1.xhtml", xhtml(head: """
            <link rel='alternate stylesheet' href='../Styles/main.css'/>
            <link rel='stylesheet' href='../Styles/missing.css'/>
            <link rel='stylesheet' href='http://example.com/x.css'/>
            <link rel='stylesheet' href='#self'/>
            """, body: Self.body + "<p class='a'>aaa</p>"))
        let chapter = try builder.withBook { try $0.convert(at: 0) }
        #expect(chapter.kinds(at: "aaa").isEmpty)
    }

    @Test func onlyTheRunsDependOnTheStyleSheets() throws {
        let chapter = Self.body + """
            <h2 id="h">Title <span class='red'>red</span></h2><p class='red'>a<img src='../Images/x.png' alt='pic'/>b</p>
            <div class='box' id='box'><p>boxed <a id='n1' href='#h'>1</a></p></div><p style='display:none'>hidden</p>
            """
        var builder = Self.book(chapters: [chapter], main: """
            @import 'parts/colors.css'; .box { border: 1px solid #ccc; display: none } h2 { text-align: center }
            p { text-indent: 2em; font-size: 1.1em }
            """)
        builder.add("OEBPS/Images/x.png", data: Data([0x89, 0x50, 0x4E, 0x47]))
        let (styled, plain) = try builder.withBook { book in
            (try book.convert(at: 0), try book.convert(at: 0, linkingStylesheets: false))
        }
        #expect(styled.text == plain.text)
        #expect(styled.attachments == plain.attachments)
        #expect(styled.anchors == plain.anchors)
        #expect(styled.styleRuns != plain.styleRuns)
    }

    private final class Counter {
        var count = 0
    }

    @Test func eachSheetIsParsedOncePerBook() throws {
        let loads = Counter()
        let cache = HTMLStylesheetCache()
        let css = Data(".red { color: #ff0000 }".utf8)
        for index in 0..<5 {
            let page = Data(xhtml(head: "<link rel='stylesheet' href='style.css'/>",
                                  body: Self.body + "<p class='red'>red \(index)</p>").utf8)
            let document = try #require(HTMLConverter.convert(
                page, resolveResource: { $0 == "style.css" ? "OEBPS/style.css" : nil },
                loadStylesheet: { name in
                    loads.count += 1
                    return name == "OEBPS/style.css" ? css : nil
                },
                stylesheetCache: cache))
            #expect(document.styleRuns.contains { $0.kind == color(0xFF0000) })
        }
        #expect(loads.count == 1)
    }

    @Test func theCacheHoldsABoundedNumberOfSheets() {
        let cache = HTMLStylesheetCache()
        let loads = Counter()
        func ask(_ index: Int) {
            _ = cache.sheet(named: "s\(index).css") {
                loads.count += 1
                return Data(".c\(index) { color: red }".utf8)
            }
        }
        for index in 0..<(HTMLStylesheetCache.maxSheets + 10) { ask(index) }
        #expect(loads.count == HTMLStylesheetCache.maxSheets + 10)
        ask(0)
        #expect(loads.count == HTMLStylesheetCache.maxSheets + 10)
        ask(HTMLStylesheetCache.maxSheets + 5)
        #expect(loads.count == HTMLStylesheetCache.maxSheets + 11)
    }

    /// The cache counts what the parsed sheets hold, not their text: a selector list of 20,000
    /// one-letter selectors is 40 KB of text and about 3 MB parsed.
    @Test func theCacheCountsParsedSize() {
        let text = String(repeating: "a,", count: 20_000) + "a { color: red }"
        let sheet = CSSStyleSheet(text: text)
        #expect(sheet.cost >= 3_000_000)
        let cache = HTMLStylesheetCache()
        let loads = Counter()
        func ask(_ index: Int) {
            _ = cache.sheet(named: "s\(index).css") {
                loads.count += 1
                return Data(text.utf8)
            }
        }
        for index in 0..<8 { ask(index) }
        #expect(loads.count == 8)
        let kept = HTMLStylesheetCache.maxCost / sheet.cost
        for index in 0..<8 { ask(index) }
        #expect(loads.count == 8 + 8 - kept)
    }

    /// A document asks for no more sheets once it has been offered as much as it applies:
    /// linking 64 large sheets parses a few of them, not all 64 again for every chapter.
    @Test func aDocumentStopsAskingForSheetsAtItsCap() throws {
        let loads = Counter()
        let sheetSize = 600_000
        let links = (0..<ContentConverter.maxStyleElements).map { "<link rel='stylesheet' href='s\($0).css'/>" }.joined()
        let page = Data(xhtml(head: links, body: Self.body + "<p class='a0'>styled</p>").utf8)
        let document = try #require(HTMLConverter.convert(
            page, resolveResource: { $0 },
            loadStylesheet: { name in
                loads.count += 1
                return Data((".a\(loads.count - 1) { color: #ff0000 }" + String(repeating: " ", count: sheetSize)).utf8)
            }))
        #expect(document.styleRuns == [ChapterContent.StyleRun(
            range: try #require(document.text.utf16Range(of: "styled")), kind: color(0xFF0000))])
        #expect(loads.count <= CSSCascade.maxSize / sheetSize + 1)
    }

    @Test func htmlConverterReadsKindleFlowSheets() throws {
        // How the MOBI importer hands KF8's CSS flows over.
        let page = Data(xhtml(head: "<link rel='stylesheet' href='kindle:flow:0001?mime=text/css'/>",
                              body: Self.body + "<p class='calibre3'>styled</p>").utf8)
        let document = try #require(HTMLConverter.convert(
            page, resolveResource: { $0.hasPrefix("kindle:flow:") ? $0 : nil },
            loadStylesheet: { $0 == "kindle:flow:0001?mime=text/css"
                ? Data("@media amzn-mobi { .calibre3 { color: red } } @media amzn-kf8 { .calibre3 { color: #00f } }".utf8)
                : nil }))
        #expect(document.styleRuns == [ChapterContent.StyleRun(
            range: try #require(document.text.utf16Range(of: "styled")), kind: color(0x0000FF))])
    }

    @Test func htmlConverterWithoutSheetsStillReadsStyleElementsAndAttributes() throws {
        let page = Data(xhtml(head: "<style>.u { text-decoration: underline }</style>",
                              body: Self.body + "<p><span class='u'>under</span> <span style='color:#ff0000'>red</span></p>").utf8)
        let document = try #require(HTMLConverter.convert(page, resolveResource: { _ in nil }))
        #expect(document.styleRuns.map(\.kind) == [.underline, color(0xFF0000)])
    }

    @Test func aSheetTooLargeForTheArchiveLimitIsLeftOut() throws {
        // Over EPUBBook.maxStylesheetEntrySize: not even read.
        let huge = String(repeating: "/* padding */", count: EPUBBook.maxStylesheetEntrySize / 13 + 10) + ".a { color: red }"
        let builder = Self.book(chapters: [Self.body + "<p class='a'>aaa</p>"], main: huge)
        let chapter = try builder.withBook { try $0.convert(at: 0) }
        #expect(chapter.kinds(at: "aaa").isEmpty)
    }
}
