import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// Seeded random input for the style sheet parser and the styled converter: whatever the
/// bytes, they return, without trapping or stalling, and the text never depends on them.
@Suite struct CSSFuzzTests {
    static let sheet = """
        @charset "utf-8"; @import url("a.css") screen; @media screen and (max-width: 10px) { p { color: red } }
        @media amzn-kf8 { .k { color: #00f; font-size: 1.2em } } @font-face { font-family: x; src: url(x.ttf) }
        body { color: #333; font: italic bold 12px/1.4 "Song", serif } p { text-indent: 2em; margin: 0 0 0 1.5em }
        h2.head > b, .a .b:first-child, #id[lang|="zh"]:not(.x) { color: rgba(10, 20, 30, .5) !important }
        .box { border: 1px solid hsl(120deg 50% 50%); background: #fafafa url(bg.png) no-repeat; padding-left: 2em }
        sup, .fn { vertical-align: super; font-size: smaller } .u { text-decoration: underline line-through red }
        .esc\\31 23 { color: #abc } p::before { content: "\\201C" } a:hover { color: red }
        """

    static let alphabet: [String] = [
        "{", "}", "(", ")", "[", "]", ";", ":", ",", ".", "#", "@", "!", "*", ">", "+", "~", "|", "=", "\"", "'",
        "\\", "/*", "*/", " ", "\n", "-", "%", "url(", "rgb(", "@media ", "@import ", "important", "color", "p",
        "1e999", "-0", "0x", "\u{0}", "\u{FFFD}", "漢", "😀", "--", "<!--", "-->",
    ]

    @Test func randomMutationsOfAStyleSheetParse() {
        var generator = SeededGenerator(seed: 0xC55_F022)
        let base = Array(Self.sheet.unicodeScalars)
        for _ in 0..<400 {
            var scalars = base
            for _ in 0..<Int.random(in: 1...12, using: &generator) {
                let position = Int.random(in: 0...scalars.count, using: &generator)
                switch Int.random(in: 0..<4, using: &generator) {
                case 0 where position < scalars.count:
                    scalars.remove(at: position)
                case 1:
                    let piece = Self.alphabet.randomElement(using: &generator) ?? ""
                    scalars.insert(contentsOf: piece.unicodeScalars, at: position)
                case 2:
                    scalars = Array(scalars.prefix(position))
                default:
                    let value = UInt32.random(in: 0...0x2FFFF, using: &generator)
                    if let scalar = Unicode.Scalar(value) { scalars.insert(scalar, at: position) }
                }
            }
            let text = String(String.UnicodeScalarView(scalars))
            let parsed = CSSStyleSheet(text: text)
            #expect(parsed.rules.count <= CSSStyleSheet.maxRules)
            _ = CSSDeclarationParser.parse(text)
        }
    }

    @Test func randomBytesParse() {
        var generator = SeededGenerator(seed: 0xB17E5)
        for _ in 0..<200 {
            let count = Int.random(in: 0...4096, using: &generator)
            let bytes = Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
            _ = CSSStyleSheet(data: bytes)
            let tokens = (0..<Int.random(in: 0...200, using: &generator)).map { _ in
                Self.alphabet.randomElement(using: &generator) ?? ""
            }
            _ = CSSStyleSheet(text: tokens.joined())
        }
    }

    @Test func pathologicalNestingParses() {
        let depth = 100_000
        for text in [
            String(repeating: "(", count: depth), String(repeating: "{", count: depth),
            String(repeating: "[", count: depth) + "p { color: red }",
            "p { color: " + String(repeating: "rgb(", count: depth) + " }",
            String(repeating: "@media screen {", count: depth),
            "p" + String(repeating: ":not(", count: depth) + " { color: red }",
            "p" + String(repeating: ":not(", count: depth) + "a" + String(repeating: ")", count: depth) + " { color: red }",
            String(repeating: "a ", count: depth) + "{ color: red }",
        ] {
            let sheet = CSSStyleSheet(text: text)
            #expect(sheet.rules.count <= 1)
        }
    }

