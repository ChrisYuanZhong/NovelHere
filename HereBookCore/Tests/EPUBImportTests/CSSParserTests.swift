import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// The style sheet parser: tokens, rules, at-rules, values and the caps.
@Suite struct CSSParserTests {
    // MARK: Tokens

    @Test func tokenizerReadsNumbersDimensionsHashesStringsAndURLs() {
        let tokens = CSSTokenizer.tokenize(#"a.b#c{x:-1.5em 50% +2 1e2px "s\"q" url( x.png ) url("y") !important}/* c */"#)
            .filter { $0 != .whitespace }
        #expect(tokens == [
            .ident("a"), .delim("."), .ident("b"), .hash("c", isIdentifier: true), .openCurly, .ident("x"), .colon,
            .dimension(-1.5, unit: "em"), .percentage(50), .number(2), .dimension(100, unit: "px"),
            .string("s\"q"), .url("x.png"), .function("url"), .string("y"), .closeParen, .delim("!"),
            .ident("important"), .closeCurly,
        ])
    }

    @Test func escapesAndUnterminatedPiecesAreHandled() {
        #expect(CSSTokenizer.tokenize(#".\31 23"#) == [.delim("."), .ident("123")])
        #expect(CSSTokenizer.tokenize("\"open\nx") == [.badString, .whitespace, .ident("x")])
        #expect(CSSTokenizer.tokenize("/* never closed") == [])
        #expect(CSSTokenizer.tokenize("url(a b)") == [.badURL])
        #expect(CSSTokenizer.tokenize("<!-- p -->") == [.cdo, .whitespace, .ident("p"), .whitespace, .cdc])
    }

    // MARK: Rules

    @Test func rulesKeepSourceOrderAndOneEntryPerSelector() {
        let sheet = CSSStyleSheet(text: "p, .a { color: red } h1 { color: blue; }")
        #expect(sheet.rules.count == 3)
        #expect(sheet.rules.map(\.selector.subject.tag) == ["p", nil, "h1"])
        #expect(sheet.declarationBlocks[sheet.rules[0].block] == sheet.declarationBlocks[sheet.rules[1].block])
    }

    @Test func invalidDeclarationsAreDroppedAndTheRestKept() {
        // From the test book: "#black", a unitless indent and a stray "*/".
        // "*/ x: y" is one declaration that does not start with a name, so it goes too.
        let declarations = CSSDeclarationParser.parse("""
            color: #black; text-indent: 30; font-size: 60%; duokan-text-indent: 0em; */
            duokan-bleed: lefttopright; */; text-align: center
            """)
        #expect(declarations.map(\.property) == [.fontSize, .textAlign])
        #expect(declarations[0].value == .length(CSSLength(value: 60, unit: .percent)))
    }

    @Test func importantIsRead() {
        let declarations = CSSDeclarationParser.parse("color: red ! IMPORTANT; font-size: 2em")
        #expect(declarations.map(\.important) == [true, false])
    }

    @Test func atRulesOtherThanMediaAndImportAreSkipped() {
        let sheet = CSSStyleSheet(text: """
            @charset "utf-8";
            @font-face { font-family: x; src: url(x.ttf) }
            @page { margin: 0 }
            @keyframes spin { from { color: red } to { color: blue } }
            @supports (display: grid) { p { color: green } }
            p { color: black }
            """)
        #expect(sheet.rules.count == 1)
        #expect(sheet.rules[0].selector.subject.tag == "p")
    }

    @Test func mediaRulesKeepScreenAllAndKF8Only() {
        let sheet = CSSStyleSheet(text: """
            @media screen { .a { color: red } }
            @media all and (min-width: 1px) { .b { color: red } }
            @media amzn-kf8 { .c { color: red } }
            @media amzn-mobi { .d { color: red } }
            @media print { .e { color: red } }
            @media not print { .f { color: red } }
            @media only screen, print { .g { color: red } }
            @media amzn-et { .h { color: red } }
            @media tv-glasses { .i { color: red } }
            @media { .j { color: red } }
            """)
        #expect(sheet.rules.map { $0.selector.subject.classes[0] } == ["a", "c", "f", "g", "j"])
    }

    @Test func importsAreReadOnlyBeforeOtherRulesAndWithMatchingMedia() {
        let sheet = CSSStyleSheet(text: """
            @charset "utf-8";
            @import url(base.css);
            @import "print.css" print;
            @import url("screen.css") screen;
            p { color: red }
            @import "late.css";
            """)
        #expect(sheet.imports == ["base.css", "screen.css"])
    }

    @Test func strayBracesAndBrokenRulesDoNotLoseTheRest() {
        let sheet = CSSStyleSheet(text: "} p { color: red; ] } div {{ color: blue } } h1 { color: gray } .x[ { color: green }")
        #expect(sheet.rules.map(\.selector.subject.tag) == ["p", "h1"])
        // An unclosed "[" holds everything after it, as in CSS.
        #expect(CSSStyleSheet(text: ".x[ { color: green } h1 { color: gray }").rules.isEmpty)
    }

    // MARK: Values

    @Test func colorsInEverySyntax() {
        func parse(_ text: String) -> CSSColor? { CSSColor.parse(CSSTokenizer.tokenize(text)[...]) }
        #expect(parse("#b50a02") == CSSColor(hex: 0xB50A02))
        #expect(parse("#FFF") == .white)
        #expect(parse("#0008") == CSSColor(red: 0, green: 0, blue: 0, alpha: 0x88))
        #expect(parse("#11223344") == CSSColor(red: 0x11, green: 0x22, blue: 0x33, alpha: 0x44))
        #expect(parse("rgb(65, 105, 225)") == CSSColor(hex: 0x4169E1))
        #expect(parse("rgba(245, 245, 245, 0.8)") == CSSColor(red: 245, green: 245, blue: 245, alpha: 204))
        #expect(parse("rgb(100% 0% 0% / 50%)") == CSSColor(red: 255, green: 0, blue: 0, alpha: 128))
        #expect(parse("hsl(0, 100%, 50%)") == CSSColor(hex: 0xFF0000))
        #expect(parse("hsl(120deg 100% 25%)") == CSSColor(hex: 0x008000))
        #expect(parse("hsla(240, 100%, 50%, 1)") == CSSColor(hex: 0x0000FF))
        #expect(parse("MidnightBlue") == CSSColor(hex: 0x191970))
        #expect(parse("transparent") == .transparent)
        for bad in ["#black", "#12345", "rgb(1, 2)", "rgb(1, 2, 3, 4, 5)", "hsl(10%, 1%, 1%)", "notacolor", "rgb(1 2, 3)"] {
            #expect(parse(bad) == nil, "\(bad)")
        }
    }

    @Test func colorKeywordsAndWideKeywords() {
        #expect(CSSDeclarationParser.parse("color: currentColor").first?.value == .currentColor)
        #expect(CSSDeclarationParser.parse("color: inherit").first?.value == .inherit)
        #expect(CSSDeclarationParser.parse("color: initial").first?.value == .initial)
        #expect(CSSDeclarationParser.parse("color: unset").first?.value == .unset)
    }

    @Test func fontSizesInEveryUnit() {
        func size(_ value: String) -> CSSValue? {
            CSSDeclarationParser.parse("font-size: \(value)").first?.value
        }
        #expect(size("12pt") == .length(CSSLength(value: 16, unit: .px)))
        #expect(size("1.2em") == .length(CSSLength(value: 1.2, unit: .em)))
        #expect(size("2rem") == .length(CSSLength(value: 2, unit: .rem)))
        #expect(size("80%") == .length(CSSLength(value: 80, unit: .percent)))
        #expect(size("x-large") == .length(CSSLength(value: 24, unit: .px)))
        #expect(size("smaller") == .length(CSSLength(value: 1 / 1.2, unit: .em)))
        #expect(size("-1em") == nil)
        #expect(size("12") == nil)
        #expect(size("calc(1em + 2px)") == nil)
    }

    @Test func fontShorthandSetsSlantWeightAndSize() {
        let declarations = CSSDeclarationParser.parse("font: italic bold 12px/1.5 serif")
        #expect(declarations.map(\.property) == [.fontStyle, .fontWeight, .fontSize])
        #expect(declarations.map(\.value) == [.keyword(.italic), .weight(700), .length(CSSLength(value: 12, unit: .px))])
        #expect(CSSDeclarationParser.parse("font: 600 oblique small-caps 1em serif").map(\.value)
            == [.keyword(.italic), .weight(600), .length(CSSLength(value: 1, unit: .em))])
        // What the shorthand leaves out is reset.
        #expect(CSSDeclarationParser.parse("font: small-caps 1em serif").map(\.value)
            == [.keyword(.normal), .weight(400), .length(CSSLength(value: 1, unit: .em))])
        #expect(CSSDeclarationParser.parse("font: bolder 1em serif").map(\.value)
            == [.keyword(.normal), .keyword(.bolder), .length(CSSLength(value: 1, unit: .em))])
        #expect(CSSDeclarationParser.parse("font: heavy 12px serif").isEmpty)
        #expect(CSSDeclarationParser.parse("font: 1200 12px serif").isEmpty)
        // A family is required.
        #expect(CSSDeclarationParser.parse("font: 12px").isEmpty)
        #expect(CSSDeclarationParser.parse("font: inherit").map(\.property) == [.fontStyle, .fontWeight, .fontSize])
    }

    @Test func fontWeightAndStyle() {
        func weight(_ text: String) -> CSSValue? {
            let declarations = CSSDeclarationParser.parse("font-weight: \(text)")
            return declarations.first { $0.property == .fontWeight }?.value
        }
        #expect(weight("normal") == .weight(400))
        #expect(weight("bold") == .weight(700))
        #expect(weight("BOLD") == .weight(700))
        #expect(weight("bolder") == .keyword(.bolder))
        #expect(weight("lighter") == .keyword(.lighter))
        #expect(weight("100") == .weight(100))
        #expect(weight("900") == .weight(900))
        #expect(weight("550.4") == .weight(550))
        #expect(weight("inherit") == .inherit)
        #expect(weight("0") == nil)
        #expect(weight("1001") == nil)
        #expect(weight("heavy") == nil)
        #expect(weight("bold 700") == nil)
        #expect(weight("700px") == nil)

        func slant(_ text: String) -> CSSValue? {
            CSSDeclarationParser.parse("font-style: \(text)").first { $0.property == .fontStyle }?.value
        }
        #expect(slant("italic") == .keyword(.italic))
        #expect(slant("oblique") == .keyword(.italic))
        #expect(slant("oblique 10deg") == .keyword(.italic))
        #expect(slant("oblique -0.1rad") == .keyword(.italic))
        #expect(slant("oblique 0deg") == .keyword(.normal))
        #expect(slant("normal") == .keyword(.normal))
        #expect(slant("initial") == .initial)
        #expect(slant("oblique 10px") == nil)
        #expect(slant("italic bold") == nil)
        #expect(slant("slanted") == nil)
    }

    /// CSS Fonts 4 §2.2: relative weights from the parent's, and both properties inherit.
    @Test func relativeWeightsAndInheritance() {
        #expect([50, 100, 349, 350, 549, 550, 749, 899, 900, 950].map(CSSCascade.bolder)
            == [400, 400, 400, 700, 700, 900, 900, 900, 900, 950])
        #expect([50, 100, 549, 550, 749, 750, 900].map(CSSCascade.lighter) == [50, 100, 100, 400, 400, 700, 700])
        let path: [(String, String?)] = [("html", nil), ("body", nil), ("div", "box"), ("span", nil)]
        let inherited = computedStyle(".box { font-weight: 800; font-style: oblique }", path: path)
        #expect(inherited.fontWeight == 800 && inherited.italic)
        let reset = computedStyle(".box { font-weight: 800; font-style: oblique } span { font: initial }", path: path)
        #expect(reset.fontWeight == 400 && !reset.italic)
        // A browser's own: <b> is bolder than what it is in, <em> italic, <th> bold.
        #expect(computedStyle("", path: [("html", nil), ("body", nil), ("b", nil)]).fontWeight == 700)
        #expect(computedStyle("p { font-weight: 600 }", path: [("html", nil), ("p", nil), ("b", nil)]).fontWeight == 900)
        #expect(computedStyle("", path: [("html", nil), ("em", nil)]).italic)
        #expect(computedStyle("", path: [("html", nil), ("th", nil)]).fontWeight == 700)
    }

    @Test func positionAndOffsets() {
        #expect(CSSDeclarationParser.parse("position: relative").first?.value == .keyword(.relative))
        #expect(CSSDeclarationParser.parse("position: absolute").first?.value == .keyword(.none))
        #expect(CSSDeclarationParser.parse("position: relative absolute").isEmpty)
        #expect(CSSDeclarationParser.parse("top: -0.5em").first?.value == .length(CSSLength(value: -0.5, unit: .em)))
        #expect(CSSDeclarationParser.parse("bottom: auto").first?.value == .keyword(.auto))
        #expect(CSSDeclarationParser.parse("top: 10%").first?.value == .length(CSSLength(value: 10, unit: .percent)))
        #expect(CSSDeclarationParser.parse("top: high").isEmpty)
    }

    @Test func boxShorthandsGiveTheLeftValue() {
        func left(_ text: String) -> [CSSValue] {
            CSSDeclarationParser.parse(text).filter { $0.property == .marginLeft || $0.property == .paddingLeft }.map(\.value)
        }
        #expect(left("margin: 1em") == [.length(CSSLength(value: 1, unit: .em))])
        #expect(left("margin: 1em 2em") == [.length(CSSLength(value: 2, unit: .em))])
        #expect(left("margin: 1em 2em 3em") == [.length(CSSLength(value: 2, unit: .em))])
        #expect(left("margin: 1em 0 1em 3em") == [.length(CSSLength(value: 3, unit: .em))])
        #expect(left("margin: 0 auto") == [.length(.zero)])
        #expect(left("padding: 1px 2px 3px 4px 5px") == [])
        #expect(left("padding: -1px") == [])
    }

    @Test func borderShorthandsResetWhatTheyLeaveOut() {
        let declarations = CSSDeclarationParser.parse("border: 1px solid #ddd")
        #expect(declarations.count == 12)
        #expect(declarations.contains { $0.property == .borderLeftColor && $0.value == .color(CSSColor(hex: 0xDDDDDD)) })
        let side = CSSDeclarationParser.parse("border-inline-start: solid")
        #expect(side.map(\.property) == [.borderLeftWidth, .borderLeftStyle, .borderLeftColor])
        #expect(side.map(\.value) == [.length(CSSLength(value: 3, unit: .px)), .keyword(.visible), .currentColor])
        #expect(CSSDeclarationParser.parse("border: 1px solid red blue").isEmpty)
    }

    @Test func backgroundShorthandTakesTheColorOrResetsIt() {
        #expect(CSSDeclarationParser.parse("background: #fff url(a.png) no-repeat").first?.value == .color(.white))
        #expect(CSSDeclarationParser.parse("background: url(a.png) no-repeat").first?.value == .color(.transparent))
    }

    @Test func textDecorationAndVerticalAlign() {
        #expect(CSSDeclarationParser.parse("text-decoration: underline red wavy").first?.value
            == .decorationLines(underline: true, lineThrough: false))
        #expect(CSSDeclarationParser.parse("text-decoration-line: underline line-through").first?.value
            == .decorationLines(underline: true, lineThrough: true))
        #expect(CSSDeclarationParser.parse("text-decoration: none").first?.value
            == .decorationLines(underline: false, lineThrough: false))
        #expect(CSSDeclarationParser.parse("vertical-align: super").first?.value == .keyword(.superscript))
        #expect(CSSDeclarationParser.parse("vertical-align: duokan-middle-line").isEmpty)
    }

    // MARK: Caps

    @Test func anOversizedSheetIsCutAfterTheLastWholeRule() {
        let rule = ".a { color: red; margin-left: 1em; padding-left: 2em; font-size: 12px; text-indent: 0 }\n"
        let fitting = CSSStyleSheet.maxSize / rule.utf8.count
        let sheet = CSSStyleSheet(text: String(repeating: rule, count: fitting + 100))
        #expect(sheet.size <= CSSStyleSheet.maxSize)
        #expect((fitting - 1...fitting).contains(sheet.rules.count))
        #expect(sheet.declarationBlocks.last?.count == 5)
    }

    /// A font carried as a data URL ahead of the rules does not crowd them out: the insides of
    /// `url()`, strings and comments are not counted against `maxSize`.
    @Test func dataURLsDoNotCountAgainstTheSize() {
        let font = String(repeating: "QUJD", count: 300_000)
        for source in ["url(data:font/woff2;base64,\(font))", "url( 'data:font/woff2;base64,\(font)' )",
                       "URL(\"data:font/woff2;base64,\(font)\")"] {
            let sheet = CSSStyleSheet(data: Data("""
                @font-face { font-family: F; src: \(source) format("woff2") }
                /* \(font) */
                .red { color: #c00 }
                p { text-indent: 2em }
                """.utf8))
            #expect(sheet.rules.count == 2)
            #expect(sheet.size < 200)
        }
        // A "}" inside a string or a comment is no place to cut.
        let quoted = String(repeating: ".q::after { content: \"}\" } /* } */\n", count: 40_000)
        let cut = CSSStyleSheet.truncated(quoted)
        #expect(cut.size <= CSSStyleSheet.maxSize)
        #expect(cut.text.hasSuffix("*/ }") || cut.text.hasSuffix("\" }"))
        // Past `maxTextSize` nothing is looked at, counted or not.
        let padded = "/*" + String(repeating: " ", count: CSSStyleSheet.maxTextSize) + "*/ .a { color: red }"
        #expect(CSSStyleSheet(text: padded).rules.isEmpty)
    }

    /// CR and FF end a string as LF does, so a string opened before one does not hide the
    /// rules after it from the size count; an escaped CR LF continues the string.
    @Test func everyNewlineEndsAStringForTheSizeCount() {
        let rule = ".a { color: red; margin-left: 1em; padding-left: 2em; font-size: 12px; text-indent: 0 }\n"
        let rules = String(repeating: rule, count: CSSStyleSheet.maxSize / rule.utf8.count + 100)
        for newline in ["\r", "\u{0C}", "\r\n"] {
            let cut = CSSStyleSheet.truncated("p { content: \"open" + newline + rules)
            #expect(cut.size <= CSSStyleSheet.maxSize)
            #expect(cut.text.utf8.count <= CSSStyleSheet.maxSize + 100)
        }
        let continued = CSSStyleSheet.truncated("p { content: \"a\\\r\nb}\" } .x { color: red }")
        #expect(continued.size == CSSStyleSheet.truncated("p { content: \"ab}\" } .x { color: red }").size)
    }

    @Test func rulesPerSheetAreCapped() {
        let sheet = CSSStyleSheet(text: String(repeating: "a,b,c,d,e,f,g,h,i,j{color:red}", count: 2_100))
        #expect(sheet.rules.count == CSSStyleSheet.maxRules)
    }

    @Test func deepMediaNestingIsCutOff() {
        let open = String(repeating: "@media screen { ", count: 50)
        let close = String(repeating: "} ", count: 50)
        let sheet = CSSStyleSheet(text: open + "p { color: red }" + close + " h1 { color: blue }")
        #expect(!sheet.rules.contains { $0.selector.subject.tag == "p" })
        #expect(sheet.rules.contains { $0.selector.subject.tag == "h1" })
    }

    @Test func importsAreCappedInDepthAndCount() {
        // Every sheet imports two more: a tree with no end.
        var made = 0
        let source: (String, String?) -> (CSSStyleSheet, String?)? = { href, _ in
            made += 1
            return (CSSStyleSheet(text: "@import '\(href)a'; @import '\(href)b'; .\(href) { color: red }"), href)
        }
        var cascade = CSSCascade()
        cascade.add(CSSStyleSheet(text: "@import 'x'; p { color: red }"), name: "root", importedSheet: source)
        #expect(made <= CSSCascade.maxImports)
        #expect(cascade.sheets.count <= CSSCascade.maxImports + 1)
    }

    @Test func importCyclesAreCut() {
        let sheets = ["a.css": "@import 'b.css'; .a { color: red }", "b.css": "@import 'a.css'; .b { color: blue }"]
        var cascade = CSSCascade()
        cascade.add(CSSStyleSheet(text: sheets["a.css"]!), name: "a.css") { href, _ in
            sheets[href].map { (CSSStyleSheet(text: $0), href) }
        }
        #expect(cascade.sheets.count == 2)
    }

    @Test func rulesPerDocumentAreCapped() {
        let big = CSSStyleSheet(text: String(repeating: "a,b,c,d,e,f,g,h,i,j{color:red}", count: 1_500))
        var cascade = CSSCascade()
        cascade.add(big, name: "one") { _, _ in nil }
        cascade.add(big, name: "two") { _, _ in nil }
        #expect(cascade.sheets.map(\.limit).reduce(0, +) == CSSCascade.maxRules)
    }
}