    /// Balanced `:not(` nesting is refused at the second level, not parsed level by level: no
    /// recursion as deep as the nesting on the small stack the importers run on, and no
    /// quadratic time.
    @Test func nestedNotSelectorsAreDroppedOnASmallStack() async {
        let depth = 100_000
        let text = "p" + String(repeating: ":not(", count: depth) + "a" + String(repeating: ")", count: depth)
            + " { color: red } q { color: blue }"
        let clock = ContinuousClock()
        let start = clock.now
        let tags = await onSmallStack { CSSStyleSheet(text: text).rules.map(\.selector.subject.tag) }
        #expect(tags == ["q"])
        #expect(clock.now - start < .seconds(10))
        #expect(CSSStyleSheet(text: "p:not(:not(.a)) { color: red }").rules.isEmpty)
    }

    @Test func notTakesAtMostThirtyTwoArguments() {
        func list(_ count: Int) -> String { (0..<count).map { ".a\($0)" }.joined(separator: ", ") }
        #expect(CSSStyleSheet(text: "p:not(\(list(32))) { color: red }").rules.count == 1)
        #expect(CSSStyleSheet(text: "p:not(\(list(33))) { color: red } q { color: blue }").rules.count == 1)
    }

    /// One `:not()` with a huge argument list against many paragraphs: the selector is
    /// dropped, where testing every argument for every paragraph took minutes.
    @Test func aLongNotListEndsQuickly() throws {
        let css = "#q { color: red } p:not(" + (0..<20_000).map { ".a\($0)" }.joined(separator: ",") + ") { color: blue }"
        let paragraphs = (0..<1_000).map { "<p id='p\($0)' class='x y z'>Paragraph \($0).</p>" }.joined()
        let clock = ContinuousClock()
        var document: ConvertedDocument?
        let time = try clock.measure { document = try styled(css, paragraphs) }
        #expect(time < .seconds(10))
        #expect(document?.formattingRuns.isEmpty == true)
    }

    /// Attribute tests against huge values: a value past `maxAttributeValueLength` is only
    /// there for `[name]`, and the ones under it spend the budget by their length.
    @Test func longAttributeValuesEndQuickly() throws {
        let css = (0..<2_000).map { "[title~=\"k\($0)\"] { color: red }" }.joined(separator: " ")
            + " [title] { text-decoration: underline } [title^=\"ab\"] { color: #00f }"
        let huge = String(repeating: "ab ", count: 170_000)
        let near = String(repeating: "ab ", count: 1_300)
        let body = (0..<4).map { "<div><p title='\(huge)\($0)'>Huge \($0).</p></div>" }.joined()
            + (0..<300).map { "<p title='\(near)\($0)'>Near \($0).</p>" }.joined()
        let clock = ContinuousClock()
        var document: ConvertedDocument?
        let time = try clock.measure { document = try styled(css, body) }
        #expect(time < .seconds(10))
        let converted = try #require(document)
        #expect(converted.text == (try convert(xhtml(body: body))).text)
        let small = try styled("[title] { text-decoration: underline } [title^=\"ab\"] { color: #00f }",
                               BookStyleTests.body + "<p title='\(huge)'>huge</p><p title='ab c'>short</p>")
        #expect(small.kinds(at: "huge") == [.underline])
        #expect(Set(small.kinds(at: "short")) == [.underline, color(0x0000FF)])
    }

    /// Paragraph runs for a paragraph of thousands of stretches are read once, not once per
    /// stretch.
    @Test func aLongCenteredParagraphOfManyStretchesEndsQuickly() throws {
        let words = (0..<8_000).map { "<i>w\($0)</i> x " }.joined()
        let clock = ContinuousClock()
        var document: ConvertedDocument?
        let time = try clock.measure {
            document = try styled(".c { text-align: center }", BookStyleTests.body + "<p class='c'>\(words)</p>")
        }
        #expect(time < .seconds(10))
        let converted = try #require(document)
        let paragraph = try #require(converted.range(of: "w0 x w1"))
        let centered = converted.styleRuns.filter { $0.kind == .alignment(.center) }
        #expect(centered.count == 1)
        #expect(centered.first?.range.lowerBound == paragraph.lowerBound)
        #expect(centered.first?.range.upperBound == converted.text.utf16.count)
    }

    @Test func aSheetMadeToBeSlowEndsQuickly() throws {
        // Thousands of backtracking selectors against deep nesting and paragraphs that share
        // no style: the document's match budget runs out, and the conversion ends.
        let chain = "section " + Array(repeating: "div", count: 29).joined(separator: " ") + " p"
        let css = (0..<2_000).map { "\(chain).c\($0 % 7), " }.joined() + "x { color: red }"
        let paragraphs = (0..<300).map { "<p class='c\($0 % 7) u\($0)'>Paragraph \($0).</p>" }.joined()
        let body = String(repeating: "<div>", count: 200) + paragraphs + String(repeating: "</div>", count: 200)
        let clock = ContinuousClock()
        var document: ConvertedDocument?
        let time = try clock.measure { document = try styled(css, body) }
        #expect(time < .seconds(10))
        #expect(document?.text == (try convert(xhtml(body: body))).text)
    }

    /// When the budget runs out, the whole document goes without the sheets: before, the
    /// paragraphs styled before it ran out were in the sheet's size and color and the rest
    /// were not, and one half got runs the book never had.
    @Test func aSpentBudgetLeavesTheWholeDocumentWithoutTheSheets() throws {
        let chain = "section " + Array(repeating: "div", count: 29).joined(separator: " ") + " p"
        let css = "p { font-size: 1.1em; color: #333 } " + (0..<2_000).map { "\(chain).c\($0 % 7), " }.joined()
            + "x { color: red }"
        let paragraphs = (0..<300).map { "<p class='c\($0 % 7) u\($0)'>Paragraph \($0).</p>" }.joined()
            + "<p style='color: #ff0000'>inline</p>"
        let body = String(repeating: "<div>", count: 200) + paragraphs + String(repeating: "</div>", count: 200)
        let document = try styled(css, body)
        #expect(document.text == (try convert(xhtml(body: body))).text)
        let inline = try #require(document.range(of: "inline"))
        #expect(document.formattingRuns == [ChapterContent.StyleRun(range: inline, kind: color(0xFF0000))])
    }

    /// Thousands of paragraphs with an id each, under a sheet that names one id: the ids no
    /// rule names do not keep the paragraphs from sharing their style, so the budget lasts.
    @Test func idsNoRuleNamesDoNotSpendTheBudget() throws {
        let rules = (0..<40).map { ".wrap\($0) p { margin-left: 0 }" }.joined(separator: " ")
        let css = "#title { color: #800000 } p { font-size: 1.1em; color: #333333 } " + rules
        let paragraphs = (0..<7_000).map { "<p id='p\($0)'>Paragraph number \($0) of the chapter.</p>" }.joined()
        let document = try styled(css, "<h1 id='title'>Title</h1><div>" + paragraphs + "</div>")
        #expect(document.formattingRuns.map(\.kind) == [color(0x800000)])
    }

    @Test func randomlyStyledDocumentsKeepTheirText() throws {
        var generator = SeededGenerator(seed: 0x5EED_0F_57)
        let body = """
            <h2 class="head">Title <b>bold</b></h2><p class="a">One <span class="k">two</span> three.</p>
            <div class="box"><p class="b">Four <sup>5</sup> <img src="x.png"/> six.</p></div>
            <span class="fn"><p>Seven <a id="n" href="#t">8</a>.</p></span><blockquote><p>Nine.</p></blockquote>
            """
        let plain = try convert(xhtml(body: body))
        for _ in 0..<150 {
            var scalars = Array(Self.sheet.unicodeScalars)
            for _ in 0..<Int.random(in: 0...8, using: &generator) {
                let position = Int.random(in: 0...scalars.count, using: &generator)
                let piece = Self.alphabet.randomElement(using: &generator) ?? ""
                scalars.insert(contentsOf: piece.unicodeScalars, at: position)
            }
            // Only the style sheet and the style attribute vary; the markup stays well-formed.
            func markupSafe(_ text: String) -> String {
                String(String.UnicodeScalarView(text.unicodeScalars.filter { !"<&\"\u{0}".unicodeScalars.contains($0) }))
            }
            let css = markupSafe(String(String.UnicodeScalarView(scalars)))
            let inline = markupSafe(Self.alphabet.randomElement(using: &generator) ?? "")
            let page = xhtml(head: "<style>\(css)</style>", body: body.replacingOccurrences(
                of: "class=\"a\"", with: "class=\"a\" style=\"\(inline)color:red\""))
            let document = try convert(page)
            #expect(document.text == plain.text)
            #expect(document.attachments == plain.attachments)
            #expect(document.anchors == plain.anchors)
            for run in document.styleRuns {
                #expect(run.range.lowerBound >= 0 && run.range.upperBound <= document.text.utf16.count && !run.range.isEmpty)
            }
        }
    }
}
